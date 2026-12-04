from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user
from app.db.session import get_db
from app.models.user import User
from app.schemas.analytics import (
    AnalyticsOverviewResponse,
    OutfitUsageResponse,
    UnusedItemsResponse,
    WardrobeDistributionResponse,
    WardrobeUtilizationResponse,
    WearFrequencyResponse,
)
from app.services.analytics import (
    get_analytics_overview,
    get_outfit_usage,
    get_unused_items,
    get_wardrobe_distribution,
    get_wardrobe_utilization,
    get_wear_frequency,
)

router = APIRouter(
    prefix="/analytics",
    tags=["analytics"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


@router.get(
    "/overview",
    response_model=AnalyticsOverviewResponse,
    summary="Get wardrobe analytics overview",
    description=(
        "Return total wardrobe items, total outfits, total wear logs, "
        "and the user's most-worn and least-worn clothing items."
    ),
)
def read_analytics_overview(
    include_archived: bool = Query(
        default=False,
        description="Include archived wardrobe items when true.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> AnalyticsOverviewResponse:
    """Return high-level wardrobe and wear summary metrics."""
    return get_analytics_overview(
        db,
        user_id=current_user.id,
        include_archived=include_archived,
    )


@router.get(
    "/wardrobe-distribution",
    response_model=WardrobeDistributionResponse,
    summary="Get wardrobe attribute distribution",
    description=(
        "Return clothing item counts grouped by category, colour (by_color), "
        "and season for the authenticated user."
    ),
)
def read_wardrobe_distribution(
    include_archived: bool = Query(
        default=False,
        description="Include archived wardrobe items when true.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> WardrobeDistributionResponse:
    """Return counts grouped by category, colour, and season."""
    return get_wardrobe_distribution(
        db,
        user_id=current_user.id,
        include_archived=include_archived,
    )


@router.get(
    "/wear-frequency",
    response_model=WearFrequencyResponse,
    summary="Get monthly wear frequency",
    description=(
        "Return chronological monthly wear counts, including zero-wear months. "
        "When year is provided, returns all 12 months (YYYY-01 through YYYY-12) for that year; "
        "otherwise spans from the user's earliest recorded wear month to their latest."
    ),
)
def read_wear_frequency(
    year: int | None = Query(
        default=None,
        ge=1970,
        le=2100,
        description="Optional 4-digit calendar year filter (e.g. 2026).",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> WearFrequencyResponse:
    """Return chronological monthly wear counts."""
    return get_wear_frequency(
        db,
        user_id=current_user.id,
        year=year,
    )


@router.get(
    "/unused-items",
    response_model=UnusedItemsResponse,
    summary="List unused or stale wardrobe items",
    description=(
        "Return paginated wardrobe items that have never been worn, or—when days is "
        "specified—have not been worn within the past N days."
    ),
)
def read_unused_items(
    days: int | None = Query(
        default=None,
        ge=1,
        le=3650,
        description="Include items not worn within the past N days. If omitted, returns only never-worn items.",
    ),
    include_never_worn: bool = Query(
        default=True,
        description="When days is specified, also include items never worn.",
    ),
    include_archived: bool = Query(
        default=False,
        description="Include archived wardrobe items when true.",
    ),
    skip: int = Query(
        default=0,
        ge=0,
        description="Number of records to skip for pagination.",
    ),
    limit: int = Query(
        default=20,
        ge=1,
        le=200,
        description="Maximum number of records to return.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> UnusedItemsResponse:
    """Return paginated never-worn or stale wardrobe items."""
    return get_unused_items(
        db,
        user_id=current_user.id,
        days=days,
        include_never_worn=include_never_worn,
        include_archived=include_archived,
        skip=skip,
        limit=limit,
    )


@router.get(
    "/outfit-usage",
    response_model=OutfitUsageResponse,
    summary="Get outfit wear usage",
    description=(
        "Return the authenticated user's outfits ordered from most-used to least-used "
        "along with wear counts and last-worn timestamps."
    ),
)
def read_outfit_usage(
    skip: int = Query(
        default=0,
        ge=0,
        description="Number of records to skip for pagination.",
    ),
    limit: int = Query(
        default=20,
        ge=1,
        le=200,
        description="Maximum number of records to return.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> OutfitUsageResponse:
    """Return outfit wear counts and last-worn dates."""
    return get_outfit_usage(
        db,
        user_id=current_user.id,
        skip=skip,
        limit=limit,
    )


@router.get(
    "/wardrobe-utilization",
    response_model=WardrobeUtilizationResponse,
    summary="Get wardrobe utilization percentage",
    description=(
        "Calculate the percentage of the user's evaluated wardrobe items worn at least once. "
        "Formula: utilization_percentage = round((worn_items / total_items) * 100, 2), "
        "where worn_items is the count of items with wear_count >= 1 (returns 0.0 when total_items == 0). "
        "This metric reflects wear-log utilization only and makes no environmental or financial savings claims."
    ),
)
def read_wardrobe_utilization(
    include_archived: bool = Query(
        default=False,
        description="Include archived wardrobe items when true.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> WardrobeUtilizationResponse:
    """Return wardrobe utilization percentage based strictly on recorded wear counts."""
    return get_wardrobe_utilization(
        db,
        user_id=current_user.id,
        include_archived=include_archived,
    )
