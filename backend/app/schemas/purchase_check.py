import uuid
from datetime import datetime
from decimal import Decimal

from pydantic import BaseModel, ConfigDict, Field


class PurchaseCheckBase(BaseModel):
    """Shared fields for PurchaseCheck schemas."""

    item_name: str = Field(..., min_length=1, max_length=150)
    category: str = Field(..., min_length=1, max_length=60)
    color: str | None = Field(default=None, max_length=50)
    brand: str | None = Field(default=None, max_length=100)
    price: Decimal | None = Field(default=None, ge=0, max_digits=10, decimal_places=2)
    image_url: str | None = Field(default=None, max_length=500)
    verdict: str = Field(default="pending", min_length=1, max_length=40)
    compatibility_score: float | None = Field(default=None, ge=0.0, le=1.0)
    redundancy_score: float | None = Field(default=None, ge=0.0, le=1.0)
    analysis_summary: str | None = None
    matching_item_ids: list[str] | None = None


class PurchaseCheckCreate(PurchaseCheckBase):
    """Schema for creating a PurchaseCheck."""

    user_id: uuid.UUID


class PurchaseCheckUpdate(BaseModel):
    """Schema for partially updating a PurchaseCheck."""

    item_name: str | None = Field(default=None, min_length=1, max_length=150)
    category: str | None = Field(default=None, min_length=1, max_length=60)
    color: str | None = Field(default=None, max_length=50)
    brand: str | None = Field(default=None, max_length=100)
    price: Decimal | None = Field(default=None, ge=0, max_digits=10, decimal_places=2)
    image_url: str | None = Field(default=None, max_length=500)
    verdict: str | None = Field(default=None, min_length=1, max_length=40)
    compatibility_score: float | None = Field(default=None, ge=0.0, le=1.0)
    redundancy_score: float | None = Field(default=None, ge=0.0, le=1.0)
    analysis_summary: str | None = None
    matching_item_ids: list[str] | None = None


class PurchaseCheckRead(PurchaseCheckBase):
    """Schema returned for a PurchaseCheck record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    created_at: datetime
    updated_at: datetime
