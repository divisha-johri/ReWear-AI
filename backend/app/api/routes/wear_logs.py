import uuid

from fastapi import APIRouter, Depends, HTTPException, Path as FastAPIPath, Query, Response, status
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.outfit import Outfit
from app.models.user import User
from app.models.wear_log import WearLog
from app.schemas.wear_log import WearLogCreateRequest, WearLogRead, WearLogUpdate
from app.services.wear_tracking import (
    get_affected_clothing_item_ids,
    normalize_utc,
    sync_clothing_items_wear_stats,
)

router = APIRouter(
    prefix="/wear-logs",
    tags=["wear-logs"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


def _validate_wear_targets(
    db: Session,
    *,
    user_id: uuid.UUID,
    clothing_item_id: uuid.UUID | None,
    outfit_id: uuid.UUID | None,
) -> None:
    if clothing_item_id is None and outfit_id is None:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Either clothing_item_id or outfit_id must be provided.",
        )

    if clothing_item_id is not None:
        item = db.scalar(
            select(ClothingItem.id).where(
                ClothingItem.id == clothing_item_id,
                ClothingItem.user_id == user_id,
            )
        )
        if item is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Clothing item not found",
            )

    if outfit_id is not None:
        outfit = db.scalar(
            select(Outfit.id).where(
                Outfit.id == outfit_id,
                Outfit.user_id == user_id,
            )
        )
        if outfit is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Outfit not found",
            )


def _get_owned_wear_log(
    db: Session,
    *,
    log_id: uuid.UUID,
    user_id: uuid.UUID,
) -> WearLog:
    wear_log = db.scalar(
        select(WearLog).where(
            WearLog.id == log_id,
            WearLog.user_id == user_id,
        )
    )
    if wear_log is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Wear log not found",
        )
    return wear_log


