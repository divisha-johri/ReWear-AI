from __future__ import annotations

import io
import ipaddress
import logging
import shutil
import socket
import uuid
import warnings
from abc import ABC, abstractmethod
from collections.abc import Iterable
from pathlib import Path
from urllib.parse import urlsplit

import httpcore2
import httpx2
from fastapi import HTTPException, UploadFile, status

from app.core.config import Settings, get_settings

logger = logging.getLogger(__name__)

ALLOWED_IMAGE_MIME_TYPES: dict[str, str] = {
    "image/jpeg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
}

MAX_DECOMPRESSED_PIXELS = 25_000_000

_MIME_TO_PIL_FORMAT: dict[str, str] = {
    "image/jpeg": "JPEG",
    "image/png": "PNG",
    "image/webp": "WEBP",
}

_BACKEND_ROOT = Path(__file__).resolve().parents[2]
_LOCAL_SCHEME = "local://"


def _sanitize_decoded_image_bytes(
    data: bytes,
    *,
    expected_mime: str,
    max_bytes: int,
    max_pixels: int = MAX_DECOMPRESSED_PIXELS,
    strip_metadata: bool = True,
) -> bytes:
    """Decode and validate an image, enforcing pixel bounds and stripping metadata."""
    # Lazy-import Pillow so application startup remains free of heavy image imports.
    from PIL import Image, ImageOps, UnidentifiedImageError

    expected_format = _MIME_TO_PIL_FORMAT.get(expected_mime)
    if expected_format is None:
        raise ValueError("Unsupported image format.")

    decompression_error = getattr(Image, "DecompressionBombError", ValueError)
    decompression_warning = getattr(Image, "DecompressionBombWarning", Warning)

    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", decompression_warning)
            with Image.open(io.BytesIO(data)) as raw_img:
                raw_format = (raw_img.format or "").upper()
                if raw_format != expected_format:
                    raise ValueError("Image container format does not match file signature.")

                width, height = raw_img.size
                if width <= 0 or height <= 0 or width * height > max_pixels:
                    raise ValueError(
                        f"Image pixel dimensions ({width}x{height}) exceed allowed bounds."
                    )

                transposed = ImageOps.exif_transpose(raw_img)
                transposed.load()
                t_width, t_height = transposed.size
                if t_width <= 0 or t_height <= 0 or t_width * t_height > max_pixels:
                    raise ValueError(
                        f"Image pixel dimensions ({t_width}x{t_height}) exceed allowed bounds."
                    )

                if not strip_metadata:
                    return data

                # Convert indexed modes while preserving transparency before rebuilding
                # pixel-only buffers so no EXIF, GPS, ICC, or text chunks survive.
                if transposed.mode == "P":
                    target_mode = "RGBA" if "transparency" in transposed.info else "RGB"
                    transposed = transposed.convert(target_mode)
                elif transposed.mode == "PA":
                    transposed = transposed.convert("RGBA")

                clean_img = Image.frombytes(
                    transposed.mode,
                    transposed.size,
                    transposed.tobytes(),
                )
                if expected_format == "JPEG":
                    if clean_img.mode not in {"RGB", "L"}:
                        clean_img = clean_img.convert("RGB")
                elif expected_format == "PNG":
                    if clean_img.mode not in {"RGB", "RGBA", "L", "LA", "1"}:
                        target_mode = "RGBA" if "A" in clean_img.getbands() else "RGB"
                        clean_img = clean_img.convert(target_mode)
                elif expected_format == "WEBP":
                    if clean_img.mode not in {"RGB", "RGBA"}:
                        target_mode = "RGBA" if "A" in clean_img.getbands() else "RGB"
                        clean_img = clean_img.convert(target_mode)

                output = io.BytesIO()
                if expected_format == "JPEG":
                    clean_img.save(output, format="JPEG", quality=92, optimize=True)
                elif expected_format == "PNG":
                    clean_img.save(output, format="PNG", optimize=True)
                else:
                    clean_img.save(output, format="WEBP", quality=90)
                sanitized = output.getvalue()
    except (
        UnidentifiedImageError,
        decompression_error,
        decompression_warning,
        OSError,
        SyntaxError,
        ValueError,
    ) as exc:
        raise ValueError(f"Malformed or oversized image payload: {exc}") from exc

    if not sanitized or len(sanitized) > max_bytes:
        raise ValueError("Sanitized image payload is empty or exceeds maximum allowed size.")
    return sanitized


