"""Visual similarity and purchase redundancy detection via ResNet50 embeddings."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from decimal import Decimal
from pathlib import Path
from typing import Any

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from torchvision import models

from ml.classifier import ImageInput, get_eval_transform, load_rgb_image
from ml.config import SIMILARITY_THRESHOLD

WardrobeEmbeddings = Mapping[str, Sequence[float]] | Sequence[tuple[str, Sequence[float]]]


def _build_resnet50_embedder(pretrained: bool = True) -> nn.Module:
    """Create a ResNet50 backbone outputting 2048-d penultimate-layer embeddings."""
    weights = models.ResNet50_Weights.DEFAULT if pretrained else None
    model = models.resnet50(weights=weights)
    # Replacing the final fc layer with Identity exposes the 2048-d avgpool output.
    model.fc = nn.Identity()
    for param in model.parameters():
        param.requires_grad = False
    model.eval()
    return model


def cosine_similarity(
    embedding_a: Sequence[float] | np.ndarray,
    embedding_b: Sequence[float] | np.ndarray,
) -> float:
    """Compute cosine similarity between two embeddings, clamped to [0.0, 1.0]."""
    vec_a = np.asarray(embedding_a, dtype=np.float32)
    vec_b = np.asarray(embedding_b, dtype=np.float32)

    if vec_a.ndim != 1 or vec_b.ndim != 1 or vec_a.shape[0] != vec_b.shape[0]:
        raise ValueError(
            f"Incompatible embedding shapes: {vec_a.shape} and {vec_b.shape}."
        )

    norm_a = float(np.linalg.norm(vec_a))
    norm_b = float(np.linalg.norm(vec_b))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0

    score = float(np.dot(vec_a, vec_b) / (norm_a * norm_b))
    return max(0.0, min(1.0, score))


def _iter_wardrobe_embeddings(
    wardrobe_embeddings: WardrobeEmbeddings,
) -> list[tuple[str, Sequence[float]]]:
    if isinstance(wardrobe_embeddings, Mapping):
        return [(str(item_id), emb) for item_id, emb in wardrobe_embeddings.items()]
    return [(str(item_id), emb) for item_id, emb in wardrobe_embeddings]


def has_cached_resnet50_weights() -> bool:
    """Return True if ImageNet ResNet50 weights exist in the local Torch Hub cache."""
    weight_filename = Path(models.ResNet50_Weights.DEFAULT.url).name
    hub_dir = Path(torch.hub.get_dir())
    return (hub_dir / "checkpoints" / weight_filename).is_file()


class WardrobeSimilarityEngine:
    """Extracts ResNet50 penultimate embeddings and flags redundant purchases."""

    def __init__(
        self,
        *,
        similarity_threshold: float = SIMILARITY_THRESHOLD,
        pretrained: bool = True,
        device: str | torch.device | None = None,
    ) -> None:
        if not 0.0 <= similarity_threshold <= 1.0:
            raise ValueError("similarity_threshold must be between 0.0 and 1.0.")
        self.similarity_threshold = similarity_threshold
        self.has_pretrained_weights: bool = bool(pretrained)
        self.device = torch.device(device) if device is not None else torch.device(
            "cuda" if torch.cuda.is_available() else "cpu"
        )
        self.transform = get_eval_transform()
        self.model = _build_resnet50_embedder(pretrained=pretrained).to(self.device)

    @torch.inference_mode()
    def extract_embedding(self, image: ImageInput) -> list[float]:
        """Extract an L2-normalized 2048-d ResNet50 penultimate-layer embedding."""
        rgb_image = load_rgb_image(image)
        tensor = self.transform(rgb_image).unsqueeze(0).to(self.device)
        features = self.model(tensor)
        normalized = F.normalize(features, p=2, dim=-1).squeeze(0)
        return normalized.cpu().tolist()

    def find_similar_items(
        self,
        query_embedding: Sequence[float],
        wardrobe_embeddings: WardrobeEmbeddings,
        *,
        threshold: float | None = None,
    ) -> list[dict[str, Any]]:
        """Rank wardrobe items by cosine similarity to a query embedding."""
        effective_threshold = self.similarity_threshold if threshold is None else threshold
        scored: list[dict[str, Any]] = []

        for item_id, candidate_emb in _iter_wardrobe_embeddings(wardrobe_embeddings):
            sim = round(cosine_similarity(query_embedding, candidate_emb), 4)
            scored.append(
                {
                    "item_id": item_id,
                    "similarity": sim,
                    "is_redundant": sim >= effective_threshold,
                }
            )

        scored.sort(key=lambda entry: entry["similarity"], reverse=True)
        return scored

    def check_purchase_redundancy(
        self,
        image: ImageInput | None,
        wardrobe_embeddings: WardrobeEmbeddings,
        *,
        item_name: str,
        category: str,
        color: str | None = None,
        brand: str | None = None,
        price: Decimal | float | None = None,
        image_url: str | None = None,
        compatibility_score: float | None = None,
        threshold: float | None = None,
        query_embedding: Sequence[float] | None = None,
    ) -> dict[str, Any]:
        """
        Evaluate a prospective purchase against existing wardrobe embeddings.

        Returns a payload matching PurchaseCheckBase in
        backend/app/schemas/purchase_check.py.
        """
        effective_threshold = self.similarity_threshold if threshold is None else threshold
        if query_embedding is None:
            if image is None:
                raise ValueError("Either image or query_embedding must be provided.")
            query_embedding = self.extract_embedding(image)
        matches = self.find_similar_items(
            query_embedding,
            wardrobe_embeddings,
            threshold=effective_threshold,
        )

        matching_item_ids = [m["item_id"] for m in matches if m["is_redundant"]]
        redundancy_score = matches[0]["similarity"] if matches else 0.0
        is_redundant = len(matching_item_ids) > 0

        if not matches:
            verdict = "unique"
            analysis_summary = (
                "No existing wardrobe embeddings to compare against; "
                "no visual redundancy detected."
            )
        elif is_redundant:
            verdict = "redundant"
            analysis_summary = (
                f"Flagged as redundant: found {len(matching_item_ids)} visually similar "
                f"wardrobe item(s) at or above the {effective_threshold:.2f} threshold "
                f"(max cosine similarity: {redundancy_score:.4f})."
            )
        else:
            verdict = "unique"
            analysis_summary = (
                f"Not redundant: max cosine similarity is {redundancy_score:.4f}, "
                f"below the {effective_threshold:.2f} redundancy threshold."
            )

        return {
            "item_name": item_name[:150],
            "category": category[:60],
            "color": color[:50] if color is not None else None,
            "brand": brand[:100] if brand is not None else None,
            "price": Decimal(str(price)) if price is not None else None,
            "image_url": image_url[:500] if image_url is not None else None,
            "verdict": verdict,
            "compatibility_score": compatibility_score,
            "redundancy_score": redundancy_score,
            "analysis_summary": analysis_summary,
            "matching_item_ids": matching_item_ids,
        }
