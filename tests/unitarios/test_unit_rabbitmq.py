import asyncio
import json
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import aio_pika
import pytest

from app.errores.exceptionsSemanticos import (
    DependenciaNoDisponible,
    ErrorEvento_id,
    ErrorTimeStamp,
)
from app.mensajeria import rabbitmq_config
from app.mensajeria import consumidor, publicador


def ejecutar(coroutine):
    return asyncio.run(coroutine)


def test_config_url_usa_host_externo_o_interno(monkeypatch):
    monkeypatch.delenv("RABBITMQ_URL", raising=False)
    monkeypatch.setenv("FRAMEWORK_TESTING_EXTERNO", "TRUE")
    monkeypatch.setenv("RABBITMQ_EXTERNAL_HOST", "mq.example")
    assert rabbitmq_config._crear_url() == (
        "amqp://guest:guest@mq.example:5672/"
    )

    monkeypatch.setenv("FRAMEWORK_TESTING_EXTERNO", "FALSE")
    monkeypatch.setenv("RABBITMQ_HOST", "rabbitmq-internal")
    assert rabbitmq_config._crear_url() == (
        "amqp://guest:guest@rabbitmq-internal:5672/"
    )
    monkeypatch.setenv("RABBITMQ_URL", "amqp://explicit-url/")
    assert rabbitmq_config._crear_url() == "amqp://explicit-url/"


def test_publicar_evento_publica_sobre_persistente(monkeypatch):
    intercambio = SimpleNamespace(publish=AsyncMock())
    conexion = SimpleNamespace(is_closed=False)
    monkeypatch.setattr(rabbitmq_config, "RABBITMQ_ENABLED", True)
    monkeypatch.setattr(publicador, "_connection", conexion)
    monkeypatch.setattr(publicador, "_exchange", intercambio)

    resultado = ejecutar(
        publicador.publicar_evento(
            "m4.ruta.estimada",
            {"eta_minutos": 12},
            trace_id="trace-123",
            event_id="event-456",
        )
    )

    assert resultado is True
    mensaje = intercambio.publish.await_args.args[0]
    sobre = json.loads(mensaje.body)
    assert sobre["event_id"] == "event-456"
    assert sobre["event_type"] == "m4.ruta.estimada"
    assert sobre["trace_id"] == "trace-123"
    assert sobre["datos"] == {"eta_minutos": 12}
    assert mensaje.delivery_mode == aio_pika.DeliveryMode.PERSISTENT
    assert mensaje.correlation_id == "trace-123"
    assert mensaje.message_id == "event-456"
    assert sobre["ocurrido_en"].endswith("+00:00")


def test_publicar_evento_falla_si_esta_deshabilitado(monkeypatch):
    monkeypatch.setattr(publicador, "_connection", None)
    monkeypatch.setattr(publicador, "_exchange", None)
    monkeypatch.setattr(rabbitmq_config, "RABBITMQ_ENABLED", False)

    assert ejecutar(
        publicador.publicar_evento("evento.test", {}, trace_id="trace-fail")
    ) is False


def test_publicar_evento_falla_si_broker_no_disponible(monkeypatch):
    monkeypatch.setattr(publicador, "_connection", None)
    monkeypatch.setattr(publicador, "_exchange", None)
    monkeypatch.setattr(rabbitmq_config, "RABBITMQ_ENABLED", True)
    monkeypatch.setattr(
        publicador.aio_pika,
        "connect_robust",
        AsyncMock(side_effect=OSError("broker offline")),
    )

    assert ejecutar(
        publicador.publicar_evento("evento.test", {}, trace_id="trace-fail")
    ) is False


def crear_mensaje(datos):
    return SimpleNamespace(
        body=json.dumps(datos).encode("utf-8"),
        correlation_id="trace-test",
        ack=AsyncMock(),
        reject=AsyncMock(),
    )


def evento_estado():
    return {
        "conductor_id": "018f1f20-7b4a-7cc2-9d41-66382a18cc5a",
        "connected": True,
        "available": True,
        "event_id": "018f1f20-7b4a-7cc2-9d41-66382a18cc5b",
        "timestamp_evento": "2026-11-28T12:00:00Z",
        "trace_id": "trace-evento",
    }


def test_consumidor_confirma_evento_nuevo(monkeypatch):
    actualizar = Mock()
    monkeypatch.setattr(
        consumidor.ServicioEstadoOperativo, "actualizar_estado", actualizar
    )
    mensaje = crear_mensaje(evento_estado())

    ejecutar(consumidor.procesar_mensaje_estado_operativo(mensaje))

    actualizar.assert_called_once()
    assert actualizar.call_args.kwargs["trace_id"] == "trace-evento"
    mensaje.ack.assert_awaited_once()
    mensaje.reject.assert_not_awaited()


@pytest.mark.parametrize("error", [ErrorEvento_id(), ErrorTimeStamp()])
def test_consumidor_confirma_eventos_duplicados_o_atrasados(monkeypatch, error):
    monkeypatch.setattr(
        consumidor.ServicioEstadoOperativo,
        "actualizar_estado",
        Mock(side_effect=error),
    )
    mensaje = crear_mensaje(evento_estado())

    ejecutar(consumidor.procesar_mensaje_estado_operativo(mensaje))

    mensaje.ack.assert_awaited_once()
    mensaje.reject.assert_not_awaited()


def test_consumidor_rechaza_payload_invalido_sin_reencolar():
    mensaje = crear_mensaje({"conductor_id": "invalido"})

    ejecutar(consumidor.procesar_mensaje_estado_operativo(mensaje))

    mensaje.reject.assert_awaited_once_with(requeue=False)
    mensaje.ack.assert_not_awaited()


def test_consumidor_reencola_si_redis_no_esta_disponible(monkeypatch):
    monkeypatch.setattr(
        consumidor.ServicioEstadoOperativo,
        "actualizar_estado",
        Mock(side_effect=DependenciaNoDisponible()),
    )
    mensaje = crear_mensaje(evento_estado())

    ejecutar(consumidor.procesar_mensaje_estado_operativo(mensaje))

    mensaje.reject.assert_awaited_once_with(requeue=True)
    mensaje.ack.assert_not_awaited()
