import uuid
from datetime import datetime
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationInfo, field_validator

from app.schemas._validators import reject_null
from app.schemas.clothing_item import ClothingItemRead

VisionBackbone = Literal["mobilenet_v3_large", "resnet50"]


class VisionTopPrediction(BaseModel):
    """Single predicted garment category and probability score."""

    category: str = Field(..., min_length=1, max_length=60)
    confidence: float = Field(..., ge=0.0, le=1.0)


class WardrobeImageAnalyzeRequest(BaseModel):
    """Options for running vision analysis on an owned wardrobe item's stored image."""

    apply_suggestions: bool = False
    include_embedding: bool = True
    color_clusters: int = Field(default=3, ge=1, le=5)
    backbone: VisionBackbone | None = None

    @field_validator("apply_suggestions", "include_embedding", "color_clusters", mode="before")
    @classmethod
    def _reject_null_non_nullable(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)


class ClothingItemEmbeddingRead(BaseModel):
    """Metadata returned for a persisted 2048-d clothing item visual embedding."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    clothing_item_id: uuid.UUID
    model_name: str
    model_version: str
    embedding_dim: int = Field(..., ge=2048, le=2048)
    source_image_ref: str | None = None
    extracted_at: datetime
    created_at: datetime
    updated_at: datetime


class ClothingItemEmbeddingStatusResponse(BaseModel):
    """Availability and metadata for an owned clothing item's persisted visual embedding."""

    item_id: uuid.UUID
    exists: bool
    model_version: str = Field(..., min_length=1, max_length=80)
    embedding_dim: int | None = Field(default=None, ge=2048, le=2048)
    extracted_at: datetime | None = None


class WardrobeImageAnalysisResponse(BaseModel):
    """Validated response returned when analyzing an owned wardrobe item's image."""

    item_id: uuid.UUID
    category: str = Field(..., min_length=1, max_length=60)
    predicted_category: str = Field(..., min_length=1, max_length=60)
    confidence: float = Field(..., ge=0.0, le=1.0)
    is_uncertain: bool
    backbone: str = Field(..., min_length=1, max_length=60)
    has_trained_head: bool = False
    top_predictions: list[VisionTopPrediction] = Field(default_factory=list)
    color: str | None = Field(default=None, max_length=50)
    color_palette_names: list[str] = Field(default_factory=list)
    dominant_hex_codes: list[str] = Field(default_factory=list)
    applied: bool = False
    embedding_persisted: bool = False
    embedding_record: ClothingItemEmbeddingRead | None = None
    item: ClothingItemRead


class WardrobePreviewAnalysisResponse(BaseModel):
    """Preview classification and multi-color extraction returned before item creation."""

    category: str = Field(..., min_length=1, max_length=60)
    predicted_category: str = Field(..., min_length=1, max_length=60)
    confidence: float = Field(..., ge=0.0, le=1.0)
    is_uncertain: bool
    backbone: str = Field(..., min_length=1, max_length=60)
    has_trained_head: bool = False
    top_predictions: list[VisionTopPrediction] = Field(default_factory=list)
    color: str | None = Field(default=None, max_length=50)
    color_palette_names: list[str] = Field(default_factory=list)
    dominant_hex_codes: list[str] = Field(default_factory=list)
