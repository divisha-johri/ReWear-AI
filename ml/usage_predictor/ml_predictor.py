"""Leakage-safe ML 30-day wear predictor and evaluator for ReWear AI synthetic data.

Builds item-level features strictly from wear logs prior to a cutoff timestamp,
enforces the minimum-history guard (``"not_enough_data"``), trains a
``RandomForestRegressor`` (using scikit-learn when available with a pure-Python
fallback ensemble otherwise) and optional ``XGBRegressor`` when ``xgboost`` is
installed, and evaluates MAE and RMSE against ``baseline_predictor.py``.
"""

from __future__ import annotations

import json
import math
import random
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Mapping, Protocol, Sequence

try:
    from ml.usage_predictor.baseline_predictor import (
        DEFAULT_DATASET_PATH,
        HistoryGuardConfig,
        SyntheticUserDataset,
        UtilizationThresholds,
        _classify_utilization,
        _filter_logs_before_cutoff,
        _insufficient_data_record,
        _parse_iso_datetime,
        load_synthetic_user_data,
        predict_item_usage as predict_baseline_usage,
    )
except ImportError:  # Support direct execution: python3 ml/usage_predictor/ml_predictor.py
    from baseline_predictor import (  # type: ignore[no-redef]
        DEFAULT_DATASET_PATH,
        HistoryGuardConfig,
        SyntheticUserDataset,
        UtilizationThresholds,
        _classify_utilization,
        _filter_logs_before_cutoff,
        _insufficient_data_record,
        _parse_iso_datetime,
        load_synthetic_user_data,
        predict_item_usage as predict_baseline_usage,
    )

try:
    from sklearn.ensemble import RandomForestRegressor as _SklearnRandomForestRegressor

    SKLEARN_AVAILABLE = True
except ImportError:
    _SklearnRandomForestRegressor = None
    SKLEARN_AVAILABLE = False

try:
    from xgboost import XGBRegressor as _XGBRegressor

    XGBOOST_AVAILABLE = True
except ImportError:
    _XGBRegressor = None
    XGBOOST_AVAILABLE = False

CATEGORY_INDEX: dict[str, int] = {
    "tops": 0,
    "bottoms": 1,
    "outerwear": 2,
    "shoes": 3,
    "accessories": 4,
    "dresses": 5,
}

SEASON_INDEX: dict[str, int] = {
    "all_season": 0,
    "spring": 1,
    "summer": 2,
    "fall": 3,
    "winter": 4,
}

FEATURE_NAMES: tuple[str, ...] = (
    "log_count",
    "wear_rate_per_day",
    "recent_7d_logs",
    "recent_14d_logs",
    "days_since_last_wear",
    "observed_span_days",
    "days_owned",
    "category_id",
    "season_id",
    "price_inr",
    "user_total_logs",
    "user_wear_rate_per_day",
)


class RegressorProtocol(Protocol):
    """Minimal scikit-learn-compatible regressor interface."""

    def fit(self, X: Sequence[Sequence[float]], y: Sequence[float]) -> Any: ...

    def predict(self, X: Sequence[Sequence[float]]) -> Sequence[float]: ...


@dataclass
class _TreeNode:
    """Single node in a pure-Python CART regression tree."""

    value: float
    feature_idx: int | None = None
    threshold: float | None = None
    left: _TreeNode | None = None
    right: _TreeNode | None = None


