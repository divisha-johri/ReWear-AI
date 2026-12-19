"""Garment classification with MobileNetV3-Large and ResNet50 transfer learning."""

from __future__ import annotations

import io
from pathlib import Path
from typing import Any, Literal

import torch
import torch.nn as nn
from PIL import Image
from torchvision import models, transforms

from ml.config import (
    IMAGE_SIZE,
    IMAGENET_MEAN,
    IMAGENET_STD,
    MVP_CATEGORIES,
    UNCERTAINTY_THRESHOLD,
)

BackboneName = Literal["mobilenet_v3_large", "resnet50"]
ImageInput = str | Path | bytes | Image.Image

SUPPORTED_BACKBONES: tuple[str, ...] = ("mobilenet_v3_large", "resnet50")


def load_rgb_image(image: ImageInput) -> Image.Image:
    """Load an image path, raw bytes, or PIL Image as an RGB PIL Image."""
    if isinstance(image, Image.Image):
        return image.convert("RGB")
    if isinstance(image, (str, Path)):
        path = Path(image)
        if not path.is_file():
            raise FileNotFoundError(f"Image file not found: {path}")
        with Image.open(path) as img:
            return img.convert("RGB")
    if isinstance(image, (bytes, bytearray)):
        with Image.open(io.BytesIO(image)) as img:
            return img.convert("RGB")
    raise TypeError(f"Unsupported image input type: {type(image).__name__}")


def get_eval_transform(image_size: tuple[int, int] = IMAGE_SIZE) -> transforms.Compose:
    """Return standard ImageNet preprocessing transforms for inference."""
    return transforms.Compose(
        [
            transforms.Resize(image_size),
            transforms.ToTensor(),
            transforms.Normalize(mean=IMAGENET_MEAN, std=IMAGENET_STD),
        ]
    )


def _normalize_backbone_name(backbone: str) -> BackboneName:
    normalized = backbone.strip().lower().replace("-", "_")
    aliases = {
        "mobilenetv3_large": "mobilenet_v3_large",
        "mobilenet_v3_large": "mobilenet_v3_large",
        "resnet50": "resnet50",
        "resnet_50": "resnet50",
    }
    if normalized not in aliases:
        raise ValueError(
            f"Unsupported backbone '{backbone}'. Choose from: {', '.join(SUPPORTED_BACKBONES)}."
        )
    return aliases[normalized]  # type: ignore[return-value]


def _set_backbone_trainable(model: nn.Module, backbone: BackboneName, freeze_backbone: bool) -> None:
    """Freeze feature extractor layers when transfer learning, keeping the head trainable."""
    for param in model.parameters():
        param.requires_grad = not freeze_backbone

    head = model.classifier[-1] if backbone == "mobilenet_v3_large" else model.fc
    for param in head.parameters():
        param.requires_grad = True


def build_classifier_model(
    backbone: str = "mobilenet_v3_large",
    num_classes: int = len(MVP_CATEGORIES),
    *,
    pretrained: bool = True,
    freeze_backbone: bool = True,
) -> nn.Module:
    """Build a MobileNetV3-Large or ResNet50 transfer-learning classifier."""
    canonical = _normalize_backbone_name(backbone)

    if canonical == "mobilenet_v3_large":
        weights = models.MobileNet_V3_Large_Weights.DEFAULT if pretrained else None
        model = models.mobilenet_v3_large(weights=weights)
        in_features = model.classifier[-1].in_features
        model.classifier[-1] = nn.Linear(in_features, num_classes)
    else:
        weights = models.ResNet50_Weights.DEFAULT if pretrained else None
        model = models.resnet50(weights=weights)
        in_features = model.fc.in_features
        model.fc = nn.Linear(in_features, num_classes)

    _set_backbone_trainable(model, canonical, freeze_backbone)
    return model


