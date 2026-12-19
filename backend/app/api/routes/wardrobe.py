import logging
import uuid

from fastapi import (
    APIRouter,
    Body,
    Depends,
    File,
    HTTPException,
    Path as FastAPIPath,
    Query,
    Request,
    Response,
    UploadFile,
    status,
)
from pydantic import ValidationError
from sqlalchemy import delete, func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user, get_storage_backend
from app.core.config import Settings, get_settings
from app.core.rate_limit import limiter
from app.db.base import utc_now
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.clothing_item_embedding import ClothingItemEmbedding
from app.models.outfit_item import OutfitItem
from app.models.user import User
from app.models.wear_log import WearLog
from app.schemas.clothing_item import (
    ClothingItemCreateRequest,
    ClothingItemRead,
    ClothingItemUpdate,
)
from app.schemas.vision import (
    ClothingItemEmbeddingRead,
    ClothingItemEmbeddingStatusResponse,
    VisionBackbone,
    VisionTopPrediction,
    WardrobeImageAnalysisResponse,
    WardrobeImageAnalyzeRequest,
    WardrobePreviewAnalysisResponse,
)
from app.services.storage import (
    ImageStorageBackend,
    validate_image_upload,
)
from app.services.wear_tracking import _supports_row_locking
from app.services.vision_integration import (
    EMBEDDING_DIMENSION,
    VisionCheckpointError,
    VisionDependencyError,
    VisionInferenceError,
    VisionInvalidImageError,
    VisionServiceDisabledError,
    analyze_wardrobe_item_image,
)

logger = logging.getLogger(__name__)
from app.services.wear_tracking import sync_clothing_items_wear_stats

