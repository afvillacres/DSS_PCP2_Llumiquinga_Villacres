from decimal import Decimal
from uuid import UUID

from fastapi import (
    APIRouter,
    Depends,
    HTTPException,
    Query,
    Request,
    status,
)

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_db
from app.clients.product_service import get_product
from app.clients.user_service import get_internal_user
from app.crud.order import (
    create_order,
    decide_order,
    get_order,
    list_orders,
)
from app.models.order import OrderAudit
from app.schemas.auth import AuthenticatedUser
from app.schemas.order import (
    OrderApprove,
    OrderAuditRead,
    OrderCreate,
    OrderRead,
    OrderReject,
)
from app.security.dependencies import (
    get_access_token,
    require_roles,
)
from app.security.roles import (
    AUDIT_READ_ROLES,
    ORDER_CREATE_ROLES,
    ORDER_DECISION_ROLES,
    ORDER_READ_ROLES,
    ROLE_ADMIN,
    ROLE_CLIENT,
    ROLE_OPERATOR,
)

router = APIRouter(
    prefix="/orders",
    tags=["Orders"],
)

MANAGEMENT_ROLES = {ROLE_ADMIN, ROLE_OPERATOR}


def _has_management_role(user: AuthenticatedUser) -> bool:
    return bool({role.upper() for role in user.roles} & MANAGEMENT_ROLES)


@router.post(
    "/",
    response_model=OrderRead,
    status_code=status.HTTP_201_CREATED,
)
async def create_order_endpoint(
    payload: OrderCreate,
    request: Request,
    current_user: AuthenticatedUser = Depends(
        require_roles(*ORDER_CREATE_ROLES)
    ),
    token: str = Depends(get_access_token),
    db: Session = Depends(get_db),
):
    """
    Crear pedido. Exclusivo del rol CLIENTE.

    Antes de persistir:
    1. valida que el cliente exista y esté verificado en Usuarios,
    2. valida que cada producto exista en Productos,
    3. copia precio/SKU/nombre desde Productos (nunca desde el cliente).
    """

    internal_user = await get_internal_user(
        request.app.state.user_service_client,
        str(current_user.userId),
    )

    internal_roles = {role.upper() for role in internal_user.roles}

    if internal_user.id != current_user.userId:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="El token no corresponde al cliente validado",
        )

    if not internal_user.estado or not internal_user.emailVerified:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="El cliente debe estar activo y con correo verificado",
        )

    if ROLE_CLIENT not in internal_roles:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Solo un cliente puede crear pedidos",
        )

    # Un mismo producto se agrupa en una sola línea.
    quantities: dict[UUID, int] = {}
    for item in payload.items:
        quantities[item.product_id] = (
            quantities.get(item.product_id, 0) + item.quantity
        )

    items: list[dict] = []
    total = Decimal("0.00")

    for product_id, quantity in quantities.items():
        product = await get_product(
            request.app.state.product_service_client,
            token,
            str(product_id),
        )

        if not product.estado:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=f"El producto {product.sku} no está activo",
            )

        if product.precio_venta <= 0:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="El producto tiene un precio inválido en el catálogo",
            )

        if quantity > product.stock:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=(
                    f"Stock insuficiente para {product.sku}: "
                    f"disponible {product.stock}, solicitado {quantity}"
                ),
            )

        unit_price = Decimal(product.precio_venta).quantize(
            Decimal("0.01")
        )
        subtotal = (unit_price * quantity).quantize(Decimal("0.01"))
        total += subtotal

        items.append(
            {
                "product_id": product.id,
                "product_sku": product.sku,
                "product_name": product.nombre,
                "unit_price": unit_price,
                "quantity": quantity,
                "subtotal": subtotal,
            }
        )

    if total <= 0:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="El pedido debe tener un total mayor a cero",
        )

    return create_order(
        db,
        customer_id=internal_user.id,
        customer_email=internal_user.email,
        items=items,
        observacion=payload.observacion,
    )


@router.get(
    "/",
    response_model=list[OrderRead],
)
def list_orders_endpoint(
    page: int = Query(1, ge=1),
    limit: int = Query(20, ge=1, le=100),
    current_user: AuthenticatedUser = Depends(
        require_roles(*ORDER_READ_ROLES)
    ),
    db: Session = Depends(get_db),
):
    """
    El cliente solo ve sus pedidos. Operador y administrador ven todos.
    """

    scope = (
        None
        if _has_management_role(current_user)
        else current_user.userId
    )

    return list_orders(
        db,
        customer_id=scope,
        skip=(page - 1) * limit,
        limit=limit,
    )


@router.get(
    "/audit",
    response_model=list[OrderAuditRead],
)
def list_audit_endpoint(
    page: int = Query(1, ge=1),
    limit: int = Query(50, ge=1, le=200),
    _current_user: AuthenticatedUser = Depends(
        require_roles(*AUDIT_READ_ROLES)
    ),
    db: Session = Depends(get_db),
):
    statement = (
        select(OrderAudit)
        .order_by(OrderAudit.created_at.desc())
        .offset((page - 1) * limit)
        .limit(limit)
    )
    return list(db.scalars(statement).all())


@router.get(
    "/{order_id}",
    response_model=OrderRead,
)
def get_order_endpoint(
    order_id: UUID,
    current_user: AuthenticatedUser = Depends(
        require_roles(*ORDER_READ_ROLES)
    ),
    db: Session = Depends(get_db),
):
    order = get_order(db, order_id)

    if not order:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Pedido no encontrado",
        )

    if (
        order.customer_id != current_user.userId
        and not _has_management_role(current_user)
    ):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Solo puede consultar sus propios pedidos",
        )

    return order


@router.post(
    "/{order_id}/approve",
    response_model=OrderRead,
)
def approve_order_endpoint(
    order_id: UUID,
    payload: OrderApprove,
    current_user: AuthenticatedUser = Depends(
        require_roles(*ORDER_DECISION_ROLES)
    ),
    db: Session = Depends(get_db),
):
    order = get_order(db, order_id)

    if not order:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Pedido no encontrado",
        )

    if order.customer_id == current_user.userId:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Un operador no puede aprobar su propio pedido",
        )

    if order.status != "PENDIENTE":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"El pedido ya fue decidido ({order.status})",
        )

    return decide_order(
        db,
        order,
        status="APROBADA",
        decided_by=current_user.userId,
        comment=payload.comment,
    )


@router.post(
    "/{order_id}/reject",
    response_model=OrderRead,
)
def reject_order_endpoint(
    order_id: UUID,
    payload: OrderReject,
    current_user: AuthenticatedUser = Depends(
        require_roles(*ORDER_DECISION_ROLES)
    ),
    db: Session = Depends(get_db),
):
    order = get_order(db, order_id)

    if not order:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Pedido no encontrado",
        )

    if order.customer_id == current_user.userId:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Un operador no puede rechazar su propio pedido",
        )

    if order.status != "PENDIENTE":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"El pedido ya fue decidido ({order.status})",
        )

    return decide_order(
        db,
        order,
        status="RECHAZADA",
        decided_by=current_user.userId,
        comment=payload.comment,
    )
