""""
============================================================
Este archivo es el punto de entrada de la aplicación FastAPI.
Aquí se inicializa la base de datos y se crean las tablas definidas en models.py.
Tambien se configura la aplicación FastAPI y se definen los endpoints principales.
Asi como la inyeccion de dependencias para la base de datos.
Y codigo autoejecutable segun decoradores, los cuales responden a los endpoints de la API.
============================================================
"""
import logging
from app.db.database_config import engine, Base #se importan para crear las tablas en la base de datos, y para poder realizar consultas a la bd
from app.modelos import db_models #se importa models para que se ejecute el codigo de models.py y se creen las tablas en la base de datos
from fastapi import FastAPI, Request, APIRouter, Depends, status, Response, Query, Header
from uuid import UUID
from app.db.cache_config import cache
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError
from app.esquemas.esquemas import *
from app.errores.exceptionsSemanticos import ErrorHealthCheck
from app.errores.handlerManager import registrar_manejadores_excepciones
from app.servicios.cadenaDeProveedores import AdaptadorEncadenado
from app.servicios.calculosDeEstimacion import CalculosDeViaje
from app.servicios.actualizarUbicacion import ActualizarUbicacionService
from app.servicios.candidatosCercanos import CandidatosCercanos
from app.servicios.actEstadoOperativo import ServicioEstadoOperativo
from app.servicios.calculosDeEstimacion import CalculosDeViaje
from app.servicios.manejarReserva import ReservaService
from app.seguridad.idempotenciaManager import verificar_idempotencia,guardar_respuesta_idempotente
from app.seguridad.authManager import verificar_roles
from app.seguridad.rate_limit_config import verificar_rate_limit
from app.logs.logs_config import configurar_logging
from app.observabilidad import configurar_otel, instrumentar_app
from app.observabilidad.request_id_middleware import RequestIdMiddleware

configurar_logging()
configurar_otel()
logger = logging.getLogger(__name__)

Base.metadata.create_all(bind=engine) #si no habia una tabla, la crea, si ya existia, no hace nada. 
#Esto es para inicializar la base de datos y crear las tablas que se definan en models.py que hereden de Base.

# Instanciamos la aplicación principal de FastAPI
app = FastAPI(
    title="M4 - Ubicación y Disponibilidad",
    description="API encargada del rastreo de entidades",
    version="1.0.0")
#vinculamos los handlers de errores y excepciones personalizados
registrar_manejadores_excepciones(app)
# ASGI puro (no BaseHTTPMiddleware): preserva contextvars de OpenTelemetry
app.add_middleware(RequestIdMiddleware)

'''
la idea es crear tantas delegaciones de prefijos especializados en funcionalidades, de esa manera centralizamos
funcionalidades y creamos tantos .py por funcionalidad especifica o responsabilidad especifica para modular 
el codigo, si algo saliera mal no haria falta buscar tanto codigo o como premisa se sabria que modulo fallo en 
cumplir su responsabilidad asociada.

'''
ruta1 = APIRouter(prefix="/api/v1",tags=["Ubicaciones"])
ruta2 = APIRouter(prefix="/api/v1",tags=["Geocodificacion"])
ruta3 = APIRouter(prefix="/api/v1",tags=["Rutas"])
ruta4 = APIRouter(prefix="/api/v1",tags=["Disponibilidad"])
ruta5 = APIRouter(prefix="/health",tags=["Salud"])
adaptadorJerarquico = AdaptadorEncadenado()

@ruta1.put("/conductores/{conductor_id}/ubicacion",response_model=UbicacionRegistrada,
            dependencies=[Depends(verificar_roles("conductores-be", "ubicacion-be")),
            Depends(verificar_rate_limit("actualizar_ubicacion"))])
def endpoint_actualizar_ubicacion(conductor_id: UUID,datos: ActualizarUbicacion,response: Response,request: Request):
    # Delegamos la lógica al servicio
    resultado, es_nuevo = ActualizarUbicacionService.procesar(conductor_id, datos, trace_id=request.state.request_id,)
    # Definimos el código de éxito según corresponda al contrato
    response.status_code = status.HTTP_201_CREATED if es_nuevo else status.HTTP_200_OK
    return resultado

@ruta2.post("/geocodificaciones",response_model=ResultadoGeocodificacion,
            dependencies=[Depends(verificar_roles("solicitud-be", "ubicacion-be")),
            Depends(verificar_rate_limit("geocodificar"))],
            status_code=200,
            description="Consulta realizada; coincidencias puede ser una lista vacía.")
def RealizarGeocodificacion(datos:ConsultaGeocodificacion,request: Request,response:Response):
    response.headers["Cache-Control"] = "no-store"
    logger.info("[trace_id=%s]|Consulta de geocodificacion",request.state.request_id,)
    resultado = adaptadorJerarquico.resolver(datos,trace_id=request.state.request_id,)
    return resultado

@ruta3.get("/rutas/estimacion",response_model=ResultadoEstimacionRuta,
            dependencies=[Depends(verificar_roles("solicitud-be", "tarifas-be", "reservas-be", "ubicacion-be")),
            Depends(verificar_rate_limit("estimar_ruta"))],
            status_code=status.HTTP_200_OK,
            summary="Estimar distancia y tiempo entre origen y destino",)
