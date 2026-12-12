import uuid
from datetime import datetime
from typing import Any

from pydantic import (
    AliasChoices,
    BaseModel,
    ConfigDict,
    Field,
    ValidationInfo,
    field_validator,
    model_validator,
)

from app.schemas._validators import reject_null, strip_required_text

from app.schemas.clothing_item import ClothingItemRead
from app.schemas.outfit_item import OutfitItemRead


class OutfitBase(BaseModel):
    """Shared fields for Outfit schemas."""

    name: str = Field(..., min_length=1, max_length=150)
    description: str | None = None
    occasion: str | None = Field(default=None, max_length=80)
    season: str | None = Field(default=None, max_length=40)
    is_favorite: bool = Field(
        default=False,
        validation_alias=AliasChoices("is_favorite", "is_favourite"),
    )


class OutfitCreate(OutfitBase):
    """Schema for creating an Outfit with an explicit user_id (internal/DB)."""

    user_id: uuid.UUID


class OutfitItemAssignment(BaseModel):
    """Clothing item entry to attach to an outfit."""

    clothing_item_id: uuid.UUID
    role: str | None = Field(default=None, max_length=60)
    sort_order: int = Field(default=0, ge=0)


class OutfitCreateRequest(OutfitBase):
    """API request payload for creating an Outfit (user_id derived from JWT)."""

    items: list[OutfitItemAssignment] | None = Field(
        default=None,
        description="Clothing items with optional role and sort order.",
    )
    clothing_item_ids: list[uuid.UUID] | None = Field(
        default=None,
        description="Convenience list of owned clothing item UUIDs to include in the outfit.",
    )

    @field_validator("name", mode="before")
    @classmethod
    def _strip_required_name(cls, value: Any, info: ValidationInfo) -> Any:
        return strip_required_text(value, info)

    @model_validator(mode="after")
    def validate_items_input(self) -> "OutfitCreateRequest":
        if self.items is not None and self.clothing_item_ids is not None:
            raise ValueError("Provide either 'items' or 'clothing_item_ids', not both.")
        assignments = self.resolve_assignments()
        seen: set[uuid.UUID] = set()
        for entry in assignments:
            if entry.clothing_item_id in seen:
                raise ValueError("Duplicate clothing_item_id values are not allowed in an outfit.")
            seen.add(entry.clothing_item_id)
        return self

    def resolve_assignments(self) -> list[OutfitItemAssignment]:
        if self.items is not None:
            return self.items
        if self.clothing_item_ids is not None:
            return [
                OutfitItemAssignment(clothing_item_id=item_id, sort_order=index)
                for index, item_id in enumerate(self.clothing_item_ids)
            ]
        return []


class OutfitUpdate(BaseModel):
    """Schema for partially updating an Outfit."""

    name: str | None = Field(default=None, min_length=1, max_length=150)
    description: str | None = None
    occasion: str | None = Field(default=None, max_length=80)
    season: str | None = Field(default=None, max_length=40)
    is_favorite: bool | None = Field(
        default=None,
        validation_alias=AliasChoices("is_favorite", "is_favourite"),
    )
    items: list[OutfitItemAssignment] | None = Field(
        default=None,
        description="If provided, replaces the outfit's associated clothing items.",
    )
    clothing_item_ids: list[uuid.UUID] | None = Field(
        default=None,
        description="If provided, replaces the outfit's items using clothing item UUIDs.",
    )

    @field_validator("name", "is_favorite", mode="before")
    @classmethod
    def _reject_null_non_nullable(cls, value: Any, info: ValidationInfo) -> Any:
        return reject_null(value, info)

    @field_validator("name", mode="before")
    @classmethod
    def _strip_required_name(cls, value: Any, info: ValidationInfo) -> Any:
        return strip_required_text(value, info)

    @model_validator(mode="after")
    def validate_items_input(self) -> "OutfitUpdate":
        if self.items is not None and self.clothing_item_ids is not None:
            raise ValueError("Provide either 'items' or 'clothing_item_ids', not both.")
        assignments = self.resolve_assignments()
        if assignments is not None:
            seen: set[uuid.UUID] = set()
            for entry in assignments:
                if entry.clothing_item_id in seen:
                    raise ValueError("Duplicate clothing_item_id values are not allowed in an outfit.")
                seen.add(entry.clothing_item_id)
        return self

    def resolve_assignments(self) -> list[OutfitItemAssignment] | None:
        if self.items is not None:
            return self.items
        if self.clothing_item_ids is not None:
            return [
                OutfitItemAssignment(clothing_item_id=item_id, sort_order=index)
                for index, item_id in enumerate(self.clothing_item_ids)
            ]
        return None


class OutfitRead(OutfitBase):
    """Schema returned for an Outfit record."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    id: uuid.UUID
    user_id: uuid.UUID
    created_at: datetime
    updated_at: datetime


class OutfitItemDetailRead(OutfitItemRead):
    """Outfit item association including nested clothing item details."""

    clothing_item: ClothingItemRead | None = None


class OutfitDetailRead(OutfitRead):
    """Outfit response including its associated clothing items."""

    items: list[OutfitItemDetailRead] = Field(
        default_factory=list,
        validation_alias="outfit_items",
    )
