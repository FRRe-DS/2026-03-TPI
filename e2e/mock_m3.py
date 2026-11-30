"""Simulador de M3 (Conductores y Vehiculos).

Soporta consulta en lote GET /api/v1/conductores acorde a la refactorizacion de M4,
ademas de las rutas individuales de estado y vehiculo.
"""
import json
import os
import re
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

TIPO = os.getenv("M3_MOCK_TIPO", "AUTO")
PUERTO = int(os.getenv("M3_MOCK_PORT", "8090"))
REDIS_HOST = os.getenv("REDIS_HOST", "m4cache")
REDIS_PORT = int(os.getenv("REDIS_PORT", "6379"))

COLECCION = re.compile(r"^/api/v1/conductores/?$")
ESTADO = re.compile(r"^/api/v1/conductores/([^/]+)/estado$")
VEHICULO = re.compile(r"^/api/v1/conductores/([^/]+)/vehiculos/([^/]+)$")


def _leer_conductores_redis() -> list[dict]:
    """Lee ubicaciones guardadas en Redis para devolver los UUID reales del flujo E2E."""
    try:
        import redis
    except ImportError:
        return []

    registros: list[dict] = []
    vistos: set[str] = set()
    try:
        r = redis.Redis(host=REDIS_HOST, port=REDIS_PORT, decode_responses=True, socket_timeout=1.5)
        for clave in r.scan_iter(match="*UbicacionesCond*"):
            raw = r.get(clave)
            if not raw:
                continue
            try:
                doc = json.loads(raw)
            except (ValueError, TypeError):
                continue
            cid = doc.get("conductor_id")
            if not cid or str(cid) in vistos:
                continue
            vistos.add(str(cid))
            geo = doc.get("geo") if isinstance(doc.get("geo"), dict) else {}
            registros.append({
                "id": str(cid),
                "latitud": geo.get("latitud"),
                "longitud": geo.get("longitud"),
                "fecha_act_ubic": doc.get("timestamp_ubicacion"),
            })
    except Exception:
        return []
    return registros


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        parsed = urlparse(self.path)
        ruta = parsed.path
        params = parse_qs(parsed.query)

        # Endpoint GET /api/v1/conductores (listarConductores en openapiM3.yaml)
        if COLECCION.match(ruta):
            estado_param = (params.get("estado") or ["DISPONIBLE"])[0]
            habilitado_param = (params.get("habilitado") or ["true"])[0].lower()
            tipo_solicitado = (params.get("tipo_vehiculo") or [TIPO])[0]

            # Si piden estado distinto de DISPONIBLE o habilitado false, devuelve lista vacía
            if estado_param != "DISPONIBLE" or habilitado_param not in ("1", "true", "yes"):
                return self._responder(200, [])

            # Si envían latitud o longitud, valida que vengan juntas y en rango (según contrato)
            lat_vals = params.get("latitud")
            lon_vals = params.get("longitud")
            if bool(lat_vals) != bool(lon_vals):
                return self._responder(400, {"codigo": "SOLICITUD_INVALIDA", "mensaje": "latitud y longitud requieren enviarse juntas"})

            bases = _leer_conductores_redis()
            if not bases:
                bases = [{
                    "id": str(uuid.uuid4()),
                    "latitud": -27.4511,
                    "longitud": -58.9867,
                    "fecha_act_ubic": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                }]

            # Devuelve un ARRAY de objetos compatible con ConductorConUbicacion y _obtener_ids_candidatos_validos_m3
            respuesta = [
                {
                    "id": item["id"],
                    "dni": "30123456",
                    "nombre": "Mock",
                    "apellido": "Conductor",
                    "telefono": "+5491100000000",
                    "email": "mock@example.com",
                    "documentos": [],
                    "habilitacion": "APROBADA",
                    "estado": "DISPONIBLE",
                    "id_vehiculo_activo": "1",
                    "vehiculos": [
                        {
                            "id": "1",
                            "tipo": tipo_solicitado,
                            "habilitacion": "APROBADA",
                        }
                    ],
                    "latitud": item.get("latitud"),
                    "longitud": item.get("longitud"),
                    "fecha_act_ubic": item.get("fecha_act_ubic"),
                }
                for item in bases
            ]
            return self._responder(200, respuesta)

        coincidencia = ESTADO.match(ruta)
        if coincidencia:
            return self._responder(200, {
                "id_conductor": coincidencia.group(1),
                "estado": "DISPONIBLE",
                "id_vehiculo_activo": "1",
                "actualizado": datetime.now(timezone.utc).isoformat(),
            })

        if VEHICULO.match(ruta):
            return self._responder(200, {
                "id_vehiculo": "1",
                "tipo": TIPO,
                "habilitacion": "APROBADA",
            })

        return self._responder(404, {"title": "No encontrado", "status": 404})

    def _responder(self, codigo, cuerpo):
        datos = json.dumps(cuerpo).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(datos)))
        self.end_headers()
        self.wfile.write(datos)

    def log_message(self, formato, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PUERTO), Handler).serve_forever()