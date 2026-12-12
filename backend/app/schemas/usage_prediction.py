import uuid
from datetime import datetime
from decimal import Decimal
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationInfo, field_validator

from app.schemas._validators import reject_null
from app.schemas.clothing_item import ClothingItemRead

UsagePredictionMode = Literal["ml", "baseline"]
UsageUtilizationTier = Literal["underused", "balanced", "frequent"]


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


class UsagePredictionGenerateRequest(BaseModel):
    """Request payload for generating 30-day usage predictions."""

    clothing_item_ids: list[uuid.UUID] | None = Field(
        default=None,
        min_length=1,
        max_length=200,
    )
    mode: UsagePredictionMode = "ml"
    cutoff_time: datetime | None = None

    @field_validator("mode", mode="before")
    @classmethod
    def _reject_null_mode(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)

    @field_validator("clothing_item_ids")
    @classmethod
    def _deduplicate_item_ids(
        cls, value: list[uuid.UUID] | None
    ) -> list[uuid.UUID] | None:
        if value is None:
            return None
        return list(dict.fromkeys(value))


class UsagePredictionDetailRead(UsagePredictionRead):
    """Usage prediction response hydrated with the owned clothing item summary."""

    clothing_item: ClothingItemRead | None = None


class UsagePredictionInsufficientItem(BaseModel):
    """Summary for an item excluded from forecasting due to insufficient wear history."""

    clothing_item_id: uuid.UUID
    name: str
    category: str | None = None
    status: Literal["not_enough_data"] = "not_enough_data"
    message: str
    observed_logs: int = Field(..., ge=0)
    log_span_days: float = Field(..., ge=0.0)


class UsagePredictionGenerationResponse(BaseModel):
    """Result returned when generating usage predictions for a user's wardrobe."""

    status: Literal["ok", "insufficient_data"]
    detail: str | None = None
    mode: UsagePredictionMode
    model_source: str
    user_total_logs: int = Field(..., ge=0)
    user_span_days: float = Field(..., ge=0.0)
    forecasted_count: int = Field(..., ge=0)
    not_enough_data_count: int = Field(..., ge=0)
    predictions: list[UsagePredictionDetailRead] = Field(default_factory=list)
    insufficient_data_items: list[UsagePredictionInsufficientItem] = Field(
        default_factory=list
    )


class UsagePredictionListResponse(BaseModel):
    """Paginated list of persisted usage predictions belonging to the authenticated user."""

    total: int = Field(..., ge=0)
    skip: int = Field(..., ge=0)
    limit: int = Field(..., ge=1)
    items: list[UsagePredictionDetailRead] = Field(default_factory=list)
