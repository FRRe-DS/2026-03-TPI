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
COLECCION = re.compile(r"^/api/v1/conductores/?$")
ESTADO = re.compile(r"^/api/v1/conductores/([^/]+)/estado$")
VEHICULO = re.compile(r"^/api/v1/conductores/([^/]+)/vehiculos/([^/]+)$")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        parsed = urlparse(self.path)
        ruta = parsed.path
        params = parse_qs(parsed.query)

        if COLECCION.match(ruta):
            tipo_solicitado = (params.get("tipo_vehiculo") or [TIPO])[0]
            habilitado_param = (params.get("habilitado") or ["true"])[0].lower()
            estado_param = (params.get("estado") or ["DISPONIBLE"])[0]

            habilitado_ok = habilitado_param in ("1", "true", "yes")
            if estado_param != "DISPONIBLE" or not habilitado_ok:
                return self._responder(200, [])

            # Si se pasa un id puntual por query, lo respeta; si no, genera uno de ejemplo
            conductor_id = (params.get("id") or [str(uuid.uuid4())])[0]
            return self._responder(200, [
                {
                    "id": conductor_id,
                    "estado": "DISPONIBLE",
                    "habilitacion": "APROBADA",
                    "id_vehiculo_activo": 1,
                    "vehiculos": [
                        {
                            "id": 1,
                            "tipo": tipo_solicitado,
                            "habilitacion": "APROBADA",
                        }
                    ],
                }
            ])

        coincidencia = ESTADO.match(ruta)
        if coincidencia:
            return self._responder(200, {
                "id_conductor": coincidencia.group(1),
                "estado": "DISPONIBLE",
                "id_vehiculo_activo": 1,
                "actualizado": datetime.now(timezone.utc).isoformat(),
            })

        if VEHICULO.match(ruta):
            return self._responder(200, {
                "id_vehiculo": 1,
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
        pass  # sin una linea por pedido, para no ensuciar las pruebas de carga


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PUERTO), Handler).serve_forever()