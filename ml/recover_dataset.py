#!/usr/bin/env python3
"""Safe, resumable, symlink-safe SHA-256 recovery for ReWear AI Experiment 1."""

from __future__ import annotations

import argparse
import errno
import fcntl
import hashlib
import json
import os
import secrets
import signal
import stat
import sys
import zipfile
from collections import Counter
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import Any

from ml.config import MVP_CATEGORIES

CANONICAL_SPLIT_MANIFEST_PATH = Path(__file__).resolve().parent / "split_manifest.json"

EXPECTED_CATEGORIES: tuple[str, ...] = tuple(MVP_CATEGORIES)
EXPECTED_SPLIT_TOTALS: dict[str, int] = {
    "train": 944,
    "val": 203,
    "test": 203,
}
EXPECTED_TOTAL = 1350
EXPECTED_PER_SPLIT_CATEGORY_COUNTS: dict[str, dict[str, int]] = {
    "train": {
        "shirt": 105,
        "T-shirt": 105,
        "jeans": 105,
        "trousers": 105,
        "dress": 105,
        "skirt": 105,
        "jacket": 104,
        "shoes": 105,
        "accessories": 105,
    },
    "val": {
        "shirt": 23,
        "T-shirt": 23,
        "jeans": 22,
        "trousers": 22,
        "dress": 22,
        "skirt": 23,
        "jacket": 23,
        "shoes": 22,
        "accessories": 23,
    },
    "test": {
        "shirt": 22,
        "T-shirt": 22,
        "jeans": 23,
        "trousers": 23,
        "dress": 23,
        "skirt": 22,
        "jacket": 23,
        "shoes": 23,
        "accessories": 22,
    },
}
DS1_CATEGORIES: frozenset[str] = frozenset(
    {"accessories", "dress", "jacket", "shirt", "shoes", "skirt", "T-shirt"}
)
TEMP_FILE_PREFIX = ".rewear_recover_tmp."
LOCK_FILENAME = "recovery.lock"
CHUNK_SIZE = 65536
MAX_IMAGE_BYTES = 25 * 1024 * 1024  # Per-entry ZIP bomb sanity limit


class RecoveryLockError(RuntimeError):
    """Raised when another recovery process already holds the exclusive recovery lock."""


@contextmanager
def acquire_recovery_lock(lock_path: Path) -> Iterator[int]:
    """
    Acquire an exclusive non-blocking fcntl.flock advisory lock outside the repository.
    The kernel automatically releases the lock on normal exit, exceptions, or termination.
    """
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    if lock_path.parent.is_symlink() or lock_path.is_symlink():
        raise RuntimeError(f"Refusing symlink recovery lock path: {lock_path}")

    parent_fd = open_dir_nofollow(lock_path.parent)
    try:
        flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
        fd = os.open(lock_path.name, flags, 0o600, dir_fd=parent_fd)
    finally:
        os.close(parent_fd)

    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise RecoveryLockError(
                f"Another dataset recovery process is already running (lock held: {lock_path})."
            ) from exc
        yield fd
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(fd)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_fd(fd: int) -> str:
    h = hashlib.sha256()
    while chunk := os.read(fd, CHUNK_SIZE):
        h.update(chunk)
    return h.hexdigest()


def _dir_flags() -> int:
    return os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)


def _nofollow_readonly_flags() -> int:
    return os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)


def _exclusive_create_flags() -> int:
    return os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)


def open_dir_nofollow(
    path: Path,
    *,
    parent_fd: int | None = None,
    name: str | None = None,
) -> int:
    """Open an existing non-symlink directory cleanly with O_DIRECTORY | O_NOFOLLOW."""
    flags = _dir_flags()
    if parent_fd is not None and name is not None:
        return os.open(name, flags, dir_fd=parent_fd)
    return os.open(path, flags)


def _ensure_no_symlink_components(dataset_root: Path, categories: tuple[str, ...]) -> None:
    if dataset_root.is_symlink():
        raise RuntimeError(f"Refusing symlink dataset directory: {dataset_root}")
    for cat in categories:
        cat_path = dataset_root / cat
        if cat_path.is_symlink():
            raise RuntimeError(f"Refusing symlink category directory: {cat_path}")


