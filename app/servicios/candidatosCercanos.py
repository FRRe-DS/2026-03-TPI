#TODO: para los test unitarios o de integracion parcial, hacer mock del consumo M3.
#TODO: para los test de integracion docker, tener en cuenta las direcciones internas del contenedor en el entorno, asi como las url,realms,networks, nombres de contenedores.
#TODO: ver posibilidad de aumentar las cantidades minimas de conductores en varios radios, para no abortar o evitar situaciones que pocos candidatos no acepten trabajo y se cree situacion de inviabilidad de solicitud para pedir mas.
from datetime import datetime, timezone
from typing import List
from uuid import UUID
from geopy.distance import geodesic
import logging, httpx, os, time
from app.modelos.cache_models import UbicacionesCond, CacheEstOp, CacheResTemp
from app.esquemas.esquemas import QueryCercanos, ResultadoBusquedaConductores, Candidatos, VehiculosSoportados, EstadoTmp
from app.errores.exceptionsSemanticos import DependenciaNoDisponible
from app.observabilidad.metricas import registrar_busqueda_cercanos
from redis.exceptions import ConnectionError as RedisConnectionError, TimeoutError as RedisTimeoutError
from redis_om import NotFoundError

logger=logging.getLogger(__name__)
# Radios progresivos según contrato: inicia en 5 km, amplía en +1.5 km hasta máx 9.5 km
RADIOS_PROGRESIVOS = [5.0, 6.5, 8.0, 9.5]

M3_BASE_URL = os.getenv("M3_BASE_URL", "http://localhost:8080/api/v1").rstrip("/")
M3_TIMEOUT_SECONDS = float(os.getenv("M3_TIMEOUT_SECONDS", "2.5"))
KEYCLOAK_TOKEN_URL = os.getenv("KEYCLOAK_TOKEN_URL","http://keycloak-server:8080/realms/ds-2026-realm/protocol/openid-connect/token",).strip()
M3_CLIENT_ID_ACTUAL = os.getenv("M3_KEYCLOAK_CLIENT_ID", "").strip()
if M3_CLIENT_ID_ACTUAL:
    if M3_CLIENT_ID_ACTUAL == os.getenv("M3_CLIENT_ID2","").strip():
        M3_SECRET_CLIENT_ACTUAL = os.getenv("G2_CLIENT_SECRET", "").strip()
    else:
        M3_SECRET_CLIENT_ACTUAL = os.getenv("G15_CLIENT_SECRET", "").strip()

M3_SERVICE_TOKEN = os.getenv("M3_SERVICE_TOKEN", "").strip()

_TOKEN_CACHE: dict[str, float | str | None] = {
    "token": M3_SERVICE_TOKEN or None,
    "expira_en": float("inf") if M3_SERVICE_TOKEN else 0.0,
}

def _obtener_token_m3() -> str:
    ahora = time.time()
    token_actual = _TOKEN_CACHE["token"]
    expira_en = float(_TOKEN_CACHE["expira_en"] or 0.0)

    if isinstance(token_actual, str) and token_actual and ahora < (expira_en - 15.0):
        return token_actual

    if KEYCLOAK_TOKEN_URL and M3_CLIENT_ID_ACTUAL and M3_SECRET_CLIENT_ACTUAL:
        resp = httpx.post(KEYCLOAK_TOKEN_URL,data={
                "grant_type": "client_credentials",
                "client_id": M3_CLIENT_ID_ACTUAL,
                "client_secret": M3_SECRET_CLIENT_ACTUAL,},
            headers={"Content-Type": "application/x-www-form-urlencoded"},
            timeout=M3_TIMEOUT_SECONDS,)
        resp.raise_for_status()
        payload = resp.json()
        nuevo_token = payload["access_token"]
        expires_in = float(payload.get("expires_in", 300))
        _TOKEN_CACHE["token"] = nuevo_token
        _TOKEN_CACHE["expira_en"] = ahora + expires_in
        return nuevo_token
    if isinstance(token_actual, str) and token_actual:
        return token_actual
    raise RuntimeError("Faltan M3_KEYCLOAK_CLIENT_ID / M3_KEYCLOAK_CLIENT_SECRET (o M3_SERVICE_TOKEN) en el entorno.")

def _construir_headers_m3() -> dict[str, str]:
    headers = {"Accept": "application/json"}
    token = _obtener_token_m3()
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers

