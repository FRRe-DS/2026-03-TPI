# Observabilidad M4 (G03)

Stack local: OpenTelemetry Collector, Prometheus, Tempo, Loki, Promtail, Grafana y cAdvisor.

## Arranque

Desde `deploy/`, con el `.env` ya cargado:

```powershell
docker compose -f compose.ambiente.yml -f observabilidad/compose.observabilidad.yml up -d
```

La API debe exportar OTLP a `http://otel-collector:4318` (`OTEL_EXPORTER_OTLP_ENDPOINT` en `compose.ambiente.yml`).
Los logs de la API van a `LOG_DIR` (default `/var/log/m4`) montado en el volumen `m4logs` para Promtail.

## URLs

| Servicio    | URL                         |
|-------------|-----------------------------|
| Grafana     | http://localhost:3000       |
| Prometheus  | http://localhost:9090       |
| Tempo       | http://localhost:3200       |
| Loki        | http://localhost:3100       |

Usuario Grafana por defecto: `admin` / `admin`.

## Qué mirar

1. Dashboard **M4 G03** (carpeta M4): pedidos, latencia, errores, CPU, memoria y las 3 métricas de negocio.
2. Explore → Tempo: traza de un request (atributo `m4.request_id`).
3. Explore → Loki: `{service="m4-g03"}` y filtrar por `otel_trace_id` o `trace_id` (x-request-id).

## Métricas de negocio

- `m4_busqueda_cercanos_duracion` (histogram, segundos)
- `m4_ubicaciones_procesadas_total` (counter)
- `m4_reservas_total` (counter, label `resultado`)
