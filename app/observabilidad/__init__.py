"""OpenTelemetry: trazas, métricas e instrumentación de la API."""

from app.observabilidad.otel_config import configurar_otel, instrumentar_app

__all__ = ["configurar_otel", "instrumentar_app"]
