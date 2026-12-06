# ReWear AI — Small-Scale Indian Pilot Study Protocol (2–4 Weeks)

## 1. Study Overview & Objectives
This protocol defines a **2-to-4-week small-scale Indian pilot study** ($N = 15\text{–}30$ adult volunteers) evaluating ReWear AI's outfit recommender (`S = w1*C + w2*O + w3*W + w4*P + w5*U`), leakage-safe 30-day garment usage predictor, `"Not enough data yet"` confidence guards, and Indian Rupee (`₹`) cost-per-wear (`cpw_inr`) insights under real daily use. It supports empirical testing of **RQ1–RQ3** and **H1–H3** in [`research_questions.md`](research_questions.md).

---

## 2. Participant Cohort & Eligibility (India Deployment)
- **Target Sample Size:** **15 to 30 adult volunteers** residing in India (aiming for $\ge 15$ completers across at least 2 weeks).
- **Inclusion Criteria:**
  - Age $\ge 18$ years, residing in India.
  - Owns an Android or iOS smartphone and is comfortable digitizing $\ge 12\text{–}15$ frequently worn garments (with optional INR `₹` purchase prices or price bands) across MVP categories (`shirt`, `T-shirt`, `jeans`, `trousers`, `dress`, `skirt`, `jacket`, `shoes`, `accessories`).
  - Provides explicit informed consent prior to study onboarding.
- **Exclusion Criteria:**
  - Core ReWear AI team members / authors (to prevent experimenter bias).
  - Individuals unwilling to consent to de-identified wear-log and interaction telemetry.
- **Context Diversity:** Target representation across Indian climate conditions (humid/coastal, hot-dry summer, monsoon, cool winter) and daily routines (students, office/hybrid professionals).

---

## 3. Informed Consent, Privacy & No-Raw-Image Leakage Rules
1. **Explicit Informed Consent:** Every volunteer reviews and accepts a plain-language consent form detailing study duration (2–4 weeks), telemetry collected, INR pricing privacy, anonymization, and unconditional right to withdraw.
2. **Strict No-Raw-Image Leakage Policy:**
   - Raw garment photographs and user camera uploads remain strictly confined to private user storage (`storage/private/` or private user object storage) and are **never** exported to `research/exports/`, shared with ML evaluation scripts, or committed to version control.
   - Only structured, non-identifying garment attributes (`category`, `subcategory`, `color`, `season`, `material`, `purchase_price` in INR or price tier, `attributes.formality`, `attributes.occasions`) and pseudonymous IDs (`P01`–`P30`) are included in research exports.
3. **No PII in Research Artifacts:** Names, emails, phone numbers, exact GPS coordinates, and account credentials are stripped before export; weather/season context uses coarse city-level conditions (e.g., `work/cool`, `casual/summer`, `formal/winter`, `casual/monsoon`) and rounded temperature (`temperature_c`).
4. **Right to Withdraw & Delete:** Volunteers may stop participating at any point; upon request, their pseudonymous export records are deleted immediately and excluded from analysis.

---

## 4. Onboarding Minimum-History Thresholds & Study Workflow

### 4.1 Minimum-History Thresholds (`HistoryGuardConfig`)
To avoid displaying misleading low-sample forecasts during early onboarding, the usage predictor enforces strict minimum-history guards before activating 30-day wear predictions and `cpw_inr` estimates:
- **User-level threshold:** `min_user_logs >= 10` total recorded wear events before personal forecasting activates.
- **Item-level threshold:** `min_logs >= 3` wear events on a given garment.
- **Temporal span threshold:** `min_span_days >= 7.0` days between first and latest observed wear log.
- **Abstention Behavior:** While below these thresholds, the UI and backend display `"status": "not_enough_data"` with the message `"Not enough data yet"` and `confidence_score = 0.0`.

### 4.2 Timeline & Daily Wear-Logging Workflow (2–4 Weeks)