class _PurePythonDecisionTreeRegressor:
    """Deterministic CART regression tree using variance reduction."""

    def __init__(
        self,
        *,
        max_depth: int = 4,
        min_samples_leaf: int = 2,
        max_features: int | None = None,
        rng: random.Random | None = None,
    ) -> None:
        self.max_depth = max_depth
        self.min_samples_leaf = min_samples_leaf
        self.max_features = max_features
        self._rng = rng or random.Random(42)
        self._root: _TreeNode | None = None

    def fit(self, X: Sequence[Sequence[float]], y: Sequence[float]) -> _PurePythonDecisionTreeRegressor:
        indices = list(range(len(X)))
        self._root = self._build_tree(X, y, indices, depth=0)
        return self

    def predict(self, X: Sequence[Sequence[float]]) -> list[float]:
        if self._root is None:
            raise RuntimeError("Model must be fitted before calling predict.")
        return [self._predict_row(self._root, row) for row in X]

    def _predict_row(self, node: _TreeNode, row: Sequence[float]) -> float:
        while node.feature_idx is not None and node.threshold is not None:
            if row[node.feature_idx] <= node.threshold:
                assert node.left is not None
                node = node.left
            else:
                assert node.right is not None
                node = node.right
        return node.value

    def _build_tree(
        self,
        X: Sequence[Sequence[float]],
        y: Sequence[float],
        indices: list[int],
        depth: int,
    ) -> _TreeNode:
        mean_val = sum(y[i] for i in indices) / len(indices)
        if depth >= self.max_depth or len(indices) < 2 * self.min_samples_leaf:
            return _TreeNode(value=mean_val)

        n_features = len(X[0])
        feature_pool = list(range(n_features))
        if self.max_features is not None and self.max_features < n_features:
            feature_pool = self._rng.sample(feature_pool, self.max_features)

        best_sse = float("inf")
        best_feat: int | None = None
        best_thresh: float | None = None
        best_left: list[int] = []
        best_right: list[int] = []

        for feat_idx in feature_pool:
            sorted_idx = sorted(indices, key=lambda idx: X[idx][feat_idx])
            n_samples = len(sorted_idx)

            prefix_sum = [0.0] * (n_samples + 1)
            prefix_sq = [0.0] * (n_samples + 1)
            for pos, sample_idx in enumerate(sorted_idx):
                target = y[sample_idx]
                prefix_sum[pos + 1] = prefix_sum[pos] + target
                prefix_sq[pos + 1] = prefix_sq[pos] + target * target

            total_sum = prefix_sum[n_samples]
            total_sq = prefix_sq[n_samples]

            for split_pos in range(self.min_samples_leaf, n_samples - self.min_samples_leaf + 1):
                left_val = X[sorted_idx[split_pos - 1]][feat_idx]
                right_val = X[sorted_idx[split_pos]][feat_idx]
                if left_val == right_val:
                    continue

                left_n = split_pos
                right_n = n_samples - split_pos
                left_sum = prefix_sum[split_pos]
                right_sum = total_sum - left_sum
                left_sse = prefix_sq[split_pos] - (left_sum * left_sum) / left_n
                right_sse = (total_sq - prefix_sq[split_pos]) - (right_sum * right_sum) / right_n
                sse = left_sse + right_sse

                if sse < best_sse:
                    best_sse = sse
                    best_feat = feat_idx
                    best_thresh = 0.5 * (left_val + right_val)
                    best_left = sorted_idx[:split_pos]
                    best_right = sorted_idx[split_pos:]

        if best_feat is None or best_thresh is None:
            return _TreeNode(value=mean_val)

        return _TreeNode(
            value=mean_val,
            feature_idx=best_feat,
            threshold=best_thresh,
            left=self._build_tree(X, y, best_left, depth + 1),
            right=self._build_tree(X, y, best_right, depth + 1),
        )


class PurePythonRandomForestRegressor:
    """Pure-Python bootstrap-aggregated RandomForestRegressor fallback."""

    def __init__(
        self,
        n_estimators: int = 50,
        max_depth: int = 4,
        min_samples_leaf: int = 2,
        random_state: int = 42,
    ) -> None:
        self.n_estimators = n_estimators
        self.max_depth = max_depth
        self.min_samples_leaf = min_samples_leaf
        self.random_state = random_state
        self._trees: list[_PurePythonDecisionTreeRegressor] = []

    def fit(self, X: Sequence[Sequence[float]], y: Sequence[float]) -> PurePythonRandomForestRegressor:
        if not X:
            raise ValueError("Cannot fit RandomForestRegressor on an empty training set.")
        rng = random.Random(self.random_state)
        n_samples = len(X)
        max_features = max(1, int(math.sqrt(len(X[0]))))
        self._trees = []

        for _ in range(self.n_estimators):
            sample_idx = [rng.randrange(n_samples) for _ in range(n_samples)]
            X_boot = [X[i] for i in sample_idx]
            y_boot = [y[i] for i in sample_idx]
            tree = _PurePythonDecisionTreeRegressor(
                max_depth=self.max_depth,
                min_samples_leaf=self.min_samples_leaf,
                max_features=max_features,
                rng=rng,
            )
            tree.fit(X_boot, y_boot)
            self._trees.append(tree)
        return self

    def predict(self, X: Sequence[Sequence[float]]) -> list[float]:
        if not self._trees:
            raise RuntimeError("RandomForestRegressor must be fitted before calling predict.")
        if not X:
            return []
        tree_preds = [tree.predict(X) for tree in self._trees]
        return [
            sum(tree_preds[t][row_idx] for t in range(len(self._trees))) / len(self._trees)
            for row_idx in range(len(X))
        ]


