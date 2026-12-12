from __future__ import annotations

import uuid
from collections import defaultdict
from collections.abc import Iterable
from datetime import datetime, timezone

from sqlalchemy import Select, or_, select
from sqlalchemy.orm import Session

from app.db.base import utc_now
from app.models.clothing_item import ClothingItem
from app.models.outfit_item import OutfitItem
from app.models.wear_log import WearLog


def normalize_utc(dt: datetime | None) -> datetime:
    """Normalize a datetime to timezone-aware UTC, defaulting to current UTC time."""
    if dt is None:
        return utc_now()
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def get_affected_clothing_item_ids(
    db: Session,
    *,
    user_id: uuid.UUID,
    clothing_item_id: uuid.UUID | None,
    outfit_id: uuid.UUID | None,
) -> set[uuid.UUID]:
    """Return all user-owned clothing item IDs referenced directly or via an outfit."""
    affected: set[uuid.UUID] = set()
    if clothing_item_id is not None:
        affected.add(clothing_item_id)
    if outfit_id is not None:
        outfit_item_ids = db.scalars(
            select(OutfitItem.clothing_item_id).where(
                OutfitItem.user_id == user_id,
                OutfitItem.outfit_id == outfit_id,
            )
        ).all()
        affected.update(outfit_item_ids)
    return affected


def _supports_row_locking(db: Session) -> bool:
    """Return True when the bound dialect supports SELECT ... FOR UPDATE."""
    bind = db.get_bind()
    if bind is None:
        return False
    return bind.dialect.name != "sqlite"


def _build_locked_items_query(
    *,
    user_id: uuid.UUID,
    ordered_item_ids: list[uuid.UUID],
    use_for_update: bool,
) -> Select[tuple[ClothingItem]]:
    """Build deterministic ClothingItem query ordered by ID to prevent lock-order deadlocks."""
    stmt = (
        select(ClothingItem)
        .where(
            ClothingItem.user_id == user_id,
            ClothingItem.id.in_(ordered_item_ids),
        )
        .order_by(ClothingItem.id.asc())
        .execution_options(populate_existing=True)
    )
    if use_for_update:
        # Use FOR NO KEY UPDATE so concurrent child WearLog/OutfitItem inserts (which take
        # FOR KEY SHARE on clothing_items) do not deadlock, while sync updates still serialize.
        stmt = stmt.with_for_update(key_share=True)
    return stmt


def sync_clothing_items_wear_stats(
    db: Session,
    *,
    user_id: uuid.UUID,
    item_ids: Iterable[uuid.UUID],
) -> None:
    """Recompute wear_count and last_worn_at from WearLog records for the given items."""
    ordered_ids = sorted(set(item_ids))
    if not ordered_ids:
        return

    # Lock target ClothingItem rows in deterministic ID order before reading WearLog rows
    # so concurrent transactions under PostgreSQL READ COMMITTED serialize updates cleanly.
    items_stmt = _build_locked_items_query(
        user_id=user_id,
        ordered_item_ids=ordered_ids,
        use_for_update=_supports_row_locking(db),
    )
    items = list(db.scalars(items_stmt).all())
    if not items:
        return

    target_ids = set(ordered_ids)
    rows = db.execute(
        select(
            WearLog.id,
            WearLog.worn_at,
            WearLog.clothing_item_id,
            OutfitItem.clothing_item_id.label("outfit_clothing_item_id"),
        )
        .outerjoin(
            OutfitItem,
            (WearLog.outfit_id == OutfitItem.outfit_id) & (OutfitItem.user_id == user_id),
        )
        .where(
            WearLog.user_id == user_id,
            or_(
                WearLog.clothing_item_id.in_(ordered_ids),
                OutfitItem.clothing_item_id.in_(ordered_ids),
            ),
        )
    ).all()

    logs_by_item: dict[uuid.UUID, set[uuid.UUID]] = defaultdict(set)
    latest_by_item: dict[uuid.UUID, datetime] = {}

    for log_id, worn_at, direct_item_id, outfit_item_id in rows:
        normalized_worn_at = normalize_utc(worn_at)
        for candidate_id in (direct_item_id, outfit_item_id):
            if candidate_id is not None and candidate_id in target_ids:
                logs_by_item[candidate_id].add(log_id)
                prev_latest = latest_by_item.get(candidate_id)
                if prev_latest is None or normalized_worn_at > prev_latest:
                    latest_by_item[candidate_id] = normalized_worn_at

    for item in items:
        item.wear_count = len(logs_by_item.get(item.id, set()))
        item.last_worn_at = latest_by_item.get(item.id)
