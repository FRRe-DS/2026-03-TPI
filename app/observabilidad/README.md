# Observabilidad M4 (módulo de la app)

Código que instrumenta la API con **OpenTelemetry**: trazas, métricas de negocio y correlación con logs.

El stack que recibe esos datos (Grafana, Prometheus, Tempo, Loki, etc.) vive en [`deploy/observabilidad/`](../../deploy/observabilidad/README.md).

## Qué incluye este paquete

| Archivo | Rol |
|---------|-----|
| `otel_config.py` | Arranca TracerProvider + MeterProvider y exporta OTLP/HTTP |
| `metricas.py` | Las 3 métricas de negocio acordadas |
| `request_id_middleware.py` | Middleware ASGI de `x-request-id` (sin BaseHTTPMiddleware, para no romper contextvars) |
| `contexto.py` | `ContextVar` con `otel_trace_hex` / `request_id` para enriquecer logs |

### Instrumentación

- **FastAPI**: spans HTTP + métricas de latencia/pedidos
- **Redis**: spans de comandos (p. ej. `PING`, get/set)
- **SQLAlchemy**: se intenta instrumentar; con SQLAlchemy **≥ 2.1** el instrumentor oficial aún no aplica (la app sigue con trazas HTTP/Redis y métricas)
- **Threading**: para que endpoints `def` (threadpool de FastAPI) hereden el span padre

### Variables de entorno

| Variable | Default | Uso |
|----------|---------|-----|
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://otel-collector:4318` | Collector OTLP |
| `OTEL_SERVICE_NAME` | `m4-g03` | Etiqueta del servicio en Grafana |
| `OTEL_SDK_DISABLED` | `false` | `true` en tests unitarios |
| `OTEL_LOGS_EXPORTER` | `none` | Logs van a archivo → Promtail, no por OTLP |
| `LOG_DIR` | `/var/log/m4` en Docker | Carpeta del `m4.log` (no montar el volumen sobre `app/logs`) |

### Métricas de negocio

| Nombre | Tipo | Dónde se registra |
|--------|------|-------------------|
| `m4_busqueda_cercanos_duracion` | histogram (s) | `CandidatosCercanos.buscar` |
| `m4_ubicaciones_procesadas_total` | counter | éxito en `ActualizarUbicacionService.procesar` |
| `m4_reservas_total` | counter + label `resultado` (`creada` / `conflicto` / `liberada` / `idempotente`) | `ReservaService.cambiar_reserva` |

En Prometheus el histogram aparece como `m4_busqueda_cercanos_duracion_seconds_*`.

## Cómo verificar todo (local)

### 1. Build y arranque

```powershell
cd 2026-03-TPI
docker build -t ghcr.io/frre-ds/m4-g03:local .

cd deploy
# .env con IMAGE_TAG=local (y API_PORT=8002 si 8000 está ocupado)
docker compose -f compose.ambiente.yml -f observabilidad/compose.observabilidad.yml up -d
docker compose -f compose.ambiente.yml exec api python -m app.seed
```

### 2. Smoke de la API

```powershell
# desde recursos/ o con la ruta al repo
.\probar-g03.ps1 -RepoPath C:\ruta\a\2026-03-TPI -Api http://localhost:8000
```

Tiene que pasar ubicación, estado, cercanos, reserva, estimación y geocodificación.

### 3. Métricas en Prometheus

Abrir http://localhost:9090 y buscar:

- `m4_ubicaciones_procesadas_total`
- `m4_reservas_total`
- `m4_busqueda_cercanos_duracion_seconds_count`
- `http_server_duration_milliseconds_count` (pedidos HTTP)

### 4. Trazas en Tempo / Grafana

- Grafana: http://localhost:3000 (`admin` / `admin`)
- Explore → **Tempo**: buscar servicio `m4-g03` (p. ej. `PUT .../ubicacion`, `GET .../cercanos`)
- En el span HTTP debería estar el atributo `m4.request_id` (mismo valor que `x-request-id`)

### 5. Logs en Loki

En Grafana → Explore → datasource **Loki**, rango **Last 15 minutes**, query:

```logql
{service="m4-g03"}
```

Filtros útiles (sobre el texto del log, no como label):

```logql
{service="m4-g03"} |= "ubicacion"
{service="m4-g03"} |= "otel_trace_id=d132f5c6"
{service="m4-g03"} |= "trace_id=155ee2b9"
```

Si ves el panel en blanco: elegí datasource Loki (no Prometheus), usá exactamente `{service="m4-g03"}` y ampliá el rango de tiempo.

Archivo en el contenedor: `docker compose exec api tail -20 /var/log/m4/m4.log`  
Debe verse: `[otel_trace_id=d132f5c6...]|[trace_id=155ee2b9-...]|...`

### 6. Dashboard

Dashboard **M4 G03** (carpeta M4), provisionado desde  
`deploy/observabilidad/grafana/dashboards/m4-g03.json`:

- Pedidos/s, latencia p50/p95/p99, errores 5xx
- CPU y memoria del contenedor API (cAdvisor)
- Las 3 métricas de negocio

### 7. Tests unitarios

```powershell
# OTEL queda apagado vía conftest (OTEL_SDK_DISABLED=true)
python -m pytest tests/unitarios -q
```

## Criterio de “lista” (tareas #8, #15, #17, #9)

1. Las 3 métricas llegan a Prometheus/Grafana  
2. Grafana recibe métricas, trazas y logs  
3. Se puede seguir un pedido: traza en Tempo ↔ log en Loki (`otel_trace_id` / `m4.request_id`)  
4. El dashboard muestra datos y el JSON está versionado en el repo  

## Notas

- No montar el volumen de logs sobre `/tpim4/app/logs`: pisa `logs_config.py`. Usar `LOG_DIR=/var/log/m4`.
- Health (`/health/live`, `/health/ready`) está excluido de trazas HTTP a propósito.
- Detalle del compose y puertos: ver [`deploy/observabilidad/README.md`](../../deploy/observabilidad/README.md).
