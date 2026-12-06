"""Reproducible offline evaluation benchmark for ReWear AI ML modules.

Evaluates strictly on isolated synthetic data (``is_synthetic == True``):
1. Recommender Benchmark across four Indian contexts (work/cool, casual/summer,
   formal/winter, casual/monsoon) comparing WeightedRuleScorer,
   PopularityOnlyBaseline, and RandomBaseline (seed=42) at K=3.
2. Usage Predictor Benchmark running the leakage-safe time-split evaluation from
   ``ml.usage_predictor.ml_predictor`` comparing BaselinePredictor vs.
   RandomForestRegressor (and optional XGBRegressor) on MAE and RMSE, plus
   verifying the sparse-user minimum-history guard.
"""

from __future__ import annotations

import json
import random
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Sequence

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from ml.recommender.candidate_gen import (  # noqa: E402
    DEFAULT_DATASET_PATH,
    generate_candidate_outfits,
    load_synthetic_user_data,
)
from ml.recommender.scorer import score_candidates  # noqa: E402
from ml.usage_predictor.ml_predictor import run_time_split_evaluation  # noqa: E402

DEFAULT_REPORT_PATH = Path(__file__).resolve().parent / "output" / "benchmark_summary.json"
DEFAULT_REFERENCE_TIME = "2026-12-07T00:00:00+00:00"

INDIAN_CONTEXTS: tuple[dict[str, Any], ...] = (
    {
        "label": "work/cool",
        "occasion": "work",
        "season": "fall",
        "weather_condition": "cool",
        "temperature_c": 16.0,
    },
    {
        "label": "casual/summer",
        "occasion": "casual",
        "season": "summer",
        "weather_condition": "sunny",
        "temperature_c": 34.0,
    },
    {
        "label": "formal/winter",
        "occasion": "formal",
        "season": "winter",
        "weather_condition": "cool",
        "temperature_c": 9.0,
    },
    {
        "label": "casual/monsoon",
        "occasion": "casual",
        "season": "all_season",
        "weather_condition": "rainy",
        "temperature_c": 26.0,
    },
)


def _compute_past_wear_counts(
    wear_logs: Sequence[dict[str, Any]],
    reference_time: str,
) -> Counter[str]:
    """Count strictly historical synthetic wear logs prior to ``reference_time``."""
    cutoff = datetime.fromisoformat(reference_time)
    if cutoff.tzinfo is None:
        cutoff = cutoff.replace(tzinfo=timezone.utc)

    counts: Counter[str] = Counter()
    for log in wear_logs:
        if log.get("is_synthetic") is not True:
            continue
        worn_at_raw = log.get("worn_at")
        item_id = log.get("clothing_item_id")
        if not worn_at_raw or not item_id:
            continue
        worn_dt = datetime.fromisoformat(str(worn_at_raw))
        if worn_dt.tzinfo is None:
            worn_dt = worn_dt.replace(tzinfo=timezone.utc)
        if worn_dt < cutoff:
            counts[str(item_id)] += 1
    return counts


def _rank_popularity_only(
    candidates: Sequence[dict[str, Any]],
    wear_counts: Counter[str],
) -> list[dict[str, Any]]:
    """Rank candidates solely by highest historical item wear counts."""

    def sort_key(cand: dict[str, Any]) -> tuple[int, float, str]:
        item_wears = [wear_counts.get(str(item_id), 0) for item_id in cand["item_ids"]]
        total_wears = sum(item_wears)
        mean_wears = total_wears / max(1, len(item_wears))
        return (-total_wears, -mean_wears, str(cand["candidate_id"]))

    return sorted(candidates, key=sort_key)


def _rank_random_baseline(
    candidates: Sequence[dict[str, Any]],
    rng: random.Random,
) -> list[dict[str, Any]]:
    """Rank candidates using a deterministic seeded random permutation."""
    shuffled = list(candidates)
    rng.shuffle(shuffled)
    return shuffled


def _evaluate_top_k(
    top_k_candidates: Sequence[dict[str, Any]],
    scored_lookup: dict[str, dict[str, Any]],
    wardrobe_size: int,
    wear_counts: Counter[str],
    underused_max_wears: int = 2,
) -> dict[str, float]:
    """Compute Top-K quality, coverage, context-fit, and underused-inclusion metrics."""
    if not top_k_candidates or wardrobe_size <= 0:
        raise ValueError("top_k_candidates and wardrobe_size must be non-empty/positive.")

    scores: list[float] = []
    o_scores: list[float] = []
    w_scores: list[float] = []
    unique_items: set[str] = set()
    underused_hits = 0

    for cand in top_k_candidates:
        entry = scored_lookup[cand["candidate_id"]]
        scores.append(float(entry["score"]))
        o_scores.append(float(entry["breakdown"]["O"]))
        w_scores.append(float(entry["breakdown"]["W"]))

        item_ids = [str(item_id) for item_id in cand["item_ids"]]
        unique_items.update(item_ids)
        if any(wear_counts.get(item_id, 0) <= underused_max_wears for item_id in item_ids):
            underused_hits += 1

    k = len(top_k_candidates)
    mean_o = sum(o_scores) / k
    mean_w = sum(w_scores) / k
    return {
        "mean_score_S": round(sum(scores) / k, 4),
        "wardrobe_coverage_at_k": round(len(unique_items) / wardrobe_size, 4),
        "mean_O": round(mean_o, 4),
        "mean_W": round(mean_w, 4),
        "context_fit": round(0.5 * (mean_o + mean_w), 4),
        "underused_inclusion_rate": round(underused_hits / k, 4),
    }


