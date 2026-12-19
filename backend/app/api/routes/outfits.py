import uuid

from fastapi import APIRouter, Depends, HTTPException, Path as FastAPIPath, Query, Response, status
from sqlalchemy import delete, func, select, update
from sqlalchemy.orm import Session, selectinload

from app.api.deps import get_current_active_user
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.outfit import Outfit
from app.models.outfit_item import OutfitItem
from app.models.recommendation import Recommendation
from app.models.user import User
from app.models.wear_log import WearLog
from app.schemas.outfit import OutfitCreateRequest, OutfitDetailRead, OutfitUpdate
from app.services.wear_tracking import _supports_row_locking, sync_clothing_items_wear_stats

router = APIRouter(
    prefix="/outfits",
    tags=["outfits"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


_TOP_LABELS = frozenset({"shirt", "t-shirt", "t_shirt", "tshirt", "top", "tops", "blouse", "sweater", "polo", "long_sleeve", "activewear", "tee"})
_BOTTOM_LABELS = frozenset({"jeans", "trousers", "trouser", "pants", "bottom", "bottoms", "skirt", "skirts", "chinos", "slacks", "joggers", "shorts", "denim"})
_ONE_PIECE_LABELS = frozenset({"dress", "dresses", "jumpsuit", "one_piece"})


def _resolve_outfit_slot(item: ClothingItem) -> str | None:
    """Resolve a clothing item into its structural outfit slot without heavy ML imports."""
    for raw in (item.subcategory, item.category):
        token = str(raw or "").strip().lower()
        if not token:
            continue
        if token in _ONE_PIECE_LABELS:
            return "dress"
        if token in _TOP_LABELS:
            return "top"
        if token in _BOTTOM_LABELS:
            return "bottom"
    return None


def _validate_owned_clothing_items(
    db: Session,
    *,
    user_id: uuid.UUID,
    item_ids: list[uuid.UUID],
) -> None:
    if not item_ids:
        return
    unique_ids = set(item_ids)
    owned_items = list(
        db.scalars(
            select(ClothingItem).where(
                ClothingItem.user_id == user_id,
                ClothingItem.id.in_(unique_ids),
            )
        ).all()
    )
    if {item.id for item in owned_items} != unique_ids:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="One or more clothing items were not found",
        )

    slots = {_resolve_outfit_slot(item) for item in owned_items}
    if "dress" in slots and (slots & {"top", "bottom"}):
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail=(
                "Incompatible outfit pairing: a dress cannot be combined with "
                "tops or bottoms (trousers, jeans, or skirt)."
            ),
        )


def _sort_outfit_items(outfit: Outfit) -> Outfit:
    outfit.outfit_items.sort(key=lambda entry: (entry.sort_order, entry.created_at))
    return outfit


def _get_owned_outfit(
    db: Session,
    *,
    outfit_id: uuid.UUID,
    user_id: uuid.UUID,
    for_update: bool = False,
) -> Outfit:
    stmt = (
        select(Outfit)
        .options(
            selectinload(Outfit.outfit_items).selectinload(OutfitItem.clothing_item),
        )
        .where(
            Outfit.id == outfit_id,
            Outfit.user_id == user_id,
        )
        .execution_options(populate_existing=True)
    )
    if for_update and _supports_row_locking(db):
        stmt = stmt.with_for_update()
    outfit = db.scalar(stmt)
    if outfit is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Outfit not found",
        )
    return _sort_outfit_items(outfit)


