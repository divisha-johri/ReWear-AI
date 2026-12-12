from typing import Literal

from pydantic import BaseModel, Field, field_validator, model_validator

from app.schemas.user import EMAIL_PATTERN, normalize_email_value, strip_optional_text


class RegisterRequest(BaseModel):
    """Payload for registering a new user account."""

    email: str = Field(..., min_length=3, max_length=255, pattern=EMAIL_PATTERN)
    full_name: str | None = Field(default=None, min_length=1, max_length=120)
    password: str = Field(..., min_length=8, max_length=128)

    @field_validator("email", mode="before")
    @classmethod
    def normalize_email(cls, value: object) -> object:
        return normalize_email_value(value)

    @field_validator("full_name", mode="before")
    @classmethod
    def strip_full_name(cls, value: object) -> object:
        return strip_optional_text(value)


class LoginRequest(BaseModel):
    """Payload for authenticating an existing user."""

    email: str = Field(..., min_length=3, max_length=255, pattern=EMAIL_PATTERN)
    password: str = Field(..., min_length=1, max_length=128)

    @field_validator("email", mode="before")
    @classmethod
    def normalize_email(cls, value: object) -> object:
        return normalize_email_value(value)


class TokenResponse(BaseModel):
    """JWT access token response returned on login."""

    access_token: str
    token_type: str = "bearer"
    expires_in: int


class ChangePasswordRequest(BaseModel):
    """Payload for updating an authenticated user's password."""

    current_password: str = Field(..., min_length=1, max_length=128)
    new_password: str = Field(..., min_length=8, max_length=128)

    @model_validator(mode="after")
    def _reject_password_reuse(self) -> "ChangePasswordRequest":
        if self.new_password == self.current_password:
            raise ValueError("New password must be different from the current password.")
        return self


class PasswordChangeResponse(BaseModel):
    """Confirmation message returned after updating a user's password."""

    message: str


class AccountDeleteRequest(BaseModel):
    """Confirmation payload required to permanently delete a user account."""

    password: str = Field(..., min_length=1, max_length=128)
    confirm: Literal[True] = Field(
        ...,
        description="Must be true to confirm permanent account deletion.",
    )