def run_recommender_benchmark(
    dataset_path: str | Path = DEFAULT_DATASET_PATH,
    *,
    top_k: int = 3,
    max_candidates: int = 200,
    seed: int = 42,
    reference_time: str = DEFAULT_REFERENCE_TIME,
) -> dict[str, Any]:
    """Benchmark WeightedRuleScorer, PopularityOnlyBaseline, and RandomBaseline at K=3."""
    wardrobe = load_synthetic_user_data("syn_user_active", dataset_path=dataset_path)
    assert wardrobe.user.get("is_synthetic") is True
    assert all(item.get("is_synthetic") is True for item in wardrobe.clothing_items)
    assert all(log.get("is_synthetic") is True for log in wardrobe.wear_logs)

    candidates = generate_candidate_outfits(wardrobe.clothing_items, max_candidates=max_candidates)
    wear_counts = _compute_past_wear_counts(wardrobe.wear_logs, reference_time=reference_time)
    wardrobe_size = len(wardrobe.clothing_items)

    rng = random.Random(seed)
    strategies = ("WeightedRuleScorer", "PopularityOnlyBaseline", "RandomBaseline")
    per_strategy_context_metrics: dict[str, list[dict[str, Any]]] = {name: [] for name in strategies}
    unique_items_across_contexts: dict[str, set[str]] = {name: set() for name in strategies}

    popularity_ranked = _rank_popularity_only(candidates, wear_counts)

    for ctx in INDIAN_CONTEXTS:
        scored_ranked = score_candidates(
            candidates,
            user=wardrobe.user,
            wardrobe_items=wardrobe.clothing_items,
            wear_logs=wardrobe.wear_logs,
            occasion=ctx["occasion"],
            season=ctx["season"],
            weather_condition=ctx["weather_condition"],
            temperature_c=ctx["temperature_c"],
            reference_time=reference_time,
        )
        scored_lookup = {entry["candidate_id"]: entry for entry in scored_ranked}
        random_ranked = _rank_random_baseline(candidates, rng)

        top_by_strategy = {
            "WeightedRuleScorer": scored_ranked[:top_k],
            "PopularityOnlyBaseline": popularity_ranked[:top_k],
            "RandomBaseline": random_ranked[:top_k],
        }

        for strategy_name, top_cands in top_by_strategy.items():
            ctx_metrics = _evaluate_top_k(
                top_cands,
                scored_lookup=scored_lookup,
                wardrobe_size=wardrobe_size,
                wear_counts=wear_counts,
            )
            for cand in top_cands:
                unique_items_across_contexts[strategy_name].update(
                    str(item_id) for item_id in cand["item_ids"]
                )
            per_strategy_context_metrics[strategy_name].append(
                {"context": ctx["label"], **ctx_metrics}
            )

    summary: dict[str, dict[str, float]] = {}
    num_contexts = len(INDIAN_CONTEXTS)
    metric_keys = (
        "mean_score_S",
        "wardrobe_coverage_at_k",
        "mean_O",
        "mean_W",
        "context_fit",
        "underused_inclusion_rate",
    )

    for strategy_name in strategies:
        rows = per_strategy_context_metrics[strategy_name]
        averaged = {
            key: round(sum(row[key] for row in rows) / num_contexts, 4) for key in metric_keys
        }
        averaged["overall_wardrobe_coverage"] = round(
            len(unique_items_across_contexts[strategy_name]) / wardrobe_size, 4
        )
        summary[strategy_name] = averaged

    return {
        "user_id": wardrobe.user["id"],
        "user_profile": wardrobe.user["profile_type"],
        "wardrobe_items": wardrobe_size,
        "candidate_pool_size": len(candidates),
        "top_k": top_k,
        "random_seed": seed,
        "reference_time": reference_time,
        "contexts": [ctx["label"] for ctx in INDIAN_CONTEXTS],
        "summary": summary,
        "per_context": per_strategy_context_metrics,
    }