def load_all_synthetic_users(
    dataset_path: str | Path = DEFAULT_DATASET_PATH,
) -> list[SyntheticUserDataset]:
    """Load all synthetic user wardrobes from ``synthetic_dataset.json``."""
    path = Path(dataset_path)
    if not path.exists():
        raise FileNotFoundError(f"Synthetic dataset not found at: {path}")

    with path.open("r", encoding="utf-8") as fh:
        payload = json.load(fh)

    if payload.get("metadata", {}).get("is_synthetic") is not True:
        raise ValueError("Dataset metadata must have 'is_synthetic': true.")

    synthetic_users = [
        user for user in payload.get("users", []) if user.get("is_synthetic") is True
    ]
    return [load_synthetic_user_data(str(user["id"]), dataset_path=path) for user in synthetic_users]


def build_item_features_at_cutoff(
    clothing_items: Sequence[Mapping[str, Any]],
    wear_logs: Sequence[Mapping[str, Any]],
    *,
    cutoff_time: datetime | str,
) -> tuple[list[dict[str, Any]], datetime, int, float]:
    """Extract leakage-safe item features strictly from logs before ``cutoff_time``."""
    cutoff_dt = _parse_iso_datetime(cutoff_time)
    if cutoff_dt is None:
        raise ValueError("cutoff_time must be a valid datetime or ISO-8601 string.")

    past_logs, effective_cutoff = _filter_logs_before_cutoff(wear_logs, cutoff_dt)
    user_total_logs = len(past_logs)
    user_log_dts = [
        dt for dt in (_parse_iso_datetime(log.get("worn_at")) for log in past_logs) if dt is not None
    ]
    user_span_days = (
        (max(user_log_dts) - min(user_log_dts)).total_seconds() / 86400.0
        if len(user_log_dts) >= 2
        else 0.0
    )
    user_window_days = (
        max((effective_cutoff - min(user_log_dts)).total_seconds() / 86400.0, 1.0)
        if user_log_dts
        else 1.0
    )
    user_wear_rate = user_total_logs / user_window_days

    logs_by_item: dict[str, list[datetime]] = defaultdict(list)
    for log in past_logs:
        item_id = log.get("clothing_item_id")
        worn_dt = _parse_iso_datetime(log.get("worn_at"))
        if item_id is not None and worn_dt is not None:
            logs_by_item[str(item_id)].append(worn_dt)

    recent_7d_start = effective_cutoff - timedelta(days=7)
    recent_14d_start = effective_cutoff - timedelta(days=14)

    rows: list[dict[str, Any]] = []
    for item in clothing_items:
        if item.get("is_synthetic") is not True:
            continue

        item_id = str(item["id"])
        item_dts = sorted(logs_by_item.get(item_id, []))
        log_count = len(item_dts)
        item_span_days = (
            (item_dts[-1] - item_dts[0]).total_seconds() / 86400.0 if log_count >= 2 else 0.0
        )

        if log_count > 0:
            observed_window_days = max(
                (effective_cutoff - item_dts[0]).total_seconds() / 86400.0,
                item_span_days,
                1.0,
            )
            wear_rate_per_day = log_count / observed_window_days
            days_since_last_wear = max(
                0.0,
                (effective_cutoff - item_dts[-1]).total_seconds() / 86400.0,
            )
        else:
            wear_rate_per_day = 0.0
            days_since_last_wear = max(user_window_days, 30.0)

        purchase_raw = item.get("purchase_date")
        if purchase_raw:
            purchase_dt = datetime.fromisoformat(str(purchase_raw)).replace(tzinfo=timezone.utc)
            days_owned = max(0.0, (effective_cutoff - purchase_dt).total_seconds() / 86400.0)
        else:
            days_owned = 90.0

        category = str(item.get("category") or "").strip().lower()
        season = str(item.get("season") or "all_season").strip().lower()
        price_inr = float(item.get("purchase_price") or 0.0)

        feature_vector = [
            float(log_count),
            round(wear_rate_per_day, 6),
            float(sum(1 for dt in item_dts if dt >= recent_7d_start)),
            float(sum(1 for dt in item_dts if dt >= recent_14d_start)),
            round(days_since_last_wear, 4),
            round(item_span_days, 4),
            round(days_owned, 2),
            float(CATEGORY_INDEX.get(category, -1)),
            float(SEASON_INDEX.get(season, 0)),
            price_inr,
            float(user_total_logs),
            round(user_wear_rate, 6),
        ]

        rows.append(
            {
                "item": dict(item),
                "clothing_item_id": item_id,
                "observed_logs": log_count,
                "log_span_days": item_span_days,
                "features": feature_vector,
            }
        )

    return rows, effective_cutoff, user_total_logs, user_span_days


