import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.clothing_item import ClothingItemRead


class ItemWearSummary(BaseModel):
    """Summary of a clothing item's wear statistics."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    name: str
    category: str
    color: str | None = None
    wear_count: int
    last_worn_at: datetime | None = None


class AnalyticsOverviewResponse(BaseModel):
    """High-level summary of a user's wardrobe, outfits, and wear activity."""

    total_wardrobe_items: int = Field(..., ge=0)
    total_outfits: int = Field(..., ge=0)
    total_wear_logs: int = Field(..., ge=0)
    most_worn_item: ItemWearSummary | None = None
    least_worn_item: ItemWearSummary | None = None


class DistributionBucket(BaseModel):
    """Count of clothing items sharing an attribute value."""

    label: str
    count: int = Field(..., ge=0)


class WardrobeDistributionResponse(BaseModel):
    """Breakdown of wardrobe items grouped by category, colour, and season."""

    total_items: int = Field(..., ge=0)
    by_category: list[DistributionBucket] = Field(default_factory=list)
    by_color: list[DistributionBucket] = Field(default_factory=list)
    by_season: list[DistributionBucket] = Field(default_factory=list)


class MonthlyWearCount(BaseModel):
    """Total wear logs recorded for a specific calendar month."""

    year: int
    month: int = Field(..., ge=1, le=12)
    period: str = Field(..., description="Calendar month formatted as YYYY-MM.")
    wear_count: int = Field(..., ge=0)


class WearFrequencyResponse(BaseModel):
    """Chronological monthly wear frequency statistics."""

    year: int | None = None
    total_wears: int = Field(..., ge=0)
    months: list[MonthlyWearCount] = Field(default_factory=list)


class UnusedItemsResponse(BaseModel):
    """Paginated list of never-worn or recently unworn clothing items."""

    total: int = Field(..., ge=0)
    skip: int = Field(..., ge=0)
    limit: int = Field(..., ge=1)
    days: int | None = None
    items: list[ClothingItemRead] = Field(default_factory=list)


class OutfitUsageItem(BaseModel):
    """Wear usage metrics for a single outfit."""

    outfit_id: uuid.UUID
    name: str
    occasion: str | None = None
    season: str | None = None
    is_favorite: bool
    wear_count: int = Field(..., ge=0)
    last_worn_at: datetime | None = None


class OutfitUsageResponse(BaseModel):
    """Outfits ordered from most-used to least-used."""

    total_outfits: int = Field(..., ge=0)
    outfits: list[OutfitUsageItem] = Field(default_factory=list)


class WardrobeUtilizationResponse(BaseModel):
    """Wardrobe utilization percentage computed solely from recorded item wear counts."""

    total_items: int = Field(..., ge=0, description="Total wardrobe items evaluated.")
    worn_items: int = Field(
        ...,
        ge=0,
        description="Number of wardrobe items with wear_count >= 1.",
    )
    unworn_items: int = Field(
        ...,
        ge=0,
        description="Number of wardrobe items with wear_count == 0.",
    )
    utilization_percentage: float = Field(
        ...,
        ge=0.0,
        le=100.0,
        description=(
            "Percentage of evaluated wardrobe items worn at least once: "
            "round((worn_items / total_items) * 100, 2), or 0.0 when total_items is 0."
        ),
    )
