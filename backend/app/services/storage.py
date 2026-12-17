from __future__ import annotations

import ipaddress
import logging
import shutil
import socket
import uuid
from abc import ABC, abstractmethod
from collections.abc import Iterable
from pathlib import Path
from urllib.parse import urlsplit

import httpx2
from fastapi import HTTPException, UploadFile, status

from app.core.config import Settings, get_settings

logger = logging.getLogger(__name__)

ALLOWED_IMAGE_MIME_TYPES: dict[str, str] = {
    "image/jpeg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
}

_BACKEND_ROOT = Path(__file__).resolve().parents[2]
_LOCAL_SCHEME = "local://"


def detect_image_format(data: bytes) -> tuple[str, str] | None:
    """Detect image MIME type and canonical extension from magic bytes."""
    if data.startswith(b"\xff\xd8\xff"):
        return ("image/jpeg", ".jpg")
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ("image/png", ".png")
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ("image/webp", ".webp")
    return None


async def validate_image_upload(
    file: UploadFile,
    *,
    max_bytes: int,
) -> tuple[bytes, str, str]:
    """Validate uploaded image MIME type, size limit, and magic-byte format."""
    declared_mime = (file.content_type or "").split(";")[0].strip().lower()
    if declared_mime not in ALLOWED_IMAGE_MIME_TYPES:
        raise HTTPException(
            status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
            detail="Unsupported image MIME type. Allowed types: image/jpeg, image/png, image/webp.",
        )

    data = await file.read(max_bytes + 1)
    if not data:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Uploaded image file is empty.",
        )
    if len(data) > max_bytes:
        raise HTTPException(
            status_code=status.HTTP_413_CONTENT_TOO_LARGE,
            detail=f"Image file exceeds maximum allowed size of {max_bytes} bytes.",
        )

    detected = detect_image_format(data)
    if detected is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="File content is not a valid JPEG, PNG, or WebP image.",
        )

    detected_mime, canonical_ext = detected
    if detected_mime != declared_mime:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Image file signature does not match the declared MIME type.",
        )

    return data, detected_mime, canonical_ext


class ImageStorageBackend(ABC):
    """Abstract storage interface so local storage can be swapped for cloud object storage."""

    @abstractmethod
    def save_item_image(
        self,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
        data: bytes,
        extension: str,
    ) -> str:
        """Persist image bytes and return a stored database reference."""

    @abstractmethod
    def delete_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID | None = None,
        item_id: uuid.UUID | None = None,
        check_id: uuid.UUID | None = None,
    ) -> None:
        """Safely delete a previously stored image reference if managed by this backend."""

    @abstractmethod
    def read_item_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
        allow_remote: bool = False,
        max_bytes: int = 5 * 1024 * 1024,
    ) -> tuple[bytes, str]:
        """Safely load image bytes and media type for an owned item image reference."""

    @abstractmethod
    def save_purchase_check_image(
        self,
        *,
        user_id: uuid.UUID,
        check_id: uuid.UUID,
        data: bytes,
        extension: str,
    ) -> str:
        """Persist a prospective purchase image privately and return its reference."""

    @abstractmethod
    def read_purchase_check_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID,
        check_id: uuid.UUID,
    ) -> tuple[bytes, str]:
        """Safely load image bytes and media type for an owned purchase check image."""

    @abstractmethod
    def delete_user_images(
        self,
        *,
        user_id: uuid.UUID,
        item_references: Iterable[tuple[uuid.UUID, str | None]] = (),
        purchase_check_references: Iterable[tuple[uuid.UUID, str | None]] = (),
    ) -> None:
        """Best-effort cleanup of all private images owned by a deleted user."""


