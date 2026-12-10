from urllib.parse import quote_plus

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    APP_NAME: str = "order-service"
    APP_VERSION: str = "1.0.0"
    API_V1_STR: str = "/api/v1"

    # ==========================================
    # PostgreSQL (base de datos propia)
    # ==========================================

    DB_HOST: str
    DB_PORT: int = 5432
    DB_NAME: str
    DB_USER: str
    DB_PASSWORD: str

    # ==========================================
    # Microservicio de Usuarios
    # ==========================================

    USER_SERVICE_URL: str = "http://127.0.0.1:3001"
    USER_SERVICE_AUTH_ME_PATH: str = "/api/v1/auth/me"
    USER_SERVICE_INTERNAL_USER_PATH: str = "/api/v1/internal/users"

    # ==========================================
    # Microservicio de Productos
    # ==========================================

    PRODUCT_SERVICE_URL: str = "http://127.0.0.1:8000"
    PRODUCT_SERVICE_PATH: str = "/api/v1/products"

    # ==========================================
    # Seguridad service-to-service
    # ==========================================

    # Debe coincidir exactamente con INTERNAL_API_KEY del User Service.
    INTERNAL_API_KEY: str

    SERVICE_TIMEOUT_SECONDS: float = 3.0

    ENABLE_DB_HARDENING: bool = True

    model_config = SettingsConfigDict(
        env_file=".env",
        case_sensitive=True,
        extra="ignore",
    )

    @property
    def DATABASE_URL(self) -> str:
        user = quote_plus(self.DB_USER)
        password = quote_plus(self.DB_PASSWORD)

        return (
            f"postgresql+psycopg://{user}:{password}"
            f"@{self.DB_HOST}:{self.DB_PORT}/{self.DB_NAME}"
        )


settings = Settings()
