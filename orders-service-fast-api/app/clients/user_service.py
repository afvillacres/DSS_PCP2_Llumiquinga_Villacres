import httpx

from fastapi import (
    HTTPException,
    status,
)

from pydantic import ValidationError

from app.core.config import settings
from app.schemas.auth import (
    AuthenticatedUser,
    InternalUser,
)


async def validate_user_token(
    client: httpx.AsyncClient,
    token: str,
    request_id: str | None = None,
) -> AuthenticatedUser:
    """
    Valida el JWT contra el microservicio de Usuarios.

    Los roles provienen de PostgreSQL (user_roles -> roles), no del token.
    """

    headers = {
        "Authorization": f"Bearer {token}",
    }

    if request_id:
        headers["X-Request-Id"] = request_id[:64]

    try:
        response = await client.get(
            settings.USER_SERVICE_AUTH_ME_PATH,
            headers=headers,
        )
    except httpx.TimeoutException:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="El servicio de autenticación no respondió a tiempo",
        )
    except httpx.RequestError:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="El servicio de autenticación no está disponible",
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
            detail="Acceso denegado",
        )

    if response.status_code == 429 or response.status_code >= 500:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Servicio de autenticación temporalmente no disponible",
        )

    if response.status_code != 200:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Respuesta inesperada del servicio de autenticación",
        )

    try:
        return AuthenticatedUser.model_validate(response.json())
    except (ValueError, ValidationError):
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Respuesta inválida del servicio de autenticación",
        )


async def get_internal_user(
    client: httpx.AsyncClient,
    user_id: str,
) -> InternalUser:
    """
    Valida la EXISTENCIA del cliente en la base de datos de Usuarios usando
    la API interna protegida por X-Internal-Api-Key.
    """

    try:
        response = await client.get(
            f"{settings.USER_SERVICE_INTERNAL_USER_PATH}/{user_id}",
            headers={
                "X-Internal-Api-Key": settings.INTERNAL_API_KEY,
            },
        )
    except httpx.TimeoutException:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="El servicio de usuarios no respondió a tiempo",
        )
    except httpx.RequestError:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="El servicio de usuarios no está disponible",
        )

    if response.status_code == 404:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="El cliente no existe en el microservicio de usuarios",
        )

    if response.status_code == 401:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="La clave interna del servicio de órdenes no es válida",
        )

    if response.status_code != 200:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="No fue posible validar el cliente",
        )

    try:
        return InternalUser.model_validate(response.json())
    except (ValueError, ValidationError):
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Respuesta inválida del servicio de usuarios",
        )
