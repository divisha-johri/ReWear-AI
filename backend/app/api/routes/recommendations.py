import logging
import uuid
from collections import defaultdict
from typing import Any

from fastapi import (
    APIRouter,
    Body,
    Depends,
    HTTPException,
    Path as FastAPIPath,
    Query,
    Request,
    Response,
    status,
)
from sqlalchemy import func, select, update
from sqlalchemy.orm import Session, selectinload

from app.api.deps import get_current_active_user
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.outfit import Outfit
from app.models.outfit_item import OutfitItem
from app.models.recommendation import Recommendation
from app.models.user import User
from app.models.wear_log import WearLog
from app.schemas.clothing_item import ClothingItemRead
from app.schemas.outfit import OutfitDetailRead
from app.schemas.recommendation import (
    OutfitRecommendationGenerateRequest,
    RecommendationDetailRead,
    RecommendationGenerationResponse,
    RecommendationListResponse,
    RecommendationSaveOutfitRequest,
    RecommendationStatus,
    RecommendationStatusUpdate,
)
from app.schemas.user import normalize_gender_preference_value
from app.services.ml_integration import (
    MLDependencyError,
    MLInferenceError,
    MLServiceDisabledError,
    recommend_outfits,
)
from app.services.wear_tracking import _supports_row_locking

logger = logging.getLogger(__name__)