class GarmentClassifier:
    """Inference and transfer-learning wrapper for clothing category classification."""

    def __init__(
        self,
        backbone: str = "mobilenet_v3_large",
        categories: list[str] | None = None,
        *,
        checkpoint_path: str | Path | None = None,
        uncertainty_threshold: float = UNCERTAINTY_THRESHOLD,
        pretrained: bool = True,
        freeze_backbone: bool = True,
        device: str | torch.device | None = None,
    ) -> None:
        self.backbone: BackboneName = _normalize_backbone_name(backbone)
        self.categories = list(categories) if categories is not None else list(MVP_CATEGORIES)
        if not self.categories:
            raise ValueError("categories must not be empty.")
        if not 0.0 <= uncertainty_threshold <= 1.0:
            raise ValueError("uncertainty_threshold must be between 0.0 and 1.0.")

        self.uncertainty_threshold = uncertainty_threshold
        self.device = torch.device(device) if device is not None else torch.device(
            "cuda" if torch.cuda.is_available() else "cpu"
        )
        self.transform = get_eval_transform()
        self.model = build_classifier_model(
            self.backbone,
            num_classes=len(self.categories),
            pretrained=pretrained and checkpoint_path is None,
            freeze_backbone=freeze_backbone,
        ).to(self.device)
        self.has_trained_head = False

        if checkpoint_path is not None:
            self.load_checkpoint(checkpoint_path)

        self.model.eval()

    def load_checkpoint(self, checkpoint_path: str | Path) -> None:
        """Load trained classifier weights from disk and validate checkpoint metadata."""
        self.has_trained_head = False
        path = Path(checkpoint_path)
        if not path.is_file():
            raise FileNotFoundError(f"Checkpoint not found: {path}")
        if path.stat().st_size == 0:
            raise ValueError(f"Checkpoint file is empty: {path}")

        state = torch.load(path, map_location=self.device, weights_only=True)
        if isinstance(state, dict) and "state_dict" in state:
            ckpt_backbone = state.get("backbone")
            if ckpt_backbone is not None:
                normalized_ckpt_backbone = _normalize_backbone_name(str(ckpt_backbone))
                if normalized_ckpt_backbone != self.backbone:
                    raise ValueError(
                        f"Checkpoint backbone mismatch: expected '{self.backbone}', "
                        f"found '{normalized_ckpt_backbone}' in {path}."
                    )
            ckpt_categories = state.get("categories")
            if ckpt_categories is not None and list(ckpt_categories) != list(self.categories):
                raise ValueError(
                    f"Checkpoint categories mismatch in {path}: "
                    f"expected {list(self.categories)!r}, found {list(ckpt_categories)!r}."
                )
            state_dict = state["state_dict"]
        else:
            state_dict = state

        if not isinstance(state_dict, dict) or not state_dict:
            raise ValueError(f"Invalid classifier state_dict in checkpoint: {path}")

        self.model.load_state_dict(state_dict)
        self.model.eval()
        self.has_trained_head = True

    def save_checkpoint(self, checkpoint_path: str | Path) -> Path:
        """Save model weights and metadata to disk."""
        path = Path(checkpoint_path)
        path.parent.mkdir(parents=True, exist_ok=True)
        torch.save(
            {
                "backbone": self.backbone,
                "categories": self.categories,
                "state_dict": self.model.state_dict(),
            },
            path,
        )
        return path

    @torch.inference_mode()
    def predict(self, image: ImageInput, *, top_k: int = 3) -> dict[str, Any]:
        """Classify a garment image and fall back to 'uncertain' below threshold."""
        rgb_image = load_rgb_image(image)
        tensor = self.transform(rgb_image).unsqueeze(0).to(self.device)

        logits = self.model(tensor)
        probs = torch.softmax(logits, dim=-1).squeeze(0)

        k = min(max(top_k, 1), len(self.categories))
        top_probs, top_indices = torch.topk(probs, k=k)

        top_predictions = [
            {
                "category": self.categories[int(idx)],
                "confidence": round(float(prob), 4),
            }
            for prob, idx in zip(top_probs.tolist(), top_indices.tolist())
        ]

        best = top_predictions[0]
        confidence = best["confidence"]
        predicted_category = best["category"]
        is_uncertain = confidence < self.uncertainty_threshold

        return {
            "category": "uncertain" if is_uncertain else predicted_category,
            "predicted_category": predicted_category,
            "confidence": confidence,
            "is_uncertain": is_uncertain,
            "threshold": self.uncertainty_threshold,
            "backbone": self.backbone,
            "has_trained_head": self.has_trained_head,
            "top_predictions": top_predictions,
        }
