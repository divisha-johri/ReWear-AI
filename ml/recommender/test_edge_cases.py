"""Self-contained edge-case checks for ReWear AI's candidate generator and scorer.

Verifies behavior strictly on synthetic data (``is_synthetic == True``) across
five edge cases:
1. Sparse / cold-start synthetic user (second user in synthetic_dataset.json)
2. Hot summer casual context (active user)
3. Cold winter formal context (active user)
4. Empty wardrobe (0 items, 0 wear logs)
5. Incomplete / single-category wardrobe (only shirts, no bottoms or dresses)
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any, Callable

try:
    from ml.recommender.candidate_gen import (
        DEFAULT_DATASET_PATH,
        generate_candidate_outfits,
        load_synthetic_user_data,
        normalize_mvp_category,
    )
    from ml.recommender.scorer import SCORE_KEYS, score_candidates
    from ml.synthetic_data.generate_synthetic_data import (
        generate_synthetic_dataset,
        save_dataset,
    )
except ImportError:  # Support direct execution: python3 ml/recommender/test_edge_cases.py
    REPO_ROOT = Path(__file__).resolve().parents[2]
    if str(REPO_ROOT) not in sys.path:
        sys.path.insert(0, str(REPO_ROOT))
    from candidate_gen import (  # type: ignore[no-redef]
        DEFAULT_DATASET_PATH,
        generate_candidate_outfits,
        load_synthetic_user_data,
        normalize_mvp_category,
    )
    from scorer import SCORE_KEYS, score_candidates  # type: ignore[no-redef]
    from ml.synthetic_data.generate_synthetic_data import (
        generate_synthetic_dataset,
        save_dataset,
    )


def _ensure_synthetic_dataset(dataset_path: Path = DEFAULT_DATASET_PATH) -> Path:
    """Generate the isolated synthetic dataset if it does not exist on disk."""
    if not dataset_path.exists():
        save_dataset(generate_synthetic_dataset(seed=42), dataset_path)
    return dataset_path


def _load_synthetic_user_ids(dataset_path: Path) -> list[str]:
    """Read synthetic user IDs from the dataset JSON, strictly filtering is_synthetic=True."""
    _ensure_synthetic_dataset(dataset_path)
    with dataset_path.open("r", encoding="utf-8") as fh:
        payload = json.load(fh)

    if payload.get("metadata", {}).get("is_synthetic") is not True:
        raise AssertionError("Dataset metadata must have 'is_synthetic': true.")

    return [
        str(user["id"])
        for user in payload.get("users", [])
        if user.get("is_synthetic") is True
    ]


def _format_top_outfit(outfit: dict[str, Any]) -> str:
    """Format a scored outfit summary line for console output."""
    pieces = ", ".join(
        f"{item['name']} ({normalize_mvp_category(item)}, {item.get('color')})"
        for item in outfit["items"]
    )
    return (
        f"Top Outfit [{outfit['candidate_id']}] "
        f"S={outfit['score']:.4f} breakdown={outfit['breakdown']} | {pieces}"
    )


def _assert_valid_scored_outfits(ranked: list[dict[str, Any]]) -> None:
    """Validate structure, numeric ranges, and synthetic provenance of ranked outfits."""
    assert ranked, "Expected at least one scored candidate outfit."
    for idx, entry in enumerate(ranked, start=1):
        assert entry["rank"] == idx
        assert entry["is_synthetic"] is True
        assert 0.0 <= entry["score"] <= 1.0
        for key in SCORE_KEYS:
            assert 0.0 <= entry["breakdown"][key] <= 1.0


def check_sparse_cold_start_user(dataset_path: Path) -> str:
    """Check 1: Second synthetic user (sparse history) produces valid candidates & scores."""
    user_ids = _load_synthetic_user_ids(dataset_path)
    assert len(user_ids) >= 2, f"Expected at least 2 synthetic users, found {len(user_ids)}."

    second_user_id = user_ids[1]
    wardrobe = load_synthetic_user_data(second_user_id, dataset_path=dataset_path)
    assert wardrobe.user.get("is_synthetic") is True
    assert all(item.get("is_synthetic") is True for item in wardrobe.clothing_items)
    assert all(log.get("is_synthetic") is True for log in wardrobe.wear_logs)

    candidates = generate_candidate_outfits(wardrobe.clothing_items, max_candidates=200)
    ranked = score_candidates(
        candidates,
        user=wardrobe.user,
        wardrobe_items=wardrobe.clothing_items,
        wear_logs=wardrobe.wear_logs,
        occasion="casual",
        season="fall",
        weather_condition="cloudy",
        temperature_c=15.0,
    )
    _assert_valid_scored_outfits(ranked)
    return (
        f"user={wardrobe.user['profile_type']} ({second_user_id}), "
        f"items={len(wardrobe.clothing_items)}, logs={len(wardrobe.wear_logs)}, "
        f"candidates={len(candidates)}, top_S={ranked[0]['score']:.4f}"
    )


def check_hot_summer_casual(dataset_path: Path) -> str:
    """Check 2: Hot summer casual context on active user prints top scored outfit."""
    _ensure_synthetic_dataset(dataset_path)
    wardrobe = load_synthetic_user_data("syn_user_active", dataset_path=dataset_path)
    candidates = generate_candidate_outfits(wardrobe.clothing_items, max_candidates=200)
    ranked = score_candidates(
        candidates,
        user=wardrobe.user,
        wardrobe_items=wardrobe.clothing_items,
        wear_logs=wardrobe.wear_logs,
        occasion="casual",
        season="summer",
        weather_condition="hot",
        temperature_c=34.0,
        reference_time="2026-12-06T12:00:00+00:00",
    )
    _assert_valid_scored_outfits(ranked)
    return _format_top_outfit(ranked[0])


def check_cold_winter_formal(dataset_path: Path) -> str:
    """Check 3: Cold winter formal context on active user prints top scored outfit."""
    _ensure_synthetic_dataset(dataset_path)
    wardrobe = load_synthetic_user_data("syn_user_active", dataset_path=dataset_path)
    candidates = generate_candidate_outfits(wardrobe.clothing_items, max_candidates=200)
    ranked = score_candidates(
        candidates,
        user=wardrobe.user,
        wardrobe_items=wardrobe.clothing_items,
        wear_logs=wardrobe.wear_logs,
        occasion="formal",
        season="winter",
        weather_condition="cold",
        temperature_c=6.0,
        reference_time="2026-12-06T12:00:00+00:00",
    )
    _assert_valid_scored_outfits(ranked)
    return _format_top_outfit(ranked[0])


def check_empty_wardrobe(_dataset_path: Path) -> str:
    """Check 4: Empty wardrobe (0 items, 0 logs) returns an empty list cleanly."""
    candidates = generate_candidate_outfits([], max_candidates=200)
    assert candidates == [], f"Expected [], got {candidates}"
    ranked = score_candidates(
        candidates,
        user={"is_synthetic": True, "style_preferences": {}},
        wardrobe_items=[],
        wear_logs=[],
        occasion="casual",
    )
    assert ranked == [], f"Expected [], got {ranked}"
    return "candidates=[] and ranked=[] returned cleanly with 0 items and 0 wear logs"


def check_single_category_shirts_only(_dataset_path: Path) -> str:
    """Check 5: Incomplete wardrobe with only shirts returns an empty list cleanly."""
    _ensure_synthetic_dataset(DEFAULT_DATASET_PATH)
    wardrobe = load_synthetic_user_data("syn_user_active", dataset_path=DEFAULT_DATASET_PATH)
    shirts_only = [
        item
        for item in wardrobe.clothing_items
        if item.get("is_synthetic") is True and normalize_mvp_category(item) == "shirt"
    ]
    assert len(shirts_only) > 0, "Expected synthetic shirts in active user wardrobe."

    candidates = generate_candidate_outfits(shirts_only, max_candidates=200)
    assert candidates == [], f"Expected [] for shirts-only wardrobe, got {len(candidates)} items"
    ranked = score_candidates(
        candidates,
        user=wardrobe.user,
        wardrobe_items=shirts_only,
        wear_logs=[],
        occasion="work",
    )
    assert ranked == [], f"Expected [] for ranked shirts-only wardrobe, got {ranked}"
    return f"shirts_count={len(shirts_only)}, candidates=[] and ranked=[] returned cleanly"


def run_all_checks(dataset_path: Path = DEFAULT_DATASET_PATH) -> int:
    """Execute all 5 edge-case checks, print PASS/FAIL lines, and return exit code."""
    _ensure_synthetic_dataset(dataset_path)
    checks: list[tuple[str, Callable[[Path], str]]] = [
        ("1. Sparse / cold-start synthetic user", check_sparse_cold_start_user),
        ("2. Hot summer casual context (active user)", check_hot_summer_casual),
        ("3. Cold winter formal context (active user)", check_cold_winter_formal),
        ("4. Empty wardrobe (0 items, 0 wear logs)", check_empty_wardrobe),
        ("5. Incomplete / single-category wardrobe (shirts only)", check_single_category_shirts_only),
    ]

    passed = 0
    total = len(checks)

    for label, fn in checks:
        try:
            detail = fn(dataset_path)
            print(f"PASS | {label} -> {detail}")
            passed += 1
        except Exception as exc:
            print(f"FAIL | {label} -> {type(exc).__name__}: {exc}")

    failed = total - passed
    print(f"\nSummary: {passed}/{total} checks passed, {failed} failed.")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(run_all_checks())