def run_usage_predictor_benchmark(
    dataset_path: str | Path = DEFAULT_DATASET_PATH,
) -> dict[str, Any]:
    """Run leakage-safe time-split usage prediction benchmark and guard verification."""
    report = run_time_split_evaluation(dataset_path=dataset_path)
    sparse_checks = report["sparse_guard_check"]
    guard_passed = all(
        summary["forecasted_items"] == 0
        and summary["not_enough_data_items"] == summary["total_items"]
        and summary["total_items"] > 0
        for summary in sparse_checks.values()
    )

    return {
        "eval_cutoff": report["eval_cutoff"],
        "eval_window_end": report["eval_window_end"],
        "train_samples": report["train_samples"],
        "eligible_eval_items": report["eligible_eval_items"],
        "guarded_active_items": report["guarded_active_items"],
        "backend_notes": report["backend_notes"],
        "metrics": report["metrics"],
        "sparse_guard_check": sparse_checks,
        "sparse_guard_passed": guard_passed,
        "per_item_rows": report["per_item_rows"],
    }


def run_full_benchmark(
    dataset_path: str | Path = DEFAULT_DATASET_PATH,
    report_path: str | Path = DEFAULT_REPORT_PATH,
) -> dict[str, Any]:
    """Execute both benchmark sections and write the JSON summary report."""
    recommender_res = run_recommender_benchmark(dataset_path=dataset_path)
    usage_res = run_usage_predictor_benchmark(dataset_path=dataset_path)

    full_report = {
        "metadata": {
            "is_synthetic": True,
            "warning": "OFFLINE SYNTHETIC BENCHMARK ONLY — DO NOT REPORT AS PILOT STUDY RESULTS",
            "dataset_path": str(Path(dataset_path)),
            "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        },
        "recommender_benchmark": recommender_res,
        "usage_predictor_benchmark": usage_res,
    }

    out_path = Path(report_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as fh:
        json.dump(full_report, fh, indent=2)
        fh.write("\n")

    return full_report


def _print_report(report: dict[str, Any], report_path: Path) -> None:
    """Pretty-print benchmark comparison tables to stdout."""
    rec = report["recommender_benchmark"]
    print("=== 1. Recommender Benchmark (K=3 across 4 Indian Contexts, is_synthetic=True) ===")
    print(
        f"User: {rec['user_profile']} ({rec['user_id']}) | Items={rec['wardrobe_items']} | "
        f"Candidates={rec['candidate_pool_size']} | Contexts={', '.join(rec['contexts'])}\n"
    )
    header = (
        f"{'Strategy':24s} | {'Mean S':>7s} | {'Cov@3':>7s} | {'Mean O':>7s} | "
        f"{'Mean W':>7s} | {'CtxFit':>7s} | {'Underuse@3':>10s}"
    )
    print(header)
    print("-" * len(header))
    for strategy, m in rec["summary"].items():
        print(
            f"{strategy:24s} | {m['mean_score_S']:7.4f} | {m['wardrobe_coverage_at_k']:7.4f} | "
            f"{m['mean_O']:7.4f} | {m['mean_W']:7.4f} | {m['context_fit']:7.4f} | "
            f"{m['underused_inclusion_rate']:10.4f}"
        )

    usage = report["usage_predictor_benchmark"]
    print("\n=== 2. Usage Predictor Benchmark (Leakage-Safe Time-Split Evaluation) ===")
    print(
        f"Eval Window: [{usage['eval_cutoff']} -> {usage['eval_window_end']}) | "
        f"Train samples={usage['train_samples']} | Eligible items={usage['eligible_eval_items']} | "
        f"Guarded active items={usage['guarded_active_items']}"
    )
    for note in usage["backend_notes"]:
        print(f"  * {note}")
    print()
    u_header = f"{'Model':24s} | {'MAE':>8s} | {'RMSE':>8s}"
    print(u_header)
    print("-" * len(u_header))
    for model_name, vals in usage["metrics"].items():
        print(f"{model_name:24s} | {vals['mae']:8.4f} | {vals['rmse']:8.4f}")

    guard_status = "PASS" if usage["sparse_guard_passed"] else "FAIL"
    print(f"\nSparse User Minimum-History Guard ('not_enough_data'): {guard_status}")
    for model_name, s in usage["sparse_guard_check"].items():
        print(
            f"  - {model_name}: forecasted={s['forecasted_items']}/{s['total_items']}, "
            f"not_enough_data={s['not_enough_data_items']}"
        )
    print(f"\nSaved benchmark JSON report to: {report_path}")


if __name__ == "__main__":
    summary_report = run_full_benchmark(
        dataset_path=DEFAULT_DATASET_PATH,
        report_path=DEFAULT_REPORT_PATH,
    )
    _print_report(summary_report, DEFAULT_REPORT_PATH)
