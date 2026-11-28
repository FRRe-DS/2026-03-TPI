"""Contexto de correlación request/traza para logs (async + threadpool)."""

from __future__ import annotations

from contextvars import ContextVar

otel_trace_hex: ContextVar[str] = ContextVar("otel_trace_hex", default="0" * 32)
request_id_ctx: ContextVar[str] = ContextVar("request_id_ctx", default="")
