from __future__ import annotations

import uuid
from collections import Counter
from datetime import datetime, timedelta, timezone

from sqlalchemy import desc, func, select
from sqlalchemy.orm import Session

from app.db.base import utc_now
from app.models.clothing_item import ClothingItem
from app.models.outfit import Outfit
from app.models.wear_log import WearLog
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
from app.schemas.clothing_item import ClothingItemRead
from app.services.wear_tracking import normalize_utc


def _active_item_filters(user_id: uuid.UUID, include_archived: bool) -> list:
    filters = [ClothingItem.user_id == user_id]
    if not include_archived:
        filters.append(ClothingItem.is_archived.is_(False))
    return filters


def _normalize_bucket_label(value: str | None) -> str:
    if value is None:
        return "unspecified"
    cleaned = value.strip().lower()
    return cleaned if cleaned else "unspecified"


def _to_buckets(counter: Counter[str]) -> list[DistributionBucket]:
    ordered = sorted(counter.items(), key=lambda pair: (-pair[1], pair[0]))
    return [DistributionBucket(label=label, count=count) for label, count in ordered]


def _parse_aggregated_datetime(value: datetime | str | None) -> datetime | None:
    if value is None:
        return None
    if isinstance(value, str):
        parsed = datetime.fromisoformat(value)
        return normalize_utc(parsed)
    return normalize_utc(value)


def get_analytics_overview(
    db: Session,
    *,
    user_id: uuid.UUID,
    include_archived: bool = False,
) -> AnalyticsOverviewResponse:
    """Compute wardrobe, outfit, and wear overview metrics for a user."""
    item_filters = _active_item_filters(user_id, include_archived)

    total_wardrobe_items = (
        db.scalar(select(func.count(ClothingItem.id)).where(*item_filters)) or 0
    )
    total_outfits = (
        db.scalar(select(func.count(Outfit.id)).where(Outfit.user_id == user_id)) or 0
    )
    total_wear_logs = (
        db.scalar(select(func.count(WearLog.id)).where(WearLog.user_id == user_id)) or 0
    )

    most_worn = db.scalar(
        select(ClothingItem)
        .where(*item_filters)
        .order_by(
            ClothingItem.wear_count.desc(),
            ClothingItem.last_worn_at.desc().nulls_last(),
            ClothingItem.created_at.asc(),
            ClothingItem.id.asc(),
        )
        .limit(1)
    )
    least_worn = db.scalar(
        select(ClothingItem)
        .where(*item_filters)
        .order_by(
            ClothingItem.wear_count.asc(),
            ClothingItem.last_worn_at.asc().nulls_first(),
            ClothingItem.created_at.asc(),
            ClothingItem.id.asc(),
        )
        .limit(1)
    )

    return AnalyticsOverviewResponse(
        total_wardrobe_items=total_wardrobe_items,
        total_outfits=total_outfits,
        total_wear_logs=total_wear_logs,
        most_worn_item=ItemWearSummary.model_validate(most_worn) if most_worn else None,
        least_worn_item=ItemWearSummary.model_validate(least_worn) if least_worn else None,
    )


def get_wardrobe_distribution(
    db: Session,
    *,
    user_id: uuid.UUID,
    include_archived: bool = False,
) -> WardrobeDistributionResponse:
    """Compute item counts grouped by category, colour, and season."""
    item_filters = _active_item_filters(user_id, include_archived)
    rows = db.execute(
        select(ClothingItem.category, ClothingItem.color, ClothingItem.season).where(
            *item_filters
        )
    ).all()

    categories: Counter[str] = Counter()
    colors: Counter[str] = Counter()
    seasons: Counter[str] = Counter()

    for category, color, season in rows:
        categories[_normalize_bucket_label(category)] += 1
        colors[_normalize_bucket_label(color)] += 1
        seasons[_normalize_bucket_label(season)] += 1

    return WardrobeDistributionResponse(
        total_items=len(rows),
        by_category=_to_buckets(categories),
        by_color=_to_buckets(colors),
        by_season=_to_buckets(seasons),
    )


def get_wear_frequency(
    db: Session,
    *,
    user_id: uuid.UUID,
    year: int | None = None,
) -> WearFrequencyResponse:
    """Return chronological monthly wear counts, filling zero-wear months."""
    stmt = select(WearLog.worn_at).where(WearLog.user_id == user_id)
    if year is not None:
        start = datetime(year, 1, 1, tzinfo=timezone.utc)
        end = datetime(year + 1, 1, 1, tzinfo=timezone.utc)
        stmt = stmt.where(WearLog.worn_at >= start, WearLog.worn_at < end)

    timestamps = db.scalars(stmt).all()
    counts: Counter[tuple[int, int]] = Counter()
    for ts in timestamps:
        normalized = normalize_utc(ts)
        counts[(normalized.year, normalized.month)] += 1

    months: list[MonthlyWearCount] = []
    if year is not None:
        for month in range(1, 13):
            months.append(
                MonthlyWearCount(
                    year=year,
                    month=month,
                    period=f"{year:04d}-{month:02d}",
                    wear_count=counts.get((year, month), 0),
                )
            )
    elif counts:
        min_year, min_month = min(counts)
        max_year, max_month = max(counts)
        cur_year, cur_month = min_year, min_month
        while (cur_year, cur_month) <= (max_year, max_month):
            months.append(
                MonthlyWearCount(
                    year=cur_year,
                    month=cur_month,
                    period=f"{cur_year:04d}-{cur_month:02d}",
                    wear_count=counts.get((cur_year, cur_month), 0),
                )
            )
            if cur_month == 12:
                cur_year += 1
                cur_month = 1
            else:
                cur_month += 1

    return WearFrequencyResponse(
        year=year,
        total_wears=sum(counts.values()),
        months=months,
    )


