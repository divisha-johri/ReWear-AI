"""Training pipeline for MobileNetV3-Large and ResNet50 garment classifiers."""

from __future__ import annotations

import argparse
import json
from pathlib import Path, PureWindowsPath
from typing import Any

import torch
import torch.nn as nn
from PIL import Image
from sklearn.model_selection import train_test_split
from torch.utils.data import DataLoader, Dataset
from torchvision import transforms

from ml.classifier import (
    GarmentClassifier,
    SUPPORTED_BACKBONES,
    get_eval_transform,
)
from ml.config import (
    IMAGE_SIZE,
    IMAGENET_MEAN,
    IMAGENET_STD,
    MVP_CATEGORIES,
    UNCERTAINTY_THRESHOLD,
)

IMAGE_EXTENSIONS: frozenset[str] = frozenset(
    {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".jfif"}
)
DEFAULT_WEIGHTS_DIR = Path("ml/weights")
CANONICAL_SPLIT_MANIFEST_PATH = Path(__file__).resolve().parent / "split_manifest.json"
ORIGINAL_MANIFEST_TOTAL = 1350
ORIGINAL_MANIFEST_SPLIT_TOTALS: dict[str, int] = {
    "train": 944,
    "val": 203,
    "test": 203,
}
REQUIRED_SPLITS: tuple[str, ...] = ("train", "val", "test")


def get_train_transform(image_size: tuple[int, int] = IMAGE_SIZE) -> transforms.Compose:
    """Return augmented preprocessing transforms for training garment classifiers."""
    return transforms.Compose(
        [
            transforms.RandomResizedCrop(image_size, scale=(0.8, 1.0)),
            transforms.RandomHorizontalFlip(p=0.5),
            transforms.RandomRotation(degrees=15),
            transforms.ColorJitter(
                brightness=0.2,
                contrast=0.2,
                saturation=0.2,
                hue=0.05,
            ),
            transforms.ToTensor(),
            transforms.Normalize(mean=IMAGENET_MEAN, std=IMAGENET_STD),
        ]
    )


class GarmentFolderDataset(Dataset[tuple[torch.Tensor, int]]):
    """Dataset of `(image_tensor, label_idx)` samples aligned to MVP_CATEGORIES."""

    def __init__(
        self,
        samples: list[tuple[str, int]],
        transform: transforms.Compose | None = None,
    ) -> None:
        self.samples = samples
        self.transform = transform or get_eval_transform()

    def __len__(self) -> int:
        return len(self.samples)

    def __getitem__(self, index: int) -> tuple[torch.Tensor, int]:
        image_path, label = self.samples[index]
        with Image.open(image_path) as img:
            rgb = img.convert("RGB")
        return self.transform(rgb), label


def _build_category_lookup(categories: list[str]) -> dict[str, int]:
    """Map lowercased folder names to canonical MVP_CATEGORIES indices."""
    return {cat.lower(): idx for idx, cat in enumerate(categories)}


def _scan_class_folders(
    root: Path,
    categories: list[str],
) -> list[tuple[str, int]]:
    """Collect `(image_path, category_idx)` pairs from a directory of class subfolders."""
    lookup = _build_category_lookup(categories)
    samples: list[tuple[str, int]] = []

    for subdir in sorted(root.iterdir()):
        if not subdir.is_dir():
            continue
        label = lookup.get(subdir.name.lower())
        if label is None:
            continue
        for file_path in sorted(subdir.rglob("*")):
            if file_path.is_file() and file_path.suffix.lower() in IMAGE_EXTENSIONS:
                samples.append((str(file_path), label))

    return samples


def _parse_manifest_relpath_parts(raw_path: str) -> tuple[str, ...]:
    """Validate and split a Windows- or POSIX-style relative manifest path into clean segments."""
    if not isinstance(raw_path, str) or not raw_path.strip():
        raise ValueError("Manifest entry contains an empty path.")
    if "\x00" in raw_path:
        raise ValueError(f"Null byte is not allowed in manifest path: {raw_path!r}")
    if raw_path.startswith(("/", "\\")):
        raise ValueError(f"Absolute or UNC path is not allowed in split manifest: {raw_path!r}")

    win_path = PureWindowsPath(raw_path)
    if win_path.drive or win_path.is_absolute():
        raise ValueError(f"Drive or absolute path is not allowed in split manifest: {raw_path!r}")

    raw_parts = raw_path.replace("\\", "/").split("/")
    if ".." in raw_parts:
        raise ValueError(f"Path traversal ('..') is not allowed in split manifest: {raw_path!r}")

    clean_parts = tuple(part for part in raw_parts if part and part != ".")
    if not clean_parts:
        raise ValueError(f"Manifest path resolves to empty location: {raw_path!r}")
    return clean_parts


