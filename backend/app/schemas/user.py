import uuid
from datetime import datetime
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationInfo, field_validator, model_validator

from app.schemas._validators import reject_null

EMAIL_PATTERN = r"^[^@\s]+@[^@\s]+\.[^@\s]+$"
GenderPreference = Literal["male", "female", "unisex"]


def normalize_gender_preference_value(value: object) -> object:
    """Normalize gender preference aliases to male, female, or unisex."""
    if value is None:
        return None
    if isinstance(value, str):
        cleaned = value.strip().lower().replace("-", "_").replace(" ", "_")
        if not cleaned:
            return None
        if cleaned == "prefer_not_to_say":
            return "unisex"
        return cleaned
    return value


def normalize_email_value(value: object) -> object:
    """Normalize an email input by trimming whitespace and lowercasing."""
    if isinstance(value, str):
        return value.strip().lower()
    return value


def strip_optional_text(value: object) -> object:
    """Trim optional string inputs and collapse blank strings to None."""
    if isinstance(value, str):
        stripped = value.strip()
        return stripped or None
    return value


class UserBase(BaseModel):
    """Shared fields for User schemas."""

    email: str = Field(..., min_length=3, max_length=255, pattern=EMAIL_PATTERN)
    full_name: str | None = Field(default=None, max_length=120)
    style_preferences: dict[str, Any] | None = None
    climate_zone: str | None = Field(default=None, max_length=100)
    is_active: bool = True


class UserCreate(UserBase):
    """Schema for creating a User."""


class UserUpdate(BaseModel):
    """Schema for partially updating a User."""

    email: str | None = Field(default=None, min_length=3, max_length=255, pattern=EMAIL_PATTERN)
    full_name: str | None = Field(default=None, max_length=120)
    style_preferences: dict[str, Any] | None = None
    climate_zone: str | None = Field(default=None, max_length=100)
    is_active: bool | None = None


class UserProfileUpdate(BaseModel):
    """API request payload for updating the authenticated user's own profile."""

    email: str | None = Field(default=None, min_length=3, max_length=255, pattern=EMAIL_PATTERN)
    full_name: str | None = Field(default=None, max_length=120)
    style_preferences: dict[str, Any] | None = None
    climate_zone: str | None = Field(default=None, max_length=100)
    gender_preference: GenderPreference | None = None

    @field_validator("email", mode="before")
    @classmethod
    def _validate_and_normalize_email(cls, value: object, info: ValidationInfo) -> object:
        reject_null(value, info)
        return normalize_email_value(value)

    @field_validator("full_name", "climate_zone", mode="before")
    @classmethod
    def _strip_optional_fields(cls, value: object) -> object:
        return strip_optional_text(value)

    @field_validator("gender_preference", mode="before")
    @classmethod
    def _normalize_gender_preference(cls, value: object) -> object:
        return normalize_gender_preference_value(value)


class UserRead(UserBase):
    """Schema returned for a User record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    gender_preference: GenderPreference | None = None
    created_at: datetime
    updated_at: datetime

    @model_validator(mode="after")
    def _populate_gender_preference(self) -> "UserRead":
        if self.gender_preference is None and isinstance(self.style_preferences, dict):
            raw = (
                self.style_preferences.get("gender_preference")
                or self.style_preferences.get("gender")
            )
            normalized = normalize_gender_preference_value(raw)
            if normalized in {"male", "female", "unisex"}:
                self.gender_preference = normalized  # type: ignore[assignment]
        return self
