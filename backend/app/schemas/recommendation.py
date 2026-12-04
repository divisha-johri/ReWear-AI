import uuid
from datetime import datetime
from typing import Any

from pydantic import BaseModel, ConfigDict, Field


class RecommendationBase(BaseModel):
    """Shared fields for Recommendation schemas."""

    outfit_id: uuid.UUID | None = None
    recommendation_type: str = Field(..., min_length=1, max_length=60)
    title: str = Field(..., min_length=1, max_length=200)
    rationale: str | None = None
    context: dict[str, Any] | None = None
    suggested_item_ids: list[str] | None = None
    confidence_score: float | None = Field(default=None, ge=0.0, le=1.0)
    status: str = Field(default="pending", min_length=1, max_length=30)


class RecommendationCreate(RecommendationBase):
    """Schema for creating a Recommendation."""

    user_id: uuid.UUID


class RecommendationUpdate(BaseModel):
    """Schema for partially updating a Recommendation."""

    outfit_id: uuid.UUID | None = None
    recommendation_type: str | None = Field(default=None, min_length=1, max_length=60)
    title: str | None = Field(default=None, min_length=1, max_length=200)
    rationale: str | None = None
    context: dict[str, Any] | None = None
    suggested_item_ids: list[str] | None = None
    confidence_score: float | None = Field(default=None, ge=0.0, le=1.0)
    status: str | None = Field(default=None, min_length=1, max_length=30)


class RecommendationRead(RecommendationBase):
    """Schema returned for a Recommendation record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    created_at: datetime
    updated_at: datetime