# refactorizacion que reemplaza las llamadas 1-a-1 por una sola consulta GET /conductores
def _obtener_ids_candidatos_validos_m3(client: httpx.Client,tipo_vehiculo_requerido: VehiculosSoportados,trace_id: str,) -> set[str]:
    #normalizamos el tipo de vehículo (AUTO / MOTO) para mandarlo como query param y comparar
    tipo_esperado = (tipo_vehiculo_requerido.value if hasattr(tipo_vehiculo_requerido, "value") else str(tipo_vehiculo_requerido)    )

    try:
        #una sola petición HTTP a M3 pidiendo conductores DISPONIBLES y HABILITADOS del tipo requerido
        resp = client.get("/conductores",params={"estado": "DISPONIBLE","habilitado": "true","tipo_vehiculo": tipo_esperado,},)
        if resp.status_code >= 400:
            logger.warning("[trace_id=%s]|Respuesta no exitosa de M3 en GET /conductores|status=%s|body=%s",
                trace_id,resp.status_code,resp.text[:200],)
            return set()

        data = resp.json()
        if not isinstance(data, list):
            logger.warning("[trace_id=%s]|Respuesta inesperada de M3 en GET /conductores (no es lista)|tipo=%s",
                trace_id,type(data).__name__,)
            return set()

        #filtramos en memoria los conductores que realmente tienen vehículo activo válido y aprobado
        ids_validos: set[str] = set()
        for conductor in data:
            if not isinstance(conductor, dict):
                continue

            conductor_id_raw = conductor.get("id")
            if not conductor_id_raw:
                continue

            estado = conductor.get("estado")
            habilitacion = conductor.get("habilitacion")
            vehiculo_activo_id = conductor.get("id_vehiculo_activo")

            if estado != "DISPONIBLE" or habilitacion != "APROBADA" or not vehiculo_activo_id:
                continue

            vehiculos = conductor.get("vehiculos") or []
            vehiculo_valido = any(
                isinstance(v, dict)
                and str(v.get("id")) == str(vehiculo_activo_id)
                and v.get("tipo") == tipo_esperado
                and v.get("habilitacion") == "APROBADA"
                for v in vehiculos
            )

            if vehiculo_valido:
                ids_validos.add(str(conductor_id_raw))

        return ids_validos

    except httpx.TimeoutException as e:
        logger.warning("[trace_id=%s]|Timeout consultando M3 en lote (GET /conductores)|detalle=%s",
            trace_id,e,)
        return set()
    except httpx.HTTPError as e:
        logger.warning("[trace_id=%s]|Error de red/HTTP consultando M3 en lote (GET /conductores)|tipo=%s|detalle=%s",
            trace_id,type(e).__name__,e,)
        return set()
    except Exception as e:
        logger.exception("[trace_id=%s]|Error inesperado consultando M3 en lote (GET /conductores)|tipo=%s|detalle=%s",
            trace_id,type(e).__name__,e,)
        return set()

