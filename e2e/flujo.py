"""Prueba de punta a punta de M4 contra el ambiente levantado (API, bases, Keycloak y M3).

Uso: python e2e/flujo.py --realm keycloak/realm-config/ds-2026-realm.json
Solo usa la biblioteca estandar de Python. Termina con codigo 1 si algo falla.
"""
import argparse
import json
import sys
import time
import uuid
from datetime import datetime, timedelta, timezone
from urllib import error, parse, request

fallas = []
CONDUCTOR_E2E_ID = "00000000-0000-4000-8000-000000000003"


def llamar(metodo, url, token=None, cuerpo=None, encabezados=None, formulario=None):
    datos = None
    cabeceras = dict(encabezados or {})
    if token:
        cabeceras["Authorization"] = f"Bearer {token}"
    if cuerpo is not None:
        datos = json.dumps(cuerpo).encode()
        cabeceras["Content-Type"] = "application/json"
    if formulario is not None:
        datos = parse.urlencode(formulario).encode()
    pedido = request.Request(url, data=datos, headers=cabeceras, method=metodo)
    try:
        with request.urlopen(pedido, timeout=20) as respuesta:
            return respuesta.status, respuesta.read().decode()
    except error.HTTPError as exc:
        return exc.code, exc.read().decode()
    except OSError as exc:
        return 0, str(exc)


def comprobar(nombre, condicion, codigo, texto=""):
    print(f"[{'OK' if condicion else 'FALLA'}] {nombre} ({codigo})")
    if not condicion:
        fallas.append(nombre)
        print("        " + texto[:400])


def pedir_token(keycloak, realm, cliente, espera_maxima=180):
    secreto = next(c["secret"] for c in realm["clients"] if c["clientId"] == cliente)
    url = f"{keycloak}/realms/{realm['realm']}/protocol/openid-connect/token"
    limite = time.time() + espera_maxima
    while True:
        codigo, texto = llamar("POST", url, formulario={
            "grant_type": "client_credentials", "client_id": cliente, "client_secret": secreto})
        if codigo == 200:
            return json.loads(texto)["access_token"]
        if time.time() > limite:
            sys.exit(f"No se pudo obtener el token de {cliente}: {codigo}")
        time.sleep(3)


def instante(segundos=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=segundos)).strftime("%Y-%m-%dT%H:%M:%SZ")


def main():
    argumentos = argparse.ArgumentParser()
    argumentos.add_argument("--realm", required=True)
    argumentos.add_argument("--api", default="http://localhost:8000")
    argumentos.add_argument("--keycloak", default="http://localhost:8080")
    a = argumentos.parse_args()
    with open(a.realm, encoding="utf-8") as archivo:
        realm = json.load(archivo)

    codigo, texto = llamar("GET", f"{a.api}/health/live")
    comprobar("salud: viva", codigo == 200, codigo, texto)
    codigo, texto = llamar("GET", f"{a.api}/health/ready")
    comprobar("salud: lista", codigo == 200, codigo, texto)

    token_ubicacion = pedir_token(a.keycloak, realm, "grupo-03")  # rol ubicacion-be
    token_solicitud = pedir_token(a.keycloak, realm, "grupo-04")  # rol solicitud-be

    conductor = CONDUCTOR_E2E_ID
    base = f"{a.api}/api/v1/conductores/{conductor}"
    cercanos = f"{a.api}/api/v1/conductores/cercanos?origen_latitud=-27.451&origen_longitud=-58.986&tipo_vehiculo=AUTO&limite=100"
    ruta = f"{a.api}/api/v1/rutas/estimacion?origen_latitud=-27.451&origen_longitud=-58.986&destino_latitud=-27.46&destino_longitud=-58.99"

    codigo, texto = llamar("GET", ruta)
    comprobar("sin token se rechaza", codigo == 401, codigo, texto)

    codigo, texto = llamar("PUT", f"{base}/ubicacion", token_ubicacion,
                           {"latitud": -27.451, "longitud": -58.986, "timestamp_ubicacion": instante()})
    comprobar("guardar ubicacion", codigo == 201, codigo, texto)
    codigo, texto = llamar("PUT", f"{base}/estado-operativo", token_ubicacion,
                           {"connected": True, "available": True, "timestamp_evento": instante()})
    comprobar("estado disponible", codigo == 201, codigo, texto)

    codigo, texto = llamar("GET", cercanos, token_solicitud)
    comprobar("aparece en cercanos (consulta a M3)", codigo == 200 and conductor in texto, codigo, texto)

    solicitud = str(uuid.uuid4())

    def reservar(id_solicitud, estado):
        return llamar("POST", f"{base}/reserva", token_solicitud,
                      {"solicitud_id": id_solicitud, "estado_temporal": estado},
                      {"Idempotency-Key": str(uuid.uuid4())})

    codigo, texto = reservar(solicitud, "RESERVADO")
    comprobar("reservar", codigo == 201, codigo, texto)
    codigo, texto = llamar("GET", cercanos, token_solicitud)
    comprobar("reservado no aparece", codigo == 200 and conductor not in texto, codigo, texto)
    codigo, texto = reservar(str(uuid.uuid4()), "RESERVADO")
    comprobar("otra solicitud recibe conflicto", codigo == 409, codigo, texto)
    codigo, texto = reservar(solicitud, "LIBERADO")
    comprobar("liberar", codigo == 200, codigo, texto)
    codigo, texto = llamar("GET", cercanos, token_solicitud)
    comprobar("liberado vuelve a aparecer", codigo == 200 and conductor in texto, codigo, texto)

    codigo, texto = llamar("GET", ruta, token_solicitud)
    comprobar("estimacion de ruta", codigo == 200, codigo, texto)
    codigo, texto = llamar("POST", f"{a.api}/api/v1/geocodificaciones", token_solicitud,
                           {"direccion": "plaza 25 de mayo", "localidad": "Resistencia", "pais": "ar"})
    comprobar("geocodificacion", codigo == 200, codigo, texto)

    if fallas:
        sys.exit(f"Fallaron {len(fallas)} comprobaciones: {', '.join(fallas)}")
    print("La prueba de punta a punta paso completa.")


if __name__ == "__main__":
    main()
