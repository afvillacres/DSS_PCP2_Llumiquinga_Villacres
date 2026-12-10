from contextlib import asynccontextmanager

import httpx

from fastapi import FastAPI

from app.api.v1.api import api_router
from app.core.config import settings
from app.db.hardening import apply_hardening
from app.db.init_db import init_db


@asynccontextmanager
async def lifespan(app: FastAPI):
    print("🚀 Iniciando Order Service...")

    init_db()

    if settings.ENABLE_DB_HARDENING:
        apply_hardening()
        print("🔒 Controles de base de datos de Órdenes instalados")

    timeout = httpx.Timeout(
        settings.SERVICE_TIMEOUT_SECONDS,
        connect=2.0,
    )

    app.state.user_service_client = httpx.AsyncClient(
        base_url=settings.USER_SERVICE_URL.rstrip("/"),
        timeout=timeout,
        follow_redirects=False,
    )

    app.state.product_service_client = httpx.AsyncClient(
        base_url=settings.PRODUCT_SERVICE_URL.rstrip("/"),
        timeout=timeout,
        follow_redirects=False,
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
