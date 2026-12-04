import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field, model_validator


class WearLogBase(BaseModel):
    """Shared fields for WearLog schemas."""

    clothing_item_id: uuid.UUID | None = None
    outfit_id: uuid.UUID | None = None
    worn_at: datetime | None = None
    occasion: str | None = Field(default=None, max_length=80)
    weather_condition: str | None = Field(default=None, max_length=80)
    temperature_c: float | None = None
    notes: str | None = None


class WearLogCreate(WearLogBase):
    """Schema for creating a WearLog with an explicit user_id (internal/DB)."""

    user_id: uuid.UUID

    @model_validator(mode="after")
    def validate_target_present(self) -> "WearLogCreate":
        if self.clothing_item_id is None and self.outfit_id is None:
            raise ValueError("Either clothing_item_id or outfit_id must be provided.")
        return self


class WearLogCreateRequest(WearLogBase):
    """API request payload for recording a wear log (user_id derived from JWT)."""

    @model_validator(mode="after")
    def validate_target_present(self) -> "WearLogCreateRequest":
        if self.clothing_item_id is None and self.outfit_id is None:
            raise ValueError("Either clothing_item_id or outfit_id must be provided.")
        return self


class WearLogUpdate(BaseModel):
    """Schema for partially updating a WearLog."""

    clothing_item_id: uuid.UUID | None = None
    outfit_id: uuid.UUID | None = None
    worn_at: datetime | None = None
    occasion: str | None = Field(default=None, max_length=80)
    weather_condition: str | None = Field(default=None, max_length=80)
    temperature_c: float | None = None
    notes: str | None = None


class WearLogRead(WearLogBase):
    """Schema returned for a WearLog record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    worn_at: datetime
    created_at: datetime
    updated_at: datetime
