import asyncio
import json
import logging
from uuid import UUID

import aio_pika
from aio_pika.abc import AbstractIncomingMessage
from pydantic import ValidationError

from app.errores.exceptionsSemanticos import (
    DependenciaNoDisponible,
    ErrorEvento_id,
    ErrorTimeStamp,
)
from app.esquemas.esquemas import EstadoOperativo
from app.mensajeria import rabbitmq_config
from app.servicios.actEstadoOperativo import ServicioEstadoOperativo

logger = logging.getLogger(__name__)
_connection = None


async def procesar_mensaje_estado_operativo(
    mensaje: AbstractIncomingMessage,
) -> None:
    trace_id = mensaje.correlation_id or "sin-trace-id"
    try:
        contenido = json.loads(mensaje.body.decode("utf-8"))
        datos = (
            contenido.get("datos", contenido)
            if isinstance(contenido, dict)
            else None
        )
        if not isinstance(datos, dict):
            raise ValueError("El contenido del evento debe ser un objeto JSON")

        conductor_id = UUID(str(datos["conductor_id"]))
        estado = EstadoOperativo.model_validate(
            {
                "event_id": datos.get("event_id"),
                "connected": datos["connected"],
                "available": datos["available"],
                "timestamp_evento": datos.get("timestamp_evento"),
            }
        )
    except (
        UnicodeDecodeError,
        json.JSONDecodeError,
        KeyError,
        TypeError,
        ValueError,
        ValidationError,
    ) as exc:
        logger.warning(
            "[trace_id=%s]|Mensaje de estado operativo invalido|error=%s",
            trace_id,
            exc,
        )
        await mensaje.reject(requeue=False)
        return

    if isinstance(contenido, dict):
        trace_id = contenido.get("trace_id") or trace_id

    try:
        ServicioEstadoOperativo.actualizar_estado(
            conductor_id=conductor_id,
            body=estado,
            trace_id=trace_id,
        )
    except (ErrorEvento_id, ErrorTimeStamp) as exc:
        logger.info(
            "[trace_id=%s]|Evento de estado operativo ya procesado o atrasado|detalle=%s",
            trace_id,
            exc,
        )
        await mensaje.ack()
    except DependenciaNoDisponible as exc:
        logger.warning(
            "[trace_id=%s]|Redis no disponible; se reencola evento|detalle=%s",
            trace_id,
            exc,
        )
        await mensaje.reject(requeue=True)
    except Exception:
        logger.exception(
            "[trace_id=%s]|Fallo inesperado al procesar estado operativo",
            trace_id,
        )
        await mensaje.reject(requeue=True)
    else:
        await mensaje.ack()


async def consumir_eventos_estado_operativo() -> None:
    global _connection

    while True:
        try:
            _connection = await aio_pika.connect_robust(
                rabbitmq_config.RABBITMQ_URL, timeout=2
            )
            canal = await _connection.channel()
            intercambio = await canal.declare_exchange(
                rabbitmq_config.RABBITMQ_EXCHANGE,
                aio_pika.ExchangeType.TOPIC,
                durable=True,
            )
            clave_dlq = f"{rabbitmq_config.RABBITMQ_COLA_ESTADO_OP}.dlq"
            cola_dlq = await canal.declare_queue(clave_dlq, durable=True)
            await cola_dlq.bind(intercambio, routing_key=clave_dlq)

            cola = await canal.declare_queue(
                rabbitmq_config.RABBITMQ_COLA_ESTADO_OP,
                durable=True,
                arguments={
                    "x-dead-letter-exchange": rabbitmq_config.RABBITMQ_EXCHANGE,
                    "x-dead-letter-routing-key": clave_dlq,
                },
            )
            await cola.bind(
                intercambio,
                routing_key=rabbitmq_config.RABBITMQ_ROUTING_KEY_ESTADO_OP,
            )
            await cola.consume(procesar_mensaje_estado_operativo)
            await asyncio.Future()
        except asyncio.CancelledError:
            raise
        except Exception:
            logger.exception("No se pudo iniciar el consumidor RabbitMQ")
            await asyncio.sleep(5)
        finally:
            try:
                if _connection is not None and not _connection.is_closed:
                    await _connection.close()
            except Exception:
                logger.exception("No se pudo cerrar la conexion del consumidor RabbitMQ")
            finally:
                _connection = None


async def cerrar_consumidor() -> None:
    global _connection
    if _connection is not None and not _connection.is_closed:
        await _connection.close()
    _connection = None
