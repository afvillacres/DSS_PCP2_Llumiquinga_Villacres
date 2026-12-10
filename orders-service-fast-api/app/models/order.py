from datetime import datetime
from decimal import Decimal
from typing import TYPE_CHECKING
from uuid import UUID, uuid4

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    Numeric,
    String,
    Text,
    UniqueConstraint,
    func,
)
from sqlalchemy.dialects.postgresql import JSONB, UUID as PGUUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base_class import Base

if TYPE_CHECKING:
    pass


class Order(Base):
    """
    Pedido.

    Reglas de negocio replicadas como restricciones reales de PostgreSQL:

    - customer_role = 'CLIENTE': un ADMIN no puede tener pedidos.
    - status limitado a PENDIENTE/APROBADA/RECHAZADA.
    - total > 0: no se permiten pedidos exonerados.
    - decided_by <> customer_id: nadie aprueba su propio pedido.

    Los triggers instalados en app/db/hardening.py agregan:
    - inmutabilidad del cliente y del total,
    - transiciones de estado válidas,
    - consistencia total = suma de items,
    - inmutabilidad de items decididos,
    - auditoría append-only.
    """

    __tablename__ = "orders"

    __table_args__ = (
        CheckConstraint(
            "customer_role = 'CLIENTE'",
            name="chk_orders_customer_role",
        ),
        CheckConstraint(
            "status IN ('PENDIENTE', 'APROBADA', 'RECHAZADA')",
            name="chk_orders_status",
        ),
        CheckConstraint(
            "total > 0",
            name="chk_orders_total_positive",
        ),
        CheckConstraint(
            "currency ~ '^[A-Z]{3}$'",
            name="chk_orders_currency",
        ),
        CheckConstraint(
            "decided_by IS NULL OR decided_by <> customer_id",
            name="chk_orders_no_self_approval",
        ),
        CheckConstraint(
            "(status = 'PENDIENTE' "
            " AND decided_by IS NULL AND decided_at IS NULL)"
            " OR (status IN ('APROBADA', 'RECHAZADA')"
            " AND decided_by IS NOT NULL AND decided_at IS NOT NULL)",
            name="chk_orders_decision_consistency",
        ),
        Index("idx_orders_customer", "customer_id"),
        Index("idx_orders_status", "status"),
    )

    id: Mapped[UUID] = mapped_column(
        PGUUID(as_uuid=True),
        primary_key=True,
        default=uuid4,
    )

    customer_id: Mapped[UUID] = mapped_column(
        PGUUID(as_uuid=True),
        nullable=False,
    )

    customer_email: Mapped[str] = mapped_column(
        String(150),
        nullable=False,
    )

    customer_role: Mapped[str] = mapped_column(
        String(16),
        nullable=False,
        default="CLIENTE",
        server_default="CLIENTE",
    )

    status: Mapped[str] = mapped_column(
        String(20),
        nullable=False,
        default="PENDIENTE",
        server_default="PENDIENTE",
    )

    total: Mapped[Decimal] = mapped_column(
        Numeric(12, 2),
        nullable=False,
    )

    currency: Mapped[str] = mapped_column(
        String(3),
        nullable=False,
        default="USD",
        server_default="USD",
    )

    observacion: Mapped[str | None] = mapped_column(
        Text,
        nullable=True,
    )

    decision_comment: Mapped[str | None] = mapped_column(
        Text,
        nullable=True,
    )

    decided_by: Mapped[UUID | None] = mapped_column(
        PGUUID(as_uuid=True),
        nullable=True,
    )

    decided_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )

    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        onupdate=func.now(),
        nullable=False,
    )

    version: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
        default=1,
        server_default="1",
    )

    items: Mapped[list["OrderItem"]] = relationship(
        "OrderItem",
        back_populates="order",
        cascade="all, delete-orphan",
        order_by="OrderItem.created_at",
    )


class OrderItem(Base):
    __tablename__ = "order_items"

    __table_args__ = (
        CheckConstraint(
            "unit_price > 0",
            name="chk_order_items_unit_price",
        ),
        CheckConstraint(
            "quantity > 0 AND quantity <= 1000",
            name="chk_order_items_quantity",
        ),
        CheckConstraint(
            "subtotal = ROUND(unit_price * quantity, 2)",
            name="chk_order_items_subtotal",
        ),
        CheckConstraint(
            "subtotal > 0",
            name="chk_order_items_subtotal_positive",
        ),
        UniqueConstraint(
            "order_id",
            "product_id",
            name="uq_order_items_order_product",
        ),
        Index("idx_order_items_order", "order_id"),
    )

    id: Mapped[UUID] = mapped_column(
        PGUUID(as_uuid=True),
        primary_key=True,
        default=uuid4,
    )

    order_id: Mapped[UUID] = mapped_column(
        PGUUID(as_uuid=True),
        ForeignKey(
            "orders.id",
            ondelete="CASCADE",
        ),
        nullable=False,
    )

    product_id: Mapped[UUID] = mapped_column(
        PGUUID(as_uuid=True),
        nullable=False,
    )

    product_sku: Mapped[str] = mapped_column(
        String(50),
        nullable=False,
    )

    product_name: Mapped[str] = mapped_column(
        String(150),
        nullable=False,
    )

    unit_price: Mapped[Decimal] = mapped_column(
        Numeric(10, 2),
        nullable=False,
    )

    quantity: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
    )

    subtotal: Mapped[Decimal] = mapped_column(
        Numeric(12, 2),
        nullable=False,
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )

    order: Mapped["Order"] = relationship(
        "Order",
        back_populates="items",
    )


class OrderAudit(Base):
    """
    Bitácora append-only. Los triggers impiden UPDATE/DELETE/TRUNCATE.
    """

    __tablename__ = "order_audit"

    __table_args__ = (
        Index("idx_order_audit_order", "order_id"),
        Index("idx_order_audit_created", "created_at"),
    )

    id: Mapped[int] = mapped_column(
        Integer,
        primary_key=True,
        autoincrement=True,
    )

    table_name: Mapped[str] = mapped_column(
        String(64),
        nullable=False,
    )

    action: Mapped[str] = mapped_column(
        String(16),
        nullable=False,
    )

    actor_id: Mapped[UUID | None] = mapped_column(
        PGUUID(as_uuid=True),
        nullable=True,
    )

    order_id: Mapped[UUID | None] = mapped_column(
        PGUUID(as_uuid=True),
        nullable=True,
    )

    detail: Mapped[dict] = mapped_column(
        JSONB,
        nullable=False,
        default=dict,
        server_default="{}",
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        nullable=False,
    )