def normalize_manifest_relpath(raw_path: str) -> str:
    """Normalize a manifest relative path (Windows or POSIX) to forward-slash POSIX form."""
    return "/".join(_parse_manifest_relpath_parts(raw_path))


def resolve_manifest_sample_path(
    raw_path: str,
    data_root: Path,
    *,
    categories: list[str] = MVP_CATEGORIES,
) -> Path:
    """Resolve Windows- or POSIX-style relative manifest paths safely inside `data_root`."""
    clean_parts = _parse_manifest_relpath_parts(raw_path)

    resolved_root = data_root.resolve()
    full_candidate = data_root.joinpath(*clean_parts)

    candidate = full_candidate
    if len(clean_parts) >= 2 and clean_parts[0] == data_root.name:
        stripped = data_root.joinpath(*clean_parts[1:])
        if stripped.exists() or not full_candidate.exists():
            candidate = stripped
    elif (
        len(clean_parts) >= 3
        and not full_candidate.exists()
        and (
            data_root.joinpath(*clean_parts[1:]).exists()
            or (
                clean_parts[1] in categories
                and ((data_root / clean_parts[1]).is_dir() or not (data_root / clean_parts[0]).is_dir())
            )
        )
    ):
        candidate = data_root.joinpath(*clean_parts[1:])

    try:
        candidate.resolve().relative_to(resolved_root)
    except ValueError as exc:
        raise ValueError(
            f"Manifest path escapes dataset root '{data_root}': {raw_path!r}"
        ) from exc

    return candidate


def _summarize_splits(
    splits: dict[str, list[tuple[str, int]]],
    categories: list[str],
    *,
    strict_manifest: bool = False,
) -> dict[str, Any]:
    """Compute total, per-split, and per-category counts for validated splits."""
    per_split_class_counts: dict[str, dict[str, int]] = {}
    split_totals: dict[str, int] = {}
    for split_name in REQUIRED_SPLITS:
        entries = splits[split_name]
        counts = {cat: 0 for cat in categories}
        for _sample_path, label in entries:
            counts[categories[label]] += 1
        per_split_class_counts[split_name] = counts
        split_totals[split_name] = len(entries)
    return {
        "total_samples": sum(split_totals.values()),
        "split_totals": split_totals,
        "per_split_class_counts": per_split_class_counts,
        "categories": list(categories),
        "strict_manifest": strict_manifest,
    }


