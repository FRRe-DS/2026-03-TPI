"""Simulador de M3 (Conductores y Vehiculos), segun contratos/m3_conductores/openapi.yml.

Solo responde lo que consume M4: el estado del conductor y su vehiculo activo.
Todos los conductores figuran DISPONIBLE, con un vehiculo APROBADA del tipo M3_MOCK_TIPO.
Acepta cualquier identificador: M3 usa numeros y M4 usa UUID (falta acordarlo entre ambos).
"""
import json
import os
import re
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

TIPO = os.getenv("M3_MOCK_TIPO", "AUTO")
PUERTO = int(os.getenv("M3_MOCK_PORT", "8090"))

# El endpoint de lote no recibe IDs de M4; para el E2E se usa un ID estable.
CONDUCTOR_E2E_ID = "00000000-0000-4000-8000-000000000003"

CONDUCTORES = re.compile(r"^/api/v1/conductores$")
ESTADO = re.compile(r"^/api/v1/conductores/([^/]+)/estado$")
VEHICULO = re.compile(r"^/api/v1/conductores/([^/]+)/vehiculos/([^/]+)$")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        url = urlsplit(self.path)
        ruta = url.path

        if CONDUCTORES.match(ruta):
            filtros = parse_qs(url.query)
            estado = filtros.get("estado", [""])[0]
            habilitado = filtros.get("habilitado", [""])[0].lower()
            tipo_vehiculo = filtros.get("tipo_vehiculo", [""])[0]

            if (
                estado != "DISPONIBLE"
                or habilitado != "true"
                or tipo_vehiculo != TIPO
            ):
                return self._responder(200, [])

            return self._responder(200, [
                {
                    "id": CONDUCTOR_E2E_ID,
                    "estado": "DISPONIBLE",
                    "habilitacion": "APROBADA",
                    "id_vehiculo_activo": "vehiculo-mock",
                    "vehiculos": [
                        {
                            "id": "vehiculo-mock",
                            "tipo": TIPO,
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
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PUERTO), Handler).serve_forever()