@router.post(
    "",
    response_model=WearLogRead,
    status_code=status.HTTP_201_CREATED,
    summary="Record a wear log",
    description=(
        "Log a clothing item and/or outfit as worn and automatically update "
        "wear_count and last_worn_at for affected clothing items."
    ),
    responses={404: {"description": "Clothing item or outfit not found."}},
)
def create_wear_log(
    payload: WearLogCreateRequest,
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> WearLog:
    """Create a wear log entry and update clothing item wear statistics."""
    _validate_wear_targets(
        db,
        user_id=current_user.id,
        clothing_item_id=payload.clothing_item_id,
        outfit_id=payload.outfit_id,
    )

    wear_log = WearLog(
        user_id=current_user.id,
        clothing_item_id=payload.clothing_item_id,
        outfit_id=payload.outfit_id,
        worn_at=normalize_utc(payload.worn_at),
        occasion=payload.occasion,
        weather_condition=payload.weather_condition,
        temperature_c=payload.temperature_c,
        notes=payload.notes,
    )
    db.add(wear_log)
    db.flush()

    affected_item_ids = get_affected_clothing_item_ids(
        db,
        user_id=current_user.id,
        clothing_item_id=wear_log.clothing_item_id,
        outfit_id=wear_log.outfit_id,
    )
    sync_clothing_items_wear_stats(
        db,
        user_id=current_user.id,
        item_ids=affected_item_ids,
    )

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    db.refresh(wear_log)
    return wear_log


@router.get(
    "",
    response_model=list[WearLogRead],
    summary="List wear logs",
    description="Return wear logs belonging to the authenticated user.",
)
def list_wear_logs(
    clothing_item_id: uuid.UUID | None = Query(
        default=None,
        description="Filter logs referencing a specific clothing item.",
    ),
    outfit_id: uuid.UUID | None = Query(
        default=None,
        description="Filter logs referencing a specific outfit.",
    ),
    occasion: str | None = Query(
        default=None,
        description="Filter logs by occasion (case-insensitive).",
    ),
    skip: int = Query(
        default=0,
        ge=0,
        description="Number of records to skip for pagination.",
    ),
    limit: int = Query(
        default=100,
        ge=1,
        le=200,
        description="Maximum number of records to return.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> list[WearLog]:
    """List the authenticated user's wear logs ordered by most recently worn."""
    stmt = select(WearLog).where(WearLog.user_id == current_user.id)

    if clothing_item_id is not None:
        stmt = stmt.where(WearLog.clothing_item_id == clothing_item_id)
    if outfit_id is not None:
        stmt = stmt.where(WearLog.outfit_id == outfit_id)
    if occasion and occasion.strip():
        stmt = stmt.where(func.lower(WearLog.occasion) == occasion.strip().lower())

    stmt = (
        stmt.order_by(WearLog.worn_at.desc(), WearLog.created_at.desc(), WearLog.id.desc())
        .offset(skip)
        .limit(limit)
    )
    return list(db.scalars(stmt).all())


@router.get(
    "/{log_id}",
    response_model=WearLogRead,
    summary="Get a wear log",
    description="Retrieve a single wear log belonging to the authenticated user.",
    responses={404: {"description": "Wear log not found."}},
)
def get_wear_log(
    log_id: uuid.UUID = FastAPIPath(description="UUID of the wear log."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> WearLog:
    """Retrieve a single owned wear log."""
    return _get_owned_wear_log(db, log_id=log_id, user_id=current_user.id)


@router.patch(
    "/{log_id}",
    response_model=WearLogRead,
    summary="Update a wear log",
    description=(
        "Update an owned wear log and recompute wear_count and last_worn_at "
        "for all previously and newly affected clothing items."
    ),
    responses={404: {"description": "Wear log, clothing item, or outfit not found."}},
)
def update_wear_log(
    payload: WearLogUpdate,
    log_id: uuid.UUID = FastAPIPath(description="UUID of the wear log."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> WearLog:
    """Update an owned wear log and keep clothing item wear stats consistent."""
    wear_log = _get_owned_wear_log(db, log_id=log_id, user_id=current_user.id)
    old_affected_ids = get_affected_clothing_item_ids(
        db,
        user_id=current_user.id,
        clothing_item_id=wear_log.clothing_item_id,
        outfit_id=wear_log.outfit_id,
    )

    updates = payload.model_dump(exclude_unset=True)
    if "worn_at" in updates and updates["worn_at"] is not None:
        updates["worn_at"] = normalize_utc(updates["worn_at"])

    for field, value in updates.items():
        setattr(wear_log, field, value)

    _validate_wear_targets(
        db,
        user_id=current_user.id,
        clothing_item_id=wear_log.clothing_item_id,
        outfit_id=wear_log.outfit_id,
    )
    db.flush()

    new_affected_ids = get_affected_clothing_item_ids(
        db,
        user_id=current_user.id,
        clothing_item_id=wear_log.clothing_item_id,
        outfit_id=wear_log.outfit_id,
    )
    sync_clothing_items_wear_stats(
        db,
        user_id=current_user.id,
        item_ids=old_affected_ids | new_affected_ids,
    )

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    db.refresh(wear_log)
    return wear_log


@router.delete(
    "/{log_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete a wear log",
    description=(
        "Delete an owned wear log and recompute wear_count and last_worn_at "
        "for affected clothing items."
    ),
    responses={404: {"description": "Wear log not found."}},
)
def delete_wear_log(
    log_id: uuid.UUID = FastAPIPath(description="UUID of the wear log."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Response:
    """Delete an owned wear log and reconcile clothing item wear stats."""
    wear_log = _get_owned_wear_log(db, log_id=log_id, user_id=current_user.id)
    affected_item_ids = get_affected_clothing_item_ids(
        db,
        user_id=current_user.id,
        clothing_item_id=wear_log.clothing_item_id,
        outfit_id=wear_log.outfit_id,
    )

    db.delete(wear_log)
    db.flush()

    sync_clothing_items_wear_stats(
        db,
        user_id=current_user.id,
        item_ids=affected_item_ids,
    )
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    return Response(status_code=status.HTTP_204_NO_CONTENT)
