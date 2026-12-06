# ReWear AI: Context-Aware Outfit Recommendation and Leakage-Safe Garment Usage Prediction for Sustainable Wardrobes in India

> **Publication Integrity Note:** Section 4 reports offline pipeline benchmarks computed strictly on isolated synthetic test data (`"is_synthetic": true`, INR `₹` pricing) from [`ml/evaluation/benchmark.py`](../../ml/evaluation/benchmark.py). Live empirical metrics in the final manuscript will be populated exclusively from consented Indian pilot data (`"is_synthetic": false`).

---

## Abstract
- **Problem:** Personal wardrobes suffer from high item dormancy, context mismatch across diverse seasonal climates, and opaque garment value, while naive ML usage predictors risk data leakage and overconfident cold-start forecasts.
- **Approach:** We present **ReWear AI**, an India-localized wardrobe intelligence pipeline combining (1) a deterministic candidate generator and multi-factor weighted outfit scorer ($S = w_1 C + w_2 O + w_3 W + w_4 P + w_5 U$) calibrated for Indian weather/occasion contexts, and (2) a leakage-safe 30-day wear and INR (`₹`) cost-per-wear (`cpw_inr`) predictor guarded by configurable minimum-history thresholds (`"not_enough_data"`).
- **Preliminary Offline Benchmark (Synthetic):** Across four Indian contexts (`work/cool`, `casual/summer`, `formal/winter`, `casual/monsoon`), `WeightedRuleScorer` improves Top-3 mean quality score $S$ from `0.7143` (popularity) and `0.6815` (random) to `0.8182`, and improves context fit from `0.7683`/`0.6807` to `0.9208`. In time-split 30-day wear forecasting, a leakage-safe `RandomForestRegressor` reduces held-out `MAE` from `2.9320` to `2.0060` (`RMSE` `4.2272` $\rightarrow$ `2.6606`) while cleanly abstaining on `100%` (`12/12`) of sparse-user items.

---

## 1. Introduction
- Wardrobe underutilization and impulse apparel consumption in urban India.
- Challenges specific to Indian contexts: wide thermal/humidity swings (`summer` $34^\circ\text{C}$, `monsoon` rain, `winter`/`cool` evenings), varied dress codes (`work`, `formal`, `smart_casual`, `casual`, `lounging`), and INR (`₹`) value sensitivity.
- Limitations of existing wardrobe apps: popularity bias (re-suggesting staple tops), lack of temporal leakage controls in usage analytics, and misleading forecasts during cold start.
- Contributions of Member 4's ML & Research pipeline (`ml/recommender/`, `ml/usage_predictor/`, `ml/evaluation/`, `research/`).

---

## 2. Related Work
- **Context-Aware Outfit Recommendation:** Compatibility modeling (colour/formality), weather/occasion-conditioned ranking, and diversity/underused-item re-ranking.
- **Garment Usage & Cost-Per-Wear Analytics:** Personal wear-frequency forecasting, sustainable HCI nudges, and abstention/confidence guards in sparse personal informatics.
- **Leakage Prevention in Longitudinal Behavioral ML:** Temporal cutoffs and rolling pre-cutoff evaluation splits.

---

## 3. System Architecture & Methodology
### 3.1 Isolated Synthetic Testbed (`ml/synthetic_data/generate_synthetic_data.py`)
- Two deterministic profiles (`syn_user_active`: 24 items, 72 wear logs over 60 days; `syn_user_sparse`: 12 items, 5 wear logs over 14 days) tagged with `"is_synthetic": true` and INR retail prices (`₹799.00` to `₹6,499.00`).

### 3.2 Candidate Generation & Weighted Scoring (`ml/recommender/`)
- **Candidate Generation (`candidate_gen.py`):** Maps garments into 9 MVP categories (`shirt`, `T-shirt`, `jeans`, `trousers`, `dress`, `skirt`, `jacket`, `shoes`, `accessories`), constructing multi-piece (`top + bottom`) and one-piece (`dress`) outfits with stratified optional layering (`jacket`, `shoes`, `accessories`) capped deterministically (`max_candidates = 200`).
- **Weighted Scorer (`scorer.py`):**
  $$S = w_1 C + w_2 O + w_3 W + w_4 P + w_5 U, \quad (w_1, w_2, w_3, w_4, w_5) = (0.20, 0.25, 0.20, 0.20, 0.15)$$
  - $C$: Colour harmony & ordinal formality consistency
  - $O$: Occasion suitability (`work`, `casual`, `formal`, `smart_casual`, `lounging`, `social`)
  - $W$: Season, fabric, and weather/temperature layering (`sunny`, `rainy`, `cool`, `summer`, `winter`)
  - $P$: Leakage-free personal preference from `style_preferences` and wear logs strictly with `worn_at < reference_time`
  - $U$: Usage balance boosting low-wear and dormant items