def ensure_dir_chain_nofollow(
    repo_root: Path,
    dataset_dir_name: str,
    categories: tuple[str, ...],
) -> dict[str, int]:
    """
    Create/open dataset_root and category directories pinned by dir_fd using
    O_DIRECTORY | O_NOFOLLOW so symlinks cannot redirect writes outside tmp_garment_data/.
    """
    if repo_root.is_symlink():
        raise RuntimeError(f"Refusing symlink repository root: {repo_root}")
    _ensure_no_symlink_components(repo_root / dataset_dir_name, categories)

    repo_fd = open_dir_nofollow(repo_root)
    cat_fds: dict[str, int] = {}
    root_fd = -1
    try:
        try:
            os.mkdir(dataset_dir_name, 0o755, dir_fd=repo_fd)
        except FileExistsError:
            pass
        root_fd = open_dir_nofollow(
            repo_root / dataset_dir_name,
            parent_fd=repo_fd,
            name=dataset_dir_name,
        )

        for cat in categories:
            try:
                os.mkdir(cat, 0o755, dir_fd=root_fd)
            except FileExistsError:
                pass
            cat_fds[cat] = open_dir_nofollow(
                repo_root / dataset_dir_name / cat,
                parent_fd=root_fd,
                name=cat,
            )
    except Exception:
        for fd in cat_fds.values():
            os.close(fd)
        if root_fd >= 0:
            os.close(root_fd)
        raise
    finally:
        if root_fd >= 0:
            os.close(root_fd)
        os.close(repo_fd)

    return cat_fds


def validate_manifest_preflight(manifest: dict[str, Any]) -> list[dict[str, str]]:
    """
    Full preflight check before creating any directory or touching destination files.
    Enforces 1,350 entries, 944/203/203 split totals, 9 MVP categories, exact per-split
    category counts, uniqueness, and strict source-prefix <-> category mappings.
    """
    categories = manifest.get("categories")
    if list(categories or []) != list(EXPECTED_CATEGORIES):
        raise ValueError(
            f"Manifest categories mismatch: got {categories!r}, expected {list(EXPECTED_CATEGORIES)!r}"
        )

    splits = manifest.get("splits")
    if not isinstance(splits, dict) or set(splits.keys()) != set(EXPECTED_SPLIT_TOTALS):
        raise ValueError(
            "Manifest split keys mismatch: "
            f"got {sorted(splits.keys()) if isinstance(splits, dict) else type(splits).__name__}"
        )

    split_totals = {
        k: len(v) if isinstance(v, list) else -1
        for k, v in splits.items()
    }
    if split_totals != EXPECTED_SPLIT_TOTALS or sum(split_totals.values()) != EXPECTED_TOTAL:
        raise ValueError(
            f"Manifest split total mismatch: got {split_totals}, expected {EXPECTED_SPLIT_TOTALS}"
        )

    seen_rel_paths: set[str] = set()
    validated_plan: list[dict[str, str]] = []

    for split_name in ("train", "val", "test"):
        entries = splits[split_name]
        cat_counts: Counter[str] = Counter()

        for idx, item in enumerate(entries):
            if not isinstance(item, dict):
                raise ValueError(f"Invalid manifest entry at {split_name}[{idx}]")
            raw_path = item.get("path")
            label = item.get("label")
            declared_cat = item.get("category")

            if not isinstance(raw_path, str) or not raw_path or "\x00" in raw_path:
                raise ValueError(f"Invalid path at {split_name}[{idx}]: {raw_path!r}")
            if raw_path.startswith(("/", "\\")):
                raise ValueError(f"Absolute or UNC path forbidden at {split_name}[{idx}]: {raw_path!r}")
            wp = PureWindowsPath(raw_path)
            if wp.drive or wp.is_absolute() or ".." in wp.parts:
                raise ValueError(f"Unsafe path at {split_name}[{idx}]: {raw_path!r}")
            if len(wp.parts) != 3 or wp.parts[0] != "tmp_garment_data":
                raise ValueError(
                    f"Expected tmp_garment_data/<cat>/<file> at {split_name}[{idx}]: {raw_path!r}"
                )

            path_cat, filename = wp.parts[1], wp.parts[2]
            if (
                filename in ("", ".", "..")
                or filename.startswith(TEMP_FILE_PREFIX)
                or "/" in filename
                or "\\" in filename
            ):
                raise ValueError(f"Invalid filename at {split_name}[{idx}]: {filename!r}")
            if isinstance(label, bool) or not isinstance(label, int) or not (0 <= label < len(EXPECTED_CATEGORIES)):
                raise ValueError(f"Invalid label at {split_name}[{idx}]: {label!r}")
            expected_cat = EXPECTED_CATEGORIES[label]
            if declared_cat != expected_cat or path_cat != expected_cat:
                raise ValueError(
                    f"Category/label mismatch at {split_name}[{idx}]: path_cat={path_cat!r}, "
                    f"declared={declared_cat!r}, expected={expected_cat!r}"
                )

            norm_rel = f"tmp_garment_data/{path_cat}/{filename}"
            if norm_rel in seen_rel_paths:
                raise ValueError(f"Duplicate normalized manifest path: {norm_rel}")
            seen_rel_paths.add(norm_rel)

            if not filename.lower().endswith(".jpg"):
                raise ValueError(f"Unexpected extension in manifest at {split_name}[{idx}]: {filename!r}")
            if path_cat in DS1_CATEGORIES:
                if not filename.startswith("ds1_"):
                    raise ValueError(f"Expected ds1_ prefix for {path_cat}: {filename!r}")
                source_kind = "ds1"
                source_ref = filename[4:]
            elif path_cat == "jeans":
                if not filename.startswith("ds2_Jeans_"):
                    raise ValueError(f"Expected ds2_Jeans_ prefix for jeans: {filename!r}")
                source_kind = "ds2"
                source_ref = f"Clothes_Dataset/Jeans/{filename[len('ds2_Jeans_'):]}"
            elif path_cat == "trousers":
                if not filename.startswith("ds2_Celana_Panjang_"):
                    raise ValueError(f"Expected ds2_Celana_Panjang_ prefix for trousers: {filename!r}")
                source_kind = "ds2"
                source_ref = f"Clothes_Dataset/Celana_Panjang/{filename[len('ds2_Celana_Panjang_'):]}"
            else:
                raise ValueError(f"Unhandled category: {path_cat!r}")

            cat_counts[path_cat] += 1
            validated_plan.append(
                {
                    "split": split_name,
                    "category": path_cat,
                    "filename": filename,
                    "rel_posix": norm_rel,
                    "source_kind": source_kind,
                    "source_ref": source_ref,
                }
            )

        expected_counts = EXPECTED_PER_SPLIT_CATEGORY_COUNTS[split_name]
        if dict(cat_counts) != expected_counts:
            raise ValueError(
                f"Per-split category count mismatch in '{split_name}': "
                f"got {dict(cat_counts)}, expected {expected_counts}"
            )

    if len(validated_plan) != EXPECTED_TOTAL:
        raise ValueError(f"Expected {EXPECTED_TOTAL} entries, got {len(validated_plan)}")

    return validated_plan


