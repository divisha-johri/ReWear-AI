"""Training pipeline for MobileNetV3-Large and ResNet50 garment classifiers."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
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


def load_dataset_splits(
    data_dir: str | Path,
    *,
    categories: list[str] = MVP_CATEGORIES,
    train_ratio: float = 0.70,
    val_ratio: float = 0.15,
    test_ratio: float = 0.15,
    seed: int = 42,
    split_manifest_path: str | Path | None = None,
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

    if split_manifest_path is not None and Path(split_manifest_path).is_file():
        manifest = json.loads(Path(split_manifest_path).read_text(encoding="utf-8"))
        return {
            split_name: [(item["path"], int(item["label"])) for item in entries]
            for split_name, entries in manifest["splits"].items()
        }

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

    if split_manifest_path is not None:
        manifest_path = Path(split_manifest_path)
        manifest_path.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "categories": list(categories),
            "seed": seed,
            "splits": {
                split_name: [
                    {"path": path, "label": label, "category": categories[label]}
                    for path, label in entries
                ]
                for split_name, entries in splits.items()
            },
        }
        manifest_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")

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
    args = parser.parse_args()

    manifest_path = (
        Path(args.split_manifest)
        if args.split_manifest is not None
        else Path(args.output_dir) / "splits.json"
    )
    splits = load_dataset_splits(
        args.data_dir,
        seed=args.seed,
        split_manifest_path=manifest_path,
    )
    print(
        f"Loaded dataset splits -> train: {len(splits['train'])}, "
        f"val: {len(splits['val'])}, test: {len(splits['test'])}"
    )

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
