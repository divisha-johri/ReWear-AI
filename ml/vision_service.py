"""Unified FastAPI-ready vision pipeline combining classification, color, and similarity."""

from __future__ import annotations

import os
import tempfile
from decimal import Decimal
from functools import lru_cache
from pathlib import Path
from typing import Any

from ml.classifier import GarmentClassifier, ImageInput, load_rgb_image
from ml.color_extractor import extract_dominant_colors
from ml.config import SIMILARITY_THRESHOLD
from ml.similarity import WardrobeEmbeddings, WardrobeSimilarityEngine


@lru_cache(maxsize=4)
def get_classifier(
    backbone: str = "mobilenet_v3_large",
    checkpoint_path: str | None = None,
    pretrained: bool = True,
) -> GarmentClassifier:
    """Return a cached GarmentClassifier instance for reuse across FastAPI requests."""
    return GarmentClassifier(
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
    )


@lru_cache(maxsize=2)
def get_similarity_engine(pretrained: bool = True) -> WardrobeSimilarityEngine:
    """Return a cached WardrobeSimilarityEngine instance for reuse across FastAPI requests."""
    return WardrobeSimilarityEngine(pretrained=pretrained)


def extract_garment_colors(image: ImageInput, *, k: int = 3) -> dict[str, Any]:
    """Extract dominant colors from a file path, raw bytes, or PIL Image."""
    if isinstance(image, (str, Path)):
        return extract_dominant_colors(str(image), k=k)

    rgb_image = load_rgb_image(image)
    tmp_fd, tmp_path = tempfile.mkstemp(suffix=".jpg")
    os.close(tmp_fd)
    try:
        rgb_image.save(tmp_path, format="JPEG")
        return extract_dominant_colors(tmp_path, k=k)
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)


def classify_garment(
    image: ImageInput,
    *,
    backbone: str = "mobilenet_v3_large",
    checkpoint_path: str | None = None,
    pretrained: bool = True,
) -> dict[str, Any]:
    """Classify a garment image into MVP categories or 'uncertain'."""
    classifier = get_classifier(
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
    )
    return classifier.predict(image)


def extract_garment_embedding(
    image: ImageInput,
    *,
    pretrained: bool = True,
) -> list[float]:
    """Extract a 2048-d L2-normalized ResNet50 embedding for a garment image."""
    engine = get_similarity_engine(pretrained=pretrained)
    return engine.extract_embedding(image)


def analyze_wardrobe_item(
    image: ImageInput,
    *,
    backbone: str = "mobilenet_v3_large",
    checkpoint_path: str | None = None,
    include_embedding: bool = True,
    color_clusters: int = 3,
    pretrained: bool = True,
) -> dict[str, Any]:
    """
    Analyze a wardrobe upload: category classification, dominant color, and embedding.

    Designed for FastAPI wardrobe item ingestion endpoints.
    """
    classification = classify_garment(
        image,
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
    )
    colors = extract_garment_colors(image, k=color_clusters)
    embedding = (
        extract_garment_embedding(image, pretrained=pretrained)
        if include_embedding
        else None
    )

    return {
        "category": classification["category"],
        "predicted_category": classification["predicted_category"],
        "confidence": classification["confidence"],
        "is_uncertain": classification["is_uncertain"],
        "color": colors["primary_color"],
        "color_palette_names": colors["color_palette_names"],
        "dominant_hex_codes": colors["dominant_hex_codes"],
        "embedding": embedding,
        "classification_details": classification,
    }


def evaluate_purchase_candidate(
    image: ImageInput,
    wardrobe_embeddings: WardrobeEmbeddings,
    *,
    item_name: str = "Prospective Item",
    category: str | None = None,
    brand: str | None = None,
    price: Decimal | float | None = None,
    image_url: str | None = None,
    backbone: str = "mobilenet_v3_large",
    checkpoint_path: str | None = None,
    similarity_threshold: float = SIMILARITY_THRESHOLD,
    color_clusters: int = 3,
    pretrained: bool = True,
) -> dict[str, Any]:
    """
    Evaluate a prospective purchase by classifying it, extracting colors, and
    checking visual redundancy against existing wardrobe embeddings.
    """
    classification = classify_garment(
        image,
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
    )
    colors = extract_garment_colors(image, k=color_clusters)

    engine = get_similarity_engine(pretrained=pretrained)
    candidate_embedding = engine.extract_embedding(image)

    resolved_category = category or classification["category"]
    purchase_check = engine.check_purchase_redundancy(
        image=None,
        wardrobe_embeddings=wardrobe_embeddings,
        item_name=item_name,
        category=resolved_category,
        color=colors["primary_color"],
        brand=brand,
        price=price,
        image_url=image_url,
        threshold=similarity_threshold,
        query_embedding=candidate_embedding,
    )
    matches = engine.find_similar_items(
        candidate_embedding,
        wardrobe_embeddings,
        threshold=similarity_threshold,
    )

    return {
        "purchase_check": purchase_check,
        "classification": classification,
        "colors": colors,
        "embedding": candidate_embedding,
        "matches": matches,
    }


if __name__ == "__main__":
    import json
    import sys

    target_image = sys.argv[1] if len(sys.argv) > 1 else "test.jfif"
    print(f"=== Running ReWear AI Vision Service smoke test on: {target_image} ===")

    analysis = analyze_wardrobe_item(target_image, backbone="mobilenet_v3_large")
    embedding = analysis["embedding"]
    assert embedding is not None and len(embedding) == 2048

    print("\n1) MobileNetV3-Large + Color + Embedding:")
    print(
        json.dumps(
            {k: v for k, v in analysis.items() if k != "embedding"}
            | {"embedding_dim": len(embedding)},
            indent=2,
        )
    )

    resnet_cls = classify_garment(target_image, backbone="resnet50")
    print("\n2) ResNet50 classifier check:")
    print(json.dumps(resnet_cls, indent=2))

    # Build synthetic wardrobe embeddings: one identical/redundant item and one orthogonal item.
    orthogonal_embedding = [0.0] * len(embedding)
    orthogonal_embedding[0] = 1.0 if abs(embedding[0]) < 0.5 else 0.0
    if orthogonal_embedding[0] == 0.0:
        orthogonal_embedding[1] = 1.0

    redundant_result = evaluate_purchase_candidate(
        target_image,
        wardrobe_embeddings={
            "item-redundant-001": embedding,
            "item-different-002": orthogonal_embedding,
        },
        item_name="Test Garment",
        brand="ReWear",
        price=49.99,
    )
    print("\n3) Purchase check (with redundant wardrobe match):")
    print(json.dumps(redundant_result["purchase_check"], indent=2, default=str))

    unique_result = evaluate_purchase_candidate(
        target_image,
        wardrobe_embeddings={"item-different-002": orthogonal_embedding},
        item_name="Test Garment",
    )
    print("\n4) Purchase check (no redundant wardrobe match):")
    print(json.dumps(unique_result["purchase_check"], indent=2, default=str))

    backend_dir = Path(__file__).resolve().parents[1] / "backend"
    if backend_dir.is_dir():
        sys.path.insert(0, str(backend_dir))
        from app.schemas.purchase_check import PurchaseCheckBase

        validated_redundant = PurchaseCheckBase(**redundant_result["purchase_check"])
        validated_unique = PurchaseCheckBase(**unique_result["purchase_check"])
        assert validated_redundant.verdict == "redundant"
        assert validated_redundant.matching_item_ids == ["item-redundant-001"]
        assert validated_unique.verdict == "unique"
        assert validated_unique.matching_item_ids == []
        print("\n5) PurchaseCheckBase schema validation: PASSED")
