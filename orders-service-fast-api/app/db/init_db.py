from app.db.base_class import Base
from app.db.session import engine

from app.models.order import Order, OrderAudit, OrderItem  # noqa: F401


def init_db() -> None:
    Base.metadata.create_all(bind=engine)