def _count_target_wears(
    wear_logs: Sequence[Mapping[str, Any]],
    window_start: datetime,
    window_end: datetime,
    horizon_days: int = 30,
) -> dict[str, float]:
    """Count future wears in ``[window_start, window_end)`` scaled to ``horizon_days``."""
    span_days = max((window_end - window_start).total_seconds() / 86400.0, 1.0)
    scale = float(horizon_days) / span_days
    counts: dict[str, float] = defaultdict(float)

    for log in wear_logs:
        if log.get("is_synthetic") is not True:
            continue
        worn_dt = _parse_iso_datetime(log.get("worn_at"))
        item_id = log.get("clothing_item_id")
        if worn_dt is None or item_id is None:
            continue
        if window_start <= worn_dt < window_end:
            counts[str(item_id)] += scale

    return counts


def build_rolling_training_set(
    datasets: Sequence[SyntheticUserDataset],
    *,
    snapshot_cutoffs: Sequence[str | datetime],
    train_end_cutoff: str | datetime,
    horizon_days: int = 30,
) -> tuple[list[list[float]], list[float]]:
    """Build strictly pre-test rolling training samples ending before ``train_end_cutoff``."""
    end_dt = _parse_iso_datetime(train_end_cutoff)
    if end_dt is None:
        raise ValueError("train_end_cutoff must be a valid datetime or ISO-8601 string.")

    X_train: list[list[float]] = []
    y_train: list[float] = []

    for snap in snapshot_cutoffs:
        snap_dt = _parse_iso_datetime(snap)
        if snap_dt is None or snap_dt >= end_dt:
            raise ValueError(f"Snapshot cutoff {snap} must precede train_end_cutoff {end_dt}.")

        for dataset in datasets:
            feature_rows, _, _, _ = build_item_features_at_cutoff(
                dataset.clothing_items,
                dataset.wear_logs,
                cutoff_time=snap_dt,
            )
            target_by_item = _count_target_wears(
                dataset.wear_logs,
                window_start=snap_dt,
                window_end=end_dt,
                horizon_days=horizon_days,
            )
            for row in feature_rows:
                X_train.append(row["features"])
                y_train.append(round(target_by_item.get(row["clothing_item_id"], 0.0), 4))

    return X_train, y_train


def build_models(random_state: int = 42) -> tuple[dict[str, RegressorProtocol], list[str]]:
    """Instantiate RandomForestRegressor and optional XGBRegressor with clean fallback."""
    models: dict[str, RegressorProtocol] = {}
    notes: list[str] = []

    if SKLEARN_AVAILABLE and _SklearnRandomForestRegressor is not None:
        models["RandomForestRegressor"] = _SklearnRandomForestRegressor(
            n_estimators=100,
            max_depth=5,
            min_samples_leaf=2,
            random_state=random_state,
        )
        notes.append("RandomForestRegressor backend: scikit-learn")
    else:
        models["RandomForestRegressor"] = PurePythonRandomForestRegressor(
            n_estimators=50,
            max_depth=4,
            min_samples_leaf=2,
            random_state=random_state,
        )
        notes.append(
            "RandomForestRegressor backend: pure-Python fallback (scikit-learn not installed)"
        )

    if XGBOOST_AVAILABLE and _XGBRegressor is not None:
        models["XGBRegressor"] = _XGBRegressor(
            n_estimators=100,
            max_depth=4,
            learning_rate=0.08,
            random_state=random_state,
        )
        notes.append("XGBRegressor backend: xgboost")
    else:
        notes.append("XGBRegressor skipped: xgboost not installed (using clean fallback)")

    return models, notes


