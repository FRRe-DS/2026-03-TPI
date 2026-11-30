"""
En este codigo se presentan la configuracion del logger que registra en el servidor las trazabilidades para 
auditorias, posee jerarquia para auditar o ver flujos.

DEBUG = 10 (máximo detalle interno, para depurar)

INFO = 20 (eventos normales de flujo/hitos)

WARNING = 30 (advertencias o situaciones anómalas no fatales)

ERROR = 40 (errores que impiden completar una operación)

CRITICAL = 50 (fallos graves del sistema)

al colocar uno de ellos, los mensajes de logger solo imprimen si es igual o mayor a su peso

el nivel se modifica en .env
"""

import logging, os
from pathlib import Path
from logging.handlers import RotatingFileHandler


class _OtelTraceFilter(logging.Filter):
    """Prefija otel_trace_id desde ContextVar si el mensaje aún no lo trae."""

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            from app.observabilidad.contexto import otel_trace_hex

            hex_id = otel_trace_hex.get()
        except Exception:
            hex_id = "0" * 32
        msg = record.getMessage()
        if hex_id and hex_id != "0" * 32 and "[otel_trace_id=" not in msg:
            record.msg = f"[otel_trace_id={hex_id}]|{record.msg}"
        return True


def configurar_logging() -> None:
    nivel_str = os.getenv("LOG_LEVEL", "INFO").strip().upper()#aqui se modificaria el peso, se lo hace desde .env
    nivel = getattr(logging, nivel_str, logging.INFO)

    # otel_trace_id / trace_id (x-request-id) van en el mensaje para Promtail/Loki
    formato = logging.Formatter("%(asctime)s | %(levelname)s | %(name)s | %(message)s")
    # LOG_DIR evita montar un volumen encima de app/logs (pisaría logs_config.py)
    directorio_logs = Path(os.getenv("LOG_DIR", str(Path(__file__).resolve().parent)))
    directorio_logs.mkdir(parents=True, exist_ok=True)
    archivo_log = directorio_logs / "m4.log"
    root_logger = logging.getLogger()
    root_logger.setLevel(nivel)
    otel_filter = _OtelTraceFilter()
    # Evita duplicar handlers si el módulo se importa o recarga más de una vez
    if root_logger.handlers:
        for handler in root_logger.handlers:
            handler.setLevel(nivel)
            handler.setFormatter(formato)
            handler.addFilter(otel_filter)
    else:
        # Logs a archivo (no consola): Promtail lee m4.log para Loki
        file_handler = RotatingFileHandler(
        filename=archivo_log,
        maxBytes=10 * 1024 * 1024,
        backupCount=3,
        encoding="utf-8",)
            
        file_handler.setLevel(nivel)
        file_handler.setFormatter(formato)
        file_handler.addFilter(otel_filter)
        root_logger.addHandler(file_handler)

    # Silenciar librerías ruidosas para que no saturen logs cuando LOG_LEVEL=DEBUG
    for libreria in ("urllib3", "sqlalchemy.engine", "httpcore", "httpx"):
        logging.getLogger(libreria).setLevel(logging.WARNING)