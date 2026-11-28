import asyncio
import json
import logging
from datetime import datetime, timezone
from uuid import uuid4

import aio_pika

from app.mensajeria import rabbitmq_config

logger = logging.getLogger(__name__)

_connection = None
_channel = None
_exchange = None
_connection_lock = asyncio.Lock()
_CONNECT_TIMEOUT = 2
_PUBLISH_TIMEOUT = 2


async def iniciar_publicador() -> bool:
    global _connection, _channel, _exchange

    if not rabbitmq_config.RABBITMQ_ENABLED:
        return False
    async with _connection_lock:
        if _connection is not None and not _connection.is_closed:
            return True
        try:
            _connection = await asyncio.wait_for(
                aio_pika.connect_robust(
                    rabbitmq_config.RABBITMQ_URL, timeout=_CONNECT_TIMEOUT
                ),
                timeout=_CONNECT_TIMEOUT,
            )
            _channel = await _connection.channel()
            _exchange = await _channel.declare_exchange(
                rabbitmq_config.RABBITMQ_EXCHANGE,
                aio_pika.ExchangeType.TOPIC,
                durable=True,
            )
            return True
        except Exception:
            logger.exception("No se pudo iniciar el publicador RabbitMQ")
            try:
                await cerrar_publicador()
            except Exception:
                logger.exception("No se pudo cerrar la conexion parcial de RabbitMQ")
            return False


async def cerrar_publicador() -> None:
    global _connection, _channel, _exchange
    connection = _connection
    _connection = None
    _channel = None
    _exchange = None
    if connection is not None and not connection.is_closed:
        await connection.close()


async def publicar_evento(
    routing_key: str,
    payload: dict,
    trace_id: str,
    event_id: str | None = None,
) -> bool:
    if not rabbitmq_config.RABBITMQ_ENABLED:
        logger.warning(
            "[trace_id=%s]|Publicacion omitida; RabbitMQ esta deshabilitado",
            trace_id,
        )
        return False

    event_id = event_id or str(uuid4())
    sobre = {
        "event_id": event_id,
        "event_type": routing_key,
        "ocurrido_en": datetime.now(timezone.utc).isoformat(),
        "trace_id": trace_id,
        "datos": payload,
    }

    try:
        if _exchange is None or _connection is None or _connection.is_closed:
            if not await iniciar_publicador():
                logger.warning(
                    "[trace_id=%s]|No se pudo conectar a RabbitMQ para publicar",
                    trace_id,
                )
                return False

        mensaje = aio_pika.Message(
            body=json.dumps(sobre, default=str).encode("utf-8"),
            content_type="application/json",
            delivery_mode=aio_pika.DeliveryMode.PERSISTENT,
            correlation_id=trace_id,
            message_id=event_id,
        )
        await asyncio.wait_for(
            _exchange.publish(mensaje, routing_key=routing_key),
            timeout=_PUBLISH_TIMEOUT,
        )
        return True
    except Exception:
        logger.exception(
            "[trace_id=%s]|Fallo al publicar evento en RabbitMQ|routing_key=%s",
            trace_id,
            routing_key,
        )
        return False
