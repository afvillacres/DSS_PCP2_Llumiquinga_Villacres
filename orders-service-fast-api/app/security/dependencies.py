from collections.abc import Callable

from fastapi import (
    Depends,
    HTTPException,
    Request,
    Security,
    status,
)

from fastapi.security import (
    HTTPAuthorizationCredentials,
    HTTPBearer,
)

from app.clients.user_service import validate_user_token
from app.schemas.auth import AuthenticatedUser

bearer_scheme = HTTPBearer(
    scheme_name="BearerAuth",
    bearerFormat="JWT",
    description="JWT emitido por el User Service después del 2FA",
    auto_error=False,
)


async def get_current_user(
    request: Request,
    credentials: HTTPAuthorizationCredentials | None = Security(bearer_scheme),
) -> AuthenticatedUser:
    if credentials is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Se requiere un token de acceso",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if credentials.scheme.lower() != "bearer":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Esquema de autenticación inválido",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return await validate_user_token(
        client=request.app.state.user_service_client,
        token=credentials.credentials,
        request_id=request.headers.get("X-Request-Id"),
    )


async def get_access_token(
    credentials: HTTPAuthorizationCredentials | None = Security(bearer_scheme),
) -> str:
    if credentials is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Se requiere un token de acceso",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return credentials.credentials


def require_roles(*allowed_roles: str) -> Callable:
    normalized_allowed = {role.upper() for role in allowed_roles}

    async def role_dependency(
        current_user: AuthenticatedUser = Depends(get_current_user),
    ) -> AuthenticatedUser:
        user_roles = {role.upper() for role in current_user.roles}

        if not (user_roles & normalized_allowed):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="No posee los roles requeridos para realizar esta operación",
            )

        return current_user

    return role_dependency
