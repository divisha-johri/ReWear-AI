import os
import secrets
import tempfile
import unittest
import uuid
from collections.abc import Generator
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path
from unittest.mock import AsyncMock, patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event, select
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.clothing_item_embedding import ClothingItemEmbedding
from app.models.purchase_check import PurchaseCheck
from app.services.ml_integration import MLDependencyError, MLInferenceError
from app.services.storage import detect_image_format
from app.services.vision_integration import (
    EMBEDDING_DIMENSION,
    VisionCheckpointError,
    VisionDependencyError,
    VisionInferenceError,
)

# Minimal valid 1x1 PNG bytes
_VALID_PNG_BYTES = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
    b"\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\xc9\xfe\x92\xef"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class PurchaseChecksApiTests(unittest.TestCase):
    """Comprehensive tests for Purchase Analysis API (POST/GET /purchase-checks & image)."""

    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        self._prev_env = {
            "JWT_SECRET_KEY": os.environ.get("JWT_SECRET_KEY"),
            "MEDIA_STORAGE_DIR": os.environ.get("MEDIA_STORAGE_DIR"),
            "VISION_ENABLED": os.environ.get("VISION_ENABLED"),
            "ML_ENABLED": os.environ.get("ML_ENABLED"),
        }
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["MEDIA_STORAGE_DIR"] = self._tmpdir.name
        os.environ["VISION_ENABLED"] = "true"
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
        self._tmpdir.cleanup()

        for key, prev in self._prev_env.items():
            if prev is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = prev
        get_settings.cache_clear()

    def _register_and_login(self, email: str, full_name: str) -> tuple[str, dict[str, str]]:
        reg = self.client.post(
            "/auth/register",
            json={"email": email, "full_name": full_name, "password": "StrongPassword!123"},
        )
        self.assertEqual(reg.status_code, 201)
        user_id = reg.json()["id"]
        login = self.client.post(
            "/auth/login",
            json={"email": email, "password": "StrongPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        return user_id, {"Authorization": f"Bearer {login.json()['access_token']}"}

    def _create_item(
        self,
        headers: dict[str, str],
        *,
        name: str,
        category: str,
        color: str = "navy",
        is_archived: bool = False,
    ) -> dict:
        res = self.client.post(
            "/wardrobe/items",
            headers=headers,
            json={
                "name": name,
                "category": category,
                "color": color,
                "is_archived": is_archived,
            },
        )
        self.assertEqual(res.status_code, 201)
        return res.json()

    def _insert_embedding(
        self,
        *,
        user_id: str,
        item_id: str,
        model_version: str = "resnet50-imagenet-v1",
        fill_value: float = 0.02,
    ) -> None:
        with self.SessionLocal() as db:
            db.add(
                ClothingItemEmbedding(
                    user_id=uuid.UUID(user_id),
                    clothing_item_id=uuid.UUID(item_id),
                    model_name="resnet50",
                    model_version=model_version,
                    embedding_dim=EMBEDDING_DIMENSION,
                    embedding=[fill_value] * EMBEDDING_DIMENSION,
                    extracted_at=datetime.now(timezone.utc),
                )
            )
            db.commit()

    def test_error_handling_validation_disabled_ml_and_storage_cleanup(self) -> None:
        _uid, alice_headers = self._register_and_login("alice-pc-err@example.com", "Alice")

        # 1. Invalid upload types/signatures rejected before ML
        bad_mime = self.client.post(
            "/purchase-checks",
            headers=alice_headers,
            files={"file": ("notes.txt", b"hello", "text/plain")},
        )
        self.assertEqual(bad_mime.status_code, 415)

        bad_magic = self.client.post(
            "/purchase-checks",
            headers=alice_headers,
            files={"file": ("fake.png", b"not-a-real-png", "image/png")},
        )
        self.assertEqual(bad_magic.status_code, 400)

        # 2. Invalid metadata form fields rejected with 422
        bad_price = self.client.post(
            "/purchase-checks",
            headers=alice_headers,
            files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
            data={"item_name": "Jacket", "price": "-5.00"},
        )
        self.assertEqual(bad_price.status_code, 422)

        # 3. VISION_ENABLED=false cleanly returns 503
        os.environ["VISION_ENABLED"] = "false"
        get_settings.cache_clear()
        self.assertEqual(
            self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
            ).status_code,
            503,
        )

        # 4. VISION_ENABLED=true & ML_ENABLED=false gracefully runs vision-only check with compatibility_score=None
        os.environ["VISION_ENABLED"] = "true"
        os.environ["ML_ENABLED"] = "false"
        get_settings.cache_clear()
        vision_only_payload = {
            "purchase_check": {
                "item_name": "Vision Only Jacket",
                "category": "jacket",
                "color": "navy",
                "verdict": "unique",
                "redundancy_score": 0.12,
                "analysis_summary": "Unique garment.",
                "matching_item_ids": [],
            },
            "classification": {"category": "jacket", "predicted_category": "jacket", "confidence": 0.91},
            "colors": {"primary_color": "navy", "color_palette_names": ["navy"]},
            "embedding": [0.01] * EMBEDDING_DIMENSION,
            "matches": [],
        }
        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=vision_only_payload),
        ):
            vo_res = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
                data={"item_name": "Vision Only Jacket"},
            )
        self.assertEqual(vo_res.status_code, 201)
        vo_body = vo_res.json()
        self.assertEqual(vo_body["verdict"], "unique")
        self.assertEqual(vo_body["redundancy_score"], 0.12)
        self.assertIsNone(vo_body["compatibility_score"])
        self.assertEqual(vo_body["matching_outfit_count"], 0)
        self.assertEqual(vo_body["top_matching_outfits"], [])
        self.assertIn("ML features are disabled", vo_body["analysis_summary"])
        # Clean up vision-only check before verifying zero-orphan error states below
        self.assertEqual(
            self.client.delete(f"/purchase-checks/{vo_body['id']}", headers=alice_headers).status_code,
            204,
        )

        os.environ["ML_ENABLED"] = "true"
        get_settings.cache_clear()

        # 5. Missing checkpoint, dependency error, and inference errors return 503
        for exc in (
            VisionCheckpointError("missing .pth"),
            VisionDependencyError("missing torch"),
            VisionInferenceError("vision inference failure"),
        ):
            with patch(
                "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
                new=AsyncMock(side_effect=exc),
            ):
                res = self.client.post(
                    "/purchase-checks",
                    headers=alice_headers,
                    files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
                )
                self.assertEqual(res.status_code, 503)

        valid_vision_payload = {
            "purchase_check": {
                "item_name": "Navy Blazer",
                "category": "jacket",
                "color": "navy",
                "verdict": "unique",
                "redundancy_score": 0.1,
                "analysis_summary": "Unique addition.",
                "matching_item_ids": [],
            },
            "classification": {"category": "jacket", "predicted_category": "jacket", "confidence": 0.9},
            "colors": {"primary_color": "navy", "color_palette_names": ["navy"]},
            "embedding": [0.01] * EMBEDDING_DIMENSION,
            "matches": [],
        }

        for exc in (MLDependencyError("missing ml"), MLInferenceError("compat failure")):
            with patch(
                "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
                new=AsyncMock(return_value=valid_vision_payload),
            ), patch(
                "app.api.routes.purchase_checks.score_purchase_compatibility",
                new=AsyncMock(side_effect=exc),
            ):
                res = self.client.post(
                    "/purchase-checks",
                    headers=alice_headers,
                    files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
                )
                self.assertEqual(res.status_code, 503)

        # Ensure zero files stored and zero DB records persisted after errors
        stored_files = [p for p in Path(self._tmpdir.name).rglob("*") if p.is_file()]
        self.assertEqual(stored_files, [])
        with self.SessionLocal() as db:
            self.assertEqual(len(db.scalars(select(PurchaseCheck)).all()), 0)

    def test_purchase_check_missing_embeddings_and_real_compatibility_scoring(self) -> None:
        _uid, alice_headers = self._register_and_login("alice-pc-noemb@example.com", "Alice")

        # Create shirt + jeans with NO saved embeddings yet
        self._create_item(alice_headers, name="White Shirt", category="shirt", color="white")
        self._create_item(alice_headers, name="Blue Jeans", category="jeans", color="blue")

        mock_vision_unique = {
            "purchase_check": {
                "item_name": "Tailored Navy Jacket",
                "category": "jacket",
                "color": "navy",
                "verdict": "unique",
                "redundancy_score": 0.0,
                "analysis_summary": "No existing wardrobe embeddings to compare against.",
                "matching_item_ids": [],
            },
            "classification": {
                "category": "jacket",
                "predicted_category": "jacket",
                "confidence": 0.87,
                "is_uncertain": False,
            },
            "colors": {
                "primary_color": "navy",
                "color_palette_names": ["navy", "charcoal"],
                "dominant_hex_codes": ["#1A2A52", "#363E46"],
            },
            "embedding": [0.02] * EMBEDDING_DIMENSION,
            "matches": [],
        }

        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=mock_vision_unique),
        ) as mock_eval:
            res = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("jacket.png", _VALID_PNG_BYTES, "image/png")},
                data={
                    "item_name": "Tailored Navy Jacket",
                    "brand": "ReWear Studio",
                    "price": "1999.50",
                    "occasion": "casual",
                    "category": "",
                },
            )

        self.assertEqual(res.status_code, 201)
        body = res.json()
        # Passed empty dict safely when user has zero saved embeddings
        self.assertEqual(mock_eval.await_args.args[1], {})

        self.assertEqual(body["verdict"], "unique")
        self.assertEqual(body["category"], "jacket")
        self.assertEqual(body["color"], "navy")
        self.assertEqual(Decimal(body["price"]), Decimal("1999.50"))
        self.assertEqual(body["redundancy_score"], 0.0)
        # Real pure-Python compatibility scoring ran against Alice's shirt + jeans
        self.assertGreater(body["compatibility_score"], 0.0)
        self.assertGreaterEqual(body["matching_outfit_count"], 1)
        self.assertEqual(body["compared_embeddings_count"], 0)
        self.assertEqual(body["total_active_wardrobe_items"], 2)
        self.assertEqual(body["missing_embeddings_count"], 2)
        self.assertIn("have not been analyzed for embeddings yet", body["analysis_summary"])
        self.assertTrue(body["image_url"].startswith("local://users/"))

        # Retrieve candidate image privately via GET /purchase-checks/{id}/image
        img_res = self.client.get(
            f"/purchase-checks/{body['id']}/image",
            headers=alice_headers,
        )
        self.assertEqual(img_res.status_code, 200)
        self.assertEqual(img_res.headers["content-type"], "image/png")
        self.assertEqual(img_res.headers["cache-control"], "private, no-store")
        self.assertEqual(detect_image_format(img_res.content), ("image/png", ".png"))

    def test_redundant_match_filtering_pagination_and_version_scoping(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice-pc-full@example.com", "Alice")

        shirt = self._create_item(alice_headers, name="White Oxford", category="shirt", color="white")
        jeans = self._create_item(alice_headers, name="Dark Jeans", category="jeans", color="blue")
        archived_coat = self._create_item(
            alice_headers,
            name="Archived Coat",
            category="jacket",
            is_archived=True,
        )

        # Save active current-version embedding for shirt, old-version embedding + archived embedding
        self._insert_embedding(user_id=alice_id, item_id=shirt["id"], model_version="resnet50-imagenet-v1")
        self._insert_embedding(user_id=alice_id, item_id=jeans["id"], model_version="legacy-v0")
        self._insert_embedding(user_id=alice_id, item_id=archived_coat["id"], model_version="resnet50-imagenet-v1")

        redundant_vision = {
            "purchase_check": {
                "item_name": "Cotton Dress Shirt",
                "category": "shirt",
                "color": "white",
                "verdict": "redundant",
                "redundancy_score": 0.91,
                "analysis_summary": "Flagged as redundant with existing white shirt.",
                "matching_item_ids": [shirt["id"]],
            },
            "classification": {"category": "shirt", "predicted_category": "shirt", "confidence": 0.94},
            "colors": {"primary_color": "white", "color_palette_names": ["white"]},
            "embedding": [0.02] * EMBEDDING_DIMENSION,
            "matches": [
                {"item_id": shirt["id"], "similarity": 0.91, "is_redundant": True},
            ],
        }
        unique_vision = {
            "purchase_check": {
                "item_name": "Tan Leather Sneakers",
                "category": "shoes",
                "color": "tan",
                "verdict": "unique",
                "redundancy_score": 0.35,
                "analysis_summary": "Distinct from current wardrobe.",
                "matching_item_ids": [],
            },
            "classification": {"category": "shoes", "predicted_category": "shoes", "confidence": 0.89},
            "colors": {"primary_color": "tan", "color_palette_names": ["tan"]},
            "embedding": [0.01] * EMBEDDING_DIMENSION,
            "matches": [
                {"item_id": shirt["id"], "similarity": 0.35, "is_redundant": False},
            ],
        }

        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=redundant_vision),
        ) as mock_eval:
            res_redundant = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("shirt.png", _VALID_PNG_BYTES, "image/png")},
                data={"item_name": "Cotton Dress Shirt", "category": "shirt"},
            )
        self.assertEqual(res_redundant.status_code, 201)
        # Only non-archived + matching model_version embedding passed to ML
        self.assertEqual(list(mock_eval.await_args.args[1].keys()), [shirt["id"]])
        redundant_body = res_redundant.json()
        self.assertEqual(redundant_body["verdict"], "redundant")
        self.assertEqual(redundant_body["matching_item_ids"], [shirt["id"]])
        self.assertEqual(len(redundant_body["matching_items"]), 1)
        self.assertEqual(redundant_body["matching_items"][0]["name"], "White Oxford")
        self.assertEqual(redundant_body["compared_embeddings_count"], 1)
        self.assertEqual(redundant_body["missing_embeddings_count"], 1)

        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=unique_vision),
        ):
            res_unique = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("shoes.png", _VALID_PNG_BYTES, "image/png")},
                data={"item_name": "Tan Leather Sneakers", "category": "shoes"},
            )
        self.assertEqual(res_unique.status_code, 201)
        unique_id = res_unique.json()["id"]

        # List all + pagination
        all_res = self.client.get("/purchase-checks", headers=alice_headers)
        self.assertEqual(all_res.status_code, 200)
        self.assertEqual(all_res.json()["total"], 2)
        self.assertEqual(all_res.json()["items"][0]["id"], unique_id)

        page1 = self.client.get("/purchase-checks?skip=0&limit=1", headers=alice_headers)
        page2 = self.client.get("/purchase-checks?skip=1&limit=1", headers=alice_headers)
        self.assertEqual(page1.json()["total"], 2)
        self.assertEqual(len(page1.json()["items"]), 1)
        self.assertEqual(len(page2.json()["items"]), 1)
        self.assertEqual(page2.json()["items"][0]["id"], redundant_body["id"])

        # Verdict filtering (case-insensitive)
        only_redundant = self.client.get(
            "/purchase-checks?verdict=REDUNDANT",
            headers=alice_headers,
        )
        self.assertEqual(only_redundant.status_code, 200)
        self.assertEqual(only_redundant.json()["total"], 1)
        self.assertEqual(only_redundant.json()["items"][0]["id"], redundant_body["id"])
        self.assertEqual(only_redundant.json()["items"][0]["matching_items"][0]["id"], shirt["id"])

        # Retrieve single check
        detail_res = self.client.get(
            f"/purchase-checks/{redundant_body['id']}",
            headers=alice_headers,
        )
        self.assertEqual(detail_res.status_code, 200)
        self.assertEqual(detail_res.json()["matching_items"][0]["id"], shirt["id"])

    def test_cross_user_isolation_foreign_match_stripping_and_auth_guards(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice-pc-sec@example.com", "Alice")
        bob_id, bob_headers = self._register_and_login("bob-pc-sec@example.com", "Bob")

        bob_item = self._create_item(bob_headers, name="Bob Leather Coat", category="jacket")
        self._insert_embedding(user_id=bob_id, item_id=bob_item["id"])
        random_id = str(uuid.uuid4())

        # Unauthenticated rejected
        self.assertEqual(
            self.client.post(
                "/purchase-checks",
                files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
            ).status_code,
            401,
        )
        self.assertEqual(self.client.get("/purchase-checks").status_code, 401)
        self.assertEqual(self.client.get(f"/purchase-checks/{random_id}").status_code, 401)
        self.assertEqual(self.client.get(f"/purchase-checks/{random_id}/image").status_code, 401)

        # Even if buggy/mocked vision emits Bob's item ID during Alice's check, backend strips it
        injected_foreign_vision = {
            "purchase_check": {
                "item_name": "Winter Coat",
                "category": "jacket",
                "color": "black",
                "verdict": "redundant",
                "redundancy_score": 0.95,
                "analysis_summary": "Matched item.",
                "matching_item_ids": [bob_item["id"]],
            },
            "classification": {"category": "jacket", "predicted_category": "jacket", "confidence": 0.9},
            "colors": {"primary_color": "black", "color_palette_names": ["black"]},
            "embedding": [0.02] * EMBEDDING_DIMENSION,
            "matches": [
                {"item_id": bob_item["id"], "similarity": 0.95, "is_redundant": True},
            ],
        }

        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=injected_foreign_vision),
        ) as mock_eval:
            res = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("coat.png", _VALID_PNG_BYTES, "image/png")},
                data={"item_name": "Winter Coat", "category": "jacket"},
            )

        self.assertEqual(res.status_code, 201)
        # Bob's embedding was never even passed into Alice's check
        self.assertEqual(mock_eval.await_args.args[1], {})
        body = res.json()
        self.assertEqual(body["matching_item_ids"], [])
        self.assertEqual(body["matching_items"], [])
        self.assertEqual(body["similarity_matches"], [])
        self.assertEqual(body["verdict"], "unique")

        check_id = body["id"]

        # Bob cannot view Alice's check, list it, or read her private image
        bob_list = self.client.get("/purchase-checks", headers=bob_headers)
        self.assertEqual(bob_list.status_code, 200)
        self.assertEqual(bob_list.json()["total"], 0)
        self.assertEqual(
            self.client.get(f"/purchase-checks/{check_id}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.get(f"/purchase-checks/{check_id}/image", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/purchase-checks/{check_id}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/purchase-checks/{random_id}").status_code,
            401,
        )

    def test_empty_numeric_form_fields_commit_failure_cleanup_item_deletion_and_delete(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice-pc-life@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="White Tee", category="T-shirt", color="white")
        self._insert_embedding(user_id=alice_id, item_id=shirt["id"])

        matched_vision = {
            "purchase_check": {
                "item_name": "Striped Tee",
                "category": "T-shirt",
                "color": "white",
                "verdict": "redundant",
                "redundancy_score": 0.9,
                "analysis_summary": "Similar tee.",
                "matching_item_ids": [shirt["id"]],
            },
            "classification": {"category": "T-shirt", "predicted_category": "T-shirt", "confidence": 0.9},
            "colors": {"primary_color": "white", "color_palette_names": ["white"]},
            "embedding": [0.02] * EMBEDDING_DIMENSION,
            "matches": [{"item_id": shirt["id"], "similarity": 0.9, "is_redundant": True}],
        }

        # 1. Blank numeric & string multipart form fields (e.g., price="", temperature_c="") coerce cleanly to None
        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=matched_vision),
        ):
            res = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("tee.png", _VALID_PNG_BYTES, "image/png")},
                data={
                    "item_name": "Striped Tee",
                    "price": "",
                    "temperature_c": "",
                    "category": "",
                    "season": "",
                },
            )
        self.assertEqual(res.status_code, 201)
        body = res.json()
        check_id = body["id"]
        self.assertIsNone(body["price"])
        self.assertEqual(len(body["matching_items"]), 1)

        # 2. Deleting matched ClothingItem still leaves GET /purchase-checks/{id} working cleanly
        self.assertEqual(
            self.client.delete(f"/wardrobe/items/{shirt['id']}", headers=alice_headers).status_code,
            204,
        )
        after_item_del = self.client.get(f"/purchase-checks/{check_id}", headers=alice_headers)
        self.assertEqual(after_item_del.status_code, 200)
        self.assertEqual(after_item_del.json()["matching_items"], [])

        # 3. DB commit failure removes newly written private candidate image cleanly
        stored_before_fail = [p for p in Path(self._tmpdir.name).rglob("*") if p.is_file()]
        self.assertEqual(len(stored_before_fail), 1)

        with patch(
            "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
            new=AsyncMock(return_value=matched_vision),
        ), patch.object(Session, "commit", side_effect=OperationalError("db", {}, Exception("fail"))):
            with self.assertRaises(OperationalError):
                self.client.post(
                    "/purchase-checks",
                    headers=alice_headers,
                    files={"file": ("fail.png", _VALID_PNG_BYTES, "image/png")},
                )

        stored_after_fail = [p for p in Path(self._tmpdir.name).rglob("*") if p.is_file()]
        self.assertEqual(stored_after_fail, stored_before_fail)

        # 4. DELETE /purchase-checks/{id} removes DB record and stored private file
        del_res = self.client.delete(f"/purchase-checks/{check_id}", headers=alice_headers)
        self.assertEqual(del_res.status_code, 204)
        self.assertEqual(
            self.client.get(f"/purchase-checks/{check_id}", headers=alice_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/purchase-checks/{check_id}", headers=alice_headers).status_code,
            404,
        )
        self.assertEqual([p for p in Path(self._tmpdir.name).rglob("*") if p.is_file()], [])

        # 5. Rate limit on POST /purchase-checks returns 429 after 20 calls
        limiter.reset()
        os.environ["VISION_ENABLED"] = "false"
        get_settings.cache_clear()
        for _ in range(20):
            r = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("rl.png", _VALID_PNG_BYTES, "image/png")},
            )
            self.assertEqual(r.status_code, 503)
        limited = self.client.post(
            "/purchase-checks",
            headers=alice_headers,
            files={"file": ("rl.png", _VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(limited.status_code, 429)

    def test_purchase_check_error_sanitization_exif_stripping_and_delete_rollback(self) -> None:
        import io
        from PIL import Image

        _alice_id, alice_headers = self._register_and_login("alice-pc-sec@example.com", "Alice")
        os.environ["VISION_ENABLED"] = "true"
        get_settings.cache_clear()

        # 1. Sensitive paths and raw exception strings are withheld from HTTP error responses
        for exc, secret_fragment in (
            (VisionCheckpointError("/private/server/weights/resnet50.pth missing"), "/private/server"),
            (VisionDependencyError("ImportError: /venv/lib/torch.so"), "/venv/lib"),
            (VisionInferenceError("RuntimeError: CUDA out of memory at 0xdeadbeef"), "0xdeadbeef"),
        ):
            with patch(
                "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
                new=AsyncMock(side_effect=exc),
            ):
                res = self.client.post(
                    "/purchase-checks",
                    headers=alice_headers,
                    files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
                )
            self.assertEqual(res.status_code, 503)
            self.assertNotIn(secret_fragment, res.text)

        valid_vision_payload = {
            "purchase_check": {
                "item_name": "Navy Blazer",
                "category": "jacket",
                "color": "navy",
                "verdict": "unique",
                "redundancy_score": 0.1,
                "analysis_summary": "Unique addition.",
                "matching_item_ids": [],
            },
            "classification": {"category": "jacket", "predicted_category": "jacket", "confidence": 0.9},
            "colors": {"primary_color": "navy", "color_palette_names": ["navy"]},
            "embedding": [0.01] * EMBEDDING_DIMENSION,
            "matches": [],
        }

        with (
            patch(
                "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
                new=AsyncMock(return_value=valid_vision_payload),
            ),
            patch(
                "app.api.routes.purchase_checks.score_purchase_compatibility",
                new=AsyncMock(side_effect=MLInferenceError("/internal/ml/service.py failed")),
            ),
        ):
            ml_res = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
            )
        self.assertEqual(ml_res.status_code, 503)
        self.assertNotIn("/internal/ml/service.py", ml_res.text)

        # 2. Candidate image with EXIF camera/GPS metadata is sanitized on storage
        img = Image.new("RGB", (2, 2), (40, 80, 120))
        exif = img.getexif()
        exif[0x010F] = "CameraVendorSecret"
        jpeg_buf = io.BytesIO()
        img.save(jpeg_buf, format="JPEG", exif=exif.tobytes())
        with (
            patch(
                "app.api.routes.purchase_checks.evaluate_purchase_candidate_image",
                new=AsyncMock(return_value=valid_vision_payload),
            ),
            patch(
                "app.api.routes.purchase_checks.score_purchase_compatibility",
                new=AsyncMock(return_value={"compatibility_score": 0.5, "matching_outfit_count": 0, "top_matching_outfits": []}),
            ),
        ):
            created = self.client.post(
                "/purchase-checks",
                headers=alice_headers,
                files={"file": ("blazer.jpg", jpeg_buf.getvalue(), "image/jpeg")},
            )
        self.assertEqual(created.status_code, 201)
        check_id = created.json()["id"]
        fetched_img = self.client.get(f"/purchase-checks/{check_id}/image", headers=alice_headers)
        self.assertEqual(fetched_img.status_code, 200)
        self.assertNotIn(b"CameraVendorSecret", fetched_img.content)
        self.assertEqual(len(Image.open(io.BytesIO(fetched_img.content)).getexif()), 0)

        # 3. Transaction rollback on DELETE commit error preserves stored file and DB record
        with (
            patch.object(Session, "commit", side_effect=OperationalError("DELETE", {}, Exception("disk error"))),
            patch.object(Session, "rollback", wraps=Session.rollback, autospec=True) as mock_rollback,
        ):
            with self.assertRaises(OperationalError):
                self.client.delete(f"/purchase-checks/{check_id}", headers=alice_headers)
        self.assertGreaterEqual(mock_rollback.call_count, 1)
        self.assertEqual(
            self.client.get(f"/purchase-checks/{check_id}", headers=alice_headers).status_code,
            200,
        )
