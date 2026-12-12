import uuid

from fastapi import (
    APIRouter,
    Depends,
    File,
    HTTPException,
    Path as FastAPIPath,
    Query,
    Response,
    UploadFile,
    status,
)
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user
from app.core.config import get_settings
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.user import User
from app.schemas.clothing_item import (
    ClothingItemCreateRequest,
    ClothingItemRead,
    ClothingItemUpdate,
)
from app.services.storage import (
    ImageStorageBackend,
    get_image_storage,
    validate_image_upload,
)

router = APIRouter(
    prefix="/wardrobe",
    tags=["wardrobe"],
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)


def get_storage_backend() -> ImageStorageBackend:
    """Provide the configured image storage backend."""
    return get_image_storage()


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
    db.commit()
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

    db.commit()
    db.refresh(item)

    if "image_url" in updates and old_image_reference and item.image_url != old_image_reference:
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

    db.delete(item)
    db.commit()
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
    },
)
async def upload_wardrobe_item_image(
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
