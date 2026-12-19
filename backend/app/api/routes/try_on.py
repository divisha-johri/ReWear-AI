import uuid
from collections.abc import Mapping

from fastapi import (
    APIRouter,
    Depends,
    File,
    Form,
    HTTPException,
    Request,
    Response,
    UploadFile,
    status,
)
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user, get_storage_backend
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.user import User
from app.schemas.try_on import VirtualTryOnResponse
from app.services.storage import ImageStorageBackend, validate_image_upload
from app.services.try_on_integration import (
    TryOnBadCategoryError,
    TryOnBadImageError,
    TryOnEngineError,
    TryOnExecutionError,
    TryOnServiceDisabledError,
    TryOnTimeoutError,
    generate_try_on_preview,
)

router = APIRouter(
    prefix="/try-on",
    tags=["virtual-try-on"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)

_ALLOWED_OUTPUT_FORMATS = {"PNG", "JPEG", "WEBP"}


def _clean_optional_text(value: str | None) -> str | None:
    if value is None:
        return None
    cleaned = value.strip()
    return cleaned if cleaned else None


def _resolve_item_category(item: ClothingItem) -> str | None:
    raw_cat = (item.category or "").strip()
    if raw_cat and raw_cat.lower() != "uncertain":
        return raw_cat

    attrs = item.attributes if isinstance(item.attributes, Mapping) else {}
    vision = attrs.get("vision_analysis")
    if isinstance(vision, Mapping):
        predicted = str(vision.get("predicted_category") or "").strip()
        if predicted and predicted.lower() != "uncertain":
            return predicted
    return None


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


@router.post(
    "",
    response_model=VirtualTryOnResponse,
    status_code=status.HTTP_200_OK,
    summary="Generate a local Virtual Try-On fitting preview",
    description=(
        "Generate a non-generative local 2D garment fitting preview from an uploaded "
        "person photo and either an owned wardrobe item or a directly uploaded garment "
        "photo. Requires explicit user consent and never permanently stores uploaded photos."
    ),
    responses={
        400: {"description": "Consent missing, ambiguous garment input, or invalid image."},
        404: {"description": "Wardrobe item or stored item image not found."},
        413: {"description": "Uploaded image exceeds maximum file size."},
        415: {"description": "Unsupported image MIME type."},
        422: {"description": "Invalid UUID or unsupported garment category."},
        429: {"description": "Rate limit exceeded."},
        503: {"description": "Local Virtual Try-On engine is disabled or unavailable."},
        504: {"description": "Local Virtual Try-On inference timed out."},
    },
)
@limiter.limit("10/minute")
async def create_virtual_try_on_preview(
    request: Request,
    response: Response,
    person_image: UploadFile = File(..., description="Person photograph (JPEG, PNG, or WebP)."),
    garment_image: UploadFile | None = File(
        default=None,
        description="Direct garment image upload (mutually exclusive with garment_item_id).",
    ),
    garment_item_id: str | None = Form(
        default=None,
        description="Owned wardrobe clothing item UUID (mutually exclusive with garment_image).",
    ),
    garment_category: str | None = Form(
        default=None,
        description="Optional explicit garment category override.",
    ),
    consent: bool = Form(
        default=False,
        description="Explicit user consent to process the uploaded photo.",
    ),
    output_format: str = Form(
        default="PNG",
        description="Desired output image format: PNG, JPEG, or WEBP.",
    ),
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> VirtualTryOnResponse:
    """Run local CPU Virtual Try-On preview strictly in memory with no permanent photo storage."""
    settings = get_settings()
    person_bytes = b""
    garment_bytes = b""

    try:
        if not consent:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=(
                    "Explicit user consent (consent=true) is required to process your photo "
                    "for virtual try-on."
                ),
            )

        cleaned_item_id = _clean_optional_text(garment_item_id)
        has_garment_file = garment_image is not None and (
            bool((garment_image.filename or "").strip())
            or (garment_image.size or 0) > 0
        )

        if cleaned_item_id is not None and has_garment_file:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Provide either garment_item_id or garment_image, not both.",
            )
        if cleaned_item_id is None and not has_garment_file:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Either garment_item_id or garment_image must be provided.",
            )

        fmt_upper = output_format.strip().upper()
        if fmt_upper == "JPG":
            fmt_upper = "JPEG"
        if fmt_upper not in _ALLOWED_OUTPUT_FORMATS:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Unsupported output_format. Allowed values: PNG, JPEG, WEBP.",
            )

        parsed_item_id: uuid.UUID | None = None
        if cleaned_item_id is not None:
            try:
                parsed_item_id = uuid.UUID(cleaned_item_id)
            except ValueError as exc:
                raise HTTPException(
                    status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                    detail="Invalid garment_item_id UUID.",
                ) from exc

        person_bytes, _person_mime, _person_ext = await validate_image_upload(
            person_image,
            max_bytes=settings.MAX_IMAGE_UPLOAD_BYTES,
            strip_metadata=False,
        )

        explicit_category = _clean_optional_text(garment_category)
        if parsed_item_id is not None:
            item = _get_owned_item(db, item_id=parsed_item_id, user_id=current_user.id)
            try:
                garment_bytes, _garment_mime = storage.read_item_image(
                    item.image_url,
                    user_id=current_user.id,
                    item_id=item.id,
                )
            except (FileNotFoundError, ValueError) as exc:
                raise HTTPException(
                    status_code=status.HTTP_404_NOT_FOUND,
                    detail="Clothing item image not found",
                ) from exc
            resolved_category = explicit_category or _resolve_item_category(item)
            garment_source = "wardrobe_item"
        else:
            assert garment_image is not None
            garment_bytes, _garment_mime, _garment_ext = await validate_image_upload(
                garment_image,
                max_bytes=settings.MAX_IMAGE_UPLOAD_BYTES,
                strip_metadata=False,
            )
            resolved_category = explicit_category
            garment_source = "uploaded_image"

        if not settings.TRY_ON_ENABLED:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=(
                    "Virtual Try-On is disabled. Set TRY_ON_ENABLED=true to enable "
                    "local inference."
                ),
            )

        try:
            payload = await generate_try_on_preview(
                person_image_bytes=person_bytes,
                garment_image_bytes=garment_bytes,
                garment_category=resolved_category,
                output_format=fmt_upper,
                settings=settings,
            )
        except TryOnBadImageError as exc:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=str(exc),
            ) from exc
        except TryOnBadCategoryError as exc:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=str(exc),
            ) from exc
        except TryOnTimeoutError as exc:
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail=str(exc),
            ) from exc
        except (
            TryOnServiceDisabledError,
            TryOnEngineError,
            TryOnExecutionError,
        ) as exc:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=str(exc),
            ) from exc

        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"

        return VirtualTryOnResponse(
            image_data_uri=str(payload["image_data_uri"]),
            mime_type=payload["mime_type"],
            engine_name=str(payload["engine_name"]),
            processing_duration_ms=float(payload["processing_duration_ms"]),
            is_generative=bool(payload.get("is_generative", False)),
            width=payload.get("width"),
            height=payload.get("height"),
            warnings=[str(w) for w in (payload.get("warnings") or [])],
            garment_source=garment_source,
            wardrobe_item_id=parsed_item_id,
        )
    finally:
        person_bytes = b""
        garment_bytes = b""
        await person_image.close()
        if garment_image is not None:
            await garment_image.close()