def predict_with_model(
    model: RegressorProtocol,
    clothing_items: Sequence[Mapping[str, Any]],
    wear_logs: Sequence[Mapping[str, Any]],
    *,
    cutoff_time: datetime | str,
    guard: HistoryGuardConfig | None = None,
    thresholds: UtilizationThresholds | None = None,
) -> dict[str, Any]:
    """Predict 30-day wears using a fitted ML model while enforcing the history guard."""
    guard_cfg = guard or HistoryGuardConfig()
    tier_cfg = thresholds or UtilizationThresholds()

    feature_rows, effective_cutoff, user_total_logs, user_span_days = build_item_features_at_cutoff(
        clothing_items,
        wear_logs,
        cutoff_time=cutoff_time,
    )

    eligible_rows: list[dict[str, Any]] = []
    predictions: list[dict[str, Any]] = []

    for row in feature_rows:
        item = row["item"]
        observed_logs = row["observed_logs"]
        item_span_days = row["log_span_days"]

        if user_total_logs < guard_cfg.min_user_logs:
            reason = f"user has {user_total_logs} logs, requires at least {guard_cfg.min_user_logs}"
        elif user_span_days < guard_cfg.min_span_days:
            reason = (
                f"user history spans {user_span_days:.1f} days, requires at least "
                f"{guard_cfg.min_span_days:.1f} days"
            )
        elif observed_logs < guard_cfg.min_logs:
            reason = f"item has {observed_logs} logs, requires at least {guard_cfg.min_logs}"
        elif item_span_days < guard_cfg.min_span_days:
            reason = (
                f"item history spans {item_span_days:.1f} days, requires at least "
                f"{guard_cfg.min_span_days:.1f} days"
            )
        else:
            eligible_rows.append(row)
            continue

        predictions.append(
            _insufficient_data_record(
                item,
                observed_logs=observed_logs,
                log_span_days=item_span_days,
                user_total_logs=user_total_logs,
                user_span_days=user_span_days,
                reason=reason,
            )
        )

    if eligible_rows:
        raw_preds = model.predict([row["features"] for row in eligible_rows])
        for row, raw_pred in zip(eligible_rows, raw_preds):
            item = row["item"]
            observed_logs = row["observed_logs"]
            item_span_days = row["log_span_days"]
            pred_wears = round(max(0.0, float(raw_pred)), 2)
            tier, is_underused = _classify_utilization(pred_wears, tier_cfg)

            purchase_price = item.get("purchase_price")
            cpw_inr: float | None = None
            if purchase_price is not None and (observed_logs + pred_wears) > 0:
                cpw_inr = round(float(purchase_price) / (observed_logs + pred_wears), 2)

            confidence = min(
                0.95,
                0.40
                + 0.30 * min(1.0, observed_logs / 10.0)
                + 0.25 * min(1.0, item_span_days / 45.0),
            )

            predictions.append(
                {
                    "clothing_item_id": row["clothing_item_id"],
                    "name": item["name"],
                    "category": item.get("category"),
                    "subcategory": item.get("subcategory"),
                    "status": "ok",
                    "message": "ML forecast computed from verified historical wear logs.",
                    "predicted_30d_wears": pred_wears,
                    "cpw_inr": cpw_inr,
                    "currency": "INR",
                    "utilization_tier": tier,
                    "is_underused": is_underused,
                    "confidence_score": round(confidence, 4),
                    "observed_logs": observed_logs,
                    "log_span_days": round(item_span_days, 2),
                    "user_total_logs": user_total_logs,
                    "user_span_days": round(user_span_days, 2),
                    "is_synthetic": True,
                }
            )

    predictions.sort(
        key=lambda r: (
            0 if r["status"] == "ok" else 1,
            -(r["predicted_30d_wears"] if r["predicted_30d_wears"] is not None else -1.0),
            r["name"],
        )
    )

    ok_count = sum(1 for r in predictions if r["status"] == "ok")
    return {
        "cutoff_time": effective_cutoff.isoformat(),
        "user_total_logs": user_total_logs,
        "user_span_days": round(user_span_days, 2),
        "summary": {
            "total_items": len(predictions),
            "forecasted_items": ok_count,
            "not_enough_data_items": len(predictions) - ok_count,
        },
        "predictions": predictions,
    }