class LocalPrivateStorage(ImageStorageBackend):
    """Private filesystem image storage with path-traversal protection."""

    def __init__(self, base_dir: Path) -> None:
        self.base_dir = base_dir.resolve()

    def _safe_resolve(self, relative_key: str) -> Path:
        candidate_key = relative_key.strip().lstrip("/\\")
        if not candidate_key or ".." in Path(candidate_key).parts:
            raise ValueError("Invalid storage key.")
        resolved = (self.base_dir / candidate_key).resolve()
        if not resolved.is_relative_to(self.base_dir):
            raise ValueError("Resolved path escapes configured storage directory.")
        return resolved

    def resolve_reference(self, reference: str) -> Path:
        """Resolve a local:// storage reference to a safe path inside base_dir."""
        if not reference.startswith(_LOCAL_SCHEME):
            raise ValueError("Reference is not managed by local storage.")
        relative_key = reference.removeprefix(_LOCAL_SCHEME)
        return self._safe_resolve(relative_key)

    def _save_scoped_image(
        self,
        *,
        relative_dir: str,
        data: bytes,
        extension: str,
    ) -> str:
        clean_ext = extension if extension.startswith(".") else f".{extension}"
        if clean_ext not in ALLOWED_IMAGE_MIME_TYPES.values():
            raise ValueError("Unsupported image extension.")

        relative_key = f"{relative_dir}/{uuid.uuid4().hex}{clean_ext}"
        target_path = self._safe_resolve(relative_key)
        target_path.parent.mkdir(parents=True, exist_ok=True)
        target_path.write_bytes(data)
        return f"{_LOCAL_SCHEME}{relative_key}"

    def _resolve_scoped_reference(
        self,
        reference: str,
        *,
        expected_prefix: str,
    ) -> Path:
        target_path = self.resolve_reference(reference)
        relative_key = reference.removeprefix(_LOCAL_SCHEME).strip().lstrip("/\\")
        if not relative_key.startswith(expected_prefix):
            raise ValueError("Stored image reference does not match resource ownership scope.")
        return target_path

    def _read_scoped_image(
        self,
        reference: str | None,
        *,
        expected_prefix: str,
    ) -> tuple[bytes, str]:
        if not reference or not reference.startswith(_LOCAL_SCHEME):
            raise FileNotFoundError("No private local image stored for this resource.")

        target_path = self._resolve_scoped_reference(
            reference,
            expected_prefix=expected_prefix,
        )
        if not target_path.is_file():
            raise FileNotFoundError("Stored image file does not exist.")

        data = target_path.read_bytes()
        detected = detect_image_format(data)
        if detected is None:
            raise ValueError("Stored file is not a supported image format.")

        detected_mime, _ext = detected
        return data, detected_mime

    def save_item_image(
        self,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
        data: bytes,
        extension: str,
    ) -> str:
        return self._save_scoped_image(
            relative_dir=f"users/{user_id}/items/{item_id}",
            data=data,
            extension=extension,
        )

    def save_purchase_check_image(
        self,
        *,
        user_id: uuid.UUID,
        check_id: uuid.UUID,
        data: bytes,
        extension: str,
    ) -> str:
        return self._save_scoped_image(
            relative_dir=f"users/{user_id}/purchase_checks/{check_id}",
            data=data,
            extension=extension,
        )

    def delete_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID | None = None,
        item_id: uuid.UUID | None = None,
        check_id: uuid.UUID | None = None,
    ) -> None:
        if not reference or not reference.startswith(_LOCAL_SCHEME):
            return
        try:
            if user_id is not None and item_id is not None:
                target_path = self._resolve_scoped_reference(
                    reference,
                    expected_prefix=f"users/{user_id}/items/{item_id}/",
                )
            elif user_id is not None and check_id is not None:
                target_path = self._resolve_scoped_reference(
                    reference,
                    expected_prefix=f"users/{user_id}/purchase_checks/{check_id}/",
                )
            else:
                target_path = self.resolve_reference(reference)
            if target_path.is_file():
                target_path.unlink()
        except ValueError:
            return
        except OSError as exc:
            logger.warning(
                "Failed to remove private image file '%s': %s",
                reference,
                exc,
            )

    def _read_remote_image(
        self,
        reference: str,
        *,
        max_bytes: int,
    ) -> tuple[bytes, str]:
        parsed = urlsplit(reference)
        scheme = parsed.scheme.lower()
        hostname = parsed.hostname
        if scheme not in {"http", "https"} or not hostname:
            raise ValueError("Invalid remote image URL.")

        try:
            addr_infos = socket.getaddrinfo(hostname, parsed.port or (443 if scheme == "https" else 80))
        except OSError as exc:
            raise ValueError(f"Could not resolve remote image host '{hostname}'.") from exc

        for info in addr_infos:
            raw_ip = info[4][0]
            ip_obj = ipaddress.ip_address(raw_ip)
            if (
                ip_obj.is_private
                or ip_obj.is_loopback
                or ip_obj.is_link_local
                or ip_obj.is_reserved
                or ip_obj.is_multicast
            ):
                raise ValueError("Remote image URL resolves to a restricted network address.")

        try:
            with httpx2.Client(follow_redirects=False, timeout=10.0) as client:
                resp = client.get(reference)
                resp.raise_for_status()
                data = resp.content
        except Exception as exc:
            raise FileNotFoundError(f"Could not fetch remote image: {exc}") from exc

        if not data or len(data) > max_bytes:
            raise ValueError("Remote image is empty or exceeds maximum allowed size.")

        detected = detect_image_format(data)
        if detected is None:
            raise ValueError("Remote resource is not a supported JPEG, PNG, or WebP image.")

        detected_mime, _ext = detected
        return data, detected_mime

    def read_item_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
        allow_remote: bool = False,
        max_bytes: int = 5 * 1024 * 1024,
    ) -> tuple[bytes, str]:
        if allow_remote and reference and reference.strip().lower().startswith(("http://", "https://")):
            return self._read_remote_image(reference.strip(), max_bytes=max_bytes)
        return self._read_scoped_image(
            reference,
            expected_prefix=f"users/{user_id}/items/{item_id}/",
        )

    def read_purchase_check_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID,
        check_id: uuid.UUID,
    ) -> tuple[bytes, str]:
        return self._read_scoped_image(
            reference,
            expected_prefix=f"users/{user_id}/purchase_checks/{check_id}/",
        )

    def delete_user_images(
        self,
        *,
        user_id: uuid.UUID,
        item_references: Iterable[tuple[uuid.UUID, str | None]] = (),
        purchase_check_references: Iterable[tuple[uuid.UUID, str | None]] = (),
    ) -> None:
        for item_id, ref in item_references:
            self.delete_image(ref, user_id=user_id, item_id=item_id)
        for check_id, ref in purchase_check_references:
            self.delete_image(ref, user_id=user_id, check_id=check_id)

        try:
            user_dir = self._safe_resolve(f"users/{user_id}")
            if user_dir != self.base_dir and user_dir.exists():
                shutil.rmtree(user_dir)
        except ValueError:
            return
        except OSError as exc:
            logger.warning(
                "Failed to remove private storage directory for user '%s': %s",
                user_id,
                exc,
            )


def get_image_storage(settings: Settings | None = None) -> ImageStorageBackend:
    """Create the configured image storage backend."""
    resolved = settings or get_settings()
    backend = resolved.STORAGE_BACKEND.strip().lower()
    if backend == "local":
        configured_path = Path(resolved.MEDIA_STORAGE_DIR)
        base_dir = (
            configured_path
            if configured_path.is_absolute()
            else (_BACKEND_ROOT / configured_path)
        )
        return LocalPrivateStorage(base_dir=base_dir)
    raise RuntimeError(f"Unsupported STORAGE_BACKEND: {resolved.STORAGE_BACKEND}")