def _validate_public_ip(raw_ip: str) -> ipaddress.IPv4Address | ipaddress.IPv6Address:
    """Ensure a resolved or connected IP address belongs strictly to public routable space."""
    cleaned_ip = raw_ip.strip()
    if "%" in cleaned_ip:
        raise ValueError("Scoped network addresses are not permitted.")
    ip_obj = ipaddress.ip_address(cleaned_ip)
    if (
        ip_obj.is_private
        or ip_obj.is_loopback
        or ip_obj.is_link_local
        or ip_obj.is_reserved
        or ip_obj.is_multicast
        or ip_obj.is_unspecified
        or not ip_obj.is_global
    ):
        raise ValueError("Remote image URL resolves to a restricted network address.")

    if isinstance(ip_obj, ipaddress.IPv6Address):
        if ip_obj.ipv4_mapped is not None:
            _validate_public_ip(str(ip_obj.ipv4_mapped))
        if ip_obj.sixtofour is not None:
            _validate_public_ip(str(ip_obj.sixtofour))
        if ip_obj.teredo is not None:
            _validate_public_ip(str(ip_obj.teredo[0]))
            _validate_public_ip(str(ip_obj.teredo[1]))

    return ip_obj


class _PinnedPublicNetworkBackend(httpcore2._backends.sync.SyncBackend):
    """HTTP network backend that connects only to pre-validated public IPs."""

    def __init__(
        self,
        *,
        expected_host_ascii: str,
        expected_port: int,
        pinned_ips: tuple[str, ...],
    ) -> None:
        super().__init__()
        self.expected_host_ascii = expected_host_ascii
        self.expected_port = expected_port
        self.pinned_ips = pinned_ips
        self.allowed_ip_set = set(pinned_ips)
        self.blocked_reason: str | None = None

    def connect_tcp(
        self,
        host: str | bytes,
        port: int,
        timeout: float | None = None,
        local_address: str | None = None,
        socket_options: Iterable[tuple[int, int, int | bytes]] | None = None,
    ) -> httpcore2._backends.base.NetworkStream:
        host_text = host.decode("ascii") if isinstance(host, bytes) else str(host)
        if (
            host_text.rstrip(".").lower() != self.expected_host_ascii
            or port != self.expected_port
        ):
            self.blocked_reason = "Remote connection target did not match validated host."
            raise httpcore2.ConnectError(self.blocked_reason)

        last_exc: Exception | None = None
        for pinned_ip in self.pinned_ips:
            try:
                _validate_public_ip(pinned_ip)
            except ValueError as exc:
                self.blocked_reason = str(exc)
                raise httpcore2.ConnectError(self.blocked_reason) from exc

            try:
                stream = super().connect_tcp(
                    pinned_ip,
                    port,
                    timeout=timeout,
                    local_address=local_address,
                    socket_options=socket_options,
                )
            except (httpcore2.ConnectError, httpcore2.ConnectTimeout) as exc:
                last_exc = exc
                continue

            try:
                sock = stream.get_extra_info("socket")
                if sock is None:
                    raise ValueError("Connected socket metadata unavailable.")
                peer = sock.getpeername()
                if not peer or not peer[0]:
                    raise ValueError("Connected peer IP unavailable.")
                peer_ip = _validate_public_ip(str(peer[0]))
                if peer_ip.compressed not in self.allowed_ip_set:
                    raise ValueError("Connected peer IP is not in the validated public set.")
            except ValueError as exc:
                try:
                    stream.close()
                except Exception:
                    pass
                self.blocked_reason = str(exc)
                raise httpcore2.ConnectError(self.blocked_reason) from exc

            return stream

        if last_exc is not None:
            raise last_exc
        self.blocked_reason = "No validated public IP addresses available."
        raise httpcore2.ConnectError(self.blocked_reason)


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
    strip_metadata: bool = True,
    max_pixels: int = MAX_DECOMPRESSED_PIXELS,
) -> tuple[bytes, str, str]:
    """Validate uploaded image MIME type, size limit, decoded pixels, and sanitize metadata."""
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

    try:
        sanitized_data = _sanitize_decoded_image_bytes(
            data,
            expected_mime=detected_mime,
            max_bytes=max_bytes,
            max_pixels=max_pixels,
            strip_metadata=strip_metadata,
        )
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Uploaded image is malformed, corrupt, or exceeds allowed dimensions.",
        ) from exc

    return sanitized_data, detected_mime, canonical_ext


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
        if (
            scheme not in {"http", "https"}
            or not hostname
            or parsed.username is not None
            or parsed.password is not None
        ):
            raise ValueError("Invalid remote image URL.")

        target_port = parsed.port or (443 if scheme == "https" else 80)
        try:
            expected_host_ascii = hostname.encode("idna").decode("ascii").rstrip(".").lower()
        except UnicodeError as exc:
            raise ValueError("Invalid remote image hostname.") from exc

        try:
            addr_infos = socket.getaddrinfo(
                hostname,
                target_port,
                type=socket.SOCK_STREAM,
            )
        except OSError as exc:
            raise ValueError(f"Could not resolve remote image host '{hostname}'.") from exc

        pinned_ips: list[str] = []
        seen_ips: set[str] = set()
        for info in addr_infos:
            raw_ip = str(info[4][0])
            ip_obj = _validate_public_ip(raw_ip)
            normalized_ip = ip_obj.compressed
            if normalized_ip not in seen_ips:
                seen_ips.add(normalized_ip)
                pinned_ips.append(normalized_ip)

        if not pinned_ips:
            raise ValueError(f"Could not resolve remote image host '{hostname}'.")

        pinned_backend = _PinnedPublicNetworkBackend(
            expected_host_ascii=expected_host_ascii,
            expected_port=target_port,
            pinned_ips=tuple(pinned_ips),
        )
        transport = httpx2.HTTPTransport(verify=True, trust_env=False)
        pool = getattr(transport, "_pool", None)
        if pool is None or not hasattr(pool, "_network_backend"):
            transport.close()
            raise ValueError("Secure pinned HTTP transport is unavailable.")
        pool._network_backend = pinned_backend

        timeout = httpx2.Timeout(10.0, connect=5.0, read=10.0)
        buffered = bytearray()
        try:
            with httpx2.Client(
                transport=transport,
                follow_redirects=False,
                timeout=timeout,
                trust_env=False,
            ) as client:
                with client.stream("GET", reference) as resp:
                    if 300 <= resp.status_code < 400 or "location" in resp.headers:
                        raise ValueError("Remote image redirects are not permitted.")
                    resp.raise_for_status()

                    content_length_raw = resp.headers.get("content-length")
                    if content_length_raw is not None:
                        try:
                            declared_len = int(content_length_raw.strip())
                        except ValueError as exc:
                            raise ValueError("Remote image reported invalid Content-Length.") from exc
                        if declared_len <= 0 or declared_len > max_bytes:
                            raise ValueError("Remote image is empty or exceeds maximum allowed size.")

                    for chunk in resp.iter_bytes(chunk_size=16384):
                        if not chunk:
                            continue
                        buffered.extend(chunk)
                        if len(buffered) > max_bytes:
                            raise ValueError("Remote image is empty or exceeds maximum allowed size.")
        except ValueError:
            raise
        except Exception as exc:
            if pinned_backend.blocked_reason is not None:
                raise ValueError(pinned_backend.blocked_reason) from exc
            raise FileNotFoundError("Could not fetch remote image.") from exc

        data = bytes(buffered)
        if not data or len(data) > max_bytes:
            raise ValueError("Remote image is empty or exceeds maximum allowed size.")

        detected = detect_image_format(data)
        if detected is None:
            raise ValueError("Remote resource is not a supported JPEG, PNG, or WebP image.")

        detected_mime, _ext = detected
        sanitized = _sanitize_decoded_image_bytes(
            data,
            expected_mime=detected_mime,
            max_bytes=max_bytes,
            max_pixels=MAX_DECOMPRESSED_PIXELS,
            strip_metadata=True,
        )
        return sanitized, detected_mime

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
