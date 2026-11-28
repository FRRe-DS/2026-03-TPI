from datetime import timezone
from unittest.mock import AsyncMock

import pytest

from app import main
from app.esquemas.esquemas import (
    FuenteInfo,
    QueryEstimacionRuta,
    VehiculosSoportados,
)
from app.servicios.calculosDeEstimacion import CalculosDeViaje


def crear_consulta(tipo_vehiculo=VehiculosSoportados.AUTO):
    return QueryEstimacionRuta(
        origen_latitud=0.0,
        origen_longitud=0.0,
        destino_latitud=0.0,
        destino_longitud=1.0,
        tipo_vehiculo=tipo_vehiculo,
    )


def test_estimacion_devuelve_distancia_eta_fuente_y_fecha_utc():
    resultado = CalculosDeViaje(crear_consulta(), trace_id="integration-test")

    assert resultado.distancia_estimada_km == pytest.approx(144.72, abs=0.01)
    assert resultado.eta_minutos == 290
    assert resultado.fuente == FuenteInfo.ESTIMACION_LOCAL
    assert resultado.calculado_en.tzinfo == timezone.utc
    assert resultado.model_dump().keys() == {
        "distancia_estimada_km",
        "eta_minutos",
        "calculado_en",
        "fuente",
    }


def test_moto_estima_eta_menor_y_vehiculo_puede_omitirse():
    consulta_predeterminada = QueryEstimacionRuta(
        origen_latitud=0.0,
        origen_longitud=0.0,
        destino_latitud=0.0,
        destino_longitud=1.0,
    )
    consulta_moto = crear_consulta(VehiculosSoportados.MOTO)

    resultado_auto = CalculosDeViaje(
        consulta_predeterminada, trace_id="integration-test")
    resultado_moto = CalculosDeViaje(consulta_moto, trace_id="integration-test")

    assert consulta_predeterminada.tipo_vehiculo is None
    assert resultado_auto.eta_minutos == 290
    assert resultado_moto.eta_minutos == 249
    assert resultado_moto.eta_minutos < resultado_auto.eta_minutos


def test_endpoint_estimacion_devuelve_contrato_y_request_id(
    cliente_test, monkeypatch
):
    publicar = AsyncMock(return_value=False)
    monkeypatch.setattr(main, "publicar_evento", publicar)
    respuesta = cliente_test.get(
        "/api/v1/rutas/estimacion",
        params={
            "origen_latitud": 0.0,
            "origen_longitud": 0.0,
            "destino_latitud": 0.0,
            "destino_longitud": 1.0,
        },
    )

    assert respuesta.status_code == 200
    assert respuesta.json()["fuente"] == "estimacion_local"
    assert respuesta.json()["distancia_estimada_km"] == pytest.approx(
        144.72, abs=0.01
    )
    assert respuesta.json()["eta_minutos"] == 290
    assert respuesta.headers["x-request-id"]
    publicar.assert_awaited_once()
    assert publicar.await_args.args[0] == "m4.ruta.estimada"
    datos_evento = publicar.await_args.args[1]
    assert datos_evento["origen"] == {"latitud": 0.0, "longitud": 0.0}
    assert datos_evento["destino"] == {"latitud": 0.0, "longitud": 1.0}
    assert datos_evento["fuente"] == "estimacion_local"
    assert publicar.await_args.kwargs["trace_id"] == respuesta.headers["x-request-id"]


def test_endpoint_rechaza_coordenadas_fuera_de_rango(cliente_test):
    respuesta = cliente_test.get(
        "/api/v1/rutas/estimacion",
        params={
            "origen_latitud": 91,
            "origen_longitud": 0,
            "destino_latitud": 0,
            "destino_longitud": 1,
        },
    )

    assert respuesta.status_code == 422