@router.post(
    "",
    response_model=OutfitDetailRead,
    status_code=status.HTTP_201_CREATED,
    summary="Create an outfit",
    description=(
        "Create a new outfit owned by the authenticated user and optionally attach "
        "clothing items from the user's own wardrobe."
    ),
    responses={404: {"description": "One or more clothing items were not found."}},
)
def create_outfit(
    payload: OutfitCreateRequest,
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Outfit:
    """Create an outfit and link owned clothing items."""
    assignments = payload.resolve_assignments()
    _validate_owned_clothing_items(
        db,
        user_id=current_user.id,
        item_ids=[entry.clothing_item_id for entry in assignments],
    )

    outfit = Outfit(
        user_id=current_user.id,
        name=payload.name,
        description=payload.description,
        occasion=payload.occasion,
        season=payload.season,
        is_favorite=payload.is_favorite,
    )
    db.add(outfit)
    db.flush()

    for entry in assignments:
        db.add(
            OutfitItem(
                user_id=current_user.id,
                outfit_id=outfit.id,
                clothing_item_id=entry.clothing_item_id,
                role=entry.role,
                sort_order=entry.sort_order,
            )
        )

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    return _get_owned_outfit(db, outfit_id=outfit.id, user_id=current_user.id)


@router.get(
    "",
    response_model=list[OutfitDetailRead],
    summary="List outfits",
    description="Return outfits owned by the authenticated user with optional filtering.",
)
def list_outfits(
    occasion: str | None = Query(
        default=None,
        description="Filter by outfit occasion (case-insensitive).",
    ),
    season: str | None = Query(
        default=None,
        description="Filter by season (case-insensitive).",
    ),
    is_favorite: bool | None = Query(
        default=None,
        description="Filter by favourite status.",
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
) -> list[Outfit]:
    """List the authenticated user's outfits."""
    stmt = (
        select(Outfit)
        .options(
            selectinload(Outfit.outfit_items).selectinload(OutfitItem.clothing_item),
        )
        .where(Outfit.user_id == current_user.id)
    )

    if occasion and occasion.strip():
        stmt = stmt.where(func.lower(Outfit.occasion) == occasion.strip().lower())
    if season and season.strip():
        stmt = stmt.where(func.lower(Outfit.season) == season.strip().lower())
    if is_favorite is not None:
        stmt = stmt.where(Outfit.is_favorite.is_(is_favorite))

    stmt = (
        stmt.order_by(Outfit.created_at.desc(), Outfit.id.desc())
        .offset(skip)
        .limit(limit)
    )
    outfits = list(db.scalars(stmt).all())
    return [_sort_outfit_items(outfit) for outfit in outfits]


@router.get(
    "/{outfit_id}",
    response_model=OutfitDetailRead,
    summary="Get an outfit",
    description="Retrieve a single outfit and its clothing items for the authenticated user.",
    responses={404: {"description": "Outfit not found."}},
)
def get_outfit(
    outfit_id: uuid.UUID = FastAPIPath(description="UUID of the outfit."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Outfit:
    """Retrieve a single owned outfit."""
    return _get_owned_outfit(db, outfit_id=outfit_id, user_id=current_user.id)


@router.patch(
    "/{outfit_id}",
    response_model=OutfitDetailRead,
    summary="Update an outfit",
    description=(
        "Partially update an owned outfit's metadata and, if provided, replace its "
        "associated clothing items using items from the user's own wardrobe."
    ),
    responses={404: {"description": "Outfit or clothing item not found."}},
)
def update_outfit(
    payload: OutfitUpdate,
    outfit_id: uuid.UUID = FastAPIPath(description="UUID of the outfit."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Outfit:
    """Partially update an owned outfit and optionally replace its items."""
    outfit = _get_owned_outfit(
        db,
        outfit_id=outfit_id,
        user_id=current_user.id,
        for_update=True,
    )

    scalar_updates = payload.model_dump(
        exclude_unset=True,
        exclude={"items", "clothing_item_ids"},
    )
    for field, value in scalar_updates.items():
        setattr(outfit, field, value)

    assignments = payload.resolve_assignments()
    if assignments is not None:
        new_item_ids = [entry.clothing_item_id for entry in assignments]
        _validate_owned_clothing_items(db, user_id=current_user.id, item_ids=new_item_ids)
        old_item_ids = {entry.clothing_item_id for entry in outfit.outfit_items}
    else:
        new_item_ids = []
        old_item_ids = set()

    try:
        if assignments is not None:
            db.execute(
                delete(OutfitItem).where(
                    OutfitItem.outfit_id == outfit.id,
                    OutfitItem.user_id == current_user.id,
                )
            )
            db.flush()

            for entry in assignments:
                db.add(
                    OutfitItem(
                        user_id=current_user.id,
                        outfit_id=outfit.id,
                        clothing_item_id=entry.clothing_item_id,
                        role=entry.role,
                        sort_order=entry.sort_order,
                    )
                )
            db.flush()
            db.expire(outfit, ["outfit_items"])

            sync_clothing_items_wear_stats(
                db,
                user_id=current_user.id,
                item_ids=old_item_ids | set(new_item_ids),
            )

        db.commit()
    except Exception:
        db.rollback()
        raise
    return _get_owned_outfit(db, outfit_id=outfit.id, user_id=current_user.id)


@router.delete(
    "/{outfit_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete an outfit",
    description="Delete an owned outfit and keep clothing item wear stats consistent.",
    responses={404: {"description": "Outfit not found."}},
)
def delete_outfit(
    outfit_id: uuid.UUID = FastAPIPath(description="UUID of the outfit."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Response:
    """Delete an owned outfit and reconcile any linked wear logs."""
    outfit = _get_owned_outfit(
        db,
        outfit_id=outfit_id,
        user_id=current_user.id,
        for_update=True,
    )
    affected_item_ids = {entry.clothing_item_id for entry in outfit.outfit_items}

    try:
        # Remove outfit-only wear logs (which would violate ck_wear_logs_target_present if set NULL)
        # and detach outfit_id from logs that also reference an individual clothing item.
        db.execute(
            delete(WearLog).where(
                WearLog.user_id == current_user.id,
                WearLog.outfit_id == outfit.id,
                WearLog.clothing_item_id.is_(None),
            )
        )
        db.execute(
            update(WearLog)
            .where(
                WearLog.user_id == current_user.id,
                WearLog.outfit_id == outfit.id,
                WearLog.clothing_item_id.is_not(None),
            )
            .values(outfit_id=None)
        )

        db.execute(
            update(Recommendation)
            .where(
                Recommendation.user_id == current_user.id,
                Recommendation.outfit_id == outfit.id,
                Recommendation.status == "saved",
            )
            .values(outfit_id=None, status="accepted")
        )
        db.execute(
            update(Recommendation)
            .where(
                Recommendation.user_id == current_user.id,
                Recommendation.outfit_id == outfit.id,
                Recommendation.status != "saved",
            )
            .values(outfit_id=None)
        )

        db.delete(outfit)
        db.flush()

        sync_clothing_items_wear_stats(
            db,
            user_id=current_user.id,
            item_ids=affected_item_ids,
        )
        db.commit()
    except Exception:
        db.rollback()
        raise
    return Response(status_code=status.HTTP_204_NO_CONTENT)
