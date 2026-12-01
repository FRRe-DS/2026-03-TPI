# 📚 Documentación Completa del Proyecto - Sistema de Gestión de Stock

## Índice
1. [Introducción](#1-introducción)
2. [Arquitectura General](#2-arquitectura-general)
3. [Frontend: simulador del Módulo 4](#3-frontend-simulador-del-módulo-4)
4. [Backend/API del Módulo](#4-backendapi-del-módulo)
5. [Gestión del estado y almacenamiento](#5-gestión-del-estado-y-almacenamiento)
6. [Autenticación y autorización](#6-autenticación-y-autorización)
7. [Docker y Contenedores](#7-docker-y-contenedores)

---

## 1. Introducción

## ¿Qué es este proyecto?

Este repositorio contiene la implementación del Módulo 4 (M4), Ubicación y Disponibilidad, del Trabajo Práctico Integrador de Desarrollo de Software 2026. El proyecto general es una plataforma distribuida de movilidad urbana bajo demanda.

M4 ofrece servicios relacionados con la ubicación vigente de los conductores, su disponibilidad y la búsqueda de candidatos cercanos para atender solicitudes de viaje. También contempla la estimación de distancias y tiempos de llegada (ETA), junto con integraciones con otros módulos y servicios de mapas.

### Responsabilidad del módulo

* Recibir y mantener actualizada la ubicación de los conductores enviada por el Módulo 3 (M3).

* Considerar la disponibilidad y la ubicación vigente al identificar conductores aptos y cercanos.

* Proveer información de proximidad, distancia y ETA para los módulos que la consumen, en particular M5.

* Integrarse con M3, M5 y servicios de mapas, respetando las responsabilidades de cada componente.

### Tecnologías utilizadas

| Componente | Tecnología | Uso en el proyecto |
|------------|------------|------------------|
|Lenguaje y entorno|Python 3.11|Ejecución de la API|
|API|FastAPI y Uvicorn|Exposición y ejecución de los servicios|
|Validacion de datos|Pydantic|Validación de datos y definición de esquemas|
|Autenticacion y validacion|Keycloak|	Gestión de autenticación e identidad|
|Base de datos|PostgreSQL|Persistencia relacional|
|ORM y migraciones|SQLAlchemy y Alembic|Acceso a datos y gestión de cambios del esquema|
|Almacenamiento temporal|Redis om|Datos efímeros, como ubicaciones vigentes|
|Contenedores|Docker|Ejecución local de la API y sus servicios asociados|

---

## 2. Arquitectura General

### Contexto del Módulo 

El sistema completo está organizado como una plataforma distribuida de microservicios. Este repositorio contiene la implementación de M4 (Ubicación y Disponibilidad), no la de todos los módulos de la plataforma. Por eso, esta sección se enfoca en la responsabilidad de M4 y sus integraciones, en lugar de representar la arquitectura completa.

M4 expone una API REST construida con FastAPI. Recibe solicitudes de otros módulos, valida sus datos, aplica las reglas de ubicación y disponibilidad y responde según el contrato de la API. Las solicitudes autenticadas utilizan tokens JWT.

### Integración con otros módulos

* M3: envía a M4 las actualizaciones de ubicación del conductor. M4 también consulta información de M3 necesaria para determinar si un conductor es elegible.

* M5: consume información de proximidad para encontrar candidatos y gestionar reservas temporales de conductores.

* Servicios de mapas: se contemplan para las funciones relacionadas con rutas, distancias, geocodificación y estimaciones de tiempo de llegada (ETA).

### Componentes de soporte

M4 utiliza Redis para mantener información operativa temporal, como ubicaciones y estados vigentes. Estos datos se gestionan con TTL según la entidad, ya que no se requiere conservarlos indefinidamente.

El proyecto contempla PostgreSQL, pero actualmente M4 no persiste allí el estado de estas operaciones. La trazabilidad se realiza mediante logs, sin que estos reemplacen a una base de datos. Para proteger la privacidad, los logs deben evitar incluir datos sensibles, como las coordenadas exactas de los conductores.

Docker permite levantar localmente la API y sus servicios de soporte, incluido Redis y el PostgreSQL contemplado por el proyecto.M4 utiliza PostgreSQL para la persistencia relacional y Redis para información temporal, como las ubicaciones vigentes y las reservas con vencimiento. 
Docker permite ejecutar localmente la API junto con esos servicios y Keycloak, usado en el entorno de autenticación local.

M4 se ocupa de la ubicación, la disponibilidad y la proximidad; no reemplaza las responsabilidades de los otros módulos ni administra por sí solo el ciclo completo de un viaje

---

## 3. Frontend: simulador del Módulo 4

### Propósito

El frontend es una interfaz web para probar y visualizar las operaciones de M4. Funciona como un simulador de integración: puede usar Prism para responder según los ejemplos de openapi.yml sin depender de que M3 y M5 estén disponibles, o conectarse a la API real del módulo. No representa la interfaz completa para usuarios de la plataforma de movilidad.

### Organización general
Está desarrollado con React, TypeScript y Vite. La interfaz reúne las operaciones en un dashboard con un mapa compartido y paneles para conductores y estados, búsqueda de cercanos y reservas, rutas y direcciones, y salud y logs.

Como referencias de alto nivel:

* App.tsx organiza el dashboard, sus secciones y el mapa.

* api/ centraliza la comunicación con la API y los tipos derivados del contrato OpenAPI.

* conductores/, mapa/ y ui/ agrupan las vistas y controles del simulador.

* logs/ mantiene el registro de solicitudes en el navegador; se omiten los parámetros de consulta para no conservar coordenadas en esas entradas.

El token de autenticación se mantiene en memoria en el cliente. Para más detalles de ejecución y conexión con Prism o con el backend real, puede consultarse el README del frontend.

### Prueba de endpoints mediante Swagger UI

FastAPI genera una documentación interactiva de la API a partir de sus endpoints y esquemas. Con el backend en ejecución, se puede acceder a http://localhost:8000/docs para consultar las operaciones y enviar solicitudes directamente desde el navegador, sin instalar herramientas como Postman.

Los endpoints protegidos requieren un JWT válido, que se puede ingresar mediante la opción Authorize de Swagger UI. Los endpoints de salud no requieren autenticación. Esta opción es útil para explorar o probar manualmente la API; no reemplaza las pruebas automatizadas ni el simulador frontend.

---

## 4. Backend/API del Módulo

El backend implementa M4 como una API REST desarrollada con FastAPI. Atiende solicitudes de otros módulos y del simulador web, valida la información recibida y coordina las operaciones propias de ubicación y disponibilidad.

### Responsabilidades principales

* Recibir actualizaciones de ubicación y estado operativo de conductores.

* Buscar conductores cercanos que cumplan las condiciones de disponibilidad.

* Gestionar reservas temporales de conductores.

* Ofrecer estimaciones de rutas, distancias y tiempos de llegada, además de funciones de geocodificación.

* Aplicar controles transversales como autenticación, limitación de solicitudes, idempotencia, manejo de errores y trazabilidad.

### Organización del backend

* app/main.py es la puerta de entrada de la API: expone los endpoints y aplica las validaciones iniciales del contrato y los controles de seguridad. Si una solicitud no cumple esos requisitos, se rechaza antes de ejecutar la lógica del módulo.

* app/servicios/ contiene la lógica principal de ejecución: las operaciones que llevan adelante los objetivos de M4, como actualizar ubicaciones, buscar conductores cercanos o gestionar reservas temporales.

* app/esquemas/ define las estructuras tipadas de entrada y salida en Python. Sus esquemas representan los datos del contrato descrito en openapi.yml y permiten validarlos mediante Pydantic. Por su parte, app/modelos/ representa los elementos asociados a las dependencias de almacenamiento, tanto temporales —como Redis— como persistentes —como PostgreSQL—, aunque actualmente no se persista allí el estado operativo del módulo.

La modularización también separa aspectos transversales en carpetas con nombres que expresan claramente su propósito, como seguridad/, logs/ y errores/. Así, la organización facilita identificar dónde corresponde cada responsabilidad sin describir en detalle cada archivo o función.

---

## 5. Gestión del estado y almacenamiento

M4 trabaja principalmente con reportes y actualizaciones de otros módulos. Como buena parte de la información operativa —por ejemplo, las ubicaciones y las reservas temporales— cambia con frecuencia y pierde vigencia rápidamente, el módulo prioriza mantenerla en Redis con TTL definidos según cada entidad, en lugar de persistir cada cambio en una base de datos relacional.

Los logs aportan trazabilidad para analizar las solicitudes y el funcionamiento del módulo, pero no se utilizan como almacenamiento del estado de negocio ni como mecanismo para reconstruirlo.

PostgreSQL forma parte del entorno configurado y su disponibilidad se verifica, pero actualmente no se utiliza para guardar el estado operativo del flujo normal de M4. Por eso, esta sección documenta esa decisión y no un esquema de tablas que no represente el uso actual.

---

## 6. Autenticación y autorización

M4 protege sus endpoints de negocio mediante tokens JWT Bearer. En el entorno local, Keycloak permite obtener tokens para probar la integración; en el entorno de la plataforma, el emisor y la validación del token siguen el acuerdo establecido con M1.

grandes rasgos, el flujo es:

* El cliente obtiene un token de acceso.
* Envía el token en el encabezado Authorization: Bearer <token> al solicitar una operación protegida.
* M4 valida el token y verifica que tenga el rol requerido para ese endpoint.
* Si el token falta, es inválido o expiró, la API rechaza la solicitud. Si es válido pero no posee el rol necesario, también deniega el acceso.

Los endpoints de salud (/health/live y /health/ready) no requieren token. El simulador web no presenta un formulario de inicio de sesión: permite introducir un token para probar la API y lo mantiene en memoria.

La verificación del JWT y de los roles se implementa en app/seguridad/authManager.py; los endpoints declaran los roles requeridos en app/main.py. Para el entorno local, el README del frontend describe cómo obtener un token de Keycloak.

---


## 7. Docker y Contenedores

### ¿Qué es Docker?

Docker es una herramienta que "empaqueta" aplicaciones con todo lo que necesitan para funcionar, creando **contenedores** aislados.

### Docker Compose

Docker Compose permite levantar localmente la API de M4 y los servicios que esta necesita. La configuración principal está en Docker-Compose.yml.

### Servicios definidos

* API M4: se construye desde el Dockerfile, que utiliza Python 3.11, instala las dependencias y ejecuta FastAPI con Uvicorn en el puerto 8000. El contenedor corre con un usuario no privilegiado.

* Redis: servicio de caché al que la API accede por la red interna de Docker.

* PostgreSQL: incluido en el entorno y utilizado por la aplicación para comprobar disponibilidad, aunque actualmente no se persista allí el estado operativo de M4.

* Keycloak y su base de datos: servicios locales para las pruebas de autenticación; Keycloak queda disponible en el puerto 8080.

### Comandos útiles de Docker

# Construir e iniciar todos los servicios
docker-compose up --build

# Iniciar en segundo plano
docker-compose up -d

# Detener todos los servicios
docker-compose down

# Ver contenedores activos
docker ps

---

