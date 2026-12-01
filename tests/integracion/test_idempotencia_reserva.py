from uuid import uuid4

from app.db.cache_config import cache
from app.modelos.cache_models import CacheResTemp


def test_reserva_repite_resultado_y_rechaza_body_distinto(cliente_test):
    conductor_id = uuid4()
    solicitud_id = uuid4()
    clave = f"integration-{uuid4()}"
    url = f"/api/v1/conductores/{conductor_id}/reserva"
    body = {
        "estado_temporal": "RESERVADO",
        "solicitud_id": str(solicitud_id),
    }
    headers = {"idempotencyKey": clave}

    try:
        primera = cliente_test.post(url, json=body, headers=headers)
        repetida = cliente_test.post(url, json=body, headers=headers)
        diferente = cliente_test.post(
            url,
            json={"estado_temporal": "LIBERADO", "solicitud_id": str(solicitud_id)},
            headers=headers,
        )

        assert primera.status_code == 201
        assert primera.json()["estado_temporal"] == "RESERVADO"
        assert repetida.status_code == 201
        assert repetida.json() == primera.json()
        assert diferente.status_code == 422
        assert diferente.json()["status"] == 422
        assert diferente.headers["content-type"] == "application/problem+json"
        assert all(
            respuesta.headers["x-request-id"]
            for respuesta in (primera, repetida, diferente)
        )
    finally:
        cache.delete(f"idempotency:{clave}")
        CacheResTemp.delete(str(conductor_id))


def test_openapi_expone_idempotency_key_como_header_requerido(cliente_test):
    openapi = cliente_test.get("/openapi.json").json()
    parametros = openapi["paths"][
        "/api/v1/conductores/{conductor_id}/reserva"
    ]["post"]["parameters"]
    idempotency_key = next(
        parametro for parametro in parametros if parametro["name"] == "idempotencyKey"
    )

    assert idempotency_key["in"] == "header"
    assert idempotency_key["required"] is True
    assert idempotency_key["description"] == "Clave única de idempotencia"