### 3.3 Leakage-Safe Usage & INR CPW Prediction (`ml/usage_predictor/`)
- **Minimum-History Guard (`HistoryGuardConfig`):** Enforces `min_user_logs >= 10`, `min_logs >= 3`, and `min_span_days >= 7.0`; otherwise emits `status = "not_enough_data"` (`"Not enough data yet"`, `confidence_score = 0.0`).
- **Baseline (`baseline_predictor.py`):** Blends long-run observed wear rate (`[first_wear, cutoff)`) with recent 30-day wear count and computes `cpw_inr` (`₹X.XX`).
- **ML Predictor (`ml_predictor.py`):** Extracts 12 leakage-safe pre-cutoff features (`log_count`, `wear_rate_per_day`, `recent_7d_logs`, `recent_14d_logs`, `days_since_last_wear`, `observed_span_days`, `days_owned`, `category_id`, `season_id`, `price_inr`, `user_total_logs`, `user_wear_rate_per_day`) across rolling snapshots prior to `eval_cutoff`, training `RandomForestRegressor` (with pure-Python CART ensemble fallback when `scikit-learn` is absent, and optional `XGBRegressor` when `xgboost` is installed).

---

## 4. Offline Synthetic Benchmark Results (`ml/evaluation/benchmark.py`)
> *Note: Results below are measured on isolated `"is_synthetic": true` data (`seed=42`).*

### 4.1 Recommender Benchmark (`K = 3` across 4 Indian Contexts)
Evaluated on `syn_user_active` (24 items, 200 candidates) averaged across `work/cool`, `casual/summer`, `formal/winter`, and `casual/monsoon`:

| Strategy | Mean Score $S$ | Coverage@3 (per ctx) | Overall Coverage (4 ctx) | Mean $O$ | Mean $W$ | Context Fit | Underused Inclusion@3 |
|---|---:|---:|---:|---:|---:|---:|---:|
| **WeightedRuleScorer** | **0.8182** | 0.2083 | 0.5000 | **0.9739** | **0.8678** | **0.9208** | 1.0000 |
| **PopularityOnlyBaseline** | 0.7143 | 0.2083 | 0.2083 | 0.7308 | 0.8058 | 0.7683 | 1.0000 |
| **RandomBaseline (`seed=42`)** | 0.6815 | **0.3229** | **0.5833** | 0.6986 | 0.6627 | 0.6807 | 1.0000 |

- **Key Takeaway:** `WeightedRuleScorer` outperforms `PopularityOnlyBaseline` by `+0.1039` in Mean $S$, `+0.1525` in Context Fit, and more than doubles overall multi-context wardrobe coverage (`0.5000` vs. `0.2083`), while outperforming `RandomBaseline` by `+0.1367` in Mean $S$ and `+0.2401` in Context Fit.

### 4.2 Usage Predictor Benchmark (Leakage-Safe Time-Split)
- **Split Setup:** `144` rolling pre-cutoff training samples (`< 2026-11-07T00:00:00+00:00`); held-out 30-day evaluation window `[2026-11-07 -> 2026-12-07)`; `5` eligible active-user items (`19` active items guarded as `not_enough_data`).
- **Execution Backend Note:** Run with pure-Python `RandomForestRegressor` fallback (`scikit-learn` and `xgboost` not installed in the baseline Python 3.14 test environment).

| Model | Held-Out 30d MAE | Held-Out 30d RMSE | Sparse User Guard (`12` items) |
|---|---:|---:|---|
| **BaselinePredictor** | 2.9320 | 4.2272 | Guarded (`0/12` forecasted) |
| **RandomForestRegressor** | **2.0060** | **2.6606** | **PASS (`0/12` forecasted, `12/12` `not_enough_data`)** |

- **Key Takeaway:** `RandomForestRegressor` reduces 30-day `MAE` by `31.6%` (`2.9320` $\rightarrow$ `2.0060`) and `RMSE` by `37.1%` (`4.2272` $\rightarrow$ `2.6606`) relative to `BaselinePredictor`, while enforcing 100% abstention on the cold-start `syn_user_sparse` wardrobe.

---

## 5. Planned Indian Pilot Evaluation
- **Design:** 2–4 week consent-based pilot ($N = 15\text{–}30$ volunteers in India) governed by [`pilot_protocol.md`](../pilot_protocol.md) and [`pilot_survey.md`](../surveys/pilot_survey.md).
- **Planned Analyses:** Paired comparison of recommendation acceptance and wardrobe utilization (`RQ1`, `RQ3`), longitudinal `MAE`/`RMSE` validation (`RQ2`), and Likert-scale evaluation of recommendation relevance, confidence-guard trust, and `₹` `cpw_inr` utility.

---

## 6. Limitations & Ethics
- **Synthetic Testbed Scope:** Synthetic logs lack real-world behavioural drift, laundry cycles, and multi-user variance; synthetic metrics validate pipeline correctness rather than human preference.
- **Small Eligible Sample in Short Time-Splits:** Only `5` active items met `min_logs >= 3` prior to the mid-history split cutoff, highlighting the real cold-start trade-off between accuracy and coverage.
- **Privacy & No-Raw-Image Leakage:** Volunteer garment photos never leave private storage; only pseudonymous structured attributes (`is_synthetic: false`) enter research exports.
- **Logging Burden & Self-Report Bias:** Mitigated through 1-tap logging and pre/post adherence checks.

---

## 7. Conclusion & Future Work
- Summary of ReWear AI's leakage-safe, India-localized recommender and usage-forecasting framework.
- Future work: Live pilot validation (`N = 15–30`), `XGBRegressor` / hierarchical shrinkage models across multi-user pilot cohorts, and integration of Member 3's visual similarity embeddings with Member 4's multi-factor scorer.