def validate_zip_member(info: zipfile.ZipInfo, expected_member: str) -> None:
    """Reject traversal, symlinks, non-files, empty or oversized archive members."""
    name = info.filename
    if (
        not name
        or "\x00" in name
        or "\\" in name
        or name.startswith("/")
        or PureWindowsPath(name).drive
        or PurePosixPath(name).is_absolute()
        or ".." in PurePosixPath(name).parts
        or info.is_dir()
    ):
        raise ValueError(f"Unsafe ZIP member path: {name!r}")
    if name != expected_member:
        raise ValueError(f"ZIP member mismatch: expected {expected_member!r}, got {name!r}")

    unix_mode = (info.external_attr >> 16) & 0o170000
    if unix_mode == stat.S_IFLNK:
        raise ValueError(f"Refusing symlink ZIP member: {name!r}")
    if info.file_size <= 0 or info.file_size > MAX_IMAGE_BYTES:
        raise ValueError(f"Unexpected ZIP member size ({info.file_size} bytes) for {name!r}")


def read_zip_member_bytes(zf: zipfile.ZipFile, member: str) -> bytes:
    info = zf.getinfo(member)
    validate_zip_member(info, member)
    chunks: list[bytes] = []
    total = 0
    with zf.open(info, "r") as fh:
        while chunk := fh.read(CHUNK_SIZE):
            total += len(chunk)
            if total > MAX_IMAGE_BYTES:
                raise ValueError(f"ZIP member exceeded size cap: {member!r}")
            chunks.append(chunk)
    return b"".join(chunks)


