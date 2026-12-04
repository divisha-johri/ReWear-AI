import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field


class OutfitItemBase(BaseModel):
    """Shared fields for OutfitItem schemas."""

    outfit_id: uuid.UUID
    clothing_item_id: uuid.UUID
    role: str | None = Field(default=None, max_length=60)
    sort_order: int = Field(default=0, ge=0)


class OutfitItemCreate(OutfitItemBase):
    """Schema for creating an OutfitItem."""

    user_id: uuid.UUID


class OutfitItemUpdate(BaseModel):
    """Schema for partially updating an OutfitItem."""

    role: str | None = Field(default=None, max_length=60)
    sort_order: int | None = Field(default=None, ge=0)


class OutfitItemRead(OutfitItemBase):
    """Schema returned for an OutfitItem record."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    user_id: uuid.UUID
    created_at: datetime
