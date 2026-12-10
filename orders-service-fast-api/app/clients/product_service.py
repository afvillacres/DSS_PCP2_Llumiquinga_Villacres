import httpx

from fastapi import (
    HTTPException,
    status,
)

from pydantic import ValidationError

from app.core.config import settings
from app.schemas.order import ProductInfo


async def get_product(
    client: httpx.AsyncClient,
    token: str,
    product_id: str,
) -> ProductInfo:
    """
    Valida la EXISTENCIA del producto en la base de datos del microservicio
    de Productos. El precio y el SKU se copian desde esa respuesta: nunca
    desde el cuerpo enviado por el cliente.
    """

    try:
        response = await client.get(
            f"{settings.PRODUCT_SERVICE_PATH}/{product_id}",
            headers={
                "Authorization": f"Bearer {token}",
            },
        )
    except httpx.TimeoutException:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="El servicio de productos no respondió a tiempo",
        )
    except httpx.RequestError:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="El servicio de productos no está disponible",
        )

    if response.status_code == 404:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="El producto no existe en el microservicio de productos",
        )

    if response.status_code == 401:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token inválido o sesión expirada",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if response.status_code == 403:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="No posee permisos para consultar productos",
        )

    if response.status_code != 200:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="No fue posible validar el producto",
        )

    try:
        return ProductInfo.model_validate(response.json())
    except (ValueError, ValidationError):
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Respuesta inválida del servicio de productos",
        )
