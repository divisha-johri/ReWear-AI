import uuid

from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from jwt import InvalidTokenError
from sqlalchemy.orm import Session

from app.core.security import decode_access_token, extract_token_version
from app.db.session import get_db
from app.models.user import User
from app.services.storage import ImageStorageBackend, get_image_storage

bearer_scheme = HTTPBearer(auto_error=False)


def _unauthorized(detail: str = "Could not validate credentials") -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail=detail,
        headers={"WWW-Authenticate": "Bearer"},
    )


def get_current_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    db: Session = Depends(get_db),
) -> User:
    """Extract and validate a Bearer JWT and return the corresponding User."""
    if credentials is None or credentials.scheme.lower() != "bearer" or not credentials.credentials:
        raise _unauthorized("Authentication required")

    try:
        payload = decode_access_token(credentials.credentials)
        user_id = uuid.UUID(str(payload["sub"]))
        token_version = extract_token_version(payload)
    except (InvalidTokenError, KeyError, ValueError, TypeError) as exc:
        raise _unauthorized("Invalid or expired authentication token") from exc

    user = db.get(User, user_id)
    if user is None or token_version != user.token_version:
        raise _unauthorized("Invalid or expired authentication token")
    return user


def get_current_active_user(
    current_user: User = Depends(get_current_user),
) -> User:
    """Ensure the authenticated user account is active."""
    if not current_user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Inactive user account",
        )
    return current_user


def get_storage_backend() -> ImageStorageBackend:
    """Provide the configured image storage backend."""
    return get_image_storage()
