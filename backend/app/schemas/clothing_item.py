import uuid
from datetime import date, datetime
from decimal import Decimal
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, ValidationInfo, field_validator

from app.schemas._validators import reject_null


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


class ClothingItemRead(ClothingItemBase):
    """Schema returned for a ClothingItem record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    wear_count: int = Field(default=0, ge=0)
    last_worn_at: datetime | None = None
    created_at: datetime
    updated_at: datetime
