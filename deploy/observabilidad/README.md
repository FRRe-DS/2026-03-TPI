# Observabilidad M4 (G03)

Stack local: OpenTelemetry Collector, Prometheus, Tempo, Loki, Promtail, Grafana y cAdvisor.

Código de instrumentación de la API: [`app/observabilidad/`](../../app/observabilidad/README.md).

## Arranque

Desde `deploy/`, con el `.env` ya cargado **incluyendo `GRAFANA_PASSWORD`** (obligatorio; sin default):

```powershell
# en deploy/.env:
# GRAFANA_PASSWORD=elegir_una_clave
# IMAGE_TAG=local   # si usás la imagen build local

docker compose -f compose.ambiente.yml -f observabilidad/compose.observabilidad.yml up -d
```

Comportamiento OTEL:

| Compose | `OTEL_EXPORTER_OTLP_ENDPOINT` | Efecto |
|---------|-------------------------------|--------|
| Solo `compose.ambiente.yml` | vacío (default) | Telemetría apagada; no hay `Failed to export` |
| + `compose.observabilidad.yml` | `http://otel-collector:4318` | Exporta métricas y trazas al collector |

No hace falta poner el endpoint en `.env` para el stack local mergeado. Si lo dejás seteado y levantás **solo** ambiente, la API intentará exportar a un collector inexistente.

Logs de la API: `LOG_DIR` (default `/var/log/m4`) → volumen `m4logs` → Promtail.

## URLs (solo loopback)

Todos los `ports` del compose de observabilidad publican en `127.0.0.1` (no en `0.0.0.0`).

| Servicio    | URL                         | Variable de puerto (opcional) |
|-------------|-----------------------------|-------------------------------|
| Grafana     | http://127.0.0.1:3000       | `GRAFANA_PORT` |
| Prometheus  | http://127.0.0.1:9090       | `PROMETHEUS_PORT` |
| Tempo       | http://127.0.0.1:3200       | `TEMPO_PORT` |
| Loki        | http://127.0.0.1:3100       | `LOKI_PORT` |
| OTLP HTTP   | http://127.0.0.1:4318       | — |
| cAdvisor    | http://127.0.0.1:9181       | `CADVISOR_PORT` (default `9181`; evita choque con Keycloak `8081`) |

Usuario Grafana: `admin` / valor de `GRAFANA_PASSWORD`. En la nube, entrar por túnel SSH.

## Qué mirar

1. Dashboard **M4 G03** (carpeta M4): pedidos, latencia, errores, CPU/memoria del **proceso API**, y las 3 métricas de negocio.
2. Explore → Tempo: traza de un request (atributo `m4.request_id`).
3. Explore → Loki: `{service="m4-g03"}` y filtrar por `otel_trace_id` o `trace_id` (x-request-id).

## Métricas de negocio

- `m4_busqueda_cercanos_duracion` (histogram, segundos; buckets explícitos `0.05, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2.5, 5, 10`)
- `m4_ubicaciones_procesadas_total` (counter)
- `m4_reservas_total` (counter, label `resultado`)

En Prometheus: `m4_busqueda_cercanos_duracion_seconds_*`.

## CPU / memoria del proceso API

Los paneles del dashboard usan métricas OTEL del proceso (no labels de cAdvisor, que en Docker Desktop Windows suelen faltar):

- `process_runtime_cpython_cpu_time_seconds_total` (`service_name="m4-g03"`)
- `process_runtime_cpython_memory_bytes` (`type="rss"`)

cAdvisor permanece en el compose (métricas de contenedor en Linux); el puerto host por defecto es `9181`.

## Fuera de alcance (hasta acuerdo explícito)

No se agregó Grafana/collector al despliegue AWS (`compose.local.yml` / `desplegar-aws.sh`). En AWS, con solo el compose de ambiente, OTEL queda vacío y la API no intenta exportar.
