from datetime import datetime
from decimal import Decimal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field


class OrderItemCreate(BaseModel):
    """
    El cliente SOLO elige producto y cantidad.

    No se aceptan campos como unit_price, subtotal o total: el servidor
    obtiene el precio desde el microservicio de Productos. ``extra='forbid'``
    hace que un intento de manipular precios sea rechazado con 422.
    """

    model_config = ConfigDict(extra="forbid")

    product_id: UUID
    quantity: int = Field(ge=1, le=1000)


class OrderCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    items: list[OrderItemCreate] = Field(min_length=1, max_length=50)
    observacion: str | None = Field(default=None, max_length=500)


class OrderApprove(BaseModel):
    model_config = ConfigDict(extra="forbid")

    comment: str | None = Field(default=None, max_length=500)


class OrderReject(BaseModel):
    model_config = ConfigDict(extra="forbid")

    comment: str = Field(min_length=3, max_length=500)


class OrderItemRead(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    product_id: UUID
    product_sku: str
    product_name: str
    unit_price: Decimal
    quantity: int
    subtotal: Decimal


class OrderRead(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    customer_id: UUID
    customer_email: str
    customer_role: str
    status: str
    total: Decimal
    currency: str
    observacion: str | None
    decision_comment: str | None
    decided_by: UUID | None
    decided_at: datetime | None
    created_at: datetime
    updated_at: datetime
    items: list[OrderItemRead] = Field(default_factory=list)


class ProductInfo(BaseModel):
    id: UUID
    sku: str
    nombre: str
    precio_venta: Decimal
    stock: int
    estado: bool


class OrderAuditRead(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    table_name: str
    action: str
    actor_id: UUID | None
    order_id: UUID | None
    detail: dict
    created_at: datetime
