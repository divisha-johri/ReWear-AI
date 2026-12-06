# ReWear AI — Research Questions & Hypotheses

> **Scope & Data Integrity Note:** All empirical evaluations reported against these research questions must be computed exclusively from consented pilot-study observations (`is_synthetic: false`) or documented public benchmarks. Outputs from `ml/synthetic_data/` (`"is_synthetic": true`) are strictly restricted to software verification, schema checks, and pipeline smoke tests and must never be included in statistical tests or publication tables.

---

## Research Questions (RQ1–RQ4)

### RQ1 — Context-Aware Outfit Recommendation & Underutilized Garment Activation
**Question:** To what extent does a context-aware outfit recommender (incorporating weather, temperature, occasion, color/category compatibility, and recency-decay weighting) improve user outfit acceptance and re-activate underutilized wardrobe items compared to frequency-based or random wardrobe baselines?

- **Primary Metrics:**
  - Outfit acceptance / "wear-this" conversion rate (`status == "accepted"` / total surfaced recommendations)
  - Offline ranking quality (Hit@K, NDCG@K against held-out `wear_logs`)
  - Underutilized-item activation rate (share of items with `wear_count == 0` or >30 days since `last_worn_at` that receive a logged wear after being recommended)
- **Relevant Backend Models:** `Recommendation`, `Outfit`, `WearLog`, `ClothingItem`

### RQ2 — Garment Usage & Cost-Per-Wear (CPW) Forecasting
**Question:** How accurately can longitudinal wear-log and garment-attribute features predict 30-day garment wear frequency (`predicted_wears`), utilization tier (`utilization_tier`), and projected cost-per-wear (`predicted_cost_per_wear`), and how does predictive accuracy degrade between active loggers and sparse-history users?

- **Primary Metrics:**
  - Regression error on 30-day wear counts: MAE, RMSE, and calibration error
  - Utilization-tier classification accuracy & macro-F1 (e.g., `dormant`, `occasional`, `staple`)
  - Cold-start vs. warm-history stratification gap (sparse-history users with `< 10` wear logs vs. active users with `>= 25` wear logs)
- **Relevant Backend Models:** `UsagePrediction`, `WearLog`, `ClothingItem`

### RQ3 — Pre-Purchase Compatibility & Redundancy Evaluation
**Question:** Does surfacing quantitative wardrobe compatibility (`compatibility_score`), category/color redundancy (`redundancy_score`), and projected cost-per-wear during prospective purchase evaluation (`PurchaseCheck`) measurably reduce self-reported impulse or duplicate clothing purchases?

- **Primary Metrics:**
  - Pre/post intention-to-buy shift on hypothetical and real candidate garments evaluated via `PurchaseCheck`
  - Correlation between high `redundancy_score` (`>= 0.70`) and user decision to skip or defer purchase
  - Perceived decision confidence (5-point Likert scale in exit survey)
- **Relevant Backend Models:** `PurchaseCheck`, `ClothingItem`

### RQ4 — Behavioral Impact on Wardrobe Utilization & Logging Friction
**Question:** Over a 4–6 week deployment, does combined exposure to outfit recommendations and usage/CPW analytics increase overall wardrobe utilization (`worn_items / total_items`) without inducing unsustainable wear-logging fatigue?

- **Primary Metrics:**
  - Change in active wardrobe utilization percentage (`AnalyticsOverview` / `WardrobeUtilizationResponse`: `worn_items / total_items * 100`) between baseline (Weeks 1–2) and intervention (Weeks 3–5/6)
  - Weekly logging adherence and 7-day retention rate
  - System Usability Scale (SUS) score and self-reported logging burden (exit survey)
- **Relevant Backend Models:** `WearLog`, `ClothingItem`, `Recommendation`, `UsagePrediction`

---

## Hypotheses (H1–H4)

| ID | Linked RQ | Hypothesis Statement | Null Hypothesis ($H_0$) | Evaluation Method & Decision Criterion |
|---|---|---|---|---|
| **H1** | RQ1 | Context-aware recommendations with underutilized-item balancing achieve significantly higher recommendation acceptance and dormant-item activation than a recency/popularity-only baseline, without reducing user satisfaction. | There is no difference in acceptance rate or dormant-item activation between the context-aware recommender and the baseline ($\Delta = 0$). | Paired within-subject comparison (Wilcoxon signed-rank / paired $t$-test, $\alpha = 0.05$) and offline Hit@5 / NDCG@5 on held-out pilot `wear_logs`. Supported if acceptance and dormant-item activation both show statistically significant positive lift ($p < 0.05$). |
| **H2** | RQ2 | A hybrid feature model combining item attributes (category, season, color, purchase price) with user-level recency/frequency signals outperforms a global category-mean baseline in predicting 30-day wear counts, while cold-start uncertainty is reliably reflected in `confidence_score`. | The hybrid usage predictor achieves equal or higher MAE than the global category-mean baseline ($\text{MAE}_{\text{model}} \ge \text{MAE}_{\text{baseline}}$). | Time-split backtesting across pilot weeks (Weeks 1–3 train/calibrate $\rightarrow$ Weeks 4–6 test). Supported if $\text{MAE}_{\text{model}} < \text{MAE}_{\text{baseline}}$ ($p < 0.05$ via paired bootstrap) and `confidence_score` correlates negatively with absolute error ($r < 0$). |
| **H3** | RQ3 | Viewing a `PurchaseCheck` report with explicit redundancy warnings (`redundancy_score >= 0.70`) and compatible-item matches leads users to reconsider or decline redundant prospective purchases more often than compatible, non-redundant candidates. | User purchase-deferral rate is independent of surfaced `redundancy_score` and `verdict`. | McNemar's test / logistic mixed-effects regression modeling self-reported "skip/defer" outcome as a function of `redundancy_score` and `compatibility_score` (controlling for user random effects). Supported if high-redundancy items show significantly higher deferral odds ($\text{OR} > 1, p < 0.05$). |
| **H4** | RQ4 | Sustained access to ReWear AI recommendations and utilization analytics during the intervention period produces a measurable increase in wardrobe utilization percentage relative to the baseline observation window, while retaining $\ge 60\%$ weekly logging adherence among active volunteers. | Wardrobe utilization percentage does not increase from baseline to intervention ($\Delta_{\text{util}} \le 0$). | Paired pre/post comparison of per-user wardrobe utilization (Weeks 1–2 vs. Weeks 3–5/6) via paired $t$-test / Wilcoxon signed-rank test ($\alpha = 0.05$), paired with descriptive adherence and SUS ($\ge 68$ target) reporting. |

---

## Summary Mapping to Repository Modules

- `ml/recommender/` $\rightarrow$ RQ1 / H1 (context-aware outfit scoring, compatibility, dormant-item boosting)
- `ml/usage_predictor/` $\rightarrow$ RQ2 / H2 & RQ3 / H3 (30-day wear forecasting, CPW estimation, purchase redundancy/compatibility scoring)
- `ml/evaluation/` $\rightarrow$ Offline & pilot evaluation scripts enforcing `is_synthetic == False` for all RQ1–RQ4 metrics
- `research/surveys/` & `research/exports/` $\rightarrow$ Pre/post questionnaires and de-identified pilot exports (gitignored)