router = APIRouter(
    prefix="/recommendations",
    tags=["recommendations"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


def _get_owned_recommendation(
    db: Session,
    *,
    recommendation_id: uuid.UUID,
    user_id: uuid.UUID,
) -> Recommendation:
    rec = db.scalar(
        select(Recommendation).where(
            Recommendation.id == recommendation_id,
            Recommendation.user_id == user_id,
        )
    )
    if rec is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Recommendation not found",
        )
    return rec


def _parse_item_uuids(raw_ids: list[str] | None) -> list[uuid.UUID]:
    parsed: list[uuid.UUID] = []
    seen: set[uuid.UUID] = set()
    for raw in raw_ids or []:
        try:
            item_uuid = uuid.UUID(str(raw))
        except (ValueError, TypeError):
            continue
        if item_uuid not in seen:
            seen.add(item_uuid)
            parsed.append(item_uuid)
    return parsed


def _hydrate_recommendations(
    db: Session,
    *,
    user_id: uuid.UUID,
    recommendations: list[Recommendation],
    preloaded_items: dict[uuid.UUID, ClothingItem] | None = None,
) -> list[RecommendationDetailRead]:
    if not recommendations:
        return []

    if preloaded_items is not None:
        items_by_id = preloaded_items
    else:
        referenced_ids: set[uuid.UUID] = set()
        for rec in recommendations:
            referenced_ids.update(_parse_item_uuids(rec.suggested_item_ids))

        items_by_id = {}
        if referenced_ids:
            owned_items = db.scalars(
                select(ClothingItem).where(
                    ClothingItem.user_id == user_id,
                    ClothingItem.id.in_(referenced_ids),
                )
            ).all()
            items_by_id = {item.id: item for item in owned_items}

    hydrated: list[RecommendationDetailRead] = []
    for rec in recommendations:
        ordered_items = [
            ClothingItemRead.model_validate(items_by_id[item_uuid])
            for item_uuid in _parse_item_uuids(rec.suggested_item_ids)
            if item_uuid in items_by_id
        ]
        detail = RecommendationDetailRead.model_validate(rec)
        detail.items = ordered_items
        hydrated.append(detail)
    return hydrated


def _extract_roles_map(candidate: dict[str, Any]) -> dict[str, str]:
    roles_raw = candidate.get("roles")
    roles_by_item_id: dict[str, str] = {}
    if isinstance(roles_raw, dict):
        for role_name, item_payload in roles_raw.items():
            if isinstance(item_payload, dict) and item_payload.get("id") is not None:
                roles_by_item_id[str(item_payload["id"])] = str(role_name)
    return roles_by_item_id


def _build_rationale(
    *,
    occasion: str | None,
    items: list[ClothingItem],
    score: float,
    breakdown: dict[str, Any] | None,
) -> str:
    piece_names = ", ".join(item.name for item in items)
    occasion_label = occasion or "general"
    base = f"Recommended for {occasion_label} wear featuring {piece_names} (score {score:.2f})."
    if isinstance(breakdown, dict) and breakdown:
        parts = [f"{key}={float(val):.2f}" for key, val in breakdown.items() if isinstance(val, (int, float))]
        if parts:
            return f"{base} Factors: {', '.join(parts)}."
    return base


@router.post(
    "/outfits",
    response_model=RecommendationGenerationResponse,
    summary="Generate outfit recommendations",
    description=(
        "Generate and persist up to top_k outfit recommendations from the authenticated user's "
        "non-archived wardrobe and wear history using the ML recommender."
    ),
    responses={
        429: {"description": "Rate limit exceeded."},
        503: {"description": "ML recommendations are disabled or unavailable."},
    },
)
@limiter.limit("20/minute")
async def generate_outfit_recommendations(
    request: Request,
    payload: OutfitRecommendationGenerateRequest = Body(default_factory=OutfitRecommendationGenerateRequest),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> RecommendationGenerationResponse:
    """Generate and persist top-K outfit recommendations for the current user."""
    if not get_settings().ML_ENABLED:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="ML features are disabled. Set ML_ENABLED=true to enable ML inference.",
        )

    owned_items = list(
        db.scalars(
            select(ClothingItem).where(
                ClothingItem.user_id == current_user.id,
                ClothingItem.is_archived.is_(False),
            )
        ).all()
    )
    if not owned_items:
        return RecommendationGenerationResponse(
            status="insufficient_data",
            detail="Add active clothing items to your wardrobe to generate outfit recommendations.",
            generated_count=0,
            recommendations=[],
        )

    items_by_id = {item.id: item for item in owned_items}
    wear_logs = list(
        db.scalars(select(WearLog).where(WearLog.user_id == current_user.id)).all()
    )
    outfit_item_rows = db.scalars(
        select(OutfitItem).where(OutfitItem.user_id == current_user.id)
    ).all()
    outfit_items_map: dict[uuid.UUID, list[uuid.UUID]] = defaultdict(list)
    for entry in outfit_item_rows:
        outfit_items_map[entry.outfit_id].append(entry.clothing_item_id)

    try:
        candidates = await recommend_outfits(
            owned_items,
            wear_logs,
            outfit_items=outfit_items_map,
            user=current_user,
            occasion=payload.occasion,
            season=payload.season,
            weather_condition=payload.weather_condition,
            temperature_c=payload.temperature_c,
            gender_preference=payload.gender_preference,
            top_k=payload.top_k,
        )
    except MLServiceDisabledError as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=str(exc),
        ) from exc
    except (MLDependencyError, MLInferenceError) as exc:
        logger.warning(
            "Recommendation generation failed (%s): %s",
            type(exc).__name__,
            exc,
        )
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Outfit recommendation inference is currently unavailable.",
        ) from exc

    if not candidates:
        return RecommendationGenerationResponse(
            status="insufficient_data",
            detail=(
                "Not enough compatible wardrobe items (for example, a top and bottom or a dress) "
                "to assemble an outfit recommendation."
            ),
            generated_count=0,
            recommendations=[],
        )

    created_records: list[Recommendation] = []
    occasion_label = (payload.occasion or "outfit").strip() or "outfit"

    for idx, candidate in enumerate(candidates, start=1):
        raw_item_ids = [str(raw_id) for raw_id in candidate.get("item_ids", [])]
        valid_uuids = [
            item_uuid
            for item_uuid in _parse_item_uuids(raw_item_ids)
            if item_uuid in items_by_id
        ]
        if not valid_uuids:
            continue

        matched_items = [items_by_id[item_uuid] for item_uuid in valid_uuids]
        raw_score = candidate.get("score")
        confidence_score = (
            max(0.0, min(1.0, float(raw_score)))
            if isinstance(raw_score, (int, float))
            else None
        )
        breakdown = candidate.get("breakdown")
        roles_map = _extract_roles_map(candidate)

        rec = Recommendation(
            user_id=current_user.id,
            recommendation_type="outfit",
            title=f"{occasion_label.title()} Outfit #{candidate.get('rank', idx)}",
            rationale=_build_rationale(
                occasion=payload.occasion,
                items=matched_items,
                score=confidence_score or 0.0,
                breakdown=breakdown,
            ),
            context={
                "occasion": payload.occasion,
                "season": payload.season,
                "weather_condition": payload.weather_condition,
                "temperature_c": payload.temperature_c,
                "gender_preference": payload.gender_preference,
                "outfit_type": candidate.get("outfit_type"),
                "candidate_id": candidate.get("candidate_id"),
                "rank": candidate.get("rank", idx),
                "breakdown": breakdown,
                "weights": candidate.get("weights"),
                "roles": roles_map,
            },
            suggested_item_ids=[str(item_uuid) for item_uuid in valid_uuids],
            confidence_score=confidence_score,
            status="pending",
        )
        db.add(rec)
        created_records.append(rec)

    if not created_records:
        return RecommendationGenerationResponse(
            status="insufficient_data",
            detail="No valid owned clothing combinations could be generated.",
            generated_count=0,
            recommendations=[],
        )

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise

    for rec in created_records:
        db.refresh(rec)

    hydrated = _hydrate_recommendations(
        db,
        user_id=current_user.id,
        recommendations=created_records,
        preloaded_items=items_by_id,
    )
    return RecommendationGenerationResponse(
        status="ok",
        detail=None,
        generated_count=len(hydrated),
        recommendations=hydrated,
    )


