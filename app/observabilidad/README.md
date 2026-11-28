# Observabilidad M4 (módulo de la app)

Código que instrumenta la API con **OpenTelemetry**: trazas, métricas de negocio/proceso y correlación con logs.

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
- **System metrics**: CPU y memoria del **proceso** de la API (`SystemMetricsInstrumentor`)
- **Threading**: para que endpoints `def` (threadpool de FastAPI) hereden el span padre
- **SQLAlchemy**: no se instrumenta (el instrumentor oficial falla con SQLAlchemy ≥ 2.1; quedan trazas HTTP/Redis y métricas)

### Variables de entorno

| Variable | Default | Uso |
|----------|---------|-----|
| `OTEL_EXPORTER_OTLP_ENDPOINT` | vacío | Sin valor → telemetría apagada (sin `Failed to export`). Con `compose.observabilidad.yml`: `http://otel-collector:4318` |
| `OTEL_SERVICE_NAME` | `m4-g03` | Etiqueta del servicio en Grafana |
| `OTEL_SDK_DISABLED` | `false` | `true` en tests unitarios |
| `OTEL_LOGS_EXPORTER` | `none` | Logs van a archivo → Promtail, no por OTLP |
| `LOG_DIR` | `/var/log/m4` en Docker | Carpeta del `m4.log` (no montar el volumen sobre `app/logs`) |

Sin stack de observabilidad **no** hace falta setear el endpoint en `.env`. Solo hace falta al mergear `compose.observabilidad.yml` (o si se apunta a un collector externo).

### Métricas de negocio

| Nombre | Tipo | Dónde se registra |
|--------|------|-------------------|
| `m4_busqueda_cercanos_duracion` | histogram (s), buckets 0.05…10 | `CandidatosCercanos.buscar` |
| `m4_ubicaciones_procesadas_total` | counter | éxito en `ActualizarUbicacionService.procesar` |
| `m4_reservas_total` | counter + label `resultado` (`creada` / `conflicto` / `liberada` / `idempotente`) | `ReservaService.cambiar_reserva` |

En Prometheus el histogram aparece como `m4_busqueda_cercanos_duracion_seconds_*`.

### Métricas de proceso (CPU / memoria)

Expuestas por el instrumentor de system-metrics, p. ej.:

- `process_runtime_cpython_cpu_time_seconds_total`
- `process_runtime_cpython_memory_bytes` (label `type=rss`)

Filtro habitual: `service_name="m4-g03"`. El dashboard las usa en los paneles **CPU proceso API** / **Memoria proceso API**. cAdvisor sigue en el compose (útil en Linux) pero no es la fuente de esos paneles.

## Cómo verificar todo (local)

### 1. Build y arranque

```powershell
cd 2026-03-TPI
docker build -t ghcr.io/frre-ds/m4-g03:local .

cd deploy
# .env: IMAGE_TAG=local, GRAFANA_PASSWORD=... (obligatorio con observabilidad)
# API_PORT=8002 si 8000 está ocupado
docker compose -f compose.ambiente.yml -f observabilidad/compose.observabilidad.yml up -d
docker compose -f compose.ambiente.yml exec api python -m app.seed
```

Solo ambiente (sin collector):

```powershell
docker compose -f compose.ambiente.yml up -d
# OTEL vacío → no debe aparecer "Failed to export" en /var/log/m4/m4.log
```

### 2. Smoke de la API

```powershell
.\probar-g03.ps1 -RepoPath C:\ruta\a\2026-03-TPI -Api http://localhost:8000
```

Tiene que pasar ubicación, estado, cercanos, reserva, estimación y geocodificación.

### 3. Métricas en Prometheus

Abrir http://127.0.0.1:9090 y buscar:

- `m4_ubicaciones_procesadas_total`
- `m4_reservas_total`
- `m4_busqueda_cercanos_duracion_seconds_count`
- `process_runtime_cpython_cpu_time_seconds_total`
- `process_runtime_cpython_memory_bytes`
- `http_server_duration_milliseconds_count` (pedidos HTTP)

### 4. Trazas en Tempo / Grafana

- Grafana: http://127.0.0.1:3000 (`admin` / valor de `GRAFANA_PASSWORD`)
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
- CPU y memoria del **proceso API** (OTEL system-metrics)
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
- Puertos del stack solo en loopback (`127.0.0.1`); cAdvisor en host usa `9181` por defecto (evita choque con Keycloak `8081`).
- Detalle del compose y puertos: ver [`deploy/observabilidad/README.md`](../../deploy/observabilidad/README.md).
