import logging
import math
import uuid
from collections import defaultdict
from collections.abc import Mapping
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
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
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from app.api.deps import get_current_active_user
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.base import utc_now
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.outfit_item import OutfitItem
from app.models.usage_prediction import UsagePrediction
from app.models.user import User
from app.models.wear_log import WearLog
from app.schemas.clothing_item import ClothingItemRead
from app.schemas.usage_prediction import (
    UsagePredictionDetailRead,
    UsagePredictionGenerateRequest,
    UsagePredictionGenerationResponse,
    UsagePredictionInsufficientItem,
    UsagePredictionListResponse,
    UsagePredictionMode,
    UsageUtilizationTier,
)
from app.services.ml_integration import (
    MLDependencyError,
    MLInferenceError,
    MLServiceDisabledError,
    predict_usage,
)

logger = logging.getLogger(__name__)

router = APIRouter(
    prefix="/usage-predictions",
    tags=["usage-predictions"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


def _parse_utc_datetime(raw_value: Any) -> datetime:
    if isinstance(raw_value, datetime):
        return (
            raw_value.astimezone(timezone.utc)
            if raw_value.tzinfo is not None
            else raw_value.replace(tzinfo=timezone.utc)
        )
    if isinstance(raw_value, str) and raw_value.strip():
        try:
            parsed = datetime.fromisoformat(raw_value.strip())
            return (
                parsed.astimezone(timezone.utc)
                if parsed.tzinfo is not None
                else parsed.replace(tzinfo=timezone.utc)
            )
        except ValueError:
            pass
    return utc_now()


def _to_decimal_cpw(raw_cpw: Any) -> Decimal | None:
    if raw_cpw is None or isinstance(raw_cpw, bool):
        return None
    try:
        dec = Decimal(str(raw_cpw))
    except (InvalidOperation, ValueError, TypeError):
        return None
    if not dec.is_finite() or dec < Decimal("0"):
        return None
    quantized = dec.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    if quantized >= Decimal("100000000"):
        return None
    return quantized


def _validate_target_item_ids(
    db: Session,
    *,
    user_id: uuid.UUID,
    item_ids: list[uuid.UUID],
) -> set[uuid.UUID]:
    unique_ids = set(item_ids)
    matched = list(
        db.scalars(
            select(ClothingItem).where(
                ClothingItem.user_id == user_id,
                ClothingItem.id.in_(unique_ids),
            )
        ).all()
    )
    if len(matched) != len(unique_ids):
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="One or more clothing items were not found",
        )
    if any(item.is_archived for item in matched):
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
            detail="Cannot generate usage predictions for archived clothing items",
        )
    return unique_ids


def _hydrate_prediction(
    prediction: UsagePrediction,
    clothing_item: ClothingItem | None,
) -> UsagePredictionDetailRead:
    detail = UsagePredictionDetailRead.model_validate(prediction)
    if clothing_item is not None:
        detail.clothing_item = ClothingItemRead.model_validate(clothing_item)
    return detail