def _normalize_occasion_filter(raw: str | None) -> str | None:
    if raw is None:
        return None
    cleaned = raw.strip().lower()
    if not cleaned or cleaned == "all":
        return None
    return cleaned


def _normalize_weather_filter(raw: str | None) -> str | None:
    if raw is None:
        return None
    cleaned = raw.strip().lower()
    if not cleaned or cleaned == "any weather":
        return None
    if cleaned in {"cold", "cool", "winter"}:
        return "cool"
    if cleaned in {"hot", "warm", "summer"}:
        return "hot"
    if cleaned in {"rainy", "monsoon"}:
        return "rainy"
    if cleaned in {"all-season", "all_season"}:
        return "all_season"
    return cleaned


def _normalize_gender_filter(raw: str | None) -> str | None:
    if raw is None:
        return None
    cleaned = raw.strip().lower()
    if not cleaned or cleaned == "all":
        return None
    normalized = normalize_gender_preference_value(cleaned)
    if normalized not in {"male", "female", "unisex"}:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="gender_preference must be one of: male, female, unisex.",
        )
    return str(normalized)


def _matches_recommendation_filters(
    rec: Recommendation,
    *,
    occasion_filter: str | None,
    weather_filter: str | None,
    gender_filter: str | None,
) -> bool:
    ctx = rec.context if isinstance(rec.context, dict) else {}
    if occasion_filter is not None:
        rec_occasion = str(ctx.get("occasion") or "").strip().lower()
        if rec_occasion != occasion_filter:
            return False
    if weather_filter is not None:
        rec_weather = _normalize_weather_filter(
            str(ctx.get("weather_condition") or ctx.get("weather") or "")
        )
        if rec_weather != weather_filter:
            return False
    if gender_filter is not None:
        raw_gender = ctx.get("gender_preference") or ctx.get("gender")
        rec_gender = (
            str(normalize_gender_preference_value(raw_gender) or "").strip().lower()
            if raw_gender is not None
            else ""
        )
        if rec_gender != gender_filter:
            return False
    return True