| Phase | Duration | Activities & Threshold Progression | Data & Survey Touchpoints |
|---|---|---|---|
| **Phase 0: Onboarding & Pre-Pilot Survey** | Days 1–2 | Consent sign-off; app setup; catalog $\ge 12\text{–}15$ garments with INR prices (if known); complete **Pre-Pilot Survey**. | Consent record, initial wardrobe metadata, Pre-Pilot Survey (`surveys/pilot_survey.md`). |
| **Phase 1: Cold-Start & Baseline Logging** | Week 1 (Days 3–7) | Daily 1-minute wear-logging workflow (morning/evening prompt to log worn items + Indian occasion/weather). Usage forecasts display `"Not enough data yet"` until `min_user_logs >= 10`, `min_logs >= 3`, and `min_span_days >= 7.0` are met. | Daily `WearLog` entries, logging latency/adherence, cold-start guard impression feedback. |
| **Phase 2: Active ML Recommendations & INR CPW** | Weeks 2–3 (or through Week 4) | Context-aware outfit recommendations (`S = 0.20C + 0.25O + 0.20W + 0.20P + 0.15U`) active daily; 30-day wear forecasts and `cpw_inr` (`₹X.XX`) unlocked for items passing `HistoryGuardConfig`. | Recommendation impressions & accept/dismiss actions, daily wear logs, usage prediction backtests, utilization changes. |
| **Phase 3: Post-Pilot Survey & Debrief** | End of Week 2–4 | Complete **Post-Pilot Exit Survey** evaluating outfit relevance, trust in `"Not enough data yet"` guards, usefulness of `₹` cost-per-wear insights, and logging burden; optional 10-minute debrief. | Post-Pilot Survey (`surveys/pilot_survey.md`), final de-identified export freeze. |

### 4.3 Daily Wear-Logging Workflow (Participant Experience)
1. **Morning / Pre-Dressing (Optional):** Participant opens ReWear AI, selects today's occasion (`work`, `casual`, `formal`, `smart_casual`, `lounging`, `social`) and current Indian weather context (`summer`, `monsoon`, `winter`, `cool`, `sunny`, `rainy`), and views Top-3 outfit suggestions.
2. **1-Tap Logging:** Participant taps "Wore this outfit" (or selects individual garments) in under 30 seconds; an optional evening reminder catches unlogged days.
3. **Weekly Check-In:** Participant reviews wardrobe utilization (`worn_items / total_items`), dormant items ($\le 2$ wears), and `₹` `cpw_inr` on eligible items.

---

## 5. Evaluation Metrics & Analysis Plan
- **Recommender Evaluation (RQ1):**
  - Live Top-3 acceptance rate vs. baseline days, context-fit ratings across Indian seasons/occasions, and offline time-split comparison (`WeightedRuleScorer` vs. `PopularityOnlyBaseline` vs. `RandomBaseline`) on `Mean Score S`, `Wardrobe Coverage@3`, `Context Fit`, and `Underused Item Inclusion Rate`.
- **Usage Predictor Evaluation (RQ2):**
  - Leakage-safe rolling time-split `MAE` and `RMSE` (`BaselinePredictor` vs. `RandomForestRegressor` / `XGBRegressor`) on pilot users completing $\ge 3\text{–}4$ weeks.
  - Guard verification confirming `0` fabricated forecasts when `user_total_logs < 10`, `observed_logs < 3`, or `span_days < 7.0`.
- **Behavioral & Usability Evaluation (RQ3):**
  - Pre/post change in wardrobe utilization percentage (`worn_items / total_items * 100`) and dormant-item activation.
  - Pre-pilot vs. post-pilot survey shifts and post-pilot Likert scores from [`surveys/pilot_survey.md`](surveys/pilot_survey.md), plus logging adherence ($\ge 4$ logged days/week target).

---

## 6. Strict Separation of Synthetic vs. Real Pilot Data
1. Every synthetic entity carries `"is_synthetic": true` and stays strictly isolated inside `ml/synthetic_data/output/` (gitignored).
2. All pilot volunteer exports carry `"is_synthetic": false` and stay strictly isolated inside `research/exports/` (gitignored, no raw images, no PII).
3. Pilot evaluation scripts must assert `record.get("is_synthetic") is False` before computing any RQ1–RQ3 statistics.
