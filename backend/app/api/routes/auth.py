from fastapi import APIRouter, Depends, HTTPException, Request, Response, status
from sqlalchemy import func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.api.deps import get_current_active_user, get_storage_backend
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.core.security import create_access_token, hash_password, verify_password
from app.db.session import get_db
from app.models.clothing_item import ClothingItem
from app.models.purchase_check import PurchaseCheck
from app.models.user import User
from app.schemas.auth import (
    AccountDeleteRequest,
    ChangePasswordRequest,
    LoginRequest,
    PasswordChangeResponse,
    RegisterRequest,
    TokenResponse,
)
from app.schemas.user import UserProfileUpdate, UserRead
from app.services.storage import ImageStorageBackend

router = APIRouter(prefix="/auth", tags=["auth"])


@router.post(
    "/register",
    response_model=UserRead,
    status_code=status.HTTP_201_CREATED,
    responses={
        409: {"description": "Email is already registered."},
        429: {"description": "Rate limit exceeded."},
    },
)
@limiter.limit("5/minute")
def register_user(
    request: Request,
    payload: RegisterRequest,
    db: Session = Depends(get_db),
) -> User:
    """Register a new user with an Argon2-hashed password."""
    existing_user = db.scalar(select(User).where(func.lower(User.email) == payload.email))
    if existing_user is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email is already registered",
        )

    user = User(
        email=payload.email,
        full_name=payload.full_name,
        password_hash=hash_password(payload.password),
    )
    db.add(user)
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email is already registered",
        ) from exc

    db.refresh(user)
    return user


@router.post(
    "/login",
    response_model=TokenResponse,
    responses={
        401: {"description": "Invalid email or password."},
        403: {"description": "Inactive user account."},
        429: {"description": "Rate limit exceeded."},
    },
)
@limiter.limit("10/minute")
def login_user(
    request: Request,
    payload: LoginRequest,
    db: Session = Depends(get_db),
) -> TokenResponse:
    """Authenticate a user by email and password and return a signed JWT."""
    user = db.scalar(select(User).where(func.lower(User.email) == payload.email))
    if user is None or not user.password_hash or not verify_password(payload.password, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Inactive user account",
        )

    settings = get_settings()
    access_token = create_access_token(
        user.id,
        token_version=user.token_version,
        settings=settings,
    )
    return TokenResponse(
        access_token=access_token,
        token_type="bearer",
        expires_in=settings.ACCESS_TOKEN_EXPIRE_MINUTES * 60,
    )


@router.get(
    "/me",
    response_model=UserRead,
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
    },
)
def read_current_user(
    current_user: User = Depends(get_current_active_user),
) -> User:
    """Return the currently authenticated user's public profile."""
    return current_user


@router.patch(
    "/me",
    response_model=UserRead,
    summary="Update current user profile",
    description="Partially update the currently authenticated user's profile information.",
    responses={
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
        409: {"description": "Email is already registered."},
    },
)
def update_current_user(
    payload: UserProfileUpdate,
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> User:
    """Partially update the currently authenticated active user's profile."""
    updates = payload.model_dump(exclude_unset=True)

    if "email" in updates:
        new_email = updates["email"]
        existing_user = db.scalar(
            select(User).where(
                func.lower(User.email) == new_email,
                User.id != current_user.id,
            )
        )
        if existing_user is not None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Email is already registered",
            )

    gender_provided = "gender_preference" in updates
    gender_pref = updates.pop("gender_preference", None)
    existing_prefs_raw = (
        dict(current_user.style_preferences)
        if isinstance(current_user.style_preferences, dict)
        else None
    )
    existing_gender: str | None = None
    if existing_prefs_raw is not None:
        raw_existing_gender = (
            existing_prefs_raw.get("gender_preference")
            or existing_prefs_raw.get("gender")
        )
        if isinstance(raw_existing_gender, str) and raw_existing_gender.strip():
            normalized_existing = raw_existing_gender.strip().lower()
            existing_gender = (
                "unisex"
                if normalized_existing == "prefer_not_to_say"
                else normalized_existing
            )

    if "style_preferences" in updates:
        raw_prefs = updates["style_preferences"]
        if raw_prefs is None:
            if gender_provided:
                updates["style_preferences"] = (
                    {"gender_preference": gender_pref}
                    if gender_pref is not None
                    else None
                )
            elif existing_gender is not None:
                updates["style_preferences"] = {"gender_preference": existing_gender}
            else:
                updates["style_preferences"] = None
        else:
            merged_prefs = dict(raw_prefs) if isinstance(raw_prefs, dict) else {}
            if gender_provided:
                if gender_pref is not None:
                    merged_prefs["gender_preference"] = gender_pref
                    merged_prefs.pop("gender", None)
                else:
                    merged_prefs.pop("gender_preference", None)
                    merged_prefs.pop("gender", None)
            elif (
                "gender_preference" not in merged_prefs
                and "gender" not in merged_prefs
                and existing_gender is not None
            ):
                merged_prefs["gender_preference"] = existing_gender
            updates["style_preferences"] = merged_prefs
    elif gender_provided:
        if gender_pref is not None:
            next_prefs = dict(existing_prefs_raw) if existing_prefs_raw is not None else {}
            next_prefs["gender_preference"] = gender_pref
            next_prefs.pop("gender", None)
            updates["style_preferences"] = next_prefs
        elif existing_prefs_raw is not None:
            next_prefs = dict(existing_prefs_raw)
            next_prefs.pop("gender_preference", None)
            next_prefs.pop("gender", None)
            updates["style_preferences"] = next_prefs if next_prefs else None

    for field, value in updates.items():
        setattr(current_user, field, value)

    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Email is already registered",
        ) from exc

    db.refresh(current_user)
    return current_user


