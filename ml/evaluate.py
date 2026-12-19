"""Experiment 1 evaluation for MobileNetV3-Large and ResNet50 on the 15% test split."""

from __future__ import annotations

import argparse
import json
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch
from sklearn.metrics import (
    accuracy_score,
    confusion_matrix,
    precision_recall_fscore_support,
)
from torch.utils.data import DataLoader

from ml.classifier import (
    GarmentClassifier,
    SUPPORTED_BACKBONES,
    get_eval_transform,
)
from ml.config import MVP_CATEGORIES, UNCERTAINTY_THRESHOLD
from ml.train import DEFAULT_WEIGHTS_DIR, GarmentFolderDataset, load_dataset_splits

HISTORICAL_EXPERIMENT1_RESULTS_PATH = (
    Path(__file__).resolve().parent / "experiment1_results.json"
)
DEFAULT_RESULTS_PATH = Path(
    "ml/evaluation/output/recovered_experiment1_results.json"
)


def _measure_single_image_latency_ms(
    model: torch.nn.Module,
    sample_tensors: list[torch.Tensor],
    device: torch.device,
    *,
    warmup_runs: int = 5,
    max_samples: int = 50,
) -> float:
    """Measure average per-image inference latency in milliseconds on `device`."""
    if not sample_tensors:
        return 0.0

    model_on_device = model.to(device)
    model_on_device.eval()

    probe_subset = sample_tensors[:max_samples]
    warmup_input = probe_subset[0].unsqueeze(0).to(device)
    is_cuda = device.type == "cuda"

    with torch.inference_mode():
        for _ in range(warmup_runs):
            _ = model_on_device(warmup_input)
        if is_cuda:
            torch.cuda.synchronize(device)

        elapsed_seconds = 0.0
        for tensor in probe_subset:
            batch = tensor.unsqueeze(0).to(device)
            if is_cuda:
                torch.cuda.synchronize(device)
            start = time.perf_counter()
            _ = model_on_device(batch)
            if is_cuda:
                torch.cuda.synchronize(device)
            elapsed_seconds += time.perf_counter() - start

    return round((elapsed_seconds / len(probe_subset)) * 1000.0, 3)


def evaluate_checkpoint(
    backbone: str,
    checkpoint_path: str | Path,
    test_samples: list[tuple[str, int]],
    *,
    batch_size: int = 32,
    num_workers: int = 0,
    uncertainty_threshold: float = UNCERTAINTY_THRESHOLD,
    latency_max_samples: int = 50,
) -> dict[str, Any]:
    """Evaluate one saved GarmentClassifier checkpoint on the held-out test split."""
    classifier = GarmentClassifier(
        backbone=backbone,
        categories=list(MVP_CATEGORIES),
        checkpoint_path=checkpoint_path,
        uncertainty_threshold=uncertainty_threshold,
        pretrained=False,
    )

    test_dataset = GarmentFolderDataset(test_samples, transform=get_eval_transform())
    test_loader = DataLoader(
        test_dataset,
        batch_size=batch_size,
        shuffle=False,
        num_workers=num_workers,
    )

    y_true: list[int] = []
    y_pred: list[int] = []
    confidences: list[float] = []
    latency_samples: list[torch.Tensor] = []

    with torch.inference_mode():
        for images, labels in test_loader:
            if len(latency_samples) < latency_max_samples:
                needed = latency_max_samples - len(latency_samples)
                latency_samples.extend(list(images[:needed].cpu()))

            logits = classifier.model(images.to(classifier.device))
            probs = torch.softmax(logits, dim=-1)
            max_probs, preds = probs.max(dim=-1)

            y_true.extend(labels.tolist())
            y_pred.extend(preds.cpu().tolist())
            confidences.extend(max_probs.cpu().tolist())

    label_indices = list(range(len(MVP_CATEGORIES)))
    accuracy = float(accuracy_score(y_true, y_pred))

    macro_precision, macro_recall, macro_f1, _ = precision_recall_fscore_support(
        y_true,
        y_pred,
        labels=label_indices,
        average="macro",
        zero_division=0,
    )
    weighted_precision, weighted_recall, weighted_f1, _ = precision_recall_fscore_support(
        y_true,
        y_pred,
        labels=label_indices,
        average="weighted",
        zero_division=0,
    )
    per_p, per_r, per_f1, per_support = precision_recall_fscore_support(
        y_true,
        y_pred,
        labels=label_indices,
        average=None,
        zero_division=0,
    )
    cm = confusion_matrix(y_true, y_pred, labels=label_indices)

    conf_arr = np.asarray(confidences, dtype=np.float32)
    confident_mask = conf_arr >= uncertainty_threshold
    uncertain_count = int((~confident_mask).sum())
    uncertain_rate = float(uncertain_count / len(y_true)) if y_true else 0.0
    selective_accuracy = (
        float(
            accuracy_score(
                np.asarray(y_true)[confident_mask],
                np.asarray(y_pred)[confident_mask],
            )
        )
        if bool(confident_mask.any())
        else None
    )

    cpu_latency_ms = _measure_single_image_latency_ms(
        classifier.model,
        latency_samples,
        torch.device("cpu"),
        max_samples=latency_max_samples,
    )
    gpu_latency_ms = (
        _measure_single_image_latency_ms(
            classifier.model,
            latency_samples,
            torch.device("cuda"),
            max_samples=latency_max_samples,
        )
        if torch.cuda.is_available()
        else None
    )

    per_class = {
        cat: {
            "precision": round(float(per_p[idx]), 4),
            "recall": round(float(per_r[idx]), 4),
            "f1": round(float(per_f1[idx]), 4),
            "support": int(per_support[idx]),
        }
        for idx, cat in enumerate(MVP_CATEGORIES)
    }

    return {
        "backbone": classifier.backbone,
        "checkpoint_path": str(checkpoint_path),
        "test_samples": len(y_true),
        "accuracy": round(accuracy, 4),
        "precision_macro": round(float(macro_precision), 4),
        "recall_macro": round(float(macro_recall), 4),
        "macro_f1": round(float(macro_f1), 4),
        "precision_weighted": round(float(weighted_precision), 4),
        "recall_weighted": round(float(weighted_recall), 4),
        "weighted_f1": round(float(weighted_f1), 4),
        "uncertainty_threshold": uncertainty_threshold,
        "uncertain_predictions": uncertain_count,
        "uncertain_rate": round(uncertain_rate, 4),
        "selective_accuracy_above_threshold": (
            round(selective_accuracy, 4) if selective_accuracy is not None else None
        ),
        "latency_ms": {
            "cpu_avg_ms": cpu_latency_ms,
            "gpu_avg_ms": gpu_latency_ms,
            "samples_timed": len(latency_samples),
        },
        "confusion_matrix": {
            "labels": list(MVP_CATEGORIES),
            "matrix": cm.tolist(),
        },
        "per_class_metrics": per_class,
    }


