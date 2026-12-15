import uuid
from datetime import datetime
from typing import Any, Literal

from pydantic import AliasChoices, BaseModel, ConfigDict, Field, ValidationInfo, field_validator

from app.schemas._validators import reject_null, strip_required_text
from app.schemas.clothing_item import ClothingItemRead
from app.schemas.user import GenderPreference, normalize_gender_preference_value

RecommendationStatus = Literal["pending", "accepted", "dismissed", "saved"]
RecommendationDecisionStatus = Literal["accepted", "dismissed"]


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


class OutfitRecommendationGenerateRequest(BaseModel):
    """Request payload for generating top-K ML outfit recommendations."""

    occasion: str | None = Field(default="casual", max_length=80)
    season: str | None = Field(default=None, max_length=40)
    weather_condition: str | None = Field(default=None, max_length=80)
    temperature_c: float | None = Field(default=None, ge=-60.0, le=60.0)
    gender_preference: GenderPreference | None = Field(default=None)
    top_k: int = Field(default=3, ge=1, le=10)

    @field_validator("gender_preference", mode="before")
    @classmethod
    def _normalize_gender_preference(cls, value: object) -> object:
        return normalize_gender_preference_value(value)


class RecommendationDetailRead(RecommendationRead):
    """Recommendation response hydrated with owned clothing item details."""

    items: list[ClothingItemRead] = Field(default_factory=list)


class RecommendationListResponse(BaseModel):
    """Paginated list of recommendations belonging to the authenticated user."""

    total: int = Field(..., ge=0)
    skip: int = Field(..., ge=0)
    limit: int = Field(..., ge=1)
    items: list[RecommendationDetailRead] = Field(default_factory=list)


class RecommendationGenerationResponse(BaseModel):
    """Result returned when generating outfit recommendations."""

    status: Literal["ok", "insufficient_data"]
    detail: str | None = None
    generated_count: int = Field(..., ge=0)
    recommendations: list[RecommendationDetailRead] = Field(default_factory=list)


class RecommendationStatusUpdate(BaseModel):
    """Payload for accepting or dismissing a recommendation."""

    status: RecommendationDecisionStatus

    @field_validator("status", mode="before")
    @classmethod
    def _reject_null_status(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)


class RecommendationSaveOutfitRequest(BaseModel):
    """Optional metadata overrides when saving a recommendation as an Outfit."""

    name: str | None = Field(default=None, min_length=1, max_length=150)
    description: str | None = None
    occasion: str | None = Field(default=None, max_length=80)
    season: str | None = Field(default=None, max_length=40)
    is_favorite: bool = Field(
        default=False,
        validation_alias=AliasChoices("is_favorite", "is_favourite"),
    )

    @field_validator("name", "is_favorite", mode="before")
    @classmethod
    def _reject_null_non_nullable(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)

    @field_validator("name", mode="before")
    @classmethod
    def _strip_required_name(cls, value: Any, info: ValidationInfo) -> Any:
        return strip_required_text(value, info)
