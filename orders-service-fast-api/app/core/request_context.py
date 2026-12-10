"""
Identificador de correlación (defensa en profundidad / auditoría).

Cada petición a Órdenes tiene un X-Request-Id: se acepta el recibido si tiene
un formato seguro o se genera uno nuevo. Se devuelve en la respuesta, se
registra en un log estructurado y se propaga a Usuarios y Productos, de modo
que una misma operación se puede rastrear en los tres servicios.

Los logs nunca incluyen cabeceras, tokens, cuerpos ni query strings.
"""

import json
import re
import time
import uuid
from contextvars import ContextVar
from datetime import datetime, timezone

import httpx
from fastapi import Request

REQUEST_ID_HEADER = "X-Request-Id"
_VALID = re.compile(r"^[A-Za-z0-9._-]{1,64}$")

current_request_id: ContextVar[str | None] = ContextVar("current_request_id", default=None)


async def correlation_middleware(request: Request, call_next):
    received = request.headers.get(REQUEST_ID_HEADER, "")
    request_id = received if _VALID.match(received) else uuid.uuid4().hex
    token = current_request_id.set(request_id)
    started = time.perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        response.headers[REQUEST_ID_HEADER] = request_id
        return response
    finally:
        print(json.dumps({
            "ts": datetime.now(timezone.utc).isoformat(),
            "service": "order-service",
            "request_id": request_id,
            "method": request.method,
            "path": request.url.path,
            "status": status,
            "duration_ms": round((time.perf_counter() - started) * 1000, 1),
        }), flush=True)
        current_request_id.reset(token)


async def propagate_request_id(request: httpx.Request) -> None:
    """Hook de httpx: añade el X-Request-Id actual a las llamadas salientes."""
    request_id = current_request_id.get()
    if request_id and REQUEST_ID_HEADER not in request.headers:
        request.headers[REQUEST_ID_HEADER] = request_id
