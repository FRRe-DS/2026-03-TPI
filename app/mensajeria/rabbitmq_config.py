import os
from urllib.parse import quote


def _crear_url() -> str:
    url = os.getenv("RABBITMQ_URL")
    if url:
        return url

    externo = os.getenv("FRAMEWORK_TESTING_EXTERNO", "").upper() == "TRUE"
    host_variable = "RABBITMQ_EXTERNAL_HOST" if externo else "RABBITMQ_HOST"
    host = os.getenv(host_variable, "localhost" if externo else "rabbitmq")
    port = os.getenv("RABBITMQ_PORT", "5672")
    user = quote(os.getenv("RABBITMQ_USER", "guest"), safe="")
    password = quote(os.getenv("RABBITMQ_PASS", "guest"), safe="")
    return f"amqp://{user}:{password}@{host}:{port}/"


RABBITMQ_URL = _crear_url()
RABBITMQ_EXCHANGE = os.getenv("RABBITMQ_EXCHANGE", "eventos.dominio")
RABBITMQ_COLA_ESTADO_OP = os.getenv(
    "RABBITMQ_COLA_ESTADO_OP", "m4.conductor.estado_operativo"
)
RABBITMQ_ROUTING_KEY_ESTADO_OP = os.getenv(
    "RABBITMQ_ROUTING_KEY_ESTADO_OP", "m3.conductor.estado_operativo"
)
RABBITMQ_ROUTING_KEY_RUTA_ESTIMADA = os.getenv(
    "RABBITMQ_ROUTING_KEY_RUTA_ESTIMADA", "m4.ruta.estimada"
)
RABBITMQ_ENABLED = os.getenv("RABBITMQ_ENABLED", "true").strip().lower() in {
    "1",
    "true",
    "yes",
    "on",
}