@router.get(
    "",
    response_model=RecommendationListResponse,
    summary="List recommendations",
    description="Return recommendations belonging to the authenticated user with optional filters and pagination.",
)
def list_recommendations(
    status_filter: RecommendationStatus | None = Query(
        default=None,
        alias="status",
        description="Filter by recommendation status (pending, accepted, dismissed, saved).",
    ),
    recommendation_type: str | None = Query(
        default=None,
        description="Filter by recommendation type (case-insensitive).",
    ),
    occasion: str | None = Query(
        default=None,
        description="Filter by recommendation context occasion (case-insensitive).",
    ),
    weather_condition: str | None = Query(
        default=None,
        description="Filter by recommendation context weather condition.",
    ),
    gender_preference: str | None = Query(
        default=None,
        description="Filter by recommendation context gender preference (male, female, unisex).",
    ),
    skip: int = Query(
        default=0,
        ge=0,
        description="Number of records to skip for pagination.",
    ),
    limit: int = Query(
        default=20,
        ge=1,
        le=100,
        description="Maximum number of records to return.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> RecommendationListResponse:
    """List the authenticated user's recommendations ordered newest first."""
    occasion_filter = _normalize_occasion_filter(occasion)
    weather_filter = _normalize_weather_filter(weather_condition)
    gender_filter = _normalize_gender_filter(gender_preference)

    stmt = select(Recommendation).where(Recommendation.user_id == current_user.id)
    count_stmt = select(func.count(Recommendation.id)).where(
        Recommendation.user_id == current_user.id
    )

    if status_filter is not None:
        stmt = stmt.where(Recommendation.status == status_filter)
        count_stmt = count_stmt.where(Recommendation.status == status_filter)

    if recommendation_type and recommendation_type.strip():
        cleaned_type = recommendation_type.strip().lower()
        stmt = stmt.where(func.lower(Recommendation.recommendation_type) == cleaned_type)
        count_stmt = count_stmt.where(
            func.lower(Recommendation.recommendation_type) == cleaned_type
        )

    ordered_stmt = stmt.order_by(Recommendation.created_at.desc(), Recommendation.id.desc())
    if occasion_filter is None and weather_filter is None and gender_filter is None:
        total = db.scalar(count_stmt) or 0
        records = list(db.scalars(ordered_stmt.offset(skip).limit(limit)).all())
    else:
        all_candidates = list(db.scalars(ordered_stmt).all())
        filtered = [
            rec
            for rec in all_candidates
            if _matches_recommendation_filters(
                rec,
                occasion_filter=occasion_filter,
                weather_filter=weather_filter,
                gender_filter=gender_filter,
            )
        ]
        total = len(filtered)
        records = filtered[skip : skip + limit]

    return RecommendationListResponse(
        total=total,
        skip=skip,
        limit=limit,
        items=_hydrate_recommendations(
            db,
            user_id=current_user.id,
            recommendations=records,
        ),
    )


@router.get(
    "/{recommendation_id}",
    response_model=RecommendationDetailRead,
    summary="Get a recommendation",
    description="Retrieve a single recommendation owned by the authenticated user.",
    responses={404: {"description": "Recommendation not found."}},
)
def get_recommendation(
    recommendation_id: uuid.UUID = FastAPIPath(description="UUID of the recommendation."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> RecommendationDetailRead:
    """Retrieve a single recommendation belonging to the authenticated user."""
    rec = _get_owned_recommendation(
        db,
        recommendation_id=recommendation_id,
        user_id=current_user.id,
    )
    return _hydrate_recommendations(
        db,
        user_id=current_user.id,
        recommendations=[rec],
    )[0]


@router.patch(
    "/{recommendation_id}",
    response_model=RecommendationDetailRead,
    summary="Accept or dismiss a recommendation",
    description="Update the status of an owned recommendation to accepted or dismissed.",
    responses={404: {"description": "Recommendation not found."}},
)
def update_recommendation_status(
    payload: RecommendationStatusUpdate,
    recommendation_id: uuid.UUID = FastAPIPath(description="UUID of the recommendation."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> RecommendationDetailRead:
    """Update an owned recommendation status to accepted or dismissed."""
    rec = _get_owned_recommendation(
        db,
        recommendation_id=recommendation_id,
        user_id=current_user.id,
    )
    rec.status = payload.status
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    db.refresh(rec)
    return _hydrate_recommendations(
        db,
        user_id=current_user.id,
        recommendations=[rec],
    )[0]


@router.delete(
    "/{recommendation_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete a recommendation",
    description="Delete a single recommendation owned by the authenticated user.",
    responses={404: {"description": "Recommendation not found."}},
)
def delete_recommendation(
    recommendation_id: uuid.UUID = FastAPIPath(description="UUID of the recommendation."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Response:
    """Delete a single recommendation belonging to the authenticated user."""
    rec = _get_owned_recommendation(
        db,
        recommendation_id=recommendation_id,
        user_id=current_user.id,
    )
    try:
        db.delete(rec)
        db.commit()
    except Exception:
        db.rollback()
        raise
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/{recommendation_id}/save-outfit",
    response_model=OutfitDetailRead,
    status_code=status.HTTP_201_CREATED,
    summary="Save recommendation as an outfit",
    description="Create an Outfit and OutfitItems from an owned recommendation.",
    responses={
        404: {"description": "Recommendation or referenced clothing item not found."},
        409: {"description": "Recommendation has already been saved as an outfit or has no items."},
    },
)
def save_recommendation_as_outfit(
    recommendation_id: uuid.UUID = FastAPIPath(description="UUID of the recommendation."),
    payload: RecommendationSaveOutfitRequest | None = Body(default=None),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Outfit:
    """Materialize an owned recommendation into a persisted Outfit and OutfitItems."""
    rec_stmt = (
        select(Recommendation)
        .where(
            Recommendation.id == recommendation_id,
            Recommendation.user_id == current_user.id,
        )
        .execution_options(populate_existing=True)
    )
    if _supports_row_locking(db):
        rec_stmt = rec_stmt.with_for_update()
    rec = db.scalar(rec_stmt)
    if rec is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Recommendation not found",
        )
    if rec.outfit_id is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Recommendation has already been saved as an outfit",
        )

    item_uuids = _parse_item_uuids(rec.suggested_item_ids)
    if not item_uuids:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Recommendation does not contain any valid clothing items",
        )

    owned_ids = set(
        db.scalars(
            select(ClothingItem.id).where(
                ClothingItem.user_id == current_user.id,
                ClothingItem.id.in_(item_uuids),
            )
        ).all()
    )
    if owned_ids != set(item_uuids):
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="One or more recommended clothing items were not found",
        )

    ctx = rec.context if isinstance(rec.context, dict) else {}
    roles_map = ctx.get("roles") if isinstance(ctx.get("roles"), dict) else {}

    outfit_name = (
        payload.name
        if payload is not None and payload.name is not None
        else rec.title[:150]
    )
    outfit_description = (
        payload.description
        if payload is not None and payload.description is not None
        else rec.rationale
    )
    outfit_occasion = (
        payload.occasion
        if payload is not None and payload.occasion is not None
        else ctx.get("occasion")
    )
    outfit_season = (
        payload.season
        if payload is not None and payload.season is not None
        else ctx.get("season")
    )
    is_favorite = payload.is_favorite if payload is not None else False

    outfit = Outfit(
        user_id=current_user.id,
        name=outfit_name,
        description=outfit_description,
        occasion=outfit_occasion,
        season=outfit_season,
        is_favorite=is_favorite,
    )
    try:
        db.add(outfit)
        db.flush()

        for sort_idx, item_uuid in enumerate(item_uuids):
            raw_role = roles_map.get(str(item_uuid))
            clean_role = str(raw_role)[:60] if raw_role is not None else None
            db.add(
                OutfitItem(
                    user_id=current_user.id,
                    outfit_id=outfit.id,
                    clothing_item_id=item_uuid,
                    role=clean_role,
                    sort_order=sort_idx,
                )
            )

        update_result = db.execute(
            update(Recommendation)
            .where(
                Recommendation.id == rec.id,
                Recommendation.user_id == current_user.id,
                Recommendation.outfit_id.is_(None),
            )
            .values(outfit_id=outfit.id, status="saved")
        )
        if update_result.rowcount != 1:
            db.rollback()
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Recommendation has already been saved as an outfit",
            )
        db.commit()
    except HTTPException:
        raise
    except Exception:
        db.rollback()
        raise

    saved_outfit = db.scalar(
        select(Outfit)
        .options(
            selectinload(Outfit.outfit_items).selectinload(OutfitItem.clothing_item),
        )
        .where(
            Outfit.id == outfit.id,
            Outfit.user_id == current_user.id,
        )
    )
    if saved_outfit is None:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Saved outfit could not be loaded after commit.",
        )
    saved_outfit.outfit_items.sort(key=lambda entry: (entry.sort_order, entry.created_at))
    return saved_outfit
