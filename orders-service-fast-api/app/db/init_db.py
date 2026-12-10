from app.db.base_class import Base
from app.db.session import migration_engine

from app.models.order import Order, OrderAudit, OrderItem  # noqa: F401


def init_db() -> None:
    # El esquema lo crea la cuenta dueña, nunca la de ejecución.
    Base.metadata.create_all(bind=migration_engine)