@router.post(
    "/change-password",
    response_model=PasswordChangeResponse,
    summary="Change current user password",
    description="Verify the current password and update it to a new Argon2-hashed password.",
    responses={
        400: {"description": "Current password is incorrect or new password matches current password."},
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
        429: {"description": "Rate limit exceeded."},
    },
)
@limiter.limit("5/minute")
def change_password(
    request: Request,
    payload: ChangePasswordRequest,
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
) -> PasswordChangeResponse:
    """Change the authenticated user's password after verifying their current password."""
    if not current_user.password_hash or not verify_password(
        payload.current_password,
        current_user.password_hash,
    ):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Current password is incorrect",
        )

    if verify_password(payload.new_password, current_user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="New password must be different from the current password",
        )

    current_user.password_hash = hash_password(payload.new_password)
    current_user.token_version = current_user.token_version + 1
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise
    db.refresh(current_user)
    return PasswordChangeResponse(message="Password updated successfully")


@router.delete(
    "/me",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete current user account",
    description=(
        "Permanently delete the authenticated user's account, cascade-delete all dependent "
        "records, and remove privately stored wardrobe and purchase-check images."
    ),
    responses={
        400: {"description": "Password confirmation failed."},
        401: {"description": "Authentication required or invalid/expired token."},
        403: {"description": "Authenticated user account is inactive."},
        429: {"description": "Rate limit exceeded."},
    },
)
@limiter.limit("5/minute")
def delete_current_user(
    request: Request,
    payload: AccountDeleteRequest,
    current_user: User = Depends(get_current_active_user),
    db: Session = Depends(get_db),
    storage: ImageStorageBackend = Depends(get_storage_backend),
) -> Response:
    """Delete the authenticated user's account, dependent DB records, and private images."""
    if not current_user.password_hash or not verify_password(
        payload.password,
        current_user.password_hash,
    ):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Current password is incorrect",
        )

    item_refs = [
        (item_id, image_url)
        for item_id, image_url in db.execute(
            select(ClothingItem.id, ClothingItem.image_url).where(
                ClothingItem.user_id == current_user.id,
                ClothingItem.image_url.is_not(None),
            )
        ).all()
    ]
    purchase_check_refs = [
        (check_id, image_url)
        for check_id, image_url in db.execute(
            select(PurchaseCheck.id, PurchaseCheck.image_url).where(
                PurchaseCheck.user_id == current_user.id,
                PurchaseCheck.image_url.is_not(None),
            )
        ).all()
    ]

    user_id = current_user.id
    try:
        db.delete(current_user)
        db.commit()
    except Exception:
        db.rollback()
        raise

    storage.delete_user_images(
        user_id=user_id,
        item_references=item_refs,
        purchase_check_references=purchase_check_refs,
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)