@router.post(
    "",
    response_model=UsagePredictionGenerationResponse,
    summary="Generate wardrobe usage predictions",
    description=(
        "Generate and persist 30-day wear forecasts for the authenticated user's active "
        "wardrobe items using ml_integration.predict_usage(). Items without sufficient "
        "wear history are returned as insufficient_data_items without fabricated predictions."
    ),
    responses={
        404: {"description": "One or more requested clothing items were not found."},
        422: {"description": "Invalid request payload or archived clothing item requested."},
        429: {"description": "Rate limit exceeded."},
        503: {"description": "ML usage predictions are disabled or unavailable."},
    },
)
@limiter.limit("20/minute")
async def generate_usage_predictions(
    request: Request,
    payload: UsagePredictionGenerateRequest = Body(
        default_factory=UsagePredictionGenerateRequest
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> UsagePredictionGenerationResponse:
    """Generate and persist 30-day usage predictions for the current user."""
    if not get_settings().ML_ENABLED:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="ML features are disabled. Set ML_ENABLED=true to enable ML inference.",
        )

    target_id_set: set[uuid.UUID] | None = None
    if payload.clothing_item_ids is not None:
        target_id_set = _validate_target_item_ids(
            db,
            user_id=current_user.id,
            item_ids=payload.clothing_item_ids,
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
        return UsagePredictionGenerationResponse(
            status="insufficient_data",
            detail="Add active clothing items to your wardrobe to generate usage predictions.",
            mode=payload.mode,
            model_source="none",
            user_total_logs=0,
            user_span_days=0.0,
            forecasted_count=0,
            not_enough_data_count=0,
            predictions=[],
            insufficient_data_items=[],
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

    fallback_applied = False
    try:
        ml_result = await predict_usage(
            current_user.id,
            owned_items,
            wear_logs,
            outfit_items=outfit_items_map,
            mode=payload.mode,
            cutoff_time=payload.cutoff_time,
        )
    except (MLServiceDisabledError, MLDependencyError) as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=str(exc),
        ) from exc
    except MLInferenceError as exc:
        if payload.mode == "ml" and isinstance(exc.__cause__, FileNotFoundError):
            logger.warning(
                "ML bootstrap dataset unavailable; falling back to baseline usage prediction: %s",
                exc,
            )
            try:
                ml_result = await predict_usage(
                    current_user.id,
                    owned_items,
                    wear_logs,
                    outfit_items=outfit_items_map,
                    mode="baseline",
                    cutoff_time=payload.cutoff_time,
                )
                fallback_applied = True
            except (MLServiceDisabledError, MLDependencyError, MLInferenceError) as fallback_exc:
                raise HTTPException(
                    status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                    detail="Usage prediction inference is currently unavailable.",
                ) from fallback_exc
        else:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Usage prediction inference is currently unavailable.",
            ) from exc

    if not isinstance(ml_result, Mapping) or not isinstance(ml_result.get("predictions"), list):
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Usage prediction inference returned an invalid payload.",
        )

    resolved_mode_raw = str(ml_result.get("mode") or payload.mode).strip().lower()
    resolved_mode: UsagePredictionMode = "baseline" if resolved_mode_raw == "baseline" else "ml"
    model_source = str(ml_result.get("model_source") or resolved_mode)
    user_total_logs = max(0, int(ml_result.get("user_total_logs") or 0))
    user_span_days = max(0.0, float(ml_result.get("user_span_days") or 0.0))
    predicted_at = _parse_utc_datetime(ml_result.get("cutoff_time"))
    guard_meta = ml_result.get("guard") if isinstance(ml_result.get("guard"), dict) else None

    created_records: list[UsagePrediction] = []
    insufficient_items: list[UsagePredictionInsufficientItem] = []

    for entry in ml_result["predictions"]:
        if not isinstance(entry, Mapping):
            continue
        raw_item_id = entry.get("clothing_item_id")
        try:
            item_uuid = uuid.UUID(str(raw_item_id))
        except (ValueError, TypeError):
            continue

        owned_item = items_by_id.get(item_uuid)
        if owned_item is None:
            continue
        if target_id_set is not None and item_uuid not in target_id_set:
            continue

        entry_status = entry.get("status")
        raw_wears = entry.get("predicted_30d_wears")
        observed_logs = max(0, int(entry.get("observed_logs") or 0))
        log_span_days = max(0.0, float(entry.get("log_span_days") or 0.0))

        if entry_status != "ok" or raw_wears is None:
            insufficient_items.append(
                UsagePredictionInsufficientItem(
                    clothing_item_id=item_uuid,
                    name=owned_item.name,
                    category=owned_item.category,
                    status="not_enough_data",
                    message=str(entry.get("message") or "Not enough data yet"),
                    observed_logs=observed_logs,
                    log_span_days=log_span_days,
                )
            )
            continue

        if isinstance(raw_wears, bool) or not isinstance(raw_wears, (int, float)):
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Usage prediction inference returned an invalid forecast value.",
            )
        predicted_wears = float(raw_wears)
        if not math.isfinite(predicted_wears) or predicted_wears < 0.0:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Usage prediction inference returned an invalid forecast value.",
            )

        raw_conf = entry.get("confidence_score")
        confidence_score: float | None = None
        if raw_conf is not None and not isinstance(raw_conf, bool) and isinstance(raw_conf, (int, float)):
            conf_float = float(raw_conf)
            if math.isfinite(conf_float):
                confidence_score = round(max(0.0, min(1.0, conf_float)), 4)

        raw_tier = entry.get("utilization_tier")
        utilization_tier = str(raw_tier).strip()[:40] if raw_tier is not None else None

        prediction = UsagePrediction(
            user_id=current_user.id,
            clothing_item_id=item_uuid,
            prediction_horizon_days=30,
            predicted_wears=round(predicted_wears, 4),
            predicted_cost_per_wear=_to_decimal_cpw(entry.get("cpw_inr")),
            utilization_tier=utilization_tier,
            confidence_score=confidence_score,
            factors={
                "mode": resolved_mode,
                "model_source": model_source,
                "observed_logs": observed_logs,
                "log_span_days": log_span_days,
                "observed_window_days": entry.get("observed_window_days"),
                "user_total_logs": entry.get("user_total_logs", user_total_logs),
                "user_span_days": entry.get("user_span_days", user_span_days),
                "is_underused": entry.get("is_underused"),
                "currency": entry.get("currency", "INR"),
                "message": entry.get("message"),
                "guard": guard_meta,
                "requested_mode": payload.mode,
                "fallback_applied": fallback_applied,
            },
            predicted_at=predicted_at,
        )
        db.add(prediction)
        created_records.append(prediction)

    if created_records:
        try:
            db.commit()
        except Exception:
            db.rollback()
            raise
        for rec in created_records:
            db.refresh(rec)

    hydrated = [
        _hydrate_prediction(rec, items_by_id.get(rec.clothing_item_id))
        for rec in created_records
    ]

    if not hydrated:
        detail_msg: str | None = "Insufficient wear history to generate forecasts yet."
    elif fallback_applied:
        detail_msg = "ML bootstrap dataset unavailable; generated forecasts using baseline fallback."
    else:
        detail_msg = None

    return UsagePredictionGenerationResponse(
        status="ok" if hydrated else "insufficient_data",
        detail=detail_msg,
        mode=resolved_mode,
        model_source=model_source,
        user_total_logs=user_total_logs,
        user_span_days=user_span_days,
        forecasted_count=len(hydrated),
        not_enough_data_count=len(insufficient_items),
        predictions=hydrated,
        insufficient_data_items=insufficient_items,
    )