def _validate_against_canonical_manifest(
    manifest_entries: dict[str, list[dict[str, Any]]],
    *,
    categories: list[str],
    canonical_manifest_path: Path = CANONICAL_SPLIT_MANIFEST_PATH,
) -> None:
    """Verify exact split membership, per-category counts, paths, labels, and categories against canonical manifest."""
    if not canonical_manifest_path.is_file():
        raise FileNotFoundError(
            f"Canonical original split manifest not found: {canonical_manifest_path}"
        )
    if set(manifest_entries.keys()) != set(REQUIRED_SPLITS):
        raise ValueError(
            f"Strict manifest check failed: expected splits {list(REQUIRED_SPLITS)}, "
            f"got {sorted(manifest_entries.keys())}."
        )

    canonical_payload = json.loads(canonical_manifest_path.read_text(encoding="utf-8"))
    canonical_categories = canonical_payload.get("categories")
    if list(canonical_categories or []) != list(MVP_CATEGORIES) or list(categories) != list(MVP_CATEGORIES):
        raise ValueError(
            "Strict manifest check failed: canonical categories do not match MVP_CATEGORIES."
        )
    canonical_splits = canonical_payload.get("splits")
    if not isinstance(canonical_splits, dict) or set(canonical_splits.keys()) != set(REQUIRED_SPLITS):
        raise ValueError("Canonical manifest file has invalid 'splits' structure.")

    canon_counts: dict[str, dict[str, int]] = {}
    actual_counts: dict[str, dict[str, int]] = {}
    canon_by_path: dict[str, tuple[str, int, str]] = {}
    actual_by_path: dict[str, tuple[str, int, str]] = {}

    for split_name in REQUIRED_SPLITS:
        c_counts = {cat: 0 for cat in MVP_CATEGORIES}
        for item in canonical_splits[split_name]:
            norm_path = normalize_manifest_relpath(item["path"])
            lbl = int(item["label"])
            cat = str(item["category"])
            canon_by_path[norm_path] = (split_name, lbl, cat)
            c_counts[cat] += 1
        canon_counts[split_name] = c_counts

        a_counts = {cat: 0 for cat in MVP_CATEGORIES}
        for idx, item in enumerate(manifest_entries[split_name]):
            if "category" not in item or not isinstance(item["category"], str):
                raise ValueError(
                    f"Strict manifest check failed: entry {split_name}[{idx}] is missing 'category'."
                )
            norm_path = normalize_manifest_relpath(item["path"])
            lbl = int(item["label"])
            cat = str(item["category"])
            if norm_path in actual_by_path:
                first_split = actual_by_path[norm_path][0]
                raise ValueError(
                    f"Strict manifest check failed: duplicate sample path '{norm_path}' "
                    f"(seen in '{first_split}' and '{split_name}')."
                )
            actual_by_path[norm_path] = (split_name, lbl, cat)
            if 0 <= lbl < len(MVP_CATEGORIES):
                a_counts[MVP_CATEGORIES[lbl]] += 1
        actual_counts[split_name] = a_counts

    expected_split_totals = {name: len(canonical_splits[name]) for name in REQUIRED_SPLITS}
    actual_split_totals = {name: len(manifest_entries[name]) for name in REQUIRED_SPLITS}
    if (
        sum(actual_split_totals.values()) != ORIGINAL_MANIFEST_TOTAL
        or actual_split_totals != ORIGINAL_MANIFEST_SPLIT_TOTALS
        or expected_split_totals != ORIGINAL_MANIFEST_SPLIT_TOTALS
    ):
        raise ValueError(
            f"Strict manifest check failed: expected total={ORIGINAL_MANIFEST_TOTAL} with "
            f"splits={ORIGINAL_MANIFEST_SPLIT_TOTALS}, got total={sum(actual_split_totals.values())} "
            f"with splits={actual_split_totals}."
        )

    for split_name in REQUIRED_SPLITS:
        if actual_counts[split_name] != canon_counts[split_name]:
            diffs = {
                cat: (actual_counts[split_name][cat], canon_counts[split_name][cat])
                for cat in MVP_CATEGORIES
                if actual_counts[split_name][cat] != canon_counts[split_name][cat]
            }
            raise ValueError(
                f"Strict manifest check failed: per-category counts in split '{split_name}' "
                f"differ from canonical manifest (actual vs expected): {diffs}."
            )

    missing_paths = sorted(set(canon_by_path) - set(actual_by_path))
    extra_paths = sorted(set(actual_by_path) - set(canon_by_path))
    if missing_paths or extra_paths:
        raise ValueError(
            "Strict manifest check failed: sample paths do not match canonical original manifest "
            f"(missing={len(missing_paths)} e.g. {missing_paths[:3]}, "
            f"unexpected={len(extra_paths)} e.g. {extra_paths[:3]})."
        )

    for norm_path, canon_assignment in canon_by_path.items():
        actual_assignment = actual_by_path[norm_path]
        if actual_assignment != canon_assignment:
            c_split, c_lbl, c_cat = canon_assignment
            a_split, a_lbl, a_cat = actual_assignment
            raise ValueError(
                f"Strict manifest check failed for sample '{norm_path}': expected "
                f"(split={c_split!r}, label={c_lbl}, category={c_cat!r}), got "
                f"(split={a_split!r}, label={a_lbl}, category={a_cat!r})."
            )