def evaluate_all(
    data_dir: str | Path,
    *,
    weights_dir: str | Path = DEFAULT_WEIGHTS_DIR,
    output_path: str | Path = DEFAULT_RESULTS_PATH,
    backbones: list[str] | tuple[str, ...] = SUPPORTED_BACKBONES,
    batch_size: int = 32,
    seed: int = 42,
    num_workers: int = 0,
    split_manifest_path: str | Path | None = None,
    strict_manifest: bool = False,
    validate_dataset: bool = True,
    allow_overwrite: bool = False,
) -> dict[str, Any]:
    """Evaluate all saved checkpoints on the held-out 15% test split and write JSON."""
    out_file = Path(output_path)
    if not allow_overwrite:
        if out_file.resolve() == HISTORICAL_EXPERIMENT1_RESULTS_PATH.resolve():
            raise FileExistsError(
                f"Refusing to overwrite historical Experiment 1 results at {out_file}. "
                "Choose a different --output path or pass --allow-overwrite explicitly."
            )
        if out_file.exists():
            raise FileExistsError(
                f"Evaluation output file already exists: {out_file}. "
                "Pass --allow-overwrite to replace it."
            )

    manifest = (
        Path(split_manifest_path)
        if split_manifest_path is not None
        else Path(weights_dir) / "splits.json"
    )
    splits = load_dataset_splits(
        data_dir,
        seed=seed,
        split_manifest_path=manifest if (manifest.is_file() or strict_manifest) else None,
        validate=validate_dataset,
        check_images=validate_dataset,
        strict_manifest=strict_manifest,
    )
    test_samples = splits["test"]
    if not test_samples:
        raise ValueError("Held-out test split is empty.")

    models_results: dict[str, Any] = {}
    for backbone in backbones:
        ckpt_path = Path(weights_dir) / f"{backbone}.pth"
        models_results[backbone] = evaluate_checkpoint(
            backbone,
            ckpt_path,
            test_samples,
            batch_size=batch_size,
            num_workers=num_workers,
        )

    results = {
        "experiment": "Experiment 1: MobileNetV3-Large vs. ResNet50 Garment Classification",
        "categories": list(MVP_CATEGORIES),
        "split_sizes": {
            "train": len(splits["train"]),
            "val": len(splits["val"]),
            "test": len(test_samples),
        },
        "models": models_results,
    }

    out_file.parent.mkdir(parents=True, exist_ok=True)
    out_file.write_text(json.dumps(results, indent=2), encoding="utf-8")
    return results


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Evaluate saved MobileNetV3-Large and ResNet50 checkpoints on the 15% test split."
    )
    parser.add_argument("--data-dir", required=True, help="Root directory of garment dataset.")
    parser.add_argument(
        "--weights-dir",
        default=str(DEFAULT_WEIGHTS_DIR),
        help="Directory containing saved .pth checkpoints.",
    )
    parser.add_argument(
        "--output",
        default=str(DEFAULT_RESULTS_PATH),
        help="Destination JSON path for evaluation metrics (protected against accidental overwrite).",
    )
    parser.add_argument(
        "--backbones",
        nargs="+",
        default=list(SUPPORTED_BACKBONES),
        choices=list(SUPPORTED_BACKBONES),
        help="Backbones whose checkpoints should be evaluated.",
    )
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--num-workers", type=int, default=0)
    parser.add_argument(
        "--split-manifest",
        default=None,
        help="Optional split manifest JSON produced by ml/train.py.",
    )
    parser.add_argument(
        "--strict-manifest",
        action="store_true",
        help="Require an existing manifest matching the original 1,350 (944/203/203) 9-class split.",
    )
    parser.add_argument(
        "--allow-overwrite",
        action="store_true",
        help="Explicitly allow overwriting an existing evaluation output file.",
    )
    args = parser.parse_args()

    results = evaluate_all(
        args.data_dir,
        weights_dir=args.weights_dir,
        output_path=args.output,
        backbones=args.backbones,
        batch_size=args.batch_size,
        seed=args.seed,
        num_workers=args.num_workers,
        split_manifest_path=args.split_manifest,
        strict_manifest=args.strict_manifest,
        allow_overwrite=args.allow_overwrite,
    )
    print(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