def compute_mae_rmse(y_true: Sequence[float], y_pred: Sequence[float]) -> tuple[float, float]:
    """Compute Mean Absolute Error (MAE) and Root Mean Squared Error (RMSE)."""
    if not y_true or len(y_true) != len(y_pred):
        raise ValueError("y_true and y_pred must be non-empty sequences of equal length.")
    n = len(y_true)
    abs_errors = [abs(t - p) for t, p in zip(y_true, y_pred)]
    sq_errors = [(t - p) ** 2 for t, p in zip(y_true, y_pred)]
    mae = sum(abs_errors) / n
    rmse = math.sqrt(sum(sq_errors) / n)
    return round(mae, 4), round(rmse, 4)


def run_time_split_evaluation(
    dataset_path: str | Path = DEFAULT_DATASET_PATH,
    *,
    eval_cutoff: str = "2026-11-07T00:00:00+00:00",
    train_snapshots: Sequence[str] = (
        "2026-10-18T00:00:00+00:00",
        "2026-10-21T00:00:00+00:00",
        "2026-10-24T00:00:00+00:00",
        "2026-10-27T00:00:00+00:00",
    ),
    horizon_days: int = 30,
    guard: HistoryGuardConfig | None = None,
) -> dict[str, Any]:
    """Train ML models strictly prior to ``eval_cutoff`` and compare vs. baseline."""
    guard_cfg = guard or HistoryGuardConfig()
    datasets = load_all_synthetic_users(dataset_path)
    X_train, y_train = build_rolling_training_set(
        datasets,
        snapshot_cutoffs=train_snapshots,
        train_end_cutoff=eval_cutoff,
        horizon_days=horizon_days,
    )

    models, backend_notes = build_models(random_state=42)
    for model in models.values():
        model.fit(X_train, y_train)

    cutoff_dt = _parse_iso_datetime(eval_cutoff)
    assert cutoff_dt is not None
    eval_end_dt = cutoff_dt + timedelta(days=horizon_days)

    active_ds = load_synthetic_user_data("syn_user_active", dataset_path=dataset_path)
    sparse_ds = load_synthetic_user_data("syn_user_sparse", dataset_path=dataset_path)

    # Evaluate on active user at held-out window [eval_cutoff, eval_cutoff + 30d)
    actual_30d_map = _count_target_wears(
        active_ds.wear_logs,
        window_start=cutoff_dt,
        window_end=eval_end_dt,
        horizon_days=horizon_days,
    )

    baseline_res = predict_baseline_usage(
        active_ds.clothing_items,
        active_ds.wear_logs,
        cutoff_time=cutoff_dt,
        horizon_days=horizon_days,
        guard=guard_cfg,
    )
    ml_results = {
        name: predict_with_model(
            model,
            active_ds.clothing_items,
            active_ds.wear_logs,
            cutoff_time=cutoff_dt,
            guard=guard_cfg,
        )
        for name, model in models.items()
    }

    # Verify sparse user respects minimum-history guard on both baseline and ML models
    sparse_guard_check = {
        name: predict_with_model(
            model,
            sparse_ds.clothing_items,
            sparse_ds.wear_logs,
            cutoff_time="2026-12-07T00:00:00+00:00",
            guard=guard_cfg,
        )["summary"]
        for name, model in models.items()
    }

    eligible_ids = [
        row["clothing_item_id"]
        for row in baseline_res["predictions"]
        if row["status"] == "ok"
    ]
    y_true = [actual_30d_map.get(item_id, 0.0) for item_id in eligible_ids]

    baseline_map = {row["clothing_item_id"]: row for row in baseline_res["predictions"]}
    baseline_preds = [float(baseline_map[item_id]["predicted_30d_wears"]) for item_id in eligible_ids]
    baseline_mae, baseline_rmse = compute_mae_rmse(y_true, baseline_preds)

    metrics: dict[str, dict[str, float]] = {
        "BaselinePredictor": {"mae": baseline_mae, "rmse": baseline_rmse}
    }
    model_maps: dict[str, dict[str, dict[str, Any]]] = {}
    for name, res in ml_results.items():
        pred_map = {row["clothing_item_id"]: row for row in res["predictions"]}
        model_maps[name] = pred_map
        preds = [float(pred_map[item_id]["predicted_30d_wears"]) for item_id in eligible_ids]
        mae, rmse = compute_mae_rmse(y_true, preds)
        metrics[name] = {"mae": mae, "rmse": rmse}

    per_item_rows = []
    for item_id in eligible_ids:
        b_row = baseline_map[item_id]
        row_entry: dict[str, Any] = {
            "name": b_row["name"],
            "past_logs": b_row["observed_logs"],
            "actual_30d": round(actual_30d_map.get(item_id, 0.0), 2),
            "baseline_pred": b_row["predicted_30d_wears"],
            "baseline_cpw_inr": b_row["cpw_inr"],
        }
        for name, pred_map in model_maps.items():
            row_entry[f"{name}_pred"] = pred_map[item_id]["predicted_30d_wears"]
            row_entry[f"{name}_cpw_inr"] = pred_map[item_id]["cpw_inr"]
        per_item_rows.append(row_entry)

    return {
        "eval_cutoff": cutoff_dt.isoformat(),
        "eval_window_end": eval_end_dt.isoformat(),
        "train_samples": len(X_train),
        "eligible_eval_items": len(eligible_ids),
        "guarded_active_items": baseline_res["summary"]["not_enough_data_items"],
        "sparse_guard_check": sparse_guard_check,
        "backend_notes": backend_notes,
        "metrics": metrics,
        "per_item_rows": per_item_rows,
    }


