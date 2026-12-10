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

    # Mínimo privilegio: cuenta de EJECUCIÓN del servicio.
    # DB_USER/DB_PASSWORD (cuenta dueña) solo crean el esquema, los
    # triggers y esta cuenta al arrancar. Las peticiones se atienden con
    # DB_APP_USER, que no puede crear/borrar tablas ni borrar datos.
    # Si DB_APP_USER no se define, se usa la cuenta dueña (compatibilidad).
    DB_APP_USER: str | None = None
    DB_APP_PASSWORD: str | None = None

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

    def _url(self, user: str, password: str) -> str:
        return (
            f"postgresql+psycopg://{quote_plus(user)}:{quote_plus(password)}"
            f"@{self.DB_HOST}:{self.DB_PORT}/{self.DB_NAME}"
        )

    @property
    def least_privilege_enabled(self) -> bool:
        return bool(self.DB_APP_USER and self.DB_APP_PASSWORD)

    @property
    def MIGRATION_DATABASE_URL(self) -> str:
        """Cuenta dueña: solo para crear esquema, triggers y permisos."""
        return self._url(self.DB_USER, self.DB_PASSWORD)

    @property
    def DATABASE_URL(self) -> str:
        """Cuenta con la que el servicio atiende las peticiones."""
        if self.least_privilege_enabled:
            return self._url(self.DB_APP_USER, self.DB_APP_PASSWORD)
        return self.MIGRATION_DATABASE_URL


settings = Settings()
