import uuid
from datetime import datetime
from decimal import Decimal
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.clothing_item import ClothingItemRead
from app.schemas.vision import VisionBackbone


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


class PurchaseCheckAnalyzeOptions(BaseModel):
    """Validated metadata fields submitted alongside a prospective purchase image."""

    item_name: str = Field(default="Prospective Item", min_length=1, max_length=150)
    category: str | None = Field(default=None, min_length=1, max_length=60)
    brand: str | None = Field(default=None, max_length=100)
    price: Decimal | None = Field(default=None, ge=0, max_digits=10, decimal_places=2)
    occasion: str | None = Field(default="casual", max_length=80)
    season: str | None = Field(default=None, max_length=40)
    weather_condition: str | None = Field(default=None, max_length=80)
    temperature_c: float | None = Field(default=None, ge=-60.0, le=60.0)
    similarity_threshold: float = Field(default=0.82, ge=0.0, le=1.0)
    color_clusters: int = Field(default=3, ge=1, le=5)
    backbone: VisionBackbone | None = None


class PurchaseCheckDetailRead(PurchaseCheckRead):
    """Purchase check record hydrated with owned visually matching wardrobe items."""

    matching_items: list[ClothingItemRead] = Field(default_factory=list)


class PurchaseCheckAnalyzeResponse(PurchaseCheckDetailRead):
    """Full purchase analysis response combining vision redundancy and outfit compatibility."""

    classification: dict[str, Any] = Field(default_factory=dict)
    colors: dict[str, Any] = Field(default_factory=dict)
    top_matching_outfits: list[dict[str, Any]] = Field(default_factory=list)
    matching_outfit_count: int = Field(default=0, ge=0)
    similarity_matches: list[dict[str, Any]] = Field(default_factory=list)
    compared_embeddings_count: int = Field(default=0, ge=0)
    total_active_wardrobe_items: int = Field(default=0, ge=0)
    missing_embeddings_count: int = Field(default=0, ge=0)


class PurchaseCheckListResponse(BaseModel):
    """Paginated list of purchase checks belonging to the authenticated user."""

    total: int = Field(..., ge=0)
    skip: int = Field(..., ge=0)
    limit: int = Field(..., ge=1)
    items: list[PurchaseCheckDetailRead] = Field(default_factory=list)