@router.get(
    "",
    response_model=UsagePredictionListResponse,
    summary="List usage predictions",
    description=(
        "Return persisted usage predictions belonging to the authenticated user with "
        "optional filters and pagination."
    ),
)
def list_usage_predictions(
    clothing_item_id: uuid.UUID | None = Query(
        default=None,
        description="Filter predictions for a specific clothing item UUID.",
    ),
    utilization_tier: UsageUtilizationTier | None = Query(
        default=None,
        description="Filter by utilization tier (underused, balanced, frequent).",
    ),
    mode: UsagePredictionMode | None = Query(
        default=None,
        description="Filter by prediction mode (ml or baseline).",
    ),
    min_confidence: float | None = Query(
        default=None,
        ge=0.0,
        le=1.0,
        description="Return predictions with confidence_score greater than or equal to this value.",
    ),
    latest_only: bool = Query(
        default=False,
        description="When true, return only the latest persisted prediction per clothing item.",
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
) -> UsagePredictionListResponse:
    """List the authenticated user's persisted usage predictions ordered newest first."""
    base_filters = [UsagePrediction.user_id == current_user.id]
    if clothing_item_id is not None:
        base_filters.append(UsagePrediction.clothing_item_id == clothing_item_id)
    if mode is not None:
        base_filters.append(UsagePrediction.factors["mode"].as_string() == mode)

    if latest_only:
        ranked_sq = (
            select(
                UsagePrediction.id.label("pred_id"),
                func.row_number()
                .over(
                    partition_by=UsagePrediction.clothing_item_id,
                    order_by=(
                        UsagePrediction.predicted_at.desc(),
                        UsagePrediction.created_at.desc(),
                        UsagePrediction.id.desc(),
                    ),
                )
                .label("rn"),
            )
            .where(*base_filters)
            .subquery()
        )
        base_filters.append(
            UsagePrediction.id.in_(
                select(ranked_sq.c.pred_id).where(ranked_sq.c.rn == 1)
            )
        )

    if utilization_tier is not None:
        base_filters.append(UsagePrediction.utilization_tier == utilization_tier)
    if min_confidence is not None:
        base_filters.append(UsagePrediction.confidence_score >= min_confidence)

    total = db.scalar(select(func.count(UsagePrediction.id)).where(*base_filters)) or 0
    records = list(
        db.scalars(
            select(UsagePrediction)
            .options(selectinload(UsagePrediction.clothing_item))
            .where(*base_filters)
            .order_by(
                UsagePrediction.predicted_at.desc(),
                UsagePrediction.created_at.desc(),
                UsagePrediction.id.desc(),
            )
            .offset(skip)
            .limit(limit)
        ).all()
    )

    return UsagePredictionListResponse(
        total=total,
        skip=skip,
        limit=limit,
        items=[_hydrate_prediction(rec, rec.clothing_item) for rec in records],
    )


@router.get(
    "/{prediction_id}",
    response_model=UsagePredictionDetailRead,
    summary="Get a usage prediction",
    description="Retrieve a single usage prediction owned by the authenticated user.",
    responses={404: {"description": "Usage prediction not found."}},
)
def get_usage_prediction(
    prediction_id: uuid.UUID = FastAPIPath(description="UUID of the usage prediction."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> UsagePredictionDetailRead:
    """Retrieve a single persisted usage prediction owned by the current user."""
    prediction = db.scalar(
        select(UsagePrediction)
        .options(selectinload(UsagePrediction.clothing_item))
        .where(
            UsagePrediction.id == prediction_id,
            UsagePrediction.user_id == current_user.id,
        )
    )
    if prediction is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Usage prediction not found",
        )
    return _hydrate_prediction(prediction, prediction.clothing_item)


@router.delete(
    "/{prediction_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete a usage prediction",
    description="Delete a single usage prediction owned by the authenticated user.",
    responses={404: {"description": "Usage prediction not found."}},
)
def delete_usage_prediction(
    prediction_id: uuid.UUID = FastAPIPath(description="UUID of the usage prediction."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> Response:
    """Delete a single persisted usage prediction owned by the current user."""
    prediction = db.scalar(
        select(UsagePrediction).where(
            UsagePrediction.id == prediction_id,
            UsagePrediction.user_id == current_user.id,
        )
    )
    if prediction is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Usage prediction not found",
        )
    try:
        db.delete(prediction)
        db.commit()
    except Exception:
        db.rollback()
        raise
    return Response(status_code=status.HTTP_204_NO_CONTENT)
