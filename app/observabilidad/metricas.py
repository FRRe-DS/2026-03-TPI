"""Métricas de negocio M4 exportadas por OpenTelemetry."""

from __future__ import annotations

from opentelemetry import metrics

_meter = metrics.get_meter("m4-g03", version="1.0.0")

busqueda_cercanos_duracion = _meter.create_histogram(
    name="m4_busqueda_cercanos_duracion",
    unit="s",
    description="Tiempo de búsqueda de conductores cercanos",
    explicit_bucket_boundaries_advisory=[0.05, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2.5, 5, 10],
)

ubicaciones_procesadas_total = _meter.create_counter(
    name="m4_ubicaciones_procesadas_total",
    unit="1",
    description="Ubicaciones de conductores procesadas con éxito",
)

reservas_total = _meter.create_counter(
    name="m4_reservas_total",
    unit="1",
    description="Reservas creadas, liberadas, idempotentes o en conflicto",
)


def registrar_busqueda_cercanos(duracion_s: float) -> None:
    busqueda_cercanos_duracion.record(duracion_s)


def registrar_ubicacion_procesada() -> None:
    ubicaciones_procesadas_total.add(1)


def registrar_reserva(resultado: str) -> None:
    reservas_total.add(1, {"resultado": resultado})
