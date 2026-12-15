import os
import secrets
import unittest
import uuid
from collections.abc import Generator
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
from app.models.outfit import Outfit
from app.models.outfit_item import OutfitItem
from app.models.recommendation import Recommendation
from app.models.user import User
from app.services.ml_integration import MLDependencyError, MLInferenceError


class RecommendationsApiTests(unittest.TestCase):
    """End-to-end tests for Outfit Recommendation generation, management, and saving."""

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
        season: str = "spring",
    ) -> dict:
        res = self.client.post(
            "/wardrobe/items",
            headers=headers,
            json={"name": name, "category": category, "color": color, "season": season},
        )
        self.assertEqual(res.status_code, 201)
        return res.json()

    def test_ml_disabled_errors_and_insufficient_wardrobe_data(self) -> None:
        alice_headers = self._register_and_login("alice-rec-edge@example.com", "Alice")

        # 1. ML_ENABLED=false returns 503 cleanly
        os.environ["ML_ENABLED"] = "false"
        get_settings.cache_clear()
        disabled_res = self.client.post(
            "/recommendations/outfits",
            headers=alice_headers,
            json={"occasion": "casual"},
        )
        self.assertEqual(disabled_res.status_code, 503)

        # 2. ML_ENABLED=true with empty closet returns graceful insufficient_data
        os.environ["ML_ENABLED"] = "true"
        get_settings.cache_clear()
        empty_res = self.client.post(
            "/recommendations/outfits",
            headers=alice_headers,
            json={"occasion": "casual"},
        )
        self.assertEqual(empty_res.status_code, 200)
        self.assertEqual(empty_res.json()["status"], "insufficient_data")
        self.assertEqual(empty_res.json()["generated_count"], 0)
        self.assertEqual(empty_res.json()["recommendations"], [])

        # 3. Single incompatible item (e.g., 1 accessory) returns insufficient_data
        self._create_item(alice_headers, name="Leather Belt", category="accessories", color="brown")
        sparse_res = self.client.post(
            "/recommendations/outfits",
            headers=alice_headers,
            json={"occasion": "work"},
        )
        self.assertEqual(sparse_res.status_code, 200)
        self.assertEqual(sparse_res.json()["status"], "insufficient_data")
        self.assertEqual(sparse_res.json()["generated_count"], 0)

        # 4. Dependency / inference exceptions map to 503 safely
        with patch(
            "app.api.routes.recommendations.recommend_outfits",
            new=AsyncMock(side_effect=MLDependencyError("missing module")),
        ):
            self.assertEqual(
                self.client.post("/recommendations/outfits", headers=alice_headers).status_code,
                503,
            )

        with patch(
            "app.api.routes.recommendations.recommend_outfits",
            new=AsyncMock(side_effect=MLInferenceError("bad weights")),
        ):
            self.assertEqual(
                self.client.post("/recommendations/outfits", headers=alice_headers).status_code,
                503,
            )

    def test_generate_list_get_accept_dismiss_and_save_outfit_flow(self) -> None:
        alice_headers = self._register_and_login("alice-rec@example.com", "Alice")
        self.assertEqual(
            self.client.patch(
                "/auth/me",
                headers=alice_headers,
                json={"style_preferences": {"styles": ["minimal"]}, "climate_zone": "temperate"},
            ).status_code,
            200,
        )

        shirt = self._create_item(alice_headers, name="White Linen Shirt", category="tops", color="white")
        chinos = self._create_item(alice_headers, name="Navy Chinos", category="bottoms", color="navy")
        jeans = self._create_item(alice_headers, name="Black Jeans", category="bottoms", color="black")
        blazer = self._create_item(alice_headers, name="Camel Blazer", category="outerwear", color="tan")

        # Generate top-2 work outfit recommendations
        gen_res = self.client.post(
            "/recommendations/outfits",
            headers=alice_headers,
            json={
                "occasion": "work",
                "season": "spring",
                "weather_condition": "mild",
                "temperature_c": 18.0,
                "top_k": 2,
            },
        )
        self.assertEqual(gen_res.status_code, 200)
        gen_data = gen_res.json()
        self.assertEqual(gen_data["status"], "ok")
        self.assertEqual(gen_data["generated_count"], 2)
        self.assertEqual(len(gen_data["recommendations"]), 2)

        first_rec = gen_data["recommendations"][0]
        second_rec = gen_data["recommendations"][1]
        self.assertEqual(first_rec["status"], "pending")
        self.assertEqual(first_rec["recommendation_type"], "outfit")
        self.assertIsNotNone(first_rec["confidence_score"])
        self.assertGreaterEqual(len(first_rec["items"]), 2)
        owned_set = {shirt["id"], chinos["id"], jeans["id"], blazer["id"]}
        self.assertTrue(set(first_rec["suggested_item_ids"]).issubset(owned_set))

        # List with pagination & filters
        list_all = self.client.get("/recommendations?skip=0&limit=1", headers=alice_headers)
        self.assertEqual(list_all.status_code, 200)
        self.assertEqual(list_all.json()["total"], 2)
        self.assertEqual(len(list_all.json()["items"]), 1)

        # Accept first, dismiss second
        accept_res = self.client.patch(
            f"/recommendations/{first_rec['id']}",
            headers=alice_headers,
            json={"status": "accepted"},
        )
        self.assertEqual(accept_res.status_code, 200)
        self.assertEqual(accept_res.json()["status"], "accepted")

        dismiss_res = self.client.patch(
            f"/recommendations/{second_rec['id']}",
            headers=alice_headers,
            json={"status": "dismissed"},
        )
        self.assertEqual(dismiss_res.status_code, 200)
        self.assertEqual(dismiss_res.json()["status"], "dismissed")

        # Invalid decision statuses or explicit null -> 422
        for bad_patch in ({"status": None}, {"status": "unknown"}, {"status": "saved"}):
            self.assertEqual(
                self.client.patch(
                    f"/recommendations/{first_rec['id']}",
                    headers=alice_headers,
                    json=bad_patch,
                ).status_code,
                422,
            )

        # Filter by status
        accepted_list = self.client.get(
            "/recommendations?status=accepted&recommendation_type=outfit",
            headers=alice_headers,
        )
        self.assertEqual(accepted_list.status_code, 200)
        self.assertEqual(accepted_list.json()["total"], 1)
        self.assertEqual(accepted_list.json()["items"][0]["id"], first_rec["id"])

        # Retrieve single recommendation
        single_res = self.client.get(f"/recommendations/{first_rec['id']}", headers=alice_headers)
        self.assertEqual(single_res.status_code, 200)
        self.assertEqual(single_res.json()["id"], first_rec["id"])

        # Save recommendation as an Outfit
        save_res = self.client.post(
            f"/recommendations/{first_rec['id']}/save-outfit",
            headers=alice_headers,
            json={"name": "Saved Spring Work Outfit", "is_favorite": True},
        )
        self.assertEqual(save_res.status_code, 201)
        saved_outfit = save_res.json()
        self.assertEqual(saved_outfit["name"], "Saved Spring Work Outfit")
        self.assertTrue(saved_outfit["is_favorite"])
        self.assertEqual(saved_outfit["occasion"], "work")
        self.assertEqual(
            [entry["clothing_item_id"] for entry in saved_outfit["items"]],
            first_rec["suggested_item_ids"],
        )

        # Recommendation now links to outfit_id and has status="saved"
        updated_rec = self.client.get(
            f"/recommendations/{first_rec['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(updated_rec["outfit_id"], saved_outfit["id"])
        self.assertEqual(updated_rec["status"], "saved")

        # Duplicate save while outfit exists -> 409 Conflict
        dup_save = self.client.post(
            f"/recommendations/{first_rec['id']}/save-outfit",
            headers=alice_headers,
        )
        self.assertEqual(dup_save.status_code, 409)

        # Deleting the saved outfit sets recommendation.outfit_id to NULL and resets stale 'saved' status
        self.assertEqual(
            self.client.delete(f"/outfits/{saved_outfit['id']}", headers=alice_headers).status_code,
            204,
        )
        after_outfit_del = self.client.get(
            f"/recommendations/{first_rec['id']}",
            headers=alice_headers,
        ).json()
        self.assertIsNone(after_outfit_del["outfit_id"])
        self.assertEqual(after_outfit_del["status"], "accepted")
        saved_filter = self.client.get("/recommendations?status=saved", headers=alice_headers)
        self.assertEqual(saved_filter.status_code, 200)
        self.assertEqual(saved_filter.json()["total"], 0)

    def test_cross_user_isolation_item_deletion_and_auth_guards(self) -> None:
        alice_headers = self._register_and_login("alice-iso@example.com", "Alice")
        bob_headers = self._register_and_login("bob-iso@example.com", "Bob")

        shirt = self._create_item(alice_headers, name="Alice Tee", category="tops", color="white")
        jeans = self._create_item(alice_headers, name="Alice Jeans", category="bottoms", color="blue")
        bob_item = self._create_item(bob_headers, name="Bob Jacket", category="outerwear", color="black")

        # Unauthenticated rejection -> 401 on all 5 routes
        fake_id = "00000000-0000-0000-0000-000000000001"
        self.assertEqual(self.client.post("/recommendations/outfits").status_code, 401)
        self.assertEqual(self.client.get("/recommendations").status_code, 401)
        self.assertEqual(self.client.get(f"/recommendations/{fake_id}").status_code, 401)
        self.assertEqual(
            self.client.patch(f"/recommendations/{fake_id}", json={"status": "accepted"}).status_code,
            401,
        )
        self.assertEqual(self.client.post(f"/recommendations/{fake_id}/save-outfit").status_code, 401)

        # Even if ML output contained Bob's item ID, backend strips non-owned IDs cleanly
        injected_candidates = [
            {
                "candidate_id": "cand-tampered",
                "outfit_type": "multi_piece",
                "item_ids": [shirt["id"], jeans["id"], bob_item["id"]],
                "roles": {"top": {"id": shirt["id"]}, "bottom": {"id": jeans["id"]}},
                "score": 0.92,
                "breakdown": {"C": 0.9},
                "weights": {"C": 1.0},
                "rank": 1,
            }
        ]
        with patch(
            "app.api.routes.recommendations.recommend_outfits",
            new=AsyncMock(return_value=injected_candidates),
        ):
            gen_res = self.client.post("/recommendations/outfits", headers=alice_headers)
        self.assertEqual(gen_res.status_code, 200)
        rec = gen_res.json()["recommendations"][0]
        self.assertEqual(rec["suggested_item_ids"], [shirt["id"], jeans["id"]])
        self.assertNotIn(bob_item["id"], [it["id"] for it in rec["items"]])

        # Bob cannot view, accept/dismiss, or save Alice's recommendation -> 404
        self.assertEqual(
            self.client.get(f"/recommendations/{rec['id']}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.patch(
                f"/recommendations/{rec['id']}",
                headers=bob_headers,
                json={"status": "accepted"},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.post(
                f"/recommendations/{rec['id']}/save-outfit",
                headers=bob_headers,
            ).status_code,
            404,
        )
        self.assertEqual(self.client.get("/recommendations", headers=bob_headers).json()["total"], 0)

        # Whitespace-only name in save-outfit rejected with 422
        self.assertEqual(
            self.client.post(
                f"/recommendations/{rec['id']}/save-outfit",
                headers=alice_headers,
                json={"name": "   "},
            ).status_code,
            422,
        )

        # If Alice deletes one suggested item before saving, save-outfit rejects with 404 & leaves 0 Outfits
        self.assertEqual(
            self.client.delete(f"/wardrobe/items/{jeans['id']}", headers=alice_headers).status_code,
            204,
        )
        missing_save = self.client.post(
            f"/recommendations/{rec['id']}/save-outfit",
            headers=alice_headers,
        )
        self.assertEqual(missing_save.status_code, 404)
        with self.SessionLocal() as db:
            self.assertEqual(db.scalars(select(Outfit)).all(), [])

        # Verify OpenAPI schema registers all recommendation endpoints
        openapi_paths = self.client.get("/openapi.json").json()["paths"]
        self.assertIn("/recommendations/outfits", openapi_paths)
        self.assertIn("/recommendations", openapi_paths)
        self.assertIn("/recommendations/{recommendation_id}", openapi_paths)
        self.assertIn("delete", openapi_paths["/recommendations/{recommendation_id}"])
        self.assertIn("/recommendations/{recommendation_id}/save-outfit", openapi_paths)

    def test_delete_recommendation_ownership_cascade_and_integrity(self) -> None:
        alice_headers = self._register_and_login("alice-rec-del@example.com", "Alice")
        bob_headers = self._register_and_login("bob-rec-del@example.com", "Bob")

        shirt = self._create_item(alice_headers, name="White Tee", category="T-shirt")
        jeans = self._create_item(alice_headers, name="Blue Jeans", category="jeans")

        candidates = [
            {
                "candidate_id": "cand-del-1",
                "outfit_type": "two_piece",
                "item_ids": [shirt["id"], jeans["id"]],
                "roles": {"top": {"id": shirt["id"]}, "bottom": {"id": jeans["id"]}},
                "score": 0.9,
                "breakdown": {"C": 0.9},
                "weights": {"C": 1.0},
                "rank": 1,
            },
            {
                "candidate_id": "cand-del-2",
                "outfit_type": "two_piece",
                "item_ids": [shirt["id"], jeans["id"]],
                "roles": {"top": {"id": shirt["id"]}, "bottom": {"id": jeans["id"]}},
                "score": 0.85,
                "breakdown": {"C": 0.85},
                "weights": {"C": 1.0},
                "rank": 2,
            },
        ]
        with patch(
            "app.api.routes.recommendations.recommend_outfits",
            new=AsyncMock(return_value=candidates),
        ):
            gen_res = self.client.post("/recommendations/outfits", headers=alice_headers)
        self.assertEqual(gen_res.status_code, 200)
        rec_saved_id = gen_res.json()["recommendations"][0]["id"]
        rec_pending_id = gen_res.json()["recommendations"][1]["id"]

        # Materialize the first recommendation into a saved Outfit
        save_res = self.client.post(
            f"/recommendations/{rec_saved_id}/save-outfit",
            headers=alice_headers,
            json={"name": "Saved Denim Combo"},
        )
        self.assertEqual(save_res.status_code, 201)
        saved_outfit_id = save_res.json()["id"]

        # Unauthenticated and foreign/missing deletes rejected properly
        self.assertEqual(self.client.delete(f"/recommendations/{rec_pending_id}").status_code, 401)
        self.assertEqual(
            self.client.delete(
                f"/recommendations/{rec_pending_id}",
                headers=bob_headers,
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(
                f"/recommendations/{uuid.uuid4()}",
                headers=alice_headers,
            ).status_code,
            404,
        )

        # Delete the saved recommendation -> 204, saved Outfit & OutfitItems & sibling rec remain intact
        del_saved = self.client.delete(
            f"/recommendations/{rec_saved_id}",
            headers=alice_headers,
        )
        self.assertEqual(del_saved.status_code, 204)
        self.assertEqual(del_saved.content, b"")
        self.assertEqual(
            self.client.get(f"/recommendations/{rec_saved_id}", headers=alice_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/recommendations/{rec_saved_id}", headers=alice_headers).status_code,
            404,
        )

        outfit_get = self.client.get(f"/outfits/{saved_outfit_id}", headers=alice_headers)
        self.assertEqual(outfit_get.status_code, 200)
        self.assertEqual(len(outfit_get.json()["items"]), 2)

        with self.SessionLocal() as db:
            self.assertIsNone(db.get(Recommendation, uuid.UUID(rec_saved_id)))
            self.assertIsNotNone(db.get(Recommendation, uuid.UUID(rec_pending_id)))
            self.assertIsNotNone(db.get(Outfit, uuid.UUID(saved_outfit_id)))
            self.assertEqual(
                len(
                    db.scalars(
                        select(OutfitItem).where(
                            OutfitItem.outfit_id == uuid.UUID(saved_outfit_id)
                        )
                    ).all()
                ),
                2,
            )
            self.assertIsNotNone(db.get(ClothingItem, uuid.UUID(shirt["id"])))

        # Inactive user rejected with 403
        with self.SessionLocal() as db:
            rec_row = db.get(Recommendation, uuid.UUID(rec_pending_id))
            assert rec_row is not None
            owner = db.get(User, rec_row.user_id)
            assert owner is not None
            owner.is_active = False
            db.commit()
        self.assertEqual(
            self.client.delete(
                f"/recommendations/{rec_pending_id}",
                headers=alice_headers,
            ).status_code,
            403,
        )

    def test_recommendations_forward_gender_preference_and_occasion(self) -> None:
        alice_headers = self._register_and_login("alice-gender@example.com", "Alice")
        shirt = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Oxford Shirt", "category": "shirt", "color": "white"},
        ).json()
        trousers = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Chinos", "category": "trousers", "color": "beige"},
        ).json()

        captured_kwargs: dict[str, object] = {}

        async def _fake_recommend(*args, **kwargs):
            captured_kwargs.update(kwargs)
            return [
                {
                    "title": "College Casual",
                    "rationale": "Great for college.",
                    "item_ids": [shirt["id"], trousers["id"]],
                    "roles": {"top": {"id": shirt["id"]}, "bottom": {"id": trousers["id"]}},
                    "score": 0.84,
                    "breakdown": {"C": 0.84},
                    "weights": {"C": 1.0},
                    "rank": 1,
                }
            ]

        with patch(
            "app.api.routes.recommendations.recommend_outfits",
            side_effect=_fake_recommend,
        ):
            res = self.client.post(
                "/recommendations/outfits",
                headers=alice_headers,
                json={"occasion": "college", "gender_preference": "male"},
            )
        self.assertEqual(res.status_code, 200)
        self.assertEqual(captured_kwargs.get("gender_preference"), "male")
        self.assertEqual(captured_kwargs.get("occasion"), "college")
        self.assertEqual(res.json()["recommendations"][0]["context"]["occasion"], "college")
