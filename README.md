# # Sistema de Gestión de Logística y Viajes (TPI 2026)

Plataforma distribuida de movilidad urbana bajo demanda.

## 🚀 Integrantes - Grupo 03 -

* Acevedo Gomez, Amparo.
* Claver Gallino, Samira.
* Echeverria Melgratti, Lautaro.
* Gonzalez, Micaela.
* Sanchez, Abigail.
* Franco Quiroz, Facundo Agustin.
* Rocio V. Ramirez.
* Roubineau Ana Laura

* **Carrera:** Ingenieria en Sistemas
* **Materia:** Desarrollo de Software 2026

## Modulo asignado:
## ID: 
M4
## Módulo: 
Ubicación y Disponibilidad	
## Responsabilidad: 
Posición vigente, disponibilidad, proximidad, distancia y ETA (Estimated Time of Arrival / Tiempo Estimado de Llegada).
## Integraciones clave:
M3, M5, mapas

## 🛠️ Tecnologías utilizadas
* **Lenguaje:** python:3.11-slim. Version ultra ligera para ejecucion en docker sin tanta demanda de hardware
* **Framework:** FastApi: Framework moderno y liviano, desarrollado para construccion de API REST y comunicacion de las mismas.
    *  **Dependencias auxiliares:**
        * SQLAlchemy: ORM de base de datos.
        * psycopg2-binary==2.9.10: Driver para que el ORM detecte y conecte la base de datos.
        * Alembic: Control de migraciones de la base de datos en caso de ser necesario un versionado de la misma.
        * httpx: Soporte para eventos asincronicos en caso de ser necesario
        * Uvicorn: Soporte asincronico de ASGI web server, cual permite ejecucion sobre el codigo en la api
        * Pydantic-Settings: Dependencia de mapeo sobre datos de los entornos, abstrae datos y aumenta seguridad.
        * Redis_om: Dependencia para cache dedicado.
        * Base de datos utlizada: PostgreSQL 15-alphine debido a sus bajos requerimientos de hardware.
* **Control de Versiones:** Git & GitHub

## Mensajeria asincrona

M4 publica las estimaciones de ruta en el exchange Topic `eventos.dominio`
usando la clave `m4.ruta.estimada` y consume cambios de estado operativo de M3
desde `m4.conductor.estado_operativo`. Los eventos procesados correctamente,
duplicados o atrasados se confirman; los mensajes invalidos se envian a la DLQ,
y los errores temporales de Redis se reintentan.

La conexion se configura con `RABBITMQ_URL` o con `RABBITMQ_HOST`,
`RABBITMQ_EXTERNAL_HOST`, `RABBITMQ_PORT`, `RABBITMQ_USER` y `RABBITMQ_PASS`.
`RABBITMQ_ENABLED` permite deshabilitar la integracion sin afectar los
endpoints sincronos.

==========================================================================
## Comandos utiles.
* docker-compose up -build -d (reconstruye contenedores si se modificaron configuraciones)
* docker-compose up -d (arranca contenedores docker)
* docker-compose restart (reinicia contenedores)
* docker-compose exec api python -m app.seed (utilizado para inicializar la semilla de datos)
* docker-compose exc api python -m pytest -v (ejecucion de pruebas)