def read_ds1_bytes(ds1_dir_fd: int, filename: str) -> bytes:
    """Read regular non-symlink file via pinned ds1 directory fd."""
    fd = os.open(filename, _nofollow_readonly_flags(), dir_fd=ds1_dir_fd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError(f"ds1 source is not a regular file: {filename!r}")
        if st.st_size <= 0 or st.st_size > MAX_IMAGE_BYTES:
            raise ValueError(f"Unexpected ds1 file size ({st.st_size}): {filename!r}")
        chunks: list[bytes] = []
        while chunk := os.read(fd, CHUNK_SIZE):
            chunks.append(chunk)
        return b"".join(chunks)
    finally:
        os.close(fd)


def read_existing_dest_sha256(cat_fd: int, filename: str) -> str:
    """Read regular non-symlink destination file via pinned dir_fd and return SHA-256."""
    fd = os.open(filename, _nofollow_readonly_flags(), dir_fd=cat_fd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError(f"Destination is not a regular file: {filename!r}")
        return sha256_fd(fd)
    finally:
        os.close(fd)


def _write_all_checked(fd: int, data: bytes, label: str, write_fn: Any = os.write) -> None:
    """Write complete buffer via OS write_fn, raising OSError on zero-byte writes."""
    view = memoryview(data)
    written = 0
    while written < len(view):
        chunk_written = write_fn(fd, view[written:])
        if chunk_written == 0:
            raise OSError(errno.EIO, f"Zero-byte write while staging recovery file for {label!r}")
        if chunk_written < 0:
            raise OSError(errno.EIO, f"Negative write count ({chunk_written}) for {label!r}")
        written += chunk_written


def cleanup_stale_temp_files(cat_dir: Path, cat_fd: int, category: str) -> list[str]:
    """
    Remove ONLY abandoned staging files created with TEMP_FILE_PREFIX from prior abrupt
    termination (e.g. SIGKILL). Unknown or real destination files are never touched or deleted.
    """
    cleaned: list[str] = []
    for entry_name in os.listdir(cat_dir):
        if not entry_name.startswith(TEMP_FILE_PREFIX):
            continue
        os.unlink(entry_name, dir_fd=cat_fd)
        cleaned.append(f"tmp_garment_data/{category}/{entry_name}")
    return cleaned


def publish_verified_file(
    cat_fd: int,
    filename: str,
    src_bytes: bytes,
    src_hash: str,
    *,
    write_fn: Any = os.write,
    before_publish_hook: Any | None = None,
) -> tuple[str, str]:
    """
    Safely recover `filename` into pinned `cat_fd` with zero overwrite possibility:
    1. If `filename` already exists (regular file or symlink), inspect read-only without
       ever overwriting or deleting it.
    2. Otherwise write `src_bytes` into a separate temporary staging file
       (`.rewear_recover_tmp.<pid>.<rand>.<filename>`), fsync, close, verify its SHA-256,
       and atomically publish with `os.link(..., src_dir_fd=cat_fd, dst_dir_fd=cat_fd)`.
    3. `os.link` never overwrites an existing destination or symlink (`FileExistsError`),
       and if SIGKILL hits before `os.link`, no incomplete destination file ever exists.
    """
    # Check pre-existing destination before staging unnecessary bytes
    try:
        existing_hash = read_existing_dest_sha256(cat_fd, filename)
        return ("existing_match" if existing_hash == src_hash else "existing_mismatch"), existing_hash
    except FileNotFoundError:
        pass
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            return "symlink_blocked", "SYMLINK_EEXIST"
        raise

    tmp_name = f"{TEMP_FILE_PREFIX}{os.getpid()}.{secrets.token_hex(6)}.{filename}"
    tmp_fd = os.open(tmp_name, _exclusive_create_flags(), 0o644, dir_fd=cat_fd)
    try:
        try:
            _write_all_checked(tmp_fd, src_bytes, filename, write_fn=write_fn)
            os.fsync(tmp_fd)
        finally:
            os.close(tmp_fd)

        staged_hash = read_existing_dest_sha256(cat_fd, tmp_name)
        if staged_hash != src_hash:
            return "staged_hash_mismatch", staged_hash

        if before_publish_hook is not None:
            before_publish_hook()

        try:
            os.link(tmp_name, filename, src_dir_fd=cat_fd, dst_dir_fd=cat_fd)
        except FileExistsError:
            # Concurrently created destination between initial probe and atomic os.link
            try:
                existing_hash = read_existing_dest_sha256(cat_fd, filename)
                return ("existing_match" if existing_hash == src_hash else "existing_mismatch"), existing_hash
            except OSError as exc:
                if exc.errno == errno.ELOOP:
                    return "symlink_blocked", "SYMLINK_EEXIST"
                raise

        try:
            os.fsync(cat_fd)
        except OSError:
            pass
    finally:
        # Always remove only our private staging link; published `filename` keeps link count >= 1
        try:
            os.unlink(tmp_name, dir_fd=cat_fd)
        except OSError:
            pass

    final_hash = read_existing_dest_sha256(cat_fd, filename)
    if final_hash != src_hash:
        return "post_publish_mismatch", final_hash
    return "created", final_hash


def run_recovery(
    *,
    repo_root: Path,
    cache_dir: Path,
    manifest_path: Path = CANONICAL_SPLIT_MANIFEST_PATH,
    dataset_dir_name: str = "tmp_garment_data",
) -> tuple[int, dict[str, Any]]:
    """Run full preflight, safe recovery, stale temp cleanup, and independent verification."""
    resolved_repo = repo_root.resolve()
    resolved_cache = cache_dir.resolve()
    ds1_images_dir = (resolved_cache / "clothing-dataset" / "images").resolve()
    ds2_zip_path = (resolved_cache / "clothes-dataset.zip").resolve()
    lock_path = resolved_cache / LOCK_FILENAME
    report_path = resolved_cache / "recovery_report.json"

    if resolved_cache.is_relative_to(resolved_repo):
        raise ValueError(
            f"Recovery cache and lock directory must live outside the repository: {resolved_cache}"
        )

    manifest_before_bytes = manifest_path.read_bytes()
    manifest_sha256_before = sha256_bytes(manifest_before_bytes)
    manifest = json.loads(manifest_before_bytes.decode("utf-8"))
    plan = validate_manifest_preflight(manifest)

    if not ds1_images_dir.is_dir():
        raise FileNotFoundError(f"ds1 images directory missing: {ds1_images_dir}")
    if not ds2_zip_path.is_file():
        raise FileNotFoundError(f"ds2 archive missing: {ds2_zip_path}")

    created_files: list[str] = []
    existing_files_verified: list[str] = []
    cleaned_stale_temp_files: list[str] = []
    missing_source_files: list[str] = []
    hash_mismatches: list[dict[str, str]] = []
    failed_copies: list[dict[str, str]] = []
    expected_hashes: dict[str, str] = {}
    independently_verified: list[str] = []

    with acquire_recovery_lock(lock_path):
        cat_fds = ensure_dir_chain_nofollow(resolved_repo, dataset_dir_name, EXPECTED_CATEGORIES)
        ds1_dir_fd = open_dir_nofollow(ds1_images_dir)

        try:
            for cat in EXPECTED_CATEGORIES:
                cleaned_stale_temp_files.extend(
                    cleanup_stale_temp_files(
                        resolved_repo / dataset_dir_name / cat,
                        cat_fds[cat],
                        cat,
                    )
                )

            with zipfile.ZipFile(ds2_zip_path, "r") as zf:
                zip_members = set(zf.namelist())

                for entry in plan:
                    rel_posix = entry["rel_posix"]
                    category = entry["category"]
                    filename = entry["filename"]
                    cat_fd = cat_fds[category]

                    try:
                        if entry["source_kind"] == "ds1":
                            src_bytes = read_ds1_bytes(ds1_dir_fd, entry["source_ref"])
                        else:
                            if entry["source_ref"] not in zip_members:
                                missing_source_files.append(rel_posix)
                                continue
                            src_bytes = read_zip_member_bytes(zf, entry["source_ref"])
                    except FileNotFoundError:
                        missing_source_files.append(rel_posix)
                        continue
                    except Exception as exc:
                        failed_copies.append({"path": rel_posix, "error": f"Source error: {exc}"})
                        continue

                    src_hash = sha256_bytes(src_bytes)
                    expected_hashes[rel_posix] = src_hash

                    try:
                        outcome, actual_hash = publish_verified_file(
                            cat_fd,
                            filename,
                            src_bytes,
                            src_hash,
                        )
                    except Exception as exc:
                        failed_copies.append({"path": rel_posix, "error": str(exc)})
                        continue

                    if outcome == "created":
                        created_files.append(rel_posix)
                    elif outcome == "existing_match":
                        existing_files_verified.append(rel_posix)
                    else:
                        hash_mismatches.append(
                            {
                                "path": rel_posix,
                                "expected_sha256": src_hash,
                                "actual_sha256": actual_hash,
                                "reason": outcome,
                            }
                        )
                        break

            if not hash_mismatches and not missing_source_files and not failed_copies:
                for entry in plan:
                    rel_posix = entry["rel_posix"]
                    try:
                        disk_hash = read_existing_dest_sha256(
                            cat_fds[entry["category"]],
                            entry["filename"],
                        )
                    except Exception as exc:
                        failed_copies.append({"path": rel_posix, "error": f"Final verify error: {exc}"})
                        continue
                    if disk_hash != expected_hashes.get(rel_posix):
                        hash_mismatches.append(
                            {
                                "path": rel_posix,
                                "expected_sha256": expected_hashes.get(rel_posix, ""),
                                "actual_sha256": disk_hash,
                                "reason": "final_audit_mismatch",
                            }
                        )
                        break
                    independently_verified.append(rel_posix)
        finally:
            os.close(ds1_dir_fd)
            for fd in cat_fds.values():
                os.close(fd)

        manifest_preserved = manifest_path.read_bytes() == manifest_before_bytes
        total_verified = len(independently_verified)

        succeeded = (
            not hash_mismatches
            and not missing_source_files
            and not failed_copies
            and manifest_preserved
            and (len(created_files) + len(existing_files_verified) == EXPECTED_TOTAL)
            and total_verified == EXPECTED_TOTAL
        )

        report = {
            "status": "SUCCESS" if succeeded else "FAILED",
            "created_files": created_files,
            "created_count": len(created_files),
            "existing_files_verified": existing_files_verified,
            "existing_verified_count": len(existing_files_verified),
            "cleaned_stale_temp_files": cleaned_stale_temp_files,
            "cleaned_stale_temp_count": len(cleaned_stale_temp_files),
            "independently_verified_count": len(independently_verified),
            "missing_source_files": missing_source_files,
            "missing_source_count": len(missing_source_files),
            "hash_mismatches": hash_mismatches,
            "hash_mismatch_count": len(hash_mismatches),
            "failed_copies": failed_copies,
            "failed_copy_count": len(failed_copies),
            "total_verified_files": total_verified,
            "expected_total_files": EXPECTED_TOTAL,
            "manifest_sha256": manifest_sha256_before,
            "manifest_preserved_byte_for_byte": manifest_preserved,
            "lock_path": str(lock_path),
            "report_path": str(report_path),
        }
        report_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
        return (0 if succeeded else 1), report


def main() -> int:
    def _handle_sigterm(_signum: int, _frame: Any) -> None:
        raise KeyboardInterrupt("Received SIGTERM")

    signal.signal(signal.SIGTERM, _handle_sigterm)

    parser = argparse.ArgumentParser(
        description="Safely recover the 1,350 Experiment 1 garment images into tmp_garment_data/."
    )
    parser.add_argument(
        "--repo-root",
        default=str(Path(__file__).resolve().parents[1]),
        help="ReWear AI repository root containing ml/split_manifest.json.",
    )
    parser.add_argument(
        "--cache-dir",
        default=str(Path.home() / "rewear_recovery_cache"),
        help="External cache directory containing clothing-dataset/ and clothes-dataset.zip.",
    )
    parser.add_argument(
        "--manifest",
        default=None,
        help="Optional explicit manifest path (defaults to <repo-root>/ml/split_manifest.json).",
    )
    args = parser.parse_args()

    repo_root = Path(args.repo_root).resolve()
    manifest_path = Path(args.manifest).resolve() if args.manifest else repo_root / "ml" / "split_manifest.json"
    try:
        exit_code, report = run_recovery(
            repo_root=repo_root,
            cache_dir=Path(args.cache_dir).resolve(),
            manifest_path=manifest_path,
        )
    except RecoveryLockError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    summary = {
        k: report[k]
        for k in (
            "status",
            "created_count",
            "existing_verified_count",
            "cleaned_stale_temp_count",
            "independently_verified_count",
            "missing_source_count",
            "hash_mismatch_count",
            "failed_copy_count",
            "total_verified_files",
            "manifest_preserved_byte_for_byte",
            "report_path",
        )
    }
    print(json.dumps(summary, indent=2))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