router = APIRouter(
    prefix="/wardrobe",
    tags=["wardrobe"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


def _get_owned_item(
    db: Session,
    *,
    item_id: uuid.UUID,
    user_id: uuid.UUID,
) -> ClothingItem:
    item = db.scalar(
        select(ClothingItem).where(
            ClothingItem.id == item_id,
            ClothingItem.user_id == user_id,
        )
    )
    if item is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Clothing item not found",
        )
    return item


def _delete_stale_embeddings(
    db: Session,
    *,
    item_id: uuid.UUID,
    user_id: uuid.UUID,
) -> None:
    db.execute(
        delete(ClothingItemEmbedding).where(
            ClothingItemEmbedding.clothing_item_id == item_id,
            ClothingItemEmbedding.user_id == user_id,
        )
    )


def _clear_stale_vision_state(db: Session, *, item: ClothingItem) -> None:
    """Remove persisted embeddings and cached vision_analysis when an item's image changes."""
    _delete_stale_embeddings(db, item_id=item.id, user_id=item.user_id)
    if isinstance(item.attributes, dict) and "vision_analysis" in item.attributes:
        updated_attrs = dict(item.attributes)
        updated_attrs.pop("vision_analysis", None)
        item.attributes = updated_attrs or None


def _configured_embedding_model_version(settings: Settings) -> str:
    return settings.VISION_EMBEDDING_MODEL_VERSION.strip() or "resnet50-imagenet-v1"


@router.post(
    "/items",
    response_model=ClothingItemRead,
    status_code=status.HTTP_201_CREATED,
    summary="Create a wardrobe item",
    description="Add a new clothing item to the authenticated user's wardrobe.",
)
def create_wardrobe_item(
    payload: ClothingItemCreateRequest,
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> ClothingItem:
    """Create a clothing item owned by the currently authenticated user."""
    item = ClothingItem(
        user_id=current_user.id,
        **payload.model_dump(),
    )
    db.add(item)
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    db.refresh(item)
    return item


@router.get(
    "/items",
    response_model=list[ClothingItemRead],
    summary="List wardrobe items",
    description=(
        "Return clothing items owned by the authenticated user, with optional "
        "case-insensitive filtering by category, color/colour, and season."
    ),
)
def list_wardrobe_items(
    category: str | None = Query(
        default=None,
        description="Filter by clothing category (case-insensitive).",
    ),
    color: str | None = Query(
        default=None,
        description="Filter by item color (case-insensitive).",
    ),
    colour: str | None = Query(
        default=None,
        description="Alias for the color query filter (case-insensitive).",
    ),
    season: str | None = Query(
        default=None,
        description="Filter by season (case-insensitive).",
    ),
    include_archived: bool = Query(
        default=False,
        description="Include archived clothing items when true.",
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
) -> list[ClothingItem]:
    """List the authenticated user's clothing items with optional attribute filters."""
    stmt = select(ClothingItem).where(ClothingItem.user_id == current_user.id)

    if not include_archived:
        stmt = stmt.where(ClothingItem.is_archived.is_(False))

    if category and category.strip():
        stmt = stmt.where(func.lower(ClothingItem.category) == category.strip().lower())

    effective_color = color if (color and color.strip()) else colour
    if effective_color and effective_color.strip():
        stmt = stmt.where(func.lower(ClothingItem.color) == effective_color.strip().lower())

    if season and season.strip():
        stmt = stmt.where(func.lower(ClothingItem.season) == season.strip().lower())

    stmt = (
        stmt.order_by(ClothingItem.created_at.desc(), ClothingItem.id.desc())
        .offset(skip)
        .limit(limit)
    )
    return list(db.scalars(stmt).all())


@router.get(
    "/items/{item_id}",
    response_model=ClothingItemRead,
    summary="Get a wardrobe item",
    description="Retrieve a single clothing item owned by the authenticated user.",
    responses={404: {"description": "Clothing item not found."}},
)
def get_wardrobe_item(
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> ClothingItem:
    """Retrieve a clothing item belonging to the authenticated user."""
    return _get_owned_item(db, item_id=item_id, user_id=current_user.id)


@router.patch(
    "/items/{item_id}",
    response_model=ClothingItemRead,
    summary="Update a wardrobe item",
    description="Partially update attributes of a clothing item owned by the authenticated user.",
    responses={404: {"description": "Clothing item not found."}},
)
def update_wardrobe_item(
    payload: ClothingItemUpdate,
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> ClothingItem:
    """Partially update a clothing item owned by the authenticated user."""
    item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
    old_image_reference = item.image_url
    updates = payload.model_dump(exclude_unset=True)
    for field, value in updates.items():
        setattr(item, field, value)

    image_changed = "image_url" in updates and item.image_url != old_image_reference
    if image_changed:
        _clear_stale_vision_state(db, item=item)
    elif ("category" in updates or "color" in updates) and isinstance(item.attributes, dict):
        if isinstance(item.attributes.get("vision_analysis"), dict):
            updated_attrs = dict(item.attributes)
            vision_meta = dict(updated_attrs["vision_analysis"])
            if "category" in updates and item.category:
                vision_meta["category"] = item.category
                vision_meta["is_uncertain"] = item.category.strip().lower() == "uncertain"
            if "color" in updates and item.color is not None:
                vision_meta["color"] = item.color
            vision_meta["user_corrected"] = True
            updated_attrs["vision_analysis"] = vision_meta
            item.attributes = updated_attrs

    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    db.refresh(item)

    if image_changed and old_image_reference:
        storage.delete_image(
            old_image_reference,
            user_id=current_user.id,
            item_id=item.id,
        )

    return item


@router.delete(
    "/items/{item_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete a wardrobe item",
    description="Delete a clothing item owned by the authenticated user and clean up any stored local image.",
    responses={404: {"description": "Clothing item not found."}},
)
def delete_wardrobe_item(
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> Response:
    """Delete a clothing item belonging to the authenticated user."""
    item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
    old_image_reference = item.image_url

    linked_outfit_ids = list(
        db.scalars(
            select(WearLog.outfit_id)
            .where(
                WearLog.user_id == current_user.id,
                WearLog.clothing_item_id == item.id,
                WearLog.outfit_id.is_not(None),
            )
            .distinct()
        ).all()
    )
    sibling_item_ids: set[uuid.UUID] = set()
    if linked_outfit_ids:
        sibling_item_ids.update(
            db.scalars(
                select(OutfitItem.clothing_item_id).where(
                    OutfitItem.user_id == current_user.id,
                    OutfitItem.outfit_id.in_(linked_outfit_ids),
                    OutfitItem.clothing_item_id != item.id,
                )
            ).all()
        )

    db.delete(item)
    db.flush()
    if sibling_item_ids:
        sync_clothing_items_wear_stats(
            db,
            user_id=current_user.id,
            item_ids=sibling_item_ids,
        )
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    storage.delete_image(
        old_image_reference,
        user_id=current_user.id,
        item_id=item.id,
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/items/{item_id}/image",
    response_model=ClothingItemRead,
    summary="Upload a clothing item image",
    description=(
        "Upload and validate a JPEG, PNG, or WebP image for an owned clothing item, "
        "storing it privately under a server-generated filename and cleaning up any prior managed image."
    ),
    responses={
        400: {"description": "Empty file, invalid image signature, or MIME mismatch."},
        404: {"description": "Clothing item not found."},
        413: {"description": "Uploaded file exceeds maximum allowed size."},
        415: {"description": "Unsupported image MIME type."},
        429: {"description": "Rate limit exceeded."},
    },
)
@limiter.limit("30/minute")
async def upload_wardrobe_item_image(
    request: Request,
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    file: UploadFile = File(..., description="Image file (JPEG, PNG, or WebP)."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> ClothingItem:
    """Validate and privately store an uploaded image for an owned clothing item."""
    try:
        item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
        settings = get_settings()
        data, _mime, extension = await validate_image_upload(
            file,
            max_bytes=settings.MAX_IMAGE_UPLOAD_BYTES,
        )
    finally:
        await file.close()

    old_image_reference = item.image_url
    new_image_reference = storage.save_item_image(
        user_id=current_user.id,
        item_id=item.id,
        data=data,
        extension=extension,
    )

    try:
        item.image_url = new_image_reference
        if old_image_reference != new_image_reference:
            _clear_stale_vision_state(db, item=item)
        db.commit()
    except Exception:
        db.rollback()
        storage.delete_image(
            new_image_reference,
            user_id=current_user.id,
            item_id=item.id,
        )
        raise

    if old_image_reference and old_image_reference != new_image_reference:
        storage.delete_image(
            old_image_reference,
            user_id=current_user.id,
            item_id=item.id,
        )

    db.refresh(item)
    return item


@router.get(
    "/items/{item_id}/image",
    summary="Get a clothing item image",
    description=(
        "Retrieve the privately stored image for an owned clothing item "
        "with its verified image media type."
    ),
    responses={
        200: {
            "description": "Private clothing item image bytes.",
            "content": {
                "image/jpeg": {},
                "image/png": {},
                "image/webp": {},
            },
        },
        404: {"description": "Clothing item or stored image not found."},
    },
    response_class=Response,
)
def get_wardrobe_item_image(
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> Response:
    """Serve a privately stored image belonging to the authenticated user's clothing item."""
    item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
    try:
        data, media_type = storage.read_item_image(
            item.image_url,
            user_id=current_user.id,
            item_id=item.id,
        )
    except (FileNotFoundError, ValueError) as exc:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Clothing item image not found",
        ) from exc

    return Response(
        content=data,
        media_type=media_type,
        headers={
            "Cache-Control": "private, no-store",
            "X-Content-Type-Options": "nosniff",
        },
    )


@router.get(
    "/items/{item_id}/embedding",
    response_model=ClothingItemEmbeddingStatusResponse,
    summary="Get clothing item embedding status",
    description=(
        "Check whether a visual embedding exists for an owned clothing item under the "
        "configured VISION_EMBEDDING_MODEL_VERSION and return metadata without the vector."
    ),
    responses={
        404: {"description": "Clothing item not found."},
    },
)
def get_wardrobe_item_embedding_status(
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> ClothingItemEmbeddingStatusResponse:
    """Return whether a persisted embedding exists for an owned clothing item."""
    item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
    model_version = _configured_embedding_model_version(get_settings())
    row = db.execute(
        select(
            ClothingItemEmbedding.model_version,
            ClothingItemEmbedding.embedding_dim,
            ClothingItemEmbedding.extracted_at,
        ).where(
            ClothingItemEmbedding.clothing_item_id == item.id,
            ClothingItemEmbedding.user_id == current_user.id,
            ClothingItemEmbedding.model_version == model_version,
        )
    ).first()

    if row is None:
        return ClothingItemEmbeddingStatusResponse(
            item_id=item.id,
            exists=False,
            model_version=model_version,
            embedding_dim=None,
            extracted_at=None,
        )

    return ClothingItemEmbeddingStatusResponse(
        item_id=item.id,
        exists=True,
        model_version=row.model_version,
        embedding_dim=row.embedding_dim,
        extracted_at=row.extracted_at,
    )


@router.post(
    "/analyze-preview",
    response_model=WardrobePreviewAnalysisResponse,
    summary="Preview category and multi-color extraction for an uploaded garment photo",
    description=(
        "Run garment classification and OpenCV dominant multi-color extraction on an uploaded "
        "JPEG, PNG, or WebP image before creating or updating a wardrobe item."
    ),
    responses={
        400: {"description": "Empty file, invalid image signature, or MIME mismatch."},
        413: {"description": "Uploaded file exceeds maximum allowed size."},
        415: {"description": "Unsupported image MIME type."},
        429: {"description": "Rate limit exceeded."},
        503: {"description": "Vision analysis is disabled, missing checkpoints, or unavailable."},
    },
)
@limiter.limit("30/minute")
async def analyze_wardrobe_upload_preview(
    request: Request,
    file: UploadFile = File(..., description="Image file (JPEG, PNG, or WebP)."),
    color_clusters: int = Query(default=3, ge=1, le=5),
    backbone: VisionBackbone | None = Query(default=None),
    current_user: User = Depends(get_current_active_user),
) -> WardrobePreviewAnalysisResponse:
    """Extract garment category and multi-color palette directly from an uploaded image."""
    del current_user
    settings = get_settings()
    try:
        data, _mime, _ext = await validate_image_upload(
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

    try:
        analysis = await analyze_wardrobe_item_image(
            data,
            backbone=backbone,
            include_embedding=False,
            color_clusters=color_clusters,
            settings=settings,
        )
    except VisionInvalidImageError as exc:
        logger.warning("Wardrobe preview uploaded image invalid (%s): %s", type(exc).__name__, exc)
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
        logger.warning("Wardrobe preview vision checkpoint error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision model checkpoint is missing or invalid.",
        ) from exc
    except VisionDependencyError as exc:
        logger.warning("Wardrobe preview vision dependency error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision service dependencies are unavailable.",
        ) from exc
    except VisionInferenceError as exc:
        logger.warning("Wardrobe preview vision inference error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision analysis is currently unavailable.",
        ) from exc

    classification_details = analysis.get("classification_details")
    if not isinstance(classification_details, dict):
        classification_details = {}
    raw_top_preds = classification_details.get("top_predictions") or []
    try:
        top_predictions = [
            VisionTopPrediction.model_validate(entry)
            for entry in raw_top_preds
            if isinstance(entry, dict)
        ]
        category = str(analysis["category"])
        predicted_category = str(analysis.get("predicted_category") or category)
        return WardrobePreviewAnalysisResponse(
            category=category,
            predicted_category=predicted_category,
            confidence=float(analysis["confidence"]),
            is_uncertain=bool(analysis["is_uncertain"]),
            backbone=str(
                classification_details.get("backbone")
                or backbone
                or settings.VISION_BACKBONE
            ),
            has_trained_head=bool(classification_details.get("has_trained_head", False)),
            top_predictions=top_predictions,
            color=str(analysis["color"])[:50] if analysis.get("color") is not None else None,
            color_palette_names=[
                str(name) for name in (analysis.get("color_palette_names") or [])
            ],
            dominant_hex_codes=[
                str(code) for code in (analysis.get("dominant_hex_codes") or [])
            ],
        )
    except (KeyError, TypeError, ValueError, ValidationError) as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision analysis returned an invalid payload.",
        ) from exc


@router.post(
    "/items/{item_id}/analyze",
    response_model=WardrobeImageAnalysisResponse,
    summary="Analyze a clothing item's stored image",
    description=(
        "Run lazy-loaded garment classification, dominant color extraction, and 2048-d "
        "visual embedding extraction on an owned clothing item's privately stored image."
    ),
    responses={
        400: {"description": "Stored image is corrupt or unreadable."},
        404: {"description": "Clothing item or privately stored image not found."},
        422: {"description": "Invalid analysis request options."},
        429: {"description": "Rate limit exceeded."},
        503: {"description": "Vision analysis is disabled, missing checkpoints/dependencies, or unavailable."},
    },
)
@limiter.limit("20/minute")
async def analyze_wardrobe_item_stored_image(
    request: Request,
    item_id: uuid.UUID = FastAPIPath(description="UUID of the clothing item."),
    payload: WardrobeImageAnalyzeRequest = Body(default_factory=WardrobeImageAnalyzeRequest),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> WardrobeImageAnalysisResponse:
    """Analyze an owned clothing item's privately stored image and persist its embedding."""
    item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
    settings = get_settings()
    if not settings.VISION_ENABLED:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=(
                "Vision features are disabled. Set VISION_ENABLED=true once vision "
                "dependencies and checkpoints are configured."
            ),
        )

    try:
        image_bytes, _media_type = storage.read_item_image(
            item.image_url,
            user_id=current_user.id,
            item_id=item.id,
            allow_remote=True,
            max_bytes=settings.MAX_IMAGE_UPLOAD_BYTES,
        )
    except (FileNotFoundError, ValueError) as exc:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Clothing item image not found",
        ) from exc

    try:
        analysis = await analyze_wardrobe_item_image(
            image_bytes,
            backbone=payload.backbone,
            include_embedding=payload.include_embedding,
            color_clusters=payload.color_clusters,
            settings=settings,
        )
    except VisionInvalidImageError as exc:
        logger.warning("Wardrobe stored image invalid (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Stored clothing item image is corrupt or unreadable.",
        ) from exc
    except VisionServiceDisabledError as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail=str(exc),
        ) from exc
    except VisionCheckpointError as exc:
        logger.warning("Wardrobe analyze vision checkpoint error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision model checkpoint is missing or invalid.",
        ) from exc
    except VisionDependencyError as exc:
        logger.warning("Wardrobe analyze vision dependency error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision service dependencies are unavailable.",
        ) from exc
    except VisionInferenceError as exc:
        logger.warning("Wardrobe analyze vision inference error (%s): %s", type(exc).__name__, exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision analysis is currently unavailable.",
        ) from exc

    classification_details = analysis.get("classification_details")
    if not isinstance(classification_details, dict):
        classification_details = {}

    raw_top_preds = classification_details.get("top_predictions") or []
    try:
        top_predictions = [
            VisionTopPrediction.model_validate(entry)
            for entry in raw_top_preds
            if isinstance(entry, dict)
        ]
        backbone_name = str(
            classification_details.get("backbone")
            or payload.backbone
            or settings.VISION_BACKBONE
        )
        has_trained_head = bool(classification_details.get("has_trained_head", False))
        category = str(analysis["category"])
        predicted_category = str(analysis.get("predicted_category") or category)
        confidence = float(analysis["confidence"])
        is_uncertain = bool(analysis["is_uncertain"])
        primary_color = (
            str(analysis["color"])[:50] if analysis.get("color") is not None else None
        )
        palette_names = [
            str(name) for name in (analysis.get("color_palette_names") or [])
        ]
        hex_codes = [
            str(code) for code in (analysis.get("dominant_hex_codes") or [])
        ]
        preview_response = WardrobeImageAnalysisResponse(
            item_id=item.id,
            category=category,
            predicted_category=predicted_category,
            confidence=confidence,
            is_uncertain=is_uncertain,
            backbone=backbone_name,
            has_trained_head=has_trained_head,
            top_predictions=top_predictions,
            color=primary_color,
            color_palette_names=palette_names,
            dominant_hex_codes=hex_codes,
            applied=False,
            embedding_persisted=False,
            embedding_record=None,
            item=ClothingItemRead.model_validate(item),
        )
    except (KeyError, TypeError, ValueError, ValidationError) as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Vision analysis returned an invalid payload.",
        ) from exc

    def _apply_vision_suggestions(target_item: ClothingItem) -> None:
        if not preview_response.is_uncertain and preview_response.category != "uncertain":
            target_item.category = preview_response.category[:60]
        if preview_response.color:
            target_item.color = preview_response.color[:50]
        existing_attrs = dict(target_item.attributes) if isinstance(target_item.attributes, dict) else {}
        existing_attrs["vision_analysis"] = {
            "category": preview_response.category,
            "predicted_category": preview_response.predicted_category,
            "confidence": preview_response.confidence,
            "is_uncertain": preview_response.is_uncertain,
            "backbone": preview_response.backbone,
            "color_palette_names": preview_response.color_palette_names,
            "dominant_hex_codes": preview_response.dominant_hex_codes,
        }
        target_item.attributes = existing_attrs

    def _query_embedding_record(model_version: str) -> ClothingItemEmbedding | None:
        stmt = (
            select(ClothingItemEmbedding)
            .where(
                ClothingItemEmbedding.clothing_item_id == item.id,
                ClothingItemEmbedding.user_id == current_user.id,
                ClothingItemEmbedding.model_version == model_version,
            )
            .execution_options(populate_existing=True)
        )
        if _supports_row_locking(db):
            stmt = stmt.with_for_update()
        return db.scalar(stmt)

    embedding_record: ClothingItemEmbedding | None = None
    embedding_vector = analysis.get("embedding") if payload.include_embedding else None
    has_embedding = payload.include_embedding and isinstance(embedding_vector, list)
    model_version = _configured_embedding_model_version(settings) if has_embedding else ""
    now_dt = utc_now() if has_embedding else None

    if has_embedding:
        assert isinstance(embedding_vector, list) and now_dt is not None
        embedding_record = _query_embedding_record(model_version)
        if embedding_record is None:
            embedding_record = ClothingItemEmbedding(
                user_id=current_user.id,
                clothing_item_id=item.id,
                model_name="resnet50",
                model_version=model_version,
                embedding_dim=EMBEDDING_DIMENSION,
                embedding=embedding_vector,
                source_image_ref=item.image_url,
                extracted_at=now_dt,
            )
            db.add(embedding_record)
        else:
            embedding_record.model_name = "resnet50"
            embedding_record.embedding_dim = EMBEDDING_DIMENSION
            embedding_record.embedding = embedding_vector
            embedding_record.source_image_ref = item.image_url
            embedding_record.extracted_at = now_dt

    applied = False
    if payload.apply_suggestions:
        _apply_vision_suggestions(item)
        applied = True

    if embedding_record is not None or applied:
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            if not has_embedding:
                raise
            assert isinstance(embedding_vector, list) and now_dt is not None
            item = _get_owned_item(db, item_id=item_id, user_id=current_user.id)
            embedding_record = _query_embedding_record(model_version)
            if embedding_record is None:
                raise
            embedding_record.model_name = "resnet50"
            embedding_record.embedding_dim = EMBEDDING_DIMENSION
            embedding_record.embedding = embedding_vector
            embedding_record.source_image_ref = item.image_url
            embedding_record.extracted_at = now_dt
            if payload.apply_suggestions:
                _apply_vision_suggestions(item)
            try:
                db.commit()
            except Exception:
                db.rollback()
                raise
        except Exception:
            db.rollback()
            raise
        if embedding_record is not None:
            db.refresh(embedding_record)
        db.refresh(item)

    return WardrobeImageAnalysisResponse(
        item_id=item.id,
        category=preview_response.category,
        predicted_category=preview_response.predicted_category,
        confidence=preview_response.confidence,
        is_uncertain=preview_response.is_uncertain,
        backbone=preview_response.backbone,
        has_trained_head=preview_response.has_trained_head,
        top_predictions=preview_response.top_predictions,
        color=preview_response.color,
        color_palette_names=preview_response.color_palette_names,
        dominant_hex_codes=preview_response.dominant_hex_codes,
        applied=applied,
        embedding_persisted=embedding_record is not None,
        embedding_record=(
            ClothingItemEmbeddingRead.model_validate(embedding_record)
            if embedding_record is not None
            else None
        ),
        item=ClothingItemRead.model_validate(item),
    )
