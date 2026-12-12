import os
import secrets
import unittest
import uuid
from collections.abc import Generator
from datetime import datetime, timedelta, timezone
from unittest.mock import AsyncMock, patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event, select
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.clothing_item import ClothingItem
from app.models.usage_prediction import UsagePrediction
from app.models.user import User
from app.models.wear_log import WearLog
from app.services.ml_integration import MLDependencyError, MLInferenceError


class UsagePredictionsApiTests(unittest.TestCase):
    """End-to-end tests for Usage Prediction generation, filtering, pagination, and security."""

    def setUp(self) -> None:
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        self._prev_ml_enabled = os.environ.get("ML_ENABLED")
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["ML_ENABLED"] = "true"
        get_settings.cache_clear()
        limiter.reset()

        self.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )

        @event.listens_for(self.engine, "connect")
        def _enable_sqlite_foreign_keys(dbapi_connection, _connection_record) -> None:
            cursor = dbapi_connection.cursor()
            cursor.execute("PRAGMA foreign_keys=ON")
            cursor.close()

        Base.metadata.create_all(bind=self.engine)
        self.SessionLocal = sessionmaker(
            bind=self.engine,
            autocommit=False,
            autoflush=False,
            expire_on_commit=False,
            class_=Session,
        )

        def override_get_db() -> Generator[Session, None, None]:
            db = self.SessionLocal()
            try:
                yield db
            finally:
                db.close()

        app.dependency_overrides[get_db] = override_get_db
        self.client = TestClient(app)

    def tearDown(self) -> None:
        self.client.close()
        app.dependency_overrides.clear()
        limiter.reset()
        Base.metadata.drop_all(bind=self.engine)
        self.engine.dispose()

        if self._prev_secret is None:
            os.environ.pop("JWT_SECRET_KEY", None)
        else:
            os.environ["JWT_SECRET_KEY"] = self._prev_secret

        if self._prev_ml_enabled is None:
            os.environ.pop("ML_ENABLED", None)
        else:
            os.environ["ML_ENABLED"] = self._prev_ml_enabled
        get_settings.cache_clear()

    def _register_and_login(self, email: str, full_name: str) -> dict[str, str]:
        reg = self.client.post(
            "/auth/register",
            json={
                "email": email,
                "full_name": full_name,
                "password": "StrongPassword!123",
            },
        )
        self.assertEqual(reg.status_code, 201)
        login = self.client.post(
            "/auth/login",
            json={"email": email, "password": "StrongPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        return {"Authorization": f"Bearer {login.json()['access_token']}"}

    def _create_item(
        self,
        headers: dict[str, str],
        *,
        name: str,
        category: str,
        color: str = "navy",
        purchase_price: str | None = "1500.00",
        is_archived: bool = False,
    ) -> dict:
        payload: dict[str, object] = {
            "name": name,
            "category": category,
            "color": color,
            "season": "all",
            "is_archived": is_archived,
        }
        if purchase_price is not None:
            payload["purchase_price"] = purchase_price
        res = self.client.post("/wardrobe/items", headers=headers, json=payload)
        self.assertEqual(res.status_code, 201)
        return res.json()

    def _log_wear(
        self,
        headers: dict[str, str],
        *,
        worn_at: datetime,
        clothing_item_id: str | None = None,
        outfit_id: str | None = None,
    ) -> dict:
        payload: dict[str, object] = {"worn_at": worn_at.isoformat()}
        if clothing_item_id is not None:
            payload["clothing_item_id"] = clothing_item_id
        if outfit_id is not None:
            payload["outfit_id"] = outfit_id
        res = self.client.post("/wear-logs", headers=headers, json=payload)
        self.assertEqual(res.status_code, 201)
        return res.json()

    def test_ml_disabled_errors_validation_and_insufficient_history(self) -> None:
        alice_headers = self._register_and_login("alice-pred-edge@example.com", "Alice")

        # 1. ML_ENABLED=false cleanly returns 503
        os.environ["ML_ENABLED"] = "false"
        get_settings.cache_clear()
        disabled_res = self.client.post("/usage-predictions", headers=alice_headers, json={})
        self.assertEqual(disabled_res.status_code, 503)

        # 2. ML_ENABLED=true with empty wardrobe returns insufficient_data
        os.environ["ML_ENABLED"] = "true"
        get_settings.cache_clear()
        empty_res = self.client.post("/usage-predictions", headers=alice_headers, json={})
        self.assertEqual(empty_res.status_code, 200)
        empty_body = empty_res.json()
        self.assertEqual(empty_body["status"], "insufficient_data")
        self.assertEqual(empty_body["forecasted_count"], 0)
        self.assertEqual(empty_body["predictions"], [])

        # 3. Cold-start items with zero/sparse logs trigger history guard without fake rows
        shirt = self._create_item(alice_headers, name="White Shirt", category="shirt")
        archived = self._create_item(
            alice_headers,
            name="Old Coat",
            category="jacket",
            is_archived=True,
        )
        sparse_res = self.client.post(
            "/usage-predictions",
            headers=alice_headers,
            json={"mode": "baseline"},
        )
        self.assertEqual(sparse_res.status_code, 200)
        sparse_body = sparse_res.json()
        self.assertEqual(sparse_body["status"], "insufficient_data")
        self.assertEqual(sparse_body["forecasted_count"], 0)
        self.assertEqual(sparse_body["not_enough_data_count"], 1)
        self.assertEqual(len(sparse_body["insufficient_data_items"]), 1)
        self.assertEqual(sparse_body["insufficient_data_items"][0]["clothing_item_id"], shirt["id"])
        self.assertEqual(sparse_body["insufficient_data_items"][0]["status"], "not_enough_data")

        with self.SessionLocal() as db:
            self.assertEqual(len(db.scalars(select(UsagePrediction)).all()), 0)

        # 4. Dependency, inference, and malformed-output errors return 503
        with patch(
            "app.api.routes.usage_predictions.predict_usage",
            new=AsyncMock(side_effect=MLDependencyError("missing ml service")),
        ):
            self.assertEqual(
                self.client.post("/usage-predictions", headers=alice_headers).status_code,
                503,
            )

        with patch(
            "app.api.routes.usage_predictions.predict_usage",
            new=AsyncMock(side_effect=MLInferenceError("boom")),
        ):
            self.assertEqual(
                self.client.post("/usage-predictions", headers=alice_headers).status_code,
                503,
            )

        with patch(
            "app.api.routes.usage_predictions.predict_usage",
            new=AsyncMock(
                return_value={
                    "mode": "ml",
                    "predictions": [
                        {
                            "clothing_item_id": shirt["id"],
                            "status": "ok",
                            "predicted_30d_wears": -5.0,
                        }
                    ],
                }
            ),
        ):
            self.assertEqual(
                self.client.post("/usage-predictions", headers=alice_headers).status_code,
                503,
            )

        # 5. Request validation edge cases (null mode, unknown mode, empty list, archived item)
        self.assertEqual(
            self.client.post(
                "/usage-predictions",
                headers=alice_headers,
                json={"mode": None},
            ).status_code,
            422,
        )
        self.assertEqual(
            self.client.post(
                "/usage-predictions",
                headers=alice_headers,
                json={"mode": "neural"},
            ).status_code,
            422,
        )
        self.assertEqual(
            self.client.post(
                "/usage-predictions",
                headers=alice_headers,
                json={"clothing_item_ids": []},
            ).status_code,
            422,
        )
        self.assertEqual(
            self.client.post(
                "/usage-predictions",
                headers=alice_headers,
                json={"clothing_item_ids": [archived["id"]]},
            ).status_code,
            422,
        )

    def test_generate_persist_list_filter_paginate_and_retrieve_predictions(self) -> None:
        alice_headers = self._register_and_login("alice-pred-flow@example.com", "Alice")

        shirt = self._create_item(
            alice_headers,
            name="Oxford Shirt",
            category="shirt",
            purchase_price="1200.00",
        )
        jeans = self._create_item(
            alice_headers,
            name="Selvedge Jeans",
            category="jeans",
            purchase_price="2800.00",
        )
        blazer = self._create_item(
            alice_headers,
            name="Wool Blazer",
            category="jacket",
            purchase_price="4500.00",
        )

        # Create an outfit pairing shirt + jeans so outfit wear logs expand across both items
        outfit_res = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={
                "name": "Daily Smart Casual",
                "occasion": "casual",
                "items": [
                    {"clothing_item_id": shirt["id"], "role": "top", "sort_order": 0},
                    {"clothing_item_id": jeans["id"], "role": "bottom", "sort_order": 1},
                ],
            },
        )
        self.assertEqual(outfit_res.status_code, 201)
        outfit_id = outfit_res.json()["id"]

        base_dt = datetime.now(timezone.utc) - timedelta(days=30)
        # 10 outfit wear logs spaced 2 days apart -> >= 10 user logs and >= 7d span
        for idx in range(10):
            self._log_wear(
                alice_headers,
                outfit_id=outfit_id,
                worn_at=base_dt + timedelta(days=idx * 2),
            )
        # Plus 1 single wear for blazer -> intentionally remains under item min_logs=3 guard
        self._log_wear(
            alice_headers,
            clothing_item_id=blazer["id"],
            worn_at=base_dt + timedelta(days=5),
        )

        # Generate baseline predictions across the wardrobe (real pure-Python baseline predictor)
        cutoff_baseline = datetime.now(timezone.utc) - timedelta(minutes=5)
        gen_base = self.client.post(
            "/usage-predictions",
            headers=alice_headers,
            json={"mode": "baseline", "cutoff_time": cutoff_baseline.isoformat()},
        )
        self.assertEqual(gen_base.status_code, 200)
        base_body = gen_base.json()
        self.assertEqual(base_body["status"], "ok")
        self.assertEqual(base_body["mode"], "baseline")
        self.assertEqual(base_body["model_source"], "baseline_rate")
        self.assertEqual(base_body["forecasted_count"], 2)
        self.assertEqual(base_body["not_enough_data_count"], 1)
        self.assertEqual(base_body["insufficient_data_items"][0]["clothing_item_id"], blazer["id"])

        for pred in base_body["predictions"]:
            self.assertEqual(pred["prediction_horizon_days"], 30)
            self.assertGreaterEqual(pred["predicted_wears"], 0.0)
            self.assertIsNotNone(pred["predicted_cost_per_wear"])
            self.assertIn(pred["utilization_tier"], {"underused", "balanced", "frequent"})
            self.assertIsNotNone(pred["clothing_item"])
            self.assertEqual(pred["factors"]["mode"], "baseline")

        # Verify persisted rows in DB
        with self.SessionLocal() as db:
            rows = list(db.scalars(select(UsagePrediction)).all())
            self.assertEqual(len(rows), 2)

        # Generate ML prediction targeted strictly to shirt via real ML predictor (or bootstrap)
        cutoff_ml = datetime.now(timezone.utc)
        gen_ml = self.client.post(
            "/usage-predictions",
            headers=alice_headers,
            json={
                "mode": "ml",
                "clothing_item_ids": [shirt["id"]],
                "cutoff_time": cutoff_ml.isoformat(),
            },
        )
        self.assertEqual(gen_ml.status_code, 200)
        ml_body = gen_ml.json()
        self.assertEqual(ml_body["status"], "ok")
        self.assertEqual(ml_body["mode"], "ml")
        self.assertEqual(ml_body["forecasted_count"], 1)
        self.assertEqual(ml_body["not_enough_data_count"], 0)
        ml_pred_id = ml_body["predictions"][0]["id"]
        self.assertEqual(ml_body["predictions"][0]["clothing_item_id"], shirt["id"])
        self.assertEqual(ml_body["predictions"][0]["factors"]["mode"], "ml")

        # List all predictions (should now be 3: 2 baseline + 1 ml)
        all_res = self.client.get("/usage-predictions", headers=alice_headers)
        self.assertEqual(all_res.status_code, 200)
        self.assertEqual(all_res.json()["total"], 3)
        self.assertEqual(len(all_res.json()["items"]), 3)

        # Pagination check
        page1 = self.client.get("/usage-predictions?skip=0&limit=2", headers=alice_headers)
        page2 = self.client.get("/usage-predictions?skip=2&limit=2", headers=alice_headers)
        self.assertEqual(page1.status_code, 200)
        self.assertEqual(page2.status_code, 200)
        self.assertEqual(page1.json()["total"], 3)
        self.assertEqual(len(page1.json()["items"]), 2)
        self.assertEqual(len(page2.json()["items"]), 1)

        # Filters: clothing_item_id, mode, utilization_tier, min_confidence, latest_only
        shirt_res = self.client.get(
            f"/usage-predictions?clothing_item_id={shirt['id']}",
            headers=alice_headers,
        )
        self.assertEqual(shirt_res.status_code, 200)
        self.assertEqual(shirt_res.json()["total"], 2)

        ml_only = self.client.get("/usage-predictions?mode=ml", headers=alice_headers)
        self.assertEqual(ml_only.status_code, 200)
        self.assertEqual(ml_only.json()["total"], 1)
        self.assertEqual(ml_only.json()["items"][0]["id"], ml_pred_id)

        latest_all = self.client.get("/usage-predictions?latest_only=true", headers=alice_headers)
        self.assertEqual(latest_all.status_code, 200)
        self.assertEqual(latest_all.json()["total"], 2)
        latest_modes = {item["clothing_item_id"]: item["factors"]["mode"] for item in latest_all.json()["items"]}
        self.assertEqual(latest_modes[shirt["id"]], "ml")
        self.assertEqual(latest_modes[jeans["id"]], "baseline")

        # latest_only + mode=baseline should still return shirt's latest baseline prediction
        latest_baseline = self.client.get(
            "/usage-predictions?mode=baseline&latest_only=true",
            headers=alice_headers,
        )
        self.assertEqual(latest_baseline.status_code, 200)
        self.assertEqual(latest_baseline.json()["total"], 2)

        tier = ml_body["predictions"][0]["utilization_tier"]
        tier_res = self.client.get(
            f"/usage-predictions?utilization_tier={tier}&min_confidence=0.1",
            headers=alice_headers,
        )
        self.assertEqual(tier_res.status_code, 200)
        self.assertGreaterEqual(tier_res.json()["total"], 1)

        # Invalid filter yields 422
        self.assertEqual(
            self.client.get(
                "/usage-predictions?utilization_tier=invalid_tier",
                headers=alice_headers,
            ).status_code,
            422,
        )

        # Retrieve single prediction
        detail_res = self.client.get(f"/usage-predictions/{ml_pred_id}", headers=alice_headers)
        self.assertEqual(detail_res.status_code, 200)
        self.assertEqual(detail_res.json()["id"], ml_pred_id)
        self.assertEqual(detail_res.json()["clothing_item"]["name"], "Oxford Shirt")

    def test_cross_user_isolation_and_auth_guards(self) -> None:
        alice_headers = self._register_and_login("alice-pred-sec@example.com", "Alice")
        bob_headers = self._register_and_login("bob-pred-sec@example.com", "Bob")

        alice_shirt = self._create_item(alice_headers, name="Alice Tee", category="T-shirt")
        bob_shirt = self._create_item(bob_headers, name="Bob Tee", category="T-shirt")
        random_id = str(uuid.uuid4())

        # Unauthenticated requests blocked with 401
        self.assertEqual(self.client.post("/usage-predictions", json={}).status_code, 401)
        self.assertEqual(self.client.get("/usage-predictions").status_code, 401)
        self.assertEqual(self.client.get(f"/usage-predictions/{random_id}").status_code, 401)

        # Bob cannot request prediction for Alice's clothing item
        self.assertEqual(
            self.client.post(
                "/usage-predictions",
                headers=bob_headers,
                json={"clothing_item_ids": [alice_shirt["id"]]},
            ).status_code,
            404,
        )

        # Persist prediction for Alice using mocked ML payload containing BOTH Alice's and Bob's item IDs;
        # backend ownership filter must ignore Bob's foreign item ID completely.
        with patch(
            "app.api.routes.usage_predictions.predict_usage",
            new=AsyncMock(
                return_value={
                    "user_id": "alice",
                    "mode": "ml",
                    "model_source": "mock_rf",
                    "cutoff_time": datetime.now(timezone.utc).isoformat(),
                    "user_total_logs": 12,
                    "user_span_days": 20.0,
                    "predictions": [
                        {
                            "clothing_item_id": alice_shirt["id"],
                            "status": "ok",
                            "predicted_30d_wears": 4.75,
                            "cpw_inr": 150.0,
                            "utilization_tier": "frequent",
                            "confidence_score": 0.85,
                            "observed_logs": 6,
                            "log_span_days": 14.0,
                        },
                        {
                            "clothing_item_id": bob_shirt["id"],
                            "status": "ok",
                            "predicted_30d_wears": 9.99,
                            "cpw_inr": 99.0,
                            "utilization_tier": "frequent",
                            "confidence_score": 0.9,
                            "observed_logs": 8,
                            "log_span_days": 14.0,
                        },
                    ],
                }
            ),
        ):
            gen_res = self.client.post("/usage-predictions", headers=alice_headers, json={})

        self.assertEqual(gen_res.status_code, 200)
        body = gen_res.json()
        self.assertEqual(body["forecasted_count"], 1)
        self.assertEqual(len(body["predictions"]), 1)
        alice_pred_id = body["predictions"][0]["id"]
        self.assertEqual(body["predictions"][0]["clothing_item_id"], alice_shirt["id"])

        # Bob sees empty prediction list and receives 404 for Alice's prediction ID
        bob_list = self.client.get("/usage-predictions", headers=bob_headers)
        self.assertEqual(bob_list.status_code, 200)
        self.assertEqual(bob_list.json()["total"], 0)
        self.assertEqual(bob_list.json()["items"], [])

        self.assertEqual(
            self.client.get(f"/usage-predictions/{alice_pred_id}", headers=bob_headers).status_code,
            404,
        )

    def test_ml_missing_bootstrap_dataset_falls_back_to_baseline(self) -> None:
        alice_headers = self._register_and_login("alice-pred-fallback@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="Linen Shirt", category="shirt")
        jeans = self._create_item(alice_headers, name="Chinos", category="jeans")

        outfit_res = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={
                "name": "Casual Pair",
                "items": [
                    {"clothing_item_id": shirt["id"], "role": "top", "sort_order": 0},
                    {"clothing_item_id": jeans["id"], "role": "bottom", "sort_order": 1},
                ],
            },
        )
        self.assertEqual(outfit_res.status_code, 201)
        outfit_id = outfit_res.json()["id"]

        # 6 outfit logs over 12 days (< 28 days history -> ml mode tries bootstrap dataset -> FileNotFoundError if absent)
        base_dt = datetime.now(timezone.utc) - timedelta(days=12)
        for idx in range(6):
            self._log_wear(
                alice_headers,
                outfit_id=outfit_id,
                worn_at=base_dt + timedelta(days=idx * 2),
            )

        from app.services.ml_integration import _ensure_repo_root_on_path

        _ensure_repo_root_on_path()
        import ml.service as ml_service_mod

        ml_service_mod._get_bootstrap_ml_model.cache_clear()
        with (
            patch(
                "ml.service.load_all_synthetic_users",
                side_effect=FileNotFoundError("Synthetic dataset not found"),
            ),
            self.assertLogs("app.api.routes.usage_predictions", level="WARNING") as log_ctx,
        ):
            gen_res = self.client.post(
                "/usage-predictions",
                headers=alice_headers,
                json={"mode": "ml"},
            )

        self.assertEqual(gen_res.status_code, 200)
        body = gen_res.json()
        self.assertEqual(body["status"], "ok")
        self.assertEqual(body["mode"], "baseline")
        self.assertEqual(body["model_source"], "baseline_rate")
        self.assertEqual(body["forecasted_count"], 2)
        self.assertIn("baseline fallback", body["detail"])
        for pred in body["predictions"]:
            self.assertTrue(pred["factors"]["fallback_applied"])
            self.assertEqual(pred["factors"]["requested_mode"], "ml")
            self.assertEqual(pred["factors"]["mode"], "baseline")
        self.assertTrue(any("bootstrap dataset unavailable" in msg for msg in log_ctx.output))

    def test_delete_usage_prediction_ownership_and_integrity(self) -> None:
        alice_headers = self._register_and_login("alice-pred-del@example.com", "Alice")
        bob_headers = self._register_and_login("bob-pred-del@example.com", "Bob")

        shirt = self._create_item(alice_headers, name="Daily Tee", category="T-shirt")
        jeans = self._create_item(alice_headers, name="Work Jeans", category="jeans")
        base_dt = datetime.now(timezone.utc) - timedelta(days=5)
        self._log_wear(alice_headers, clothing_item_id=shirt["id"], worn_at=base_dt)

        with patch(
            "app.api.routes.usage_predictions.predict_usage",
            new=AsyncMock(
                return_value={
                    "user_id": "alice",
                    "mode": "baseline",
                    "model_source": "baseline_rate",
                    "cutoff_time": datetime.now(timezone.utc).isoformat(),
                    "user_total_logs": 1,
                    "user_span_days": 5.0,
                    "predictions": [
                        {
                            "clothing_item_id": shirt["id"],
                            "status": "ok",
                            "predicted_30d_wears": 3.5,
                            "cpw_inr": 200.0,
                            "utilization_tier": "balanced",
                            "confidence_score": 0.72,
                            "observed_logs": 1,
                            "log_span_days": 5.0,
                        },
                        {
                            "clothing_item_id": jeans["id"],
                            "status": "ok",
                            "predicted_30d_wears": 2.0,
                            "cpw_inr": 350.0,
                            "utilization_tier": "balanced",
                            "confidence_score": 0.65,
                            "observed_logs": 1,
                            "log_span_days": 5.0,
                        },
                    ],
                }
            ),
        ):
            gen_res = self.client.post(
                "/usage-predictions",
                headers=alice_headers,
                json={"mode": "baseline"},
            )
        self.assertEqual(gen_res.status_code, 200)
        pred_1_id = gen_res.json()["predictions"][0]["id"]
        pred_2_id = gen_res.json()["predictions"][1]["id"]

        # OpenAPI schema includes DELETE /usage-predictions/{prediction_id}
        openapi_paths = self.client.get("/openapi.json").json()["paths"]
        self.assertIn("/usage-predictions/{prediction_id}", openapi_paths)
        self.assertIn("delete", openapi_paths["/usage-predictions/{prediction_id}"])

        # Unauthenticated, foreign, and missing deletes rejected
        self.assertEqual(self.client.delete(f"/usage-predictions/{pred_1_id}").status_code, 401)
        self.assertEqual(
            self.client.delete(
                f"/usage-predictions/{pred_1_id}",
                headers=bob_headers,
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(
                f"/usage-predictions/{uuid.uuid4()}",
                headers=alice_headers,
            ).status_code,
            404,
        )

        # Delete Alice's first prediction -> 204 with empty body
        del_res = self.client.delete(f"/usage-predictions/{pred_1_id}", headers=alice_headers)
        self.assertEqual(del_res.status_code, 204)
        self.assertEqual(del_res.content, b"")
        self.assertEqual(
            self.client.get(f"/usage-predictions/{pred_1_id}", headers=alice_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/usage-predictions/{pred_1_id}", headers=alice_headers).status_code,
            404,
        )

        # Sibling prediction, referenced clothing item, and wear log remain untouched
        list_res = self.client.get("/usage-predictions", headers=alice_headers)
        self.assertEqual(list_res.status_code, 200)
        self.assertEqual(list_res.json()["total"], 1)
        self.assertEqual(list_res.json()["items"][0]["id"], pred_2_id)

        with self.SessionLocal() as db:
            self.assertIsNone(db.get(UsagePrediction, uuid.UUID(pred_1_id)))
            self.assertIsNotNone(db.get(UsagePrediction, uuid.UUID(pred_2_id)))
            shirt_row = db.get(ClothingItem, uuid.UUID(shirt["id"]))
            assert shirt_row is not None
            self.assertEqual(shirt_row.wear_count, 1)
            self.assertEqual(
                len(
                    db.scalars(
                        select(WearLog).where(WearLog.clothing_item_id == shirt_row.id)
                    ).all()
                ),
                1,
            )

        # Inactive user rejected with 403
        with self.SessionLocal() as db:
            pred_row = db.get(UsagePrediction, uuid.UUID(pred_2_id))
            assert pred_row is not None
            owner = db.get(User, pred_row.user_id)
            assert owner is not None
            owner.is_active = False
            db.commit()
        self.assertEqual(
            self.client.delete(
                f"/usage-predictions/{pred_2_id}",
                headers=alice_headers,
            ).status_code,
            403,
        )
