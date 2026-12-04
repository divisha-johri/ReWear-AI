import uuid
from datetime import datetime
from decimal import Decimal
from typing import Any

from pydantic import BaseModel, ConfigDict, Field


class UsagePredictionBase(BaseModel):
    """Shared fields for UsagePrediction schemas."""

    clothing_item_id: uuid.UUID
    prediction_horizon_days: int = Field(default=30, gt=0)
    predicted_wears: float = Field(..., ge=0.0)
    predicted_cost_per_wear: Decimal | None = Field(
        default=None,
        ge=0,
        max_digits=10,
        decimal_places=2,
    )
    utilization_tier: str | None = Field(default=None, max_length=40)
    confidence_score: float | None = Field(default=None, ge=0.0, le=1.0)
    factors: dict[str, Any] | None = None
    predicted_at: datetime | None = None


class UsagePredictionCreate(UsagePredictionBase):
    """Schema for creating a UsagePrediction."""

    user_id: uuid.UUID


class UsagePredictionUpdate(BaseModel):
    """Schema for partially updating a UsagePrediction."""

    prediction_horizon_days: int | None = Field(default=None, gt=0)
    predicted_wears: float | None = Field(default=None, ge=0.0)
    predicted_cost_per_wear: Decimal | None = Field(
        default=None,
        ge=0,
        max_digits=10,
        decimal_places=2,
    )
    utilization_tier: str | None = Field(default=None, max_length=40)
    confidence_score: float | None = Field(default=None, ge=0.0, le=1.0)
    factors: dict[str, Any] | None = None
    predicted_at: datetime | None = None


class UsagePredictionRead(UsagePredictionBase):
    """Schema returned for a UsagePrediction record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    predicted_at: datetime
    created_at: datetime
    updated_at: datetime
