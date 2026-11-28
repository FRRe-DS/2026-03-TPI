"""
Configuración de OpenTelemetry (trazas + métricas) vía OTLP/HTTP.

Variables:
  OTEL_EXPORTER_OTLP_ENDPOINT  ej. http://otel-collector:4318
  OTEL_SERVICE_NAME            default m4-g03
  OTEL_SDK_DISABLED            true/1 para apagar (tests)
"""

from __future__ import annotations

import logging
import os

from opentelemetry import metrics, trace
from opentelemetry.sdk.resources import Resource

logger = logging.getLogger(__name__)

_CONFIGURADO = False


def _endpoint_base() -> str:
    return os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT", "").strip().rstrip("/")


def otel_habilitado() -> bool:
    if os.getenv("OTEL_SDK_DISABLED", "").strip().lower() in ("true", "1", "yes"):
        return False
    return bool(_endpoint_base())


def configurar_otel() -> bool:
    """Inicializa TracerProvider y MeterProvider. Idempotente."""
    global _CONFIGURADO
    if _CONFIGURADO:
        return otel_habilitado()
    if not otel_habilitado():
        logger.info("OpenTelemetry deshabilitado (sin OTEL_EXPORTER_OTLP_ENDPOINT o OTEL_SDK_DISABLED)")
        _CONFIGURADO = True
        return False

    from opentelemetry.exporter.otlp.proto.http.metric_exporter import OTLPMetricExporter
    from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
    from opentelemetry.sdk.metrics import MeterProvider
    from opentelemetry.sdk.metrics.export import PeriodicExportingMetricReader
    from opentelemetry.sdk.trace import TracerProvider
    from opentelemetry.sdk.trace.export import BatchSpanProcessor

    service_name = os.getenv("OTEL_SERVICE_NAME", "m4-g03").strip() or "m4-g03"
    resource = Resource.create(
        {
            "service.name": service_name,
            "service.namespace": "m4",
            "deployment.environment": os.getenv("OTEL_ENVIRONMENT", "local"),
        }
    )

    base = _endpoint_base()
    traces_url = f"{base}/v1/traces"
    metrics_url = f"{base}/v1/metrics"

    tracer_provider = TracerProvider(resource=resource)
    tracer_provider.add_span_processor(
        BatchSpanProcessor(OTLPSpanExporter(endpoint=traces_url))
    )
    trace.set_tracer_provider(tracer_provider)

    metric_reader = PeriodicExportingMetricReader(
        OTLPMetricExporter(endpoint=metrics_url),
        export_interval_millis=int(os.getenv("OTEL_METRIC_EXPORT_INTERVAL", "10000")),
    )
    metrics.set_meter_provider(MeterProvider(resource=resource, metric_readers=[metric_reader]))

    os.environ.setdefault("OTEL_LOGS_EXPORTER", "none")
    # Logs a archivo → Promtail → Loki (correlación vía ContextVar en logs_config)
    try:
        from opentelemetry.instrumentation.threading import ThreadingInstrumentor

        ThreadingInstrumentor().instrument()
    except Exception as exc:
        logger.warning("No se pudo instrumentar threading OTEL: %s", exc)

    # CPU/memoria del proceso API (portable; cAdvisor en Docker Desktop Windows no trae label name)
    try:
        from opentelemetry.instrumentation.system_metrics import SystemMetricsInstrumentor

        SystemMetricsInstrumentor().instrument()
    except Exception as exc:
        logger.warning("No se pudo instrumentar system-metrics OTEL: %s", exc)

    logger.info(
        "OpenTelemetry activo|service=%s|endpoint=%s",
        service_name,
        base,
    )
    _CONFIGURADO = True
    return True


def instrumentar_app(app, engine=None, redis_client=None) -> None:
    """Instrumenta FastAPI y Redis. Requiere configurar_otel() previo.

    SQLAlchemy 2.1.3 queda fuera del rango del instrumentor oficial; no se instrumenta.
    """
    if not otel_habilitado():
        return

    from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
    from opentelemetry.instrumentation.redis import RedisInstrumentor

    FastAPIInstrumentor.instrument_app(app, excluded_urls="health/live,health/ready")

    try:
        RedisInstrumentor().instrument()
    except Exception as exc:
        logger.warning("No se pudo instrumentar Redis: %s", exc)
