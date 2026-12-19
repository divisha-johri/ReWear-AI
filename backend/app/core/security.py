import uuid
from datetime import datetime, timedelta, timezone
from typing import Any

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError
from jwt import InvalidTokenError

from app.core.config import Settings, get_settings

_password_hasher = PasswordHasher()


def hash_password(password: str) -> str:
    """Hash a plain-text password using Argon2."""
    return _password_hasher.hash(password)


def verify_password(plain_password: str, password_hash: str) -> bool:
    """Verify a plain-text password against an Argon2 password hash."""
    if not plain_password or not password_hash:
        return False
    try:
        return _password_hasher.verify(password_hash, plain_password)
    except (VerifyMismatchError, InvalidHashError, VerificationError):
        return False


_INSECURE_SECRET_PLACEHOLDERS = {
    "changeme",
    "change-me",
    "default",
    "dev-secret",
    "jwt-secret",
    "replace-me",
    "secret",
    "your-secret-key",
}
_MIN_JWT_SECRET_LENGTH = 32


def get_jwt_secret(settings: Settings | None = None) -> str:
    """Return the configured JWT signing secret or fail if missing or insecure."""
    resolved = settings or get_settings()
    secret = (resolved.JWT_SECRET_KEY or "").strip()
    if not secret:
        raise RuntimeError("JWT_SECRET_KEY environment variable must be set.")
    if (secret.startswith("<") and secret.endswith(">")) or secret.lower() in _INSECURE_SECRET_PLACEHOLDERS:
        raise RuntimeError("JWT_SECRET_KEY must not use a placeholder or default value.")
    if len(secret) < _MIN_JWT_SECRET_LENGTH:
        raise RuntimeError(
            f"JWT_SECRET_KEY must be at least {_MIN_JWT_SECRET_LENGTH} characters long."
        )
    return secret


def extract_token_version(payload: dict[str, Any]) -> int:
    """Validate and return the token version claim, defaulting legacy tokens to 0."""
    if "tv" not in payload:
        return 0
    raw_tv = payload["tv"]
    if isinstance(raw_tv, bool) or not isinstance(raw_tv, int) or raw_tv < 0:
        raise InvalidTokenError("Invalid token version.")
    return raw_tv


def create_access_token(
    subject: str | uuid.UUID,
    *,
    token_version: int = 0,
    expires_delta: timedelta | None = None,
    extra_claims: dict[str, Any] | None = None,
    settings: Settings | None = None,
) -> str:
    """Create a signed JWT access token for the given subject."""
    if isinstance(token_version, bool) or not isinstance(token_version, int) or token_version < 0:
        raise ValueError("token_version must be a non-negative integer.")
    resolved = settings or get_settings()
    secret = get_jwt_secret(resolved)
    now = datetime.now(timezone.utc)
    expire_delta = expires_delta or timedelta(minutes=resolved.ACCESS_TOKEN_EXPIRE_MINUTES)

    payload: dict[str, Any] = {
        "sub": str(subject),
        "type": "access",
        "tv": token_version,
        "iat": now,
        "exp": now + expire_delta,
    }
    if extra_claims:
        payload.update(extra_claims)

    return jwt.encode(payload, secret, algorithm=resolved.JWT_ALGORITHM)


def decode_access_token(
    token: str,
    *,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Decode and validate a signed JWT access token."""
    resolved = settings or get_settings()
    secret = get_jwt_secret(resolved)
    payload = jwt.decode(
        token,
        secret,
        algorithms=[resolved.JWT_ALGORITHM],
        options={"require": ["exp", "sub"]},
    )
    if payload.get("type") != "access":
        raise InvalidTokenError("Invalid token type.")
    extract_token_version(payload)
    return payload
