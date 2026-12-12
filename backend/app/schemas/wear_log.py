import uuid
from datetime import datetime, timezone
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, ValidationInfo, field_validator, model_validator

from app.schemas._validators import reject_null

_MIN_WORN_AT = datetime(1970, 1, 1, tzinfo=timezone.utc)
_MAX_WORN_AT = datetime(2100, 12, 31, 23, 59, 59, 999999, tzinfo=timezone.utc)


def validate_worn_at_range(value: datetime | None) -> datetime | None:
    """Restrict worn_at timestamps to 1970..2100 UTC to prevent unbounded analytics spans."""
    if value is None:
        return None
    utc_dt = (
        value.replace(tzinfo=timezone.utc)
        if value.tzinfo is None
        else value.astimezone(timezone.utc)
    )
    if utc_dt < _MIN_WORN_AT or utc_dt > _MAX_WORN_AT:
        raise ValueError("worn_at must be between 1970-01-01 and 2100-12-31 UTC.")
    return value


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

    @field_validator("worn_at")
    @classmethod
    def _validate_worn_at_range(cls, value: datetime | None) -> datetime | None:
        return validate_worn_at_range(value)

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

    @field_validator("worn_at", mode="before")
    @classmethod
    def _reject_null_non_nullable(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)

    @field_validator("worn_at")
    @classmethod
    def _validate_worn_at_range(cls, value: datetime | None) -> datetime | None:
        return validate_worn_at_range(value)

    @model_validator(mode="after")
    def validate_target_not_cleared(self) -> "WearLogUpdate":
        if (
            "clothing_item_id" in self.model_fields_set
            and "outfit_id" in self.model_fields_set
            and self.clothing_item_id is None
            and self.outfit_id is None
        ):
            raise ValueError("Either clothing_item_id or outfit_id must remain set.")
        return self


class WearLogRead(WearLogBase):
    """Schema returned for a WearLog record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    worn_at: datetime
    created_at: datetime
    updated_at: datetime