def validate_dataset_splits(
    splits: dict[str, list[tuple[str, int]]],
    *,
    categories: list[str] = MVP_CATEGORIES,
    manifest_categories: list[str] | None = None,
    manifest_entries: dict[str, list[dict[str, Any]]] | None = None,
    data_root: Path | None = None,
    check_images: bool = True,
    strict_manifest: bool = False,
    canonical_manifest_path: Path = CANONICAL_SPLIT_MANIFEST_PATH,
) -> dict[str, Any]:
    """Validate dataset splits for path safety, readability, labels, duplicates, and balance."""
    if not categories:
        raise ValueError("categories must not be empty.")
    if manifest_categories is not None and list(manifest_categories) != list(categories):
        raise ValueError(
            f"Manifest categories {manifest_categories!r} do not match expected {list(categories)!r}."
        )

    missing_splits = [name for name in REQUIRED_SPLITS if name not in splits]
    if missing_splits:
        raise ValueError(f"Dataset is missing required splits: {missing_splits}.")

    if strict_manifest:
        if manifest_entries is None:
            raise ValueError("--strict-manifest requires an existing manifest JSON.")
        if list(categories) != list(MVP_CATEGORIES):
            raise ValueError("--strict-manifest requires the 9 canonical MVP_CATEGORIES.")

    resolved_root = data_root.resolve() if data_root is not None else None
    seen_paths: dict[Path, str] = {}
    per_split_class_counts: dict[str, dict[str, int]] = {}
    split_totals: dict[str, int] = {}

    for split_name in REQUIRED_SPLITS:
        samples = splits[split_name]
        if not samples:
            raise ValueError(f"Split '{split_name}' must contain at least one sample.")

        raw_items = manifest_entries.get(split_name) if manifest_entries is not None else None
        if raw_items is not None and len(raw_items) != len(samples):
            raise ValueError(
                f"Manifest entry count mismatch in split '{split_name}': "
                f"{len(raw_items)} != {len(samples)}."
            )

        for idx, (sample_path, label) in enumerate(samples):
            if isinstance(label, bool) or not isinstance(label, int):
                raise ValueError(
                    f"Invalid label type in split '{split_name}' at index {idx}: {label!r}."
                )
            if label < 0 or label >= len(categories):
                raise ValueError(
                    f"Out-of-range label {label} in split '{split_name}' for {sample_path!r} "
                    f"(valid: 0..{len(categories) - 1})."
                )
            if raw_items is not None:
                entry = raw_items[idx]
                declared_cat = entry.get("category")
                expected_cat = categories[label]
                if declared_cat is not None and declared_cat != expected_cat:
                    raise ValueError(
                        f"Category/label mismatch in split '{split_name}' for {entry.get('path')!r}: "
                        f"category={declared_cat!r} does not match label {label} ({expected_cat!r})."
                    )

    if strict_manifest and manifest_entries is not None:
        _validate_against_canonical_manifest(
            manifest_entries,
            categories=categories,
            canonical_manifest_path=canonical_manifest_path,
        )

    for split_name in REQUIRED_SPLITS:
        samples = splits[split_name]
        counts = {cat: 0 for cat in categories}
        for sample_path, label in samples:
            path_obj = Path(sample_path)
            resolved_sample = path_obj.resolve()

            if resolved_root is not None:
                try:
                    resolved_sample.relative_to(resolved_root)
                except ValueError as exc:
                    raise ValueError(
                        f"Sample path in split '{split_name}' escapes dataset root '{data_root}': {sample_path!r}"
                    ) from exc

            if resolved_sample in seen_paths:
                first_split = seen_paths[resolved_sample]
                if first_split == split_name:
                    raise ValueError(
                        f"Duplicate image path inside split '{split_name}': {sample_path!r}"
                    )
                raise ValueError(
                    f"Duplicate image path shared across splits '{first_split}' and '{split_name}': "
                    f"{sample_path!r}"
                )
            seen_paths[resolved_sample] = split_name

            if not path_obj.is_file():
                raise ValueError(
                    f"Missing image file in split '{split_name}': {sample_path!r}"
                )
            if path_obj.suffix.lower() not in IMAGE_EXTENSIONS:
                raise ValueError(
                    f"Unsupported image extension '{path_obj.suffix}' in split '{split_name}': {sample_path!r}"
                )
            if path_obj.stat().st_size == 0:
                raise ValueError(
                    f"Zero-byte corrupt image in split '{split_name}': {sample_path!r}"
                )

            if check_images:
                try:
                    with Image.open(path_obj) as probe:
                        probe.verify()
                    with Image.open(path_obj) as decoded:
                        decoded.convert("RGB")
                except (OSError, ValueError, SyntaxError) as exc:
                    raise ValueError(
                        f"Unreadable/corrupt image in split '{split_name}': {sample_path!r}"
                    ) from exc

            counts[categories[label]] += 1

        missing_categories = [cat for cat, cnt in counts.items() if cnt == 0]
        if missing_categories:
            raise ValueError(
                f"Split '{split_name}' has 0 samples for required categories: {missing_categories}."
            )

        per_split_class_counts[split_name] = counts
        split_totals[split_name] = len(samples)

    total_samples = sum(split_totals.values())
    return {
        "total_samples": total_samples,
        "split_totals": split_totals,
        "per_split_class_counts": per_split_class_counts,
        "categories": list(categories),
        "strict_manifest": strict_manifest,
    }


