"""Middleware ASGI puro para x-request-id (evita BaseHTTPMiddleware que rompe contextvars/OTEL)."""

from __future__ import annotations

import logging
import re
import uuid

from opentelemetry import trace
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from app.observabilidad.contexto import otel_trace_hex, request_id_ctx

logger = logging.getLogger(__name__)
REQUEST_ID_PATTERN = re.compile(r"^[A-Za-z0-9._-]{1,128}$")


class RequestIdMiddleware:
    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        headers = {k.decode("latin-1").lower(): v.decode("latin-1") for k, v in scope.get("headers", [])}
        xrequest_id = headers.get("x-request-id")
        if not xrequest_id or not REQUEST_ID_PATTERN.match(xrequest_id):
            xrequest_id = str(uuid.uuid4())

        if "state" not in scope:
            scope["state"] = {}
        scope["state"]["request_id"] = xrequest_id

        span = trace.get_current_span()
        if span.is_recording():
            span.set_attribute("m4.request_id", xrequest_id)
            otel_hex = format(span.get_span_context().trace_id, "032x")
        else:
            otel_hex = "0" * 32

        token_otel = otel_trace_hex.set(otel_hex)
        token_req = request_id_ctx.set(xrequest_id)

        path = scope.get("path", "")
        method = scope.get("method", "")
        logger.info(
            "[otel_trace_id=%s]|[trace_id=%s]|Peticion recibida|metodo=%s|ruta=%s",
            otel_hex,
            xrequest_id,
            method,
            path,
        )

        async def send_with_request_id(message: Message) -> None:
            if message["type"] == "http.response.start":
                raw_headers = list(message.get("headers", []))
                raw_headers.append((b"x-request-id", xrequest_id.encode("latin-1")))
                message = {**message, "headers": raw_headers}
            await send(message)

        try:
            await self.app(scope, receive, send_with_request_id)
        finally:
            otel_trace_hex.reset(token_otel)
            request_id_ctx.reset(token_req)
