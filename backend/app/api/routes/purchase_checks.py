import logging
import math
import uuid
from collections import defaultdict
from collections.abc import Mapping
from decimal import Decimal, ROUND_HALF_UP
from typing import Any

from fastapi import (
    APIRouter,
    Depends,
    File,
    Form,
    HTTPException,
    Path as FastAPIPath,
    Query,
    Request,
    Response,
    UploadFile,
    status,
)
from fastapi.encoders import jsonable_encoder
from pydantic import ValidationError
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user, get_storage_backend
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.clothing_item_embedding import ClothingItemEmbedding
from app.models.outfit_item import OutfitItem
from app.models.purchase_check import PurchaseCheck
from app.models.user import User
from app.models.wear_log import WearLog
from app.schemas.clothing_item import ClothingItemRead
from app.schemas.purchase_check import (
    PurchaseCheckAnalyzeOptions,
    PurchaseCheckAnalyzeResponse,
    PurchaseCheckDetailRead,
    PurchaseCheckListResponse,
)
from app.services.ml_integration import (
    MLDependencyError,
    MLInferenceError,
    MLServiceDisabledError,
    score_purchase_compatibility,
)
from app.services.storage import (
    ImageStorageBackend,
    validate_image_upload,
)

logger = logging.getLogger(__name__)
from app.services.vision_integration import (
    EMBEDDING_DIMENSION,
    VisionCheckpointError,
    VisionDependencyError,
    VisionInferenceError,
    VisionInvalidImageError,
    VisionServiceDisabledError,
    evaluate_purchase_candidate_image,
)