def RealizarCalculosEstimados(
    request: Request,
    origen_latitud: float = Query(..., ge=-90, le=90),
    origen_longitud: float = Query(..., ge=-180, le=180),
    destino_latitud: float = Query(..., ge=-90, le=90),
    destino_longitud: float = Query(..., ge=-180, le=180),
    tipo_vehiculo: VehiculosSoportados | None = None,
):
    query = QueryEstimacionRuta(origen_latitud=origen_latitud,
                                origen_longitud=origen_longitud,
                                destino_latitud=destino_latitud,
                                destino_longitud=destino_longitud,
                                tipo_vehiculo=tipo_vehiculo,)
    logger.info("[trace_id=%s]|Consulta de calculo de tiempo/distancia estimados|tipo_vehiculo=%s",request.state.request_id,query.tipo_vehiculo,)
    return CalculosDeViaje(query,trace_id=request.state.request_id)

@ruta4.post("/conductores/{conductor_id}/reserva",response_model=ResultadoReservaTemporal,
    dependencies=[Depends(verificar_roles("solicitud-be")),Depends(verificar_rate_limit("reservar_conductor")),]
    ,description="Reservar temporalmente o informar el resultado de la oferta")
async def RealizarReserva(conductor_id: UUID,datos: CambioReservaTemporal,response: Response,request:Request,
    idempotencyKey: str = Header(..., alias="idempotencyKey", description="Clave única de idempotencia"),
    idempotencia_ctx: tuple[str, str]= Depends(verificar_idempotencia)):
    resultado, es_nueva_reserva = ReservaService.cambiar_reserva(conductor_id, datos,trace_id = getattr(request.state, "request_id"))
    # Si se creó la reserva temporal devolvemos 201; si se actualizó devolvemos 200
    if es_nueva_reserva:
        response.status_code = status.HTTP_201_CREATED
    else:
        response.status_code = status.HTTP_200_OK
    bodyJson=resultado.model_dump(mode="json")
    _, body_hash = idempotencia_ctx
    guardar_respuesta_idempotente(idempotencyKey,body_hash,response.status_code,body_dict=bodyJson,)
    return resultado

@ruta4.get("/conductores/cercanos", response_model=ResultadoBusquedaConductores,
        dependencies=[Depends(verificar_roles("solicitud-be", "ubicacion-be")),
        Depends(verificar_rate_limit("buscar_conductores_cercanos"))],
        status_code=200,
        description="Búsqueda realizada; conductores puede ser lista vacía si no hay candidatos en ningún radio.")
def BuscarConductoresCercanos(
    request: Request,
    response: Response,
    origen_latitud: float = Query(..., ge=-90, le=90),
    origen_longitud: float = Query(..., ge=-180, le=180),
    tipo_vehiculo: VehiculosSoportados = Query(...),
    radio_km: float = Query(default=5.0, gt=0, description="Radio inicial de búsqueda en kilómetros"),
    limite: int | None = Query(default=20, ge=1, le=100),
):
    # Contrato exige Cache-Control: no-store (respuesta contiene coordenadas/ubicación)
    response.headers["Cache-Control"] = "no-store"
    query=QueryCercanos(origen_latitud=origen_latitud,
                        origen_longitud=origen_longitud,
                        tipo_vehiculo=tipo_vehiculo,
                        radio_km=radio_km,
                        limite=limite,)
    logger.info("[trace_id=%s]|Consulta conductores cercanos|tipo_vehiculo=%s|limite=%s",request.state.request_id,query.tipo_vehiculo,query.limite,)
    resultado = CandidatosCercanos.buscar(query,trace_id=request.state.request_id)
    return resultado

@ruta4.put("/conductores/{conductor_id}/estado-operativo",response_model=EstadoOperativoRegistrado,
        dependencies=[Depends(verificar_roles("conductores-be", "ubicacion-be")),
        Depends(verificar_rate_limit("buscar_conductores_cercanos"))])
def actualizarEstadoOperativo(request: Request,response: Response,conductor_id: UUID,body: EstadoOperativo):
    resultado, es_nuevo = ServicioEstadoOperativo.actualizar_estado(conductor_id=conductor_id,body=body,trace_id=request.state.request_id,)
    response.status_code = status.HTTP_201_CREATED if es_nuevo else status.HTTP_200_OK
    return resultado

@ruta5.get("/live", status_code=200)
def consultar_liveness():
    """
    LIVENESS:
    Valida únicamente que el servidor de FastAPI esté respondiendo. 
    No consulta bases de datos para evitar reinicios innecesarios en bucle por problemas de red pasajeros.
    """
    return {"status": "UP"}

@ruta5.get("/ready", status_code=200)
def consultar_readiness():
    """
    READINESS:
    Verifica la salud operativa de las dependencias críticas:
    1. PostgreSQL (via SQLAlchemy engine)
    2. Redis (via cliente de caché)
    Si alguna falla, dispara una excepción semántica que el manejador global traduce a 503.
    """
    
    # 1. Validación de PostgreSQL (m4db) usando el engine configurado en database_config
    try:
        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))
    except SQLAlchemyError as e:
        raise ErrorHealthCheck(
            detail="No se pudo establecer conexión con la base de datos relacional."
        )

    # 2. Validación de Redis (m4cache) usando tu objeto 'cache' de cache_config
    try:
        # El comando ping() verifica si el servidor Redis responde correctamente
        cache.ping()
    except Exception as e:
        raise ErrorHealthCheck(
            detail="El motor de caché Redis no responde a las solicitudes de ping.")

    return {"status": "READY"}

for router in (ruta1, ruta2, ruta3, ruta4, ruta5):
    app.include_router(router)

# OTEL al final: middleware HTTP queda por fuera de las rutas y correlaciona logs↔trazas
instrumentar_app(app, engine=engine)