class CandidatosCercanos:
    @staticmethod
    def buscar(query: QueryCercanos,trace_id:str) -> ResultadoBusquedaConductores:
        inicio = time.perf_counter()
        try:
            return CandidatosCercanos._buscar_interno(query, trace_id)
        finally:
            registrar_busqueda_cercanos(time.perf_counter() - inicio)

    @staticmethod
    def _buscar_interno(query: QueryCercanos,trace_id:str) -> ResultadoBusquedaConductores:
        logger.info("[trace_id=%s]|Inicio de busqueda cercana de candidatos.",trace_id)
        try:
            pks = UbicacionesCond.all_pks()
        except Exception as e:
            logger.exception("[trace_id=%s]|Error al listar ubicaciones en Redis|Tipo = %s|Detalle = %s",trace_id,type(e).__name__,e,)
            raise DependenciaNoDisponible(detail="No se pudo acceder al almacén de ubicaciones (Redis). Intente nuevamente en unos instantes."
            ,retry_after=1) from e
        
        todas_ubicaciones = []
        for pk in pks:
            try:
                todas_ubicaciones.append(UbicacionesCond.get(pk))
            except NotFoundError:
                logger.debug("[trace_id=%s]|La ubicacion expiro entre all_pks() y get(pk), se omite el registro|pk=%s",
                    trace_id,pk,)
                continue
            except (RedisConnectionError, RedisTimeoutError) as e:
                logger.exception("[trace_id=%s]|Error de Redis al recuperar ubicacion|Tipo=%s|Detalle=%s",
                    trace_id,type(e).__name__,e,)
                raise DependenciaNoDisponible(detail="No se pudo acceder al almacén de ubicaciones (Redis). Intente nuevamente en unos instantes.",
                    retry_after=1,) from e
            except Exception as e:
                logger.warning("[trace_id=%s]|No se pudo recuperar una ubicacion, se omite el registro|pk=%s|Tipo=%s|Detalle=%s",
                    trace_id,pk,type(e).__name__,e,)
                continue
        
        candidatos_finales: List[Candidatos] = []
        radios_busqueda = [query.radio_km] + [
            radio for radio in RADIOS_PROGRESIVOS if radio > query.radio_km
        ]
        radio_aplicado = radios_busqueda[-1]
        #preparamos headers y variables de timeout para consumir M3
        timeout = httpx.Timeout(M3_TIMEOUT_SECONDS)
        headers = _construir_headers_m3()

        #calculamos la distancia una sola vez por ubicación y ordenamos de menor a mayor distancia
        punto_origen = (query.origen_latitud, query.origen_longitud)
        ubicaciones_con_distancia = []
        for ubicacion in todas_ubicaciones:
            punto_conductor = (ubicacion.geo.latitud, ubicacion.geo.longitud)
            distancia_km = geodesic(punto_origen, punto_conductor).kilometers
            ubicaciones_con_distancia.append((distancia_km, ubicacion))

        #ordenamos de más cercano a más lejano antes de filtrar por radio, Redis y lote M3
        ubicaciones_con_distancia.sort(key=lambda item: item[0])

        with httpx.Client(base_url=M3_BASE_URL, headers=headers, timeout=timeout) as m3_client:
            # pedimos el lote de conductores válidos UNA sola vez antes del bucle de radios
            ids_validos_m3 = _obtener_ids_candidatos_validos_m3(client=m3_client,tipo_vehiculo_requerido=query.tipo_vehiculo,trace_id=trace_id,)
            for radio_km in radios_busqueda:
                candidatos_radio: List[Candidatos] = []

                #iteramos sobre las ubicaciones ya ordenadas por distancia
                for distancia_km, ubicacion in ubicaciones_con_distancia:
                    conductor_id = ubicacion.conductor_id

                    if distancia_km > radio_km:
                        logger.debug("[trace_id=%s]|Candidato encontrado pero fuera del radio de busqueda|conductor_id=%s|distancia_km=%.2f|radio_km=%.2f",
                            trace_id,conductor_id,distancia_km,radio_km,)
                        continue

                    try:
                        estado_op = CacheEstOp.get(str(conductor_id))
                        connected = getattr(estado_op, "connected", False)
                        available = getattr(estado_op, "available", False)
                        if not estado_op or not connected or not available:
                            logger.debug("[trace_id=%s]|Candidato encontrado pero no cumple la regla de negocio de disponibilidad|conductor_id=%s",
                                trace_id,conductor_id,)
                            continue
                    #TODO:considerar que se puede consultar luego su estado operativo asi que esto estara de mas poner continue abajo
                    except NotFoundError:
                        logger.debug("[trace_id=%s]|Sin registro en CacheEstOp, se descarta candidato|conductor_id=%s",
                            trace_id,conductor_id,)
                        continue
                    except (RedisConnectionError, RedisTimeoutError) as e:
                        logger.exception("[trace_id=%s]|Error de redis|Tipo= %s|Detalle= %s",trace_id,type(e).__name__,e,)
                        continue
                    except Exception as e:
                        logger.exception("[trace_id=%s]|Error inesperado de datos|Tipo= %s|Detalle= %s",
                            trace_id,type(e).__name__,e,)
                        continue
                    try:
                        reserva = CacheResTemp.get(str(conductor_id))
                        if reserva and reserva.estado_temporal == EstadoTmp.RESERVADO:
                            logger.debug("[trace_id=%s]|Estado temporal %s impide candidatura|Conductor id =%s",
                                trace_id,reserva.estado_temporal,conductor_id,)
                            continue
                    except NotFoundError:
                        logger.debug("[trace_id=%s]|Sin reserva temporal activa para conductor,esta libre|conductor_id=%s",
                            trace_id,conductor_id,)
                    except (RedisConnectionError, RedisTimeoutError) as e:
                        logger.exception("[trace_id=%s]|No se pudo acceder a registro de reservas|Tipo= %s|Detalle= %s",
                            trace_id,type(e).__name__,e,)
                        continue
                    except Exception as e:
                        logger.exception("[trace_id=%s]|No se pudo acceder a registro de reservas|Tipo= %s|Detalle= %s",
                            trace_id,type(e).__name__,e,)
                        continue

                    #en lugar de llamar a M3 por cada candidato, comprobamos si su ID vino válido en el lote
                    if str(conductor_id) not in ids_validos_m3:
                        logger.info("[trace_id=%s]|Candidato descartado tras validación en lote con M3|conductor_id=%s",
                            trace_id,conductor_id,)
                        continue

                    eta_estimado = max(1, round(distancia_km * 3))
                    candidato = Candidatos(
                        conductor_id=conductor_id,
                        distancia_origen_km=round(distancia_km, 2),
                        eta_retiro_minutos=eta_estimado,
                        tipo_vehiculo=query.tipo_vehiculo,)
                    candidatos_radio.append(candidato)
                    #si ya tenemos query.limite candidatos (ya ordenados por cercanía), cortamos acá
                    if query.limite and len(candidatos_radio) >= query.limite:
                        break

                if candidatos_radio:
                    candidatos_finales = candidatos_radio
                    radio_aplicado = radio_km
                    break
        
        candidatos_finales.sort(key=lambda x: x.distancia_origen_km)
        
        if query.limite:
            candidatos_finales = candidatos_finales[: query.limite]
        
        if candidatos_finales:
            logger.info("[trace_id=%s]|Se encontraron candidatos.|Cantidad = %d|radio_aplicado_km=%.2f",
                trace_id,len(candidatos_finales),radio_aplicado,)
        else:
            logger.info("[trace_id=%s]|No se encontraron candidatos.|Se devuelve conductores vacio",trace_id,)
        
        return ResultadoBusquedaConductores(
            conductores=candidatos_finales,
            radio_aplicado_km=radio_aplicado,
            generado_en=datetime.now(timezone.utc),)