router = APIRouter(
    prefix="/purchase-checks",
    tags=["purchase-checks"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


def _clean_optional_text(value: str | None) -> str | None:
    if value is None:
        return None
    cleaned = value.strip()
    return cleaned if cleaned else None


def _parse_owned_uuids(
    raw_ids: list[str] | None,
    items_by_id: dict[uuid.UUID, ClothingItem],
) -> list[uuid.UUID]:
    parsed: list[uuid.UUID] = []
    seen: set[uuid.UUID] = set()
    for raw in raw_ids or []:
        try:
            item_uuid = uuid.UUID(str(raw))
        except (ValueError, TypeError):
            continue
        if item_uuid in items_by_id and item_uuid not in seen:
            seen.add(item_uuid)
            parsed.append(item_uuid)
    return parsed


def _hydrate_purchase_checks(
    db: Session,
    *,
    user_id: uuid.UUID,
    checks: list[PurchaseCheck],
    preloaded_items: dict[uuid.UUID, ClothingItem] | None = None,
) -> list[PurchaseCheckDetailRead]:
    if not checks:
        return []

    if preloaded_items is not None:
        items_by_id = preloaded_items
    else:
        referenced_ids: set[uuid.UUID] = set()
        for chk in checks:
            for raw_id in chk.matching_item_ids or []:
                try:
                    referenced_ids.add(uuid.UUID(str(raw_id)))
                except (ValueError, TypeError):
                    continue
        items_by_id = {}
        if referenced_ids:
            owned_items = db.scalars(
                select(ClothingItem).where(
                    ClothingItem.user_id == user_id,
                    ClothingItem.id.in_(referenced_ids),
                )
            ).all()
            items_by_id = {item.id: item for item in owned_items}

    hydrated: list[PurchaseCheckDetailRead] = []
    for chk in checks:
        matched_uuids = _parse_owned_uuids(chk.matching_item_ids, items_by_id)
        detail = PurchaseCheckDetailRead.model_validate(chk)
        detail.matching_items = [
            ClothingItemRead.model_validate(items_by_id[item_uuid])
            for item_uuid in matched_uuids
        ]
        hydrated.append(detail)
    return hydrated


def _get_owned_purchase_check(
    db: Session,
    *,
    check_id: uuid.UUID,
    user_id: uuid.UUID,
) -> PurchaseCheck:
    chk = db.scalar(
        select(PurchaseCheck).where(
            PurchaseCheck.id == check_id,
            PurchaseCheck.user_id == user_id,
        )
    )
    if chk is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Purchase check not found",
        )
    return chk


def _clamp_unit_score(raw_value: Any, *, default: float = 0.0) -> float:
    if isinstance(raw_value, bool) or not isinstance(raw_value, (int, float)):
        return default
    val = float(raw_value)
    if not math.isfinite(val):
        return default
    return round(max(0.0, min(1.0, val)), 4)


@router.post(
    "",
    response_model=PurchaseCheckAnalyzeResponse,
    status_code=status.HTTP_201_CREATED,
    summary="Analyze a prospective clothing purchase",
    description=(
        "Upload a prospective garment image, store it privately, classify category and dominant colors, "
        "check visual redundancy against the user's saved 2048-d wardrobe embeddings, score wardrobe "
        "outfit compatibility, and persist the PurchaseCheck result."
    ),
    responses={
        400: {"description": "Empty file, invalid image signature, or MIME mismatch."},
        413: {"description": "Uploaded file exceeds maximum allowed size."},
        415: {"description": "Unsupported image MIME type."},
        422: {"description": "Invalid purchase metadata options."},
        429: {"description": "Rate limit exceeded."},
        503: {"description": "Vision or ML services are disabled, missing checkpoints/dependencies, or unavailable."},
    },
)
@limiter.limit("20/minute")
async def create_purchase_check(
    request: Request,
    file: UploadFile = File(..., description="Candidate garment image (JPEG, PNG, or WebP)."),
    item_name: str = Form(default="Prospective Item"),
    category: str | None = Form(default=None),
    brand: str | None = Form(default=None),
    price: str | None = Form(default=None),
    occasion: str | None = Form(default="casual"),
    season: str | None = Form(default=None),
    weather_condition: str | None = Form(default=None),
    temperature_c: str | None = Form(default=None),
    similarity_threshold: float = Form(default=0.82),
    color_clusters: int = Form(default=3),
    backbone: str | None = Form(default=None),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> PurchaseCheckAnalyzeResponse:
    """Analyze a prospective purchase image and persist a PurchaseCheck record."""
    try:
        try:
            options = PurchaseCheckAnalyzeOptions(
                item_name=item_name.strip() if item_name else "",
                category=_clean_optional_text(category),
                brand=_clean_optional_text(brand),
                price=_clean_optional_text(price),
                occasion=_clean_optional_text(occasion),
                season=_clean_optional_text(season),
                weather_condition=_clean_optional_text(weather_condition),
                temperature_c=_clean_optional_text(temperature_c),
                similarity_threshold=similarity_threshold,
                color_clusters=color_clusters,
                backbone=_clean_optional_text(backbone),
            )
        except ValidationError as exc:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=jsonable_encoder(exc.errors()),
            ) from exc

        settings = get_settings()
        image_bytes, _mime, extension = await validate_image_upload(
            file,
            max_bytes=settings.MAX_IMAGE_UPLOAD_BYTES,
        )
    finally:
        await file.close()

    if not settings.VISION_ENABLED:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=(
                "Vision features are disabled. Set VISION_ENABLED=true once vision "
                "dependencies and checkpoints are configured."
            ),
        )

    owned_items = list(
        db.scalars(
            select(ClothingItem).where(
                ClothingItem.user_id == current_user.id,
                ClothingItem.is_archived.is_(False),
            )
        ).all()
    )
    items_by_id = {item.id: item for item in owned_items}

    wardrobe_embeddings: dict[str, list[float]] = {}
    if items_by_id:
        model_version = settings.VISION_EMBEDDING_MODEL_VERSION.strip() or "resnet50-imagenet-v1"
        embedding_rows = db.scalars(
            select(ClothingItemEmbedding).where(
                ClothingItemEmbedding.user_id == current_user.id,
                ClothingItemEmbedding.model_version == model_version,
                ClothingItemEmbedding.clothing_item_id.in_(items_by_id.keys()),
            )
        ).all()
        for emb_row in embedding_rows:
            if (
                isinstance(emb_row.embedding, list)
                and len(emb_row.embedding) == EMBEDDING_DIMENSION
            ):
                wardrobe_embeddings[str(emb_row.clothing_item_id)] = emb_row.embedding

    try:
        vision_res = await evaluate_purchase_candidate_image(
            image_bytes,
            wardrobe_embeddings,
            item_name=options.item_name,
            category=options.category,
            brand=options.brand,
            price=options.price,
            backbone=options.backbone,
            similarity_threshold=options.similarity_threshold,
            color_clusters=options.color_clusters,
            settings=settings,
        )
    except VisionInvalidImageError as exc:
        logger.warning("Purchase check uploaded image invalid (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Uploaded image is corrupt or unreadable.",
        ) from exc
    except VisionServiceDisabledError as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=str(exc),
        ) from exc
    except VisionCheckpointError as exc:
        logger.warning("Purchase check vision checkpoint error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision model checkpoint is missing or invalid.",
        ) from exc
    except VisionDependencyError as exc:
        logger.warning("Purchase check vision dependency error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision service dependencies are unavailable.",
        ) from exc
    except VisionInferenceError as exc:
        logger.warning("Purchase check vision inference error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Purchase image analysis is currently unavailable.",
        ) from exc

    vision_pc = vision_res.get("purchase_check")
    classification = vision_res.get("classification")
    colors = vision_res.get("colors")
    if (
        not isinstance(vision_pc, Mapping)
        or not isinstance(classification, Mapping)
        or not isinstance(colors, Mapping)
    ):
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision purchase evaluation returned an invalid payload.",
        )

    raw_category = vision_pc.get("category") or classification.get("category") or "uncertain"
    resolved_category = str(options.category or raw_category)[:60]
    raw_color = vision_pc.get("color") if vision_pc.get("color") is not None else colors.get("primary_color")
    resolved_color = str(raw_color)[:50] if raw_color is not None else None

    raw_matches = vision_res.get("matches")
    sanitized_matches: list[dict[str, Any]] = []
    if isinstance(raw_matches, list):
        for entry in raw_matches:
            if not isinstance(entry, Mapping):
                continue
            try:
                match_uuid = uuid.UUID(str(entry.get("item_id")))
            except (ValueError, TypeError):
                continue
            if match_uuid not in items_by_id:
                continue
            sim_score = _clamp_unit_score(entry.get("similarity"), default=0.0)
            sanitized_matches.append(
                {
                    "item_id": str(match_uuid),
                    "similarity": sim_score,
                    "is_redundant": bool(
                        entry.get("is_redundant", sim_score >= options.similarity_threshold)
                    ),
                }
            )

    matched_uuids = _parse_owned_uuids(
        [
            str(entry["item_id"])
            for entry in sanitized_matches
            if entry["is_redundant"]
        ]
        or [str(x) for x in (vision_pc.get("matching_item_ids") or [])],
        items_by_id,
    )
    matched_id_strings = [str(uid) for uid in matched_uuids]

    check_id = uuid.uuid4()
    redundancy_score = _clamp_unit_score(vision_pc.get("redundancy_score"), default=0.0)
    verdict = "redundant" if matched_id_strings else "unique"

    total_active = len(owned_items)
    compared_count = len(wardrobe_embeddings)
    missing_embeddings_count = max(0, total_active - compared_count)

    compatibility_score: float | None = None
    matching_outfit_count = 0
    top_matching_outfits: list[dict[str, Any]] = []

    if settings.ML_ENABLED:
        wear_logs = list(
            db.scalars(select(WearLog).where(WearLog.user_id == current_user.id)).all()
        )
        outfit_item_rows = db.scalars(
            select(OutfitItem).where(OutfitItem.user_id == current_user.id)
        ).all()
        outfit_items_map: dict[uuid.UUID, list[uuid.UUID]] = defaultdict(list)
        for oi in outfit_item_rows:
            outfit_items_map[oi.outfit_id].append(oi.clothing_item_id)

        candidate_dict = {
            "id": f"purchase_candidate_{check_id}",
            "user_id": str(current_user.id),
            "name": options.item_name,
            "category": resolved_category,
            "color": resolved_color,
            "brand": options.brand,
            "purchase_price": float(options.price) if options.price is not None else 0.0,
            "season": options.season,
            "attributes": {
                "predicted_category": classification.get("predicted_category"),
                "color_palette_names": colors.get("color_palette_names"),
            },
        }

        try:
            compat_res = await score_purchase_compatibility(
                candidate_dict,
                owned_items,
                wear_logs=wear_logs,
                outfit_items=outfit_items_map,
                user=current_user,
                occasion=options.occasion,
                season=options.season,
                weather_condition=options.weather_condition,
                temperature_c=options.temperature_c,
                top_k=3,
                settings=settings,
            )
        except MLServiceDisabledError as exc:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=str(exc),
            ) from exc
        except (MLDependencyError, MLInferenceError) as exc:
            logger.warning(
                "Purchase compatibility scoring error (%s): %s",
                type(exc).__name__,
                exc,
            )
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Purchase compatibility scoring is currently unavailable.",
            ) from exc

        if not isinstance(compat_res, Mapping):
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Purchase compatibility scoring returned an invalid payload.",
            )

        compatibility_score = _clamp_unit_score(compat_res.get("compatibility_score"), default=0.0)
        matching_outfit_count = max(0, int(compat_res.get("matching_outfit_count") or 0))
        raw_top_outfits = compat_res.get("top_matching_outfits")
        top_matching_outfits = (
            [dict(entry) for entry in raw_top_outfits if isinstance(entry, Mapping)]
            if isinstance(raw_top_outfits, list)
            else []
        )

    summary_parts = [
        str(vision_pc.get("analysis_summary") or f"Visual check verdict: {verdict}.").strip()
    ]
    if missing_embeddings_count > 0:
        summary_parts.append(
            f"Compared against {compared_count} of {total_active} active wardrobe item embeddings "
            f"({missing_embeddings_count} item(s) have not been analyzed for embeddings yet)."
        )
    if compatibility_score is not None:
        summary_parts.append(
            f"Outfit compatibility score: {compatibility_score:.4f} across {matching_outfit_count} matching outfit(s)."
        )
    else:
        summary_parts.append("Outfit compatibility scoring skipped (ML features are disabled).")
    analysis_summary = " ".join(summary_parts)

    quantized_price = (
        options.price.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        if options.price is not None
        else None
    )

    saved_image_ref = storage.save_purchase_check_image(
        user_id=current_user.id,
        check_id=check_id,
        data=image_bytes,
        extension=extension,
    )

    purchase_check = PurchaseCheck(
        id=check_id,
        user_id=current_user.id,
        item_name=options.item_name[:150],
        category=resolved_category,
        color=resolved_color,
        brand=options.brand[:100] if options.brand is not None else None,
        price=quantized_price,
        image_url=saved_image_ref,
        verdict=verdict,
        compatibility_score=compatibility_score,
        redundancy_score=redundancy_score,
        analysis_summary=analysis_summary,
        matching_item_ids=matched_id_strings,
    )

    try:
        db.add(purchase_check)
        db.commit()
        db.refresh(purchase_check)
    except Exception:
        db.rollback()
        storage.delete_image(
            saved_image_ref,
            user_id=current_user.id,
            check_id=check_id,
        )
        raise

    hydrated = _hydrate_purchase_checks(
        db,
        user_id=current_user.id,
        checks=[purchase_check],
        preloaded_items=items_by_id,
    )[0]

    return PurchaseCheckAnalyzeResponse(
        **hydrated.model_dump(),
        classification=dict(classification),
        colors=dict(colors),
        top_matching_outfits=top_matching_outfits,
        matching_outfit_count=matching_outfit_count,
        similarity_matches=sanitized_matches,
        compared_embeddings_count=compared_count,
        total_active_wardrobe_items=total_active,
        missing_embeddings_count=missing_embeddings_count,
    )


