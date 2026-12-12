import uuid
from datetime import date, datetime
from decimal import Decimal
from typing import Any
from urllib.parse import urlsplit

from pydantic import BaseModel, ConfigDict, Field, ValidationInfo, field_validator

from app.schemas._validators import reject_null, strip_required_text


def validate_client_image_url(value: object) -> object:
    """Validate client-supplied image URLs; local:// references remain server-managed."""
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError("image_url must be a valid URL string.")
    cleaned = value.strip()
    if not cleaned:
        return None
    if any(ch.isspace() for ch in cleaned):
        raise ValueError("image_url cannot contain whitespace.")
    parsed = urlsplit(cleaned)
    scheme = parsed.scheme.lower()
    if scheme == "local":
        raise ValueError(
            "local:// image references are server-managed and cannot be submitted directly."
        )
    if scheme not in {"http", "https"} or not parsed.netloc:
        raise ValueError("image_url must be an absolute http:// or https:// URL.")
    return cleaned


class ClothingItemBase(BaseModel):
    """Shared fields for ClothingItem schemas."""

    name: str = Field(..., min_length=1, max_length=150)
    category: str = Field(..., min_length=1, max_length=60)
    subcategory: str | None = Field(default=None, max_length=60)
    color: str | None = Field(default=None, max_length=50)
    brand: str | None = Field(default=None, max_length=100)
    size: str | None = Field(default=None, max_length=30)
    season: str | None = Field(default=None, max_length=40)
    material: str | None = Field(default=None, max_length=100)
    image_url: str | None = Field(default=None, max_length=500)
    purchase_price: Decimal | None = Field(default=None, ge=0, max_digits=10, decimal_places=2)
    purchase_date: date | None = None
    is_archived: bool = False
    attributes: dict[str, Any] | None = None


class ClothingItemCreate(ClothingItemBase):
    """Schema for creating a ClothingItem with an explicit user_id (internal/DB)."""

    user_id: uuid.UUID
    wear_count: int = Field(default=0, ge=0)
    last_worn_at: datetime | None = None


class ClothingItemCreateRequest(ClothingItemBase):
    """API request payload for creating a ClothingItem (user_id and wear stats are server-managed)."""

    @field_validator("name", "category", mode="before")
    @classmethod
    def _strip_required_fields(cls, value: object, info: ValidationInfo) -> object:
        return strip_required_text(value, info)

    @field_validator("image_url", mode="before")
    @classmethod
    def _validate_client_image_url(cls, value: object) -> object:
        return validate_client_image_url(value)


class ClothingItemUpdate(BaseModel):
    """Schema for partially updating a ClothingItem."""

    name: str | None = Field(default=None, min_length=1, max_length=150)
    category: str | None = Field(default=None, min_length=1, max_length=60)
    subcategory: str | None = Field(default=None, max_length=60)
    color: str | None = Field(default=None, max_length=50)
    brand: str | None = Field(default=None, max_length=100)
    size: str | None = Field(default=None, max_length=30)
    season: str | None = Field(default=None, max_length=40)
    material: str | None = Field(default=None, max_length=100)
    image_url: str | None = Field(default=None, max_length=500)
    purchase_price: Decimal | None = Field(default=None, ge=0, max_digits=10, decimal_places=2)
    purchase_date: date | None = None
    is_archived: bool | None = None
    attributes: dict[str, Any] | None = None

    @field_validator("name", "category", "is_archived", mode="before")
    @classmethod
    def _reject_null_non_nullable(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)

    @field_validator("name", "category", mode="before")
    @classmethod
    def _strip_required_fields(cls, value: Any, info: ValidationInfo) -> Any:
        return strip_required_text(value, info)

    @field_validator("image_url", mode="before")
    @classmethod
    def _validate_client_image_url(cls, value: object) -> object:
        return validate_client_image_url(value)


class ClothingItemRead(ClothingItemBase):
    """Schema returned for a ClothingItem record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    wear_count: int = Field(default=0, ge=0)
    last_worn_at: datetime | None = None
    created_at: datetime
    updated_at: datetime
