from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.core.config import settings

# Cuenta de EJECUCIÓN: atiende todas las peticiones (mínimo privilegio).
engine = create_engine(
    settings.DATABASE_URL,
    pool_pre_ping=True,
    pool_size=10,
    max_overflow=20,
)

# Cuenta DUEÑA: solo se usa al arrancar para crear el esquema, los
# controles de PostgreSQL y los permisos de la cuenta de ejecución.
migration_engine = (
    create_engine(settings.MIGRATION_DATABASE_URL, pool_pre_ping=True, pool_size=2, max_overflow=0)
    if settings.least_privilege_enabled
    else engine
)

SessionLocal = sessionmaker(
    autocommit=False,
    autoflush=False,
    bind=engine,
)
