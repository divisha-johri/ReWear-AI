# ReWear AI — Research Questions & Hypotheses (India Deployment)

> **Scope & Data Integrity Note:** Offline pipeline benchmarks in `ml/evaluation/` run strictly on isolated synthetic records (`"is_synthetic": true`, INR `₹` pricing) for software verification and baseline comparison. All empirical claims, hypothesis tests, and pilot findings reported for publication must come exclusively from consented Indian pilot-study observations (`"is_synthetic": false`).

---

## Research Questions (RQ1–RQ3)

### RQ1 — Multi-Factor Weighted Outfit Recommendation Across Indian Contexts
**Question:** How effectively does a multi-factor weighted outfit recommender—scoring candidates via $S = w_1 C + w_2 O + w_3 W + w_4 P + w_5 U$ (with default weights $w_1=0.20, w_2=0.25, w_3=0.20, w_4=0.20, w_5=0.15$)—improve context suitability, overall outfit quality, and wardrobe variety across Indian weather and occasion contexts (`work/cool`, `casual/summer`, `formal/winter`, `casual/monsoon`) compared to popularity-only and random baselines?

- **Sub-factors Evaluated:**
  - $C$: Colour harmony & formality compatibility across multi-piece (`shirt`/`T-shirt` + `jeans`/`trousers`/`skirt`) and one-piece (`dress`) outfits with optional `jacket`, `shoes`, and `accessories`
  - $O$: Occasion alignment (`work`, `casual`, `formal`, `smart_casual`, `lounging`, `social`)
  - $W$: Indian seasonal & weather fit (`summer`, `winter`, `monsoon`/rainy, `cool`)
  - $P$: Leakage-free personal preference from past wear history strictly prior to `reference_time`
  - $U$: Usage balance promoting lower-wear and dormant items
- **Primary Metrics:** Mean Total Score $S$ at Top-$3$, `Wardrobe Coverage@3` (per-context and overall across contexts), `Context Fit` (mean $O$ and $W$), `Underused Item Inclusion Rate`, and live pilot outfit acceptance rate.
- **Implementation:** [`ml/recommender/candidate_gen.py`](../ml/recommender/candidate_gen.py), [`ml/recommender/scorer.py`](../ml/recommender/scorer.py).

### RQ2 — Leakage-Safe 30-Day Usage Prediction & Minimum-History Guards
**Question:** How accurately can leakage-safe machine learning regressors (`RandomForestRegressor`, and `XGBRegressor` where available) trained strictly on pre-cutoff item and user features predict 30-day wear counts compared to a historical rate baseline (`BaselinePredictor`), and how reliably do configurable minimum-history guards (`"not_enough_data"`) prevent overconfident forecasts for sparse or cold-start wardrobes?

- **Minimum-History Guard Thresholds (`HistoryGuardConfig`):**
  - User-level minimum: $\ge 10$ historical wear logs (`min_user_logs = 10`)
  - Item-level minimum: $\ge 3$ historical wear logs (`min_logs = 3`)
  - Observation span minimum: $\ge 7.0$ days (`min_span_days = 7.0`)
  - Below any threshold, the predictor must return `status = "not_enough_data"` (`"Not enough data yet"`) with `confidence_score = 0.0` rather than a fabricated forecast.
- **Primary Metrics:** Held-out 30-day `MAE` and `RMSE` on eligible items, guard precision on sparse/new items (`not_enough_data` trigger rate), and user trust in abstention messages.
- **Implementation:** [`ml/usage_predictor/baseline_predictor.py`](../ml/usage_predictor/baseline_predictor.py), [`ml/usage_predictor/ml_predictor.py`](../ml/usage_predictor/ml_predictor.py).

### RQ3 — Behavioral Impact of Underused-Garment & INR (`₹`) Cost-Per-Wear Insights
**Question:** During a small-scale Indian pilot deployment, does surfacing underused-item recommendations alongside transparent Indian Rupee (`₹`) cost-per-wear (`cpw_inr`) and utilization-tier insights (`underused`, `balanced`, `frequent`) increase user wardrobe utilization and support more deliberate clothing use without creating excessive logging friction?

- **Primary Metrics:**
  - Change in active wardrobe utilization (`worn_items / total_items * 100`) from baseline logging days to active intervention weeks
  - Activation rate of previously dormant or underused garments ($\le 2$ wears at onboarding)
  - Post-pilot Likert ratings for recommendation relevance, trust in `"Not enough data yet"` confidence guards, perceived usefulness of `₹` cost-per-wear (`cpw_inr`), and daily logging burden.
- **Implementation:** `ml/usage_predictor/` (`cpw_inr`), [`ml/evaluation/benchmark.py`](../ml/evaluation/benchmark.py), [`surveys/pilot_survey.md`](surveys/pilot_survey.md).

---

## Hypotheses (H1–H3)

| ID | Linked RQ | Hypothesis Statement | Null Hypothesis ($H_0$) | Evaluation Method & Decision Criterion |
|---|---|---|---|---|
| **H1** | RQ1 | `WeightedRuleScorer` ($S = w_1 C + w_2 O + w_3 W + w_4 P + w_5 U$) achieves significantly higher Mean Total Score $S$, `Context Fit` ($O, W$), and multi-context wardrobe coverage than `PopularityOnlyBaseline`, and higher quality and context fit than `RandomBaseline`. | There is no difference in Mean Score $S$, `Context Fit`, or user acceptance between `WeightedRuleScorer` and the popularity/random baselines ($\Delta = 0$). | Offline Top-3 comparison across Indian contexts (`work/cool`, `casual/summer`, `formal/winter`, `casual/monsoon`) plus paired within-subject comparison of recommendation acceptance in the Indian pilot ($\alpha = 0.05$). |
| **H2** | RQ2 | A leakage-safe `RandomForestRegressor` (or `XGBRegressor`) trained on pre-cutoff rolling windows achieves lower 30-day `MAE` and `RMSE` than `BaselinePredictor` on history-sufficient items, while `HistoryGuardConfig` (`min_user_logs=10`, `min_logs=3`, `min_span_days=7.0`) cleanly abstains on 100% of cold-start wardrobes. | The ML regressor achieves equal or higher `MAE`/`RMSE` than `BaselinePredictor` ($\text{MAE}_{\text{ML}} \ge \text{MAE}_{\text{base}}$). | Rolling pre-cutoff time-split backtesting (`MAE`, `RMSE` over held-out 30-day window) and paired bootstrap / Wilcoxon signed-rank error comparison across pilot completers, plus 100% guard pass verification on sparse users. |
| **H3** | RQ3 | Exposing underused-item nudges and INR (`₹`) `cpw_inr` analytics alongside honest `"Not enough data yet"` guards produces positive gains in wardrobe utilization and high user trust ($\ge 3.5 / 5$ median Likert score on trust and usefulness) while maintaining $\ge 60\%$ daily/weekly logging adherence. | Surfacing underused items and `₹` `cpw_inr` insights yields no increase in wardrobe utilization or dormant-item activation ($\Delta_{\text{util}} \le 0$). | Pre/post pilot comparison of wardrobe utilization percentage and dormant-item wear rate (paired $t$-test / Wilcoxon signed-rank test, $\alpha = 0.05$) combined with post-pilot survey analysis (`research/surveys/pilot_survey.md`). |