def load_dataset_splits(
    data_dir: str | Path,
    *,
    categories: list[str] = MVP_CATEGORIES,
    train_ratio: float = 0.70,
    val_ratio: float = 0.15,
    test_ratio: float = 0.15,
    seed: int = 42,
    split_manifest_path: str | Path | None = None,
    validate: bool = True,
    check_images: bool = True,
    strict_manifest: bool = False,
) -> dict[str, list[tuple[str, int]]]:
    """
    Load or generate deterministic 70/15/15 train/val/test splits.

    Supports either pre-split folders (`data_dir/train`, `data_dir/val`,
    `data_dir/test`) or a single folder of class subdirectories split via
    stratified sampling.
    """
    root = Path(data_dir)
    if not root.is_dir():
        raise FileNotFoundError(f"Dataset directory not found: {root}")

    manifest_file = Path(split_manifest_path) if split_manifest_path is not None else None
    if strict_manifest and (manifest_file is None or not manifest_file.is_file()):
        raise FileNotFoundError(
            f"--strict-manifest requires an existing split manifest file (got: {manifest_file})."
        )

    if manifest_file is not None and manifest_file.is_file():
        manifest = json.loads(manifest_file.read_text(encoding="utf-8"))
        manifest_splits = manifest.get("splits")
        if not isinstance(manifest_splits, dict):
            raise ValueError(f"Invalid split manifest format in {manifest_file}: missing 'splits' mapping.")

        splits: dict[str, list[tuple[str, int]]] = {}
        manifest_entries: dict[str, list[dict[str, Any]]] = {}
        for split_name, entries in manifest_splits.items():
            if not isinstance(entries, list):
                raise ValueError(f"Manifest split '{split_name}' must be a list.")
            resolved_entries: list[tuple[str, int]] = []
            typed_entries: list[dict[str, Any]] = []
            for idx, item in enumerate(entries):
                if not isinstance(item, dict) or "path" not in item or "label" not in item:
                    raise ValueError(
                        f"Manifest entry at {split_name}[{idx}] must contain 'path' and 'label'."
                    )
                label_val = item["label"]
                if isinstance(label_val, bool) or not isinstance(label_val, int):
                    raise ValueError(
                        f"Invalid manifest label at {split_name}[{idx}]: {label_val!r}."
                    )
                sample_path = resolve_manifest_sample_path(
                    item["path"],
                    root,
                    categories=categories,
                )
                resolved_entries.append((str(sample_path), int(label_val)))
                typed_entries.append(item)
            splits[split_name] = resolved_entries
            manifest_entries[split_name] = typed_entries

        if validate or strict_manifest:
            validate_dataset_splits(
                splits,
                categories=categories,
                manifest_categories=manifest.get("categories"),
                manifest_entries=manifest_entries,
                data_root=root,
                check_images=check_images,
                strict_manifest=strict_manifest,
            )
        return splits

    pre_split_dirs = {name: root / name for name in ("train", "val", "test")}
    if all(path.is_dir() for path in pre_split_dirs.values()):
        splits = {
            name: _scan_class_folders(path, categories)
            for name, path in pre_split_dirs.items()
        }
    else:
        if abs((train_ratio + val_ratio + test_ratio) - 1.0) > 1e-6:
            raise ValueError("train_ratio + val_ratio + test_ratio must equal 1.0.")

        all_samples = _scan_class_folders(root, categories)
        if not all_samples:
            raise ValueError(
                f"No images found under {root} matching categories {categories}."
            )

        labels = [label for _, label in all_samples]
        min_class_count = min(labels.count(c) for c in set(labels))
        use_stratify = min_class_count >= 3 and len(all_samples) >= len(set(labels)) * 3

        train_samples, temp_samples = train_test_split(
            all_samples,
            train_size=train_ratio,
            random_state=seed,
            stratify=labels if use_stratify else None,
        )

        temp_labels = [label for _, label in temp_samples]
        temp_min_count = min(temp_labels.count(c) for c in set(temp_labels))
        stratify_temp = temp_min_count >= 2 and len(temp_samples) >= len(set(temp_labels)) * 2
        val_fraction_of_temp = val_ratio / (val_ratio + test_ratio)

        val_samples, test_samples = train_test_split(
            temp_samples,
            train_size=val_fraction_of_temp,
            random_state=seed,
            stratify=temp_labels if stratify_temp else None,
        )
        splits = {
            "train": train_samples,
            "val": val_samples,
            "test": test_samples,
        }

    if validate:
        validate_dataset_splits(
            splits,
            categories=categories,
            data_root=root,
            check_images=check_images,
            strict_manifest=False,
        )

    if manifest_file is not None:
        resolved_root = root.resolve()

        def _portable_manifest_path(sample_path: str) -> str:
            rel = Path(sample_path).resolve().relative_to(resolved_root)
            return (Path(root.name) / rel).as_posix()

        manifest_file.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "categories": list(categories),
            "seed": seed,
            "splits": {
                split_name: [
                    {
                        "path": _portable_manifest_path(path),
                        "label": label,
                        "category": categories[label],
                    }
                    for path, label in entries
                ]
                for split_name, entries in splits.items()
            },
        }
        manifest_file.write_text(json.dumps(payload, indent=2), encoding="utf-8")

    return splits


