from datetime import datetime, timezone
from decimal import Decimal
from uuid import UUID

from sqlalchemy import select
from sqlalchemy.orm import Session, selectinload

from app.models.order import Order, OrderItem


def create_order(
    db: Session,
    customer_id: UUID,
    customer_email: str,
    items: list[dict],
    observacion: str | None,
) -> Order:
    total = sum(
        (item["subtotal"] for item in items),
        start=Decimal("0.00"),
    )

    order = Order(
        customer_id=customer_id,
        customer_email=customer_email,
        customer_role="CLIENTE",
        status="PENDIENTE",
        total=total,
        currency="USD",
        observacion=observacion,
    )

    order.items = [
        OrderItem(
            product_id=item["product_id"],
            product_sku=item["product_sku"],
            product_name=item["product_name"],
            unit_price=item["unit_price"],
            quantity=item["quantity"],
            subtotal=item["subtotal"],
        )
        for item in items
    ]

    db.add(order)

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise

    return get_order(db, order.id)


def get_order(db: Session, order_id: UUID) -> Order | None:
    statement = (
        select(Order)
        .options(selectinload(Order.items))
        .where(Order.id == order_id)
    )
    return db.scalar(statement)


def list_orders(
    db: Session,
    customer_id: UUID | None,
    skip: int,
    limit: int,
) -> list[Order]:
    statement = (
        select(Order)
        .options(selectinload(Order.items))
        .order_by(Order.created_at.desc())
        .offset(skip)
        .limit(limit)
    )

    if customer_id is not None:
        statement = statement.where(Order.customer_id == customer_id)

    return list(db.scalars(statement).all())


def decide_order(
    db: Session,
    order: Order,
    status: str,
    decided_by: UUID,
    comment: str | None,
) -> Order:
    order.status = status
    order.decided_by = decided_by
    order.decided_at = datetime.now(timezone.utc)
    order.decision_comment = comment

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise

    return get_order(db, order.id)
