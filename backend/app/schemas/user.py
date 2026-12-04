import uuid
from datetime import datetime
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

EMAIL_PATTERN = r"^[^@\s]+@[^@\s]+\.[^@\s]+$"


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


class UserRead(UserBase):
    """Schema returned for a User record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    created_at: datetime
    updated_at: datetime