def _run_epoch(
    model: nn.Module,
    loader: DataLoader[tuple[torch.Tensor, int]],
    criterion: nn.Module,
    device: torch.device,
    *,
    optimizer: torch.optim.Optimizer | None = None,
) -> tuple[float, float]:
    """Run one training or validation epoch and return `(avg_loss, accuracy)`."""
    is_train = optimizer is not None
    model.train(is_train)

    total_loss = 0.0
    total_correct = 0
    total_samples = 0

    context = torch.enable_grad() if is_train else torch.inference_mode()
    with context:
        for images, labels in loader:
            images = images.to(device)
            labels = labels.to(device)

            if is_train:
                optimizer.zero_grad()

            logits = model(images)
            loss = criterion(logits, labels)

            if is_train:
                loss.backward()
                optimizer.step()

            batch_size = labels.size(0)
            total_loss += float(loss.item()) * batch_size
            preds = logits.argmax(dim=-1)
            total_correct += int((preds == labels).sum().item())
            total_samples += batch_size

    if total_samples == 0:
        return 0.0, 0.0
    return total_loss / total_samples, total_correct / total_samples


def train_backbone(
    backbone: str,
    splits: dict[str, list[tuple[str, int]]],
    *,
    output_dir: str | Path = DEFAULT_WEIGHTS_DIR,
    epochs: int = 10,
    batch_size: int = 32,
    learning_rate: float = 1e-3,
    freeze_backbone: bool = True,
    pretrained: bool = True,
    num_workers: int = 0,
    device: str | torch.device | None = None,
) -> dict[str, Any]:
    """Train a GarmentClassifier backbone and save the best validation checkpoint."""
    torch.manual_seed(42)

    train_dataset = GarmentFolderDataset(splits["train"], transform=get_train_transform())
    val_dataset = GarmentFolderDataset(splits["val"], transform=get_eval_transform())

    train_loader = DataLoader(
        train_dataset,
        batch_size=batch_size,
        shuffle=True,
        num_workers=num_workers,
    )
    val_loader = DataLoader(
        val_dataset,
        batch_size=batch_size,
        shuffle=False,
        num_workers=num_workers,
    )

    classifier = GarmentClassifier(
        backbone=backbone,
        categories=list(MVP_CATEGORIES),
        uncertainty_threshold=UNCERTAINTY_THRESHOLD,
        pretrained=pretrained,
        freeze_backbone=freeze_backbone,
        device=device,
    )
    model = classifier.model
    criterion = nn.CrossEntropyLoss()
    trainable_params = [p for p in model.parameters() if p.requires_grad]
    optimizer = torch.optim.Adam(trainable_params, lr=learning_rate)

    checkpoint_path = Path(output_dir) / f"{classifier.backbone}.pth"
    best_val_acc = -1.0
    best_val_loss = float("inf")
    best_epoch = 0
    history: list[dict[str, float | int]] = []

    for epoch in range(1, epochs + 1):
        train_loss, train_acc = _run_epoch(
            model, train_loader, criterion, classifier.device, optimizer=optimizer
        )
        val_loss, val_acc = _run_epoch(
            model, val_loader, criterion, classifier.device, optimizer=None
        )

        history.append(
            {
                "epoch": epoch,
                "train_loss": round(train_loss, 4),
                "train_acc": round(train_acc, 4),
                "val_loss": round(val_loss, 4),
                "val_acc": round(val_acc, 4),
            }
        )

        is_better = (val_acc > best_val_acc) or (
            val_acc == best_val_acc and val_loss < best_val_loss
        )
        if is_better:
            best_val_acc = val_acc
            best_val_loss = val_loss
            best_epoch = epoch
            classifier.save_checkpoint(checkpoint_path)

        print(
            f"[{classifier.backbone}] Epoch {epoch}/{epochs} | "
            f"train_loss={train_loss:.4f} train_acc={train_acc:.4f} | "
            f"val_loss={val_loss:.4f} val_acc={val_acc:.4f}"
        )

    return {
        "backbone": classifier.backbone,
        "checkpoint_path": str(checkpoint_path),
        "best_epoch": best_epoch,
        "best_val_acc": round(best_val_acc, 4),
        "best_val_loss": round(best_val_loss, 4),
        "history": history,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Train MobileNetV3-Large and ResNet50 on a 70/15/15 garment dataset split."
    )
    parser.add_argument("--data-dir", required=True, help="Root directory of garment dataset.")
    parser.add_argument(
        "--output-dir",
        default=str(DEFAULT_WEIGHTS_DIR),
        help="Directory to save best validation checkpoints.",
    )
    parser.add_argument(
        "--backbones",
        nargs="+",
        default=list(SUPPORTED_BACKBONES),
        choices=list(SUPPORTED_BACKBONES),
        help="Model architectures to train.",
    )
    parser.add_argument("--epochs", type=int, default=10)
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--lr", type=float, default=1e-3)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--num-workers", type=int, default=0)
    parser.add_argument(
        "--unfreeze-backbone",
        action="store_true",
        help="Fine-tune all backbone layers instead of training only the classifier head.",
    )
    parser.add_argument(
        "--no-pretrained",
        action="store_true",
        help="Initialize models without ImageNet pretrained weights.",
    )
    parser.add_argument(
        "--split-manifest",
        default=None,
        help="Optional JSON file path to save/load exact 70/15/15 split assignments.",
    )
    parser.add_argument(
        "--validate-only",
        action="store_true",
        help="Validate dataset paths, images, labels, and class counts, then exit without training.",
    )
    parser.add_argument(
        "--strict-manifest",
        action="store_true",
        help="Require an existing manifest matching the original 1,350 (944/203/203) 9-class split.",
    )
    args = parser.parse_args()

    manifest_path = (
        Path(args.split_manifest)
        if args.split_manifest is not None
        else (
            CANONICAL_SPLIT_MANIFEST_PATH
            if args.strict_manifest
            else Path(args.output_dir) / "splits.json"
        )
    )
    splits = load_dataset_splits(
        args.data_dir,
        seed=args.seed,
        split_manifest_path=manifest_path,
        validate=True,
        check_images=True,
        strict_manifest=args.strict_manifest,
    )
    summary_report = _summarize_splits(
        splits,
        list(MVP_CATEGORIES),
        strict_manifest=args.strict_manifest,
    )
    print(
        f"Loaded dataset splits -> train: {len(splits['train'])}, "
        f"val: {len(splits['val'])}, test: {len(splits['test'])}"
    )

    if args.validate_only:
        print("Dataset validation succeeded (validate-only mode; skipping training).")
        print(json.dumps(summary_report, indent=2))
        return

    summaries = []
    for backbone in args.backbones:
        summary = train_backbone(
            backbone,
            splits,
            output_dir=args.output_dir,
            epochs=args.epochs,
            batch_size=args.batch_size,
            learning_rate=args.lr,
            freeze_backbone=not args.unfreeze_backbone,
            pretrained=not args.no_pretrained,
            num_workers=args.num_workers,
        )
        summaries.append(summary)

    print("\nTraining complete:")
    print(json.dumps(summaries, indent=2))


if __name__ == "__main__":
    main()