if __name__ == "__main__":
    report = run_time_split_evaluation()
    print("=== ReWear AI Usage Predictor — Leakage-Safe Time-Split Evaluation ===")
    print(f"Train snapshots (< eval_cutoff): {report['train_samples']} rolling samples")
    print(f"Held-out eval window: [{report['eval_cutoff']} -> {report['eval_window_end']})")
    print(
        f"Active user guard summary: {report['eligible_eval_items']} eligible items, "
        f"{report['guarded_active_items']} guarded ('not_enough_data')"
    )
    for note in report["backend_notes"]:
        print(f"  * {note}")

    print("\n--- Sparse User Minimum-History Guard Check ---")
    for model_name, summary in report["sparse_guard_check"].items():
        print(
            f"  {model_name:22s}: forecasted={summary['forecasted_items']}/{summary['total_items']}, "
            f"not_enough_data={summary['not_enough_data_items']}"
        )

    print("\n--- Held-Out 30-Day Error Metrics (Eligible Items) ---")
    for model_name, vals in report["metrics"].items():
        print(f"  {model_name:22s} | MAE = {vals['mae']:.4f} | RMSE = {vals['rmse']:.4f}")

    print("\n--- Per-Item Forecast Comparison (Eligible Items) ---")
    for row in report["per_item_rows"]:
        rf_pred = row.get("RandomForestRegressor_pred")
        rf_cpw = row.get("RandomForestRegressor_cpw_inr")
        xgb_part = (
            f" | xgb={row['XGBRegressor_pred']:5.2f}"
            if "XGBRegressor_pred" in row
            else ""
        )
        cpw_str = f"₹{rf_cpw:.2f}" if rf_cpw is not None else "n/a"
        print(
            f"  {row['name']:26s} | past={row['past_logs']:2d} | actual_30d={row['actual_30d']:5.2f} "
            f"| base={row['baseline_pred']:5.2f} | rf={rf_pred:5.2f}{xgb_part} | rf_cpw={cpw_str:>8s}"
        )