def get_unused_items(
    db: Session,
    *,
    user_id: uuid.UUID,
    days: int | None = None,
    include_never_worn: bool = True,
    include_archived: bool = False,
    skip: int = 0,
    limit: int = 20,
) -> UnusedItemsResponse:
    """Return paginated clothing items that were never worn or not worn within N days."""
    item_filters = _active_item_filters(user_id, include_archived)

    if days is None:
        unused_condition = (ClothingItem.wear_count == 0) | (ClothingItem.last_worn_at.is_(None))
    else:
        cutoff = utc_now() - timedelta(days=days)
        if include_never_worn:
            unused_condition = (
                (ClothingItem.last_worn_at < cutoff)
                | (ClothingItem.last_worn_at.is_(None))
                | (ClothingItem.wear_count == 0)
            )
        else:
            unused_condition = (
                ClothingItem.last_worn_at.is_not(None)
                & (ClothingItem.last_worn_at < cutoff)
            )

    total = (
        db.scalar(select(func.count(ClothingItem.id)).where(*item_filters, unused_condition))
        or 0
    )
    items = list(
        db.scalars(
            select(ClothingItem)
            .where(*item_filters, unused_condition)
            .order_by(
                ClothingItem.last_worn_at.asc().nulls_first(),
                ClothingItem.created_at.asc(),
                ClothingItem.id.asc(),
            )
            .offset(skip)
            .limit(limit)
        ).all()
    )

    return UnusedItemsResponse(
        total=total,
        skip=skip,
        limit=limit,
        days=days,
        items=[ClothingItemRead.model_validate(item) for item in items],
    )


def get_outfit_usage(
    db: Session,
    *,
    user_id: uuid.UUID,
    skip: int = 0,
    limit: int = 20,
) -> OutfitUsageResponse:
    """Return user outfits ordered by wear count and last-worn timestamp."""
    total_outfits = (
        db.scalar(select(func.count(Outfit.id)).where(Outfit.user_id == user_id)) or 0
    )

    wear_count_col = func.count(WearLog.id).label("wear_count")
    last_worn_col = func.max(WearLog.worn_at).label("last_worn_at")

    rows = db.execute(
        select(
            Outfit.id,
            Outfit.name,
            Outfit.occasion,
            Outfit.season,
            Outfit.is_favorite,
            wear_count_col,
            last_worn_col,
        )
        .outerjoin(
            WearLog,
            (WearLog.outfit_id == Outfit.id) & (WearLog.user_id == user_id),
        )
        .where(Outfit.user_id == user_id)
        .group_by(
            Outfit.id,
            Outfit.name,
            Outfit.occasion,
            Outfit.season,
            Outfit.is_favorite,
            Outfit.created_at,
        )
        .order_by(
            desc(wear_count_col),
            desc(last_worn_col).nulls_last(),
            Outfit.created_at.asc(),
            Outfit.id.asc(),
        )
        .offset(skip)
        .limit(limit)
    ).all()

    outfits = [
        OutfitUsageItem(
            outfit_id=outfit_id,
            name=name,
            occasion=occasion,
            season=season,
            is_favorite=is_favorite,
            wear_count=wear_count,
            last_worn_at=_parse_aggregated_datetime(last_worn_at),
        )
        for outfit_id, name, occasion, season, is_favorite, wear_count, last_worn_at in rows
    ]

    return OutfitUsageResponse(
        total_outfits=total_outfits,
        outfits=outfits,
    )


def get_wardrobe_utilization(
    db: Session,
    *,
    user_id: uuid.UUID,
    include_archived: bool = False,
) -> WardrobeUtilizationResponse:
    """Compute the percentage of wardrobe items worn at least once."""
    item_filters = _active_item_filters(user_id, include_archived)
    total_items = (
        db.scalar(select(func.count(ClothingItem.id)).where(*item_filters)) or 0
    )
    worn_items = (
        db.scalar(
            select(func.count(ClothingItem.id)).where(
                *item_filters,
                ClothingItem.wear_count > 0,
            )
        )
        or 0
    )
    unworn_items = total_items - worn_items
    utilization_percentage = (
        round((worn_items / total_items) * 100.0, 2) if total_items > 0 else 0.0
    )

    return WardrobeUtilizationResponse(
        total_items=total_items,
        worn_items=worn_items,
        unworn_items=unworn_items,
        utilization_percentage=utilization_percentage,
    )
