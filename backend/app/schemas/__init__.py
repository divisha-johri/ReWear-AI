"""Pydantic schemas for ReWear AI entities."""

from app.schemas.analytics import (
    AnalyticsOverviewResponse,
    DistributionBucket,
    ItemWearSummary,
    MonthlyWearCount,
    OutfitUsageItem,
    OutfitUsageResponse,
    UnusedItemsResponse,
    WardrobeDistributionResponse,
    WardrobeUtilizationResponse,
    WearFrequencyResponse,
)
from app.schemas.auth import LoginRequest, RegisterRequest, TokenResponse
from app.schemas.clothing_item import (
    ClothingItemCreate,
    ClothingItemCreateRequest,
    ClothingItemRead,
    ClothingItemUpdate,
)
from app.schemas.outfit import (
    OutfitCreate,
    OutfitCreateRequest,
    OutfitDetailRead,
    OutfitItemAssignment,
    OutfitItemDetailRead,
    OutfitRead,
    OutfitUpdate,
)
from app.schemas.outfit_item import OutfitItemCreate, OutfitItemRead, OutfitItemUpdate
from app.schemas.purchase_check import PurchaseCheckCreate, PurchaseCheckRead, PurchaseCheckUpdate
from app.schemas.recommendation import (
    RecommendationCreate,
    RecommendationRead,
    RecommendationUpdate,
)
from app.schemas.usage_prediction import (
    UsagePredictionCreate,
    UsagePredictionRead,
    UsagePredictionUpdate,
)
from app.schemas.user import UserCreate, UserRead, UserUpdate
from app.schemas.wear_log import WearLogCreate, WearLogCreateRequest, WearLogRead, WearLogUpdate

__all__ = [
    "AnalyticsOverviewResponse",
    "ClothingItemCreate",
    "ClothingItemCreateRequest",
    "ClothingItemRead",
    "ClothingItemUpdate",
    "DistributionBucket",
    "ItemWearSummary",
    "LoginRequest",
    "MonthlyWearCount",
    "OutfitCreate",
    "OutfitCreateRequest",
    "OutfitDetailRead",
    "OutfitItemAssignment",
    "OutfitItemCreate",
    "OutfitItemDetailRead",
    "OutfitItemRead",
    "OutfitItemUpdate",
    "OutfitRead",
    "OutfitUpdate",
    "OutfitUsageItem",
    "OutfitUsageResponse",
    "PurchaseCheckCreate",
    "PurchaseCheckRead",
    "PurchaseCheckUpdate",
    "RecommendationCreate",
    "RecommendationRead",
    "RecommendationUpdate",
    "RegisterRequest",
    "TokenResponse",
    "UnusedItemsResponse",
    "UsagePredictionCreate",
    "UsagePredictionRead",
    "UsagePredictionUpdate",
    "UserCreate",
    "UserRead",
    "UserUpdate",
    "WardrobeDistributionResponse",
    "WardrobeUtilizationResponse",
    "WearFrequencyResponse",
    "WearLogCreate",
    "WearLogCreateRequest",
    "WearLogRead",
    "WearLogUpdate",
]