@router.get(
    "",
    response_model=PurchaseCheckListResponse,
    summary="List purchase checks",
    description="Return persisted purchase evaluations belonging to the authenticated user with optional verdict filtering and pagination.",
)
def list_purchase_checks(
    verdict: str | None = Query(
        default=None,
        description="Filter by verdict (case-insensitive, e.g., unique or redundant).",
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
) -> PurchaseCheckListResponse:
    """List persisted purchase checks for the authenticated user ordered newest first."""
    base_filters = [PurchaseCheck.user_id == current_user.id]
    cleaned_verdict = _clean_optional_text(verdict)
    if cleaned_verdict is not None:
        base_filters.append(func.lower(PurchaseCheck.verdict) == cleaned_verdict.lower())

    total = db.scalar(select(func.count(PurchaseCheck.id)).where(*base_filters)) or 0
    checks = list(
        db.scalars(
            select(PurchaseCheck)
            .where(*base_filters)
            .order_by(PurchaseCheck.created_at.desc(), PurchaseCheck.id.desc())
            .offset(skip)
            .limit(limit)
        ).all()
    )

    return PurchaseCheckListResponse(
        total=total,
        skip=skip,
        limit=limit,
        items=_hydrate_purchase_checks(
            db,
            user_id=current_user.id,
            checks=checks,
        ),
    )


@router.get(
    "/{check_id}",
    response_model=PurchaseCheckDetailRead,
    summary="Get a purchase check",
    description="Retrieve a single persisted purchase check owned by the authenticated user.",
    responses={404: {"description": "Purchase check not found."}},
)
def get_purchase_check(
    check_id: uuid.UUID = FastAPIPath(description="UUID of the purchase check."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> PurchaseCheckDetailRead:
    """Retrieve a single purchase check owned by the current user."""
    chk = _get_owned_purchase_check(db, check_id=check_id, user_id=current_user.id)
    return _hydrate_purchase_checks(
        db,
        user_id=current_user.id,
        checks=[chk],
    )[0]


@router.get(
    "/{check_id}/image",
    summary="Get a purchase check candidate image",
    description="Retrieve the privately stored candidate garment image for an owned purchase check.",
    responses={
        200: {
            "description": "Private candidate garment image bytes.",
            "content": {
                "image/jpeg": {},
                "image/png": {},
                "image/webp": {},
            },
        },
        404: {"description": "Purchase check or stored image not found."},
    },
    response_class=Response,
)
def get_purchase_check_image(
    check_id: uuid.UUID = FastAPIPath(description="UUID of the purchase check."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> Response:
    """Serve the privately stored candidate image for an owned purchase check."""
    chk = _get_owned_purchase_check(db, check_id=check_id, user_id=current_user.id)
    try:
        data, media_type = storage.read_purchase_check_image(
            chk.image_url,
            user_id=current_user.id,
            check_id=chk.id,
        )
    except (FileNotFoundError, ValueError) as exc:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Purchase check image not found",
        ) from exc

    return Response(
        content=data,
        media_type=media_type,
        headers={
            "Cache-Control": "private, no-store",
            "X-Content-Type-Options": "nosniff",
        },
    )


@router.delete(
    "/{check_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete a purchase check",
    description="Delete an owned purchase check and clean up its privately stored candidate image.",
    responses={404: {"description": "Purchase check not found."}},
)
def delete_purchase_check(
    check_id: uuid.UUID = FastAPIPath(description="UUID of the purchase check."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> Response:
    """Delete an owned purchase check and remove its private local image if present."""
    chk = _get_owned_purchase_check(db, check_id=check_id, user_id=current_user.id)
    old_image_ref = chk.image_url

    try:
        db.delete(chk)
        db.commit()
    except Exception:
        db.rollback()
        raise
    storage.delete_image(
        old_image_ref,
        user_id=current_user.id,
        check_id=check_id,
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)
