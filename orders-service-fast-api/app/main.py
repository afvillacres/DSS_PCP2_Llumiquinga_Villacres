from contextlib import asynccontextmanager

import httpx

from fastapi import FastAPI

from app.api.v1.api import api_router
from app.core.config import settings
from app.core.request_context import correlation_middleware, propagate_request_id
from app.db.hardening import apply_hardening
from app.db.least_privilege import apply_least_privilege
from app.db.init_db import init_db


@asynccontextmanager
async def lifespan(app: FastAPI):
    print("🚀 Iniciando Order Service...")

    init_db()

    if settings.ENABLE_DB_HARDENING:
        apply_hardening()
        print("🔒 Controles de base de datos de Órdenes instalados")

    if settings.least_privilege_enabled:
        apply_least_privilege()
        print(f"🔐 Peticiones atendidas con la cuenta limitada '{settings.DB_APP_USER}'")

    timeout = httpx.Timeout(
        settings.SERVICE_TIMEOUT_SECONDS,
        connect=2.0,
    )

    app.state.user_service_client = httpx.AsyncClient(
        base_url=settings.USER_SERVICE_URL.rstrip("/"),
        timeout=timeout,
        follow_redirects=False,
        event_hooks={"request": [propagate_request_id]},
    )

    app.state.product_service_client = httpx.AsyncClient(
        base_url=settings.PRODUCT_SERVICE_URL.rstrip("/"),
        timeout=timeout,
        follow_redirects=False,
        event_hooks={"request": [propagate_request_id]},
    )

    print("✅ Order Service inicializado")

    try:
        yield
    finally:
        await app.state.user_service_client.aclose()
        await app.state.product_service_client.aclose()
        print("🛑 Order Service detenido")


app = FastAPI(
    title=settings.APP_NAME,
    version=settings.APP_VERSION,
    description=(
        "Microservicio de órdenes. Valida clientes en el microservicio de "
        "Usuarios y productos en el microservicio de Productos antes de "
        "persistir un pedido."
    ),
    lifespan=lifespan,
)


# Correlación: X-Request-Id en respuesta, logs y llamadas a otros servicios
app.middleware("http")(correlation_middleware)


@app.get("/health", tags=["Health"])
def health():
    return {
        "status": "ok",
        "service": settings.APP_NAME,
    }


app.include_router(
    api_router,
    prefix=settings.API_V1_STR,
)
