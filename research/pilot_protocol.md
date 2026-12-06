# ReWear AI — Pilot Study Protocol (4–6 Weeks, $N = 30\text{–}50$)

## 1. Study Objectives
This protocol governs the consent-based longitudinal pilot study evaluating ReWear AI's outfit recommendation engine, usage/cost-per-wear forecasting, pre-purchase evaluation, and wardrobe utilization analytics under real-world daily use. It directly supports empirical validation of **RQ1–RQ4** and **H1–H4** defined in [`research_questions.md`](research_questions.md).

---

## 2. Participant Cohort & Recruitment
- **Target Sample Size:** **30 to 50 adult volunteers** (targeting $\ge 30$ completers after an expected ~15–20% attrition buffer).
- **Eligibility (Inclusion Criteria):**
  - Age $\ge 18$ years.
  - Owns and regularly uses an Android or iOS smartphone capable of running the ReWear AI pilot build.
  - Willing to digitize an initial personal wardrobe (recommended minimum: 15 frequently worn or representative items across at least 3 categories) and log daily outfits/garments over 4–6 weeks.
  - Provides explicit written/electronic informed consent prior to data collection.
- **Exclusion Criteria:**
  - Members of the core ReWear AI development/research team (to prevent experimenter bias in acceptance and usability metrics).
  - Participants unwilling to consent to de-identified wear-log and interaction telemetry.
- **Stratification Goal:** Aim for balanced representation across wardrobe sizes (small $< 30$ items, medium $30\text{–}70$, large $> 70$), climates/work contexts, and gender/style preferences.

---

## 3. Informed Consent, Privacy & Ethics
1. **Explicit Informed Consent:** Before onboarding, participants review a plain-language consent form covering study duration (4–6 weeks), data collected (garment metadata, wear logs, recommendation interactions, survey responses), anonymization procedures, and right to withdraw.
2. **Data Minimization & Image Handling:**
   - Garment photographs remain scoped to the participant's private account/storage and are **never** exported into `research/exports/`.
   - Research exports contain only pseudonymous participant IDs (`P01`–`P50`) and structured non-identifying attributes (category, subcategory, color, season, price band/value, timestamps, weather/occasion tags, and model scores).
3. **Voluntary Participation & Withdrawal:** Participants may pause logging or withdraw at any time without penalty. Upon withdrawal request, their records are deleted from active study exports and excluded from downstream analysis (or retained only up to withdrawal if explicitly permitted by the participant).
4. **No Deception / No Dark Patterns:** Recommendations and purchase checks display transparent rationales (`rationale`, `compatibility_score`, `redundancy_score`) without coercive nudges.

---

## 4. Study Timeline (4–6 Week Longitudinal Design)

| Phase | Timing | Activities & System Configuration | Data Collected |
|---|---|---|---|
| **Phase 0: Onboarding & Baseline Survey** | Week 0 (Days 1–3) | Informed consent; app installation; initial wardrobe upload ($\ge 15$ items); baseline questionnaire on shopping habits, perceived wardrobe utilization, and demographic/climate context. | Consent timestamp, initial `ClothingItem` catalog, Baseline Survey (`research/surveys/`). |
| **Phase 1: Baseline Observation** | Weeks 1–2 (14 days) | Participants log daily outfits/items (`WearLog`) via mobile reminders. Proactive AI outfit recommendations and usage predictions are held at baseline/passive analytics mode to capture natural wearing baseline and establish wear history. | Baseline `WearLog` stream, logging adherence, natural wardrobe utilization baseline. |
| **Phase 2: Active ML Intervention** | Weeks 3–5 (21 days) | Full ML features enabled: daily context-aware `Recommendation` cards, 30-day `UsagePrediction` / CPW insights, and `PurchaseCheck` evaluations (including structured candidate-item prompts if participants evaluate prospective purchases). | Recommendation impressions & accept/dismiss actions, wear logs, `UsagePrediction` snapshots, `PurchaseCheck` logs & decisions. |
| **Phase 3: Optional Extension & Exit Evaluation** | Week 6 (up to Day 42) | Optional 1-week stabilization/follow-up for late onboarders; **Exit Survey** (SUS usability, perceived helpfulness, logging friction, purchase-decision reflection) and optional 15-minute semi-structured interviews ($n = 8\text{–}12$). | Exit Survey, qualitative interview notes (de-identified), final data freeze. |

> **Flexibility Note:** Minimum valid participation for longitudinal analysis is **4 weeks** (Weeks 1–4); participants completing the full **6 weeks** provide extended backtesting windows for RQ2 usage-prediction calibration.

---

## 5. Strict Separation of Synthetic vs. Real Data
Mixing synthetic test records with volunteer observations invalidates empirical claims and violates research integrity. ReWear AI enforces **four hard boundaries** between synthetic and real pilot data:

1. **Explicit Schema Provenance Flag (`is_synthetic`):**
   - Every synthetic user, clothing item, outfit, and wear log generated by `ml/synthetic_data/generate_synthetic_data.py` **must** carry `"is_synthetic": true` and a `synthetic_profile` tag.
   - Real pilot records exported from volunteer sessions **must** originate from consented pilot cohort accounts and carry `"is_synthetic": false` alongside a pseudonymous `cohort_id` (e.g., `pilot_2026_v1`).
2. **Filesystem & Git Isolation:**
   - Synthetic outputs reside exclusively in `ml/synthetic_data/output/` (gitignored).
   - De-identified pilot study exports reside exclusively in `research/exports/` (gitignored, encrypted at rest on authorized researcher machines, never committed to Git).
   - Survey instruments/templates live in `research/surveys/`; manuscripts and aggregated non-identifying tables live in `research/paper/`.
3. **Database & Account Isolation:**
   - Synthetic seed data must **never** be loaded into the production/pilot PostgreSQL database used by human volunteers. Synthetic runs are restricted to local/CI SQLite or isolated dev instances.
4. **Pipeline Guardrails in `ml/evaluation/`:**
   - All evaluation runners computing RQ1–RQ4 metrics **must** assert `record.get("is_synthetic") is False` (raising a `ValueError` immediately if any synthetic record is detected in a pilot evaluation dataset).
   - Synthetic datasets may **only** be used for:
     - Unit and integration tests of recommender/predictor logic
     - Schema compatibility checks against backend models
     - Edge-case verification (e.g., active-user vs. sparse-history cold-start behavior)

---

## 6. Data Management, Exports & Reproducibility
- **Export Format:** De-identified JSON/CSV/Parquet snapshots stored under `research/exports/` (ignored by `.gitignore`).
- **Minimum Adherence Threshold for Per-Protocol Analysis:**
  - Participants logging wear events on $\ge 4$ days/week during Phase 1 and Phase 2 are included in per-protocol analyses; all consented participants meeting minimum onboarding criteria are reported in an intention-to-treat sensitivity analysis to quantify attrition bias.
- **Adverse Event / Technical Issue Tracking:** Bugs causing missed notifications or broken logging flows are logged with timestamps so affected days can be flagged in sensitivity analyses.
