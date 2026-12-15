import os
import secrets
import sys
import tempfile
import threading
import unittest
import uuid
from collections.abc import Generator
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi.testclient import TestClient
from pydantic import ValidationError
from sqlalchemy import create_engine, event, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import Settings, get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.clothing_item import ClothingItem
from app.models.clothing_item_embedding import ClothingItemEmbedding
from app.models.user import User
from app.services.vision_integration import (
    EMBEDDING_DIMENSION,
    VisionCheckpointError,
    VisionDependencyError,
    VisionInferenceError,
    VisionServiceDisabledError,
    analyze_wardrobe_item_image,
    classify_garment_image,
    evaluate_purchase_candidate_image,
    extract_garment_image_colors,
    extract_garment_image_embedding,
)

# Minimal valid 1x1 PNG header + IDAT + IEND bytes for storage upload tests
_VALID_PNG_BYTES = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
    b"\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\xc9\xfe\x92\xef"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class VisionIntegrationServiceTests(unittest.IsolatedAsyncioTestCase):
    """Unit tests for lazy-loaded vision wrappers, config, and missing checkpoint/dep handling."""

    def setUp(self) -> None:
        self._prev_vision_enabled = os.environ.get("VISION_ENABLED")
        self._prev_ckpt = os.environ.get("VISION_CHECKPOINT_PATH")
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ.pop("VISION_ENABLED", None)
        os.environ.pop("VISION_CHECKPOINT_PATH", None)
        get_settings.cache_clear()

    def tearDown(self) -> None:
        for key, prev in (
            ("VISION_ENABLED", self._prev_vision_enabled),
            ("VISION_CHECKPOINT_PATH", self._prev_ckpt),
            ("JWT_SECRET_KEY", self._prev_secret),
        ):
            if prev is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = prev
        get_settings.cache_clear()

    def test_vision_disabled_by_default_and_no_heavy_imports_on_startup(self) -> None:
        settings = Settings(_env_file=None)
        self.assertFalse(settings.VISION_ENABLED)
        self.assertEqual(settings.VISION_BACKBONE, "mobilenet_v3_large")
        self.assertIsNone(settings.VISION_CHECKPOINT_PATH)
        self.assertFalse(settings.VISION_PRETRAINED)

        with self.assertRaises(ValidationError):
            Settings(_env_file=None, VISION_BACKBONE="vgg16")

        import app.main  # noqa: F401
        import app.services.vision_integration  # noqa: F401

        for mod_name in ("ml.vision_service", "torch", "torchvision", "cv2", "PIL", "sklearn"):
            self.assertNotIn(mod_name, sys.modules)

    async def test_disabled_vision_blocks_all_wrappers_without_importing(self) -> None:
        disabled = Settings(_env_file=None, VISION_ENABLED=False)

        with patch("app.services.vision_integration.importlib.import_module") as mock_import:
            with self.assertRaises(VisionServiceDisabledError):
                await classify_garment_image(b"img", settings=disabled)
            with self.assertRaises(VisionServiceDisabledError):
                await extract_garment_image_colors(b"img", settings=disabled)
            with self.assertRaises(VisionServiceDisabledError):
                await extract_garment_image_embedding(b"img", settings=disabled)
            with self.assertRaises(VisionServiceDisabledError):
                await analyze_wardrobe_item_image(b"img", settings=disabled)
            with self.assertRaises(VisionServiceDisabledError):
                await evaluate_purchase_candidate_image(b"img", {}, settings=disabled)

        mock_import.assert_not_called()

    async def test_missing_checkpoint_and_missing_dependencies_and_bad_embeddings(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            missing_ckpt = Path(tmpdir) / "missing.pth"
            unconfigured = Settings(_env_file=None, VISION_ENABLED=True, VISION_CHECKPOINT_PATH=None)
            with self.assertRaises(VisionCheckpointError):
                await analyze_wardrobe_item_image(b"img", settings=unconfigured)

            nonexistent = Settings(
                _env_file=None,
                VISION_ENABLED=True,
                VISION_CHECKPOINT_PATH=str(missing_ckpt),
            )
            with self.assertRaises(VisionCheckpointError):
                await classify_garment_image(b"img", settings=nonexistent)

            existing_ckpt = Path(tmpdir) / "mobilenet_v3_large.pth"
            existing_ckpt.write_bytes(b"mock-checkpoint")
            valid_settings = Settings(
                _env_file=None,
                VISION_ENABLED=True,
                VISION_CHECKPOINT_PATH=str(existing_ckpt),
            )

            with patch(
                "app.services.vision_integration.importlib.import_module",
                side_effect=ModuleNotFoundError("No module named 'torch'"),
            ):
                with self.assertRaises(VisionDependencyError):
                    await analyze_wardrobe_item_image(b"img", settings=valid_settings)

            bad_dim_module = SimpleNamespace(
                analyze_wardrobe_item=MagicMock(
                    return_value={"category": "shirt", "embedding": [0.1, 0.2]}
                ),
                extract_garment_embedding=MagicMock(return_value=[float("nan")] * EMBEDDING_DIMENSION),
            )
            with patch(
                "app.services.vision_integration.importlib.import_module",
                return_value=bad_dim_module,
            ):
                with self.assertRaises(VisionInferenceError):
                    await analyze_wardrobe_item_image(b"img", settings=valid_settings)
                with self.assertRaises(VisionInferenceError):
                    await extract_garment_image_embedding(b"img", settings=valid_settings)

    async def test_wrappers_run_in_threadpool_and_forward_arguments(self) -> None:
        caller_tid = threading.get_ident()
        worker_tids: list[int] = []
        valid_emb = [0.02] * EMBEDDING_DIMENSION

        with tempfile.TemporaryDirectory() as tmpdir:
            ckpt_file = Path(tmpdir) / "mobilenet_v3_large.pth"
            ckpt_file.write_bytes(b"ckpt-data")
            settings = Settings(
                _env_file=None,
                VISION_ENABLED=True,
                VISION_BACKBONE="mobilenet_v3_large",
                VISION_CHECKPOINT_PATH=str(ckpt_file),
                VISION_PRETRAINED=False,
            )

            def fake_analyze(image, **kwargs):
                worker_tids.append(threading.get_ident())
                return {
                    "category": "shirt",
                    "predicted_category": "shirt",
                    "confidence": 0.91,
                    "is_uncertain": False,
                    "color": "navy",
                    "color_palette_names": ["navy"],
                    "dominant_hex_codes": ["#1A2A52"],
                    "embedding": valid_emb,
                    "classification_details": {
                        "backbone": kwargs["backbone"],
                        "has_trained_head": True,
                        "top_predictions": [{"category": "shirt", "confidence": 0.91}],
                    },
                }

            def fake_colors(image, **kwargs):
                worker_tids.append(threading.get_ident())
                return {
                    "primary_color": "navy",
                    "color_palette_names": ["navy"],
                    "dominant_hex_codes": ["#1A2A52"],
                }

            fake_module = SimpleNamespace(
                analyze_wardrobe_item=MagicMock(side_effect=fake_analyze),
                extract_garment_colors=MagicMock(side_effect=fake_colors),
            )

            with patch(
                "app.services.vision_integration.importlib.import_module",
                return_value=fake_module,
            ):
                analyzed = await analyze_wardrobe_item_image(b"png-bytes", settings=settings)
                colors = await extract_garment_image_colors(b"png-bytes", k=2, settings=settings)

            self.assertEqual(analyzed["category"], "shirt")
            self.assertEqual(len(analyzed["embedding"]), EMBEDDING_DIMENSION)
            self.assertEqual(colors["primary_color"], "navy")
            self.assertEqual(len(worker_tids), 2)
            for tid in worker_tids:
                self.assertNotEqual(tid, caller_tid)

            call_kwargs = fake_module.analyze_wardrobe_item.call_args.kwargs
            self.assertEqual(call_kwargs["backbone"], "mobilenet_v3_large")
            self.assertEqual(Path(call_kwargs["checkpoint_path"]).resolve(), ckpt_file.resolve())
            self.assertFalse(call_kwargs["pretrained"])


class WardrobeVisionApiAndEmbeddingTests(unittest.TestCase):
    """Database and API tests for ClothingItemEmbedding persistence and /wardrobe/items/{id}/analyze."""

    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        self._prev_env = {
            "JWT_SECRET_KEY": os.environ.get("JWT_SECRET_KEY"),
            "MEDIA_STORAGE_DIR": os.environ.get("MEDIA_STORAGE_DIR"),
            "VISION_ENABLED": os.environ.get("VISION_ENABLED"),
            "VISION_CHECKPOINT_PATH": os.environ.get("VISION_CHECKPOINT_PATH"),
            "VISION_EMBEDDING_MODEL_VERSION": os.environ.get("VISION_EMBEDDING_MODEL_VERSION"),
        }
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["MEDIA_STORAGE_DIR"] = self._tmpdir.name
        os.environ["VISION_ENABLED"] = "true"
        os.environ.pop("VISION_CHECKPOINT_PATH", None)
        os.environ.pop("VISION_EMBEDDING_MODEL_VERSION", None)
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

    def _register_and_login(self, email: str, full_name: str) -> dict[str, str]:
        reg = self.client.post(
            "/auth/register",
            json={"email": email, "full_name": full_name, "password": "StrongPassword!123"},
        )
        self.assertEqual(reg.status_code, 201)
        login = self.client.post(
            "/auth/login",
            json={"email": email, "password": "StrongPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        return {"Authorization": f"Bearer {login.json()['access_token']}"}

    def _create_item_with_image(self, headers: dict[str, str], *, name: str = "Denim Jacket") -> dict:
        create_res = self.client.post(
            "/wardrobe/items",
            headers=headers,
            json={"name": name, "category": "outerwear", "color": "blue"},
        )
        self.assertEqual(create_res.status_code, 201)
        item_id = create_res.json()["id"]

        upload_res = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=headers,
            files={"file": ("item.png", _VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload_res.status_code, 200)
        return upload_res.json()

    def test_embedding_table_constraints_composite_fk_and_cascade(self) -> None:
        self.assertIn("clothing_item_embeddings", Base.metadata.tables)
        vec = [0.01] * EMBEDDING_DIMENSION

        with self.SessionLocal() as db:
            alice = User(email="alice-emb@example.com", password_hash="hash-a")
            bob = User(email="bob-emb@example.com", password_hash="hash-b")
            db.add_all([alice, bob])
            db.flush()

            alice_item = ClothingItem(user_id=alice.id, name="Shirt", category="shirt")
            db.add(alice_item)
            db.flush()

            # Valid embedding succeeds
            emb = ClothingItemEmbedding(
                user_id=alice.id,
                clothing_item_id=alice_item.id,
                model_name="resnet50",
                model_version="resnet50-imagenet-v1",
                embedding_dim=2048,
                embedding=vec,
                extracted_at=datetime.now(timezone.utc),
            )
            db.add(emb)
            db.commit()

            # Duplicate (clothing_item_id, model_version) fails
            db.add(
                ClothingItemEmbedding(
                    user_id=alice.id,
                    clothing_item_id=alice_item.id,
                    model_name="resnet50",
                    model_version="resnet50-imagenet-v1",
                    embedding_dim=2048,
                    embedding=vec,
                )
            )
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Non-2048 embedding_dim rejected by check constraint
            db.add(
                ClothingItemEmbedding(
                    user_id=alice.id,
                    clothing_item_id=alice_item.id,
                    model_name="resnet50",
                    model_version="v2",
                    embedding_dim=512,
                    embedding=[0.1] * 512,
                )
            )
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Cross-user ownership rejected by composite FK
            db.add(
                ClothingItemEmbedding(
                    user_id=bob.id,
                    clothing_item_id=alice_item.id,
                    model_name="resnet50",
                    model_version="v2",
                    embedding_dim=2048,
                    embedding=vec,
                )
            )
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Deleting ClothingItem cascades to delete embedding
            db.delete(alice_item)
            db.commit()
            remaining = db.scalars(select(ClothingItemEmbedding)).all()
            self.assertEqual(len(remaining), 0)

    def test_analyze_wardrobe_image_errors_ownership_and_missing_checkpoint(self) -> None:
        alice_headers = self._register_and_login("alice-vis-sec@example.com", "Alice")
        bob_headers = self._register_and_login("bob-vis-sec@example.com", "Bob")

        # Item without uploaded image
        no_img_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Bare Tee", "category": "T-shirt"},
        )
        self.assertEqual(no_img_res.status_code, 201)
        no_img_id = no_img_res.json()["id"]

        alice_item = self._create_item_with_image(alice_headers)
        alice_item_id = alice_item["id"]

        # Unauthenticated rejected
        self.assertEqual(
            self.client.post(f"/wardrobe/items/{alice_item_id}/analyze").status_code,
            401,
        )

        # Cross-user rejected with 404 even before ML checks
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{alice_item_id}/analyze",
                headers=bob_headers,
            ).status_code,
            404,
        )

        # Missing item rejected with 404
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{uuid.uuid4()}/analyze",
                headers=alice_headers,
            ).status_code,
            404,
        )

        # Disabled VISION_ENABLED returns 503
        os.environ["VISION_ENABLED"] = "false"
        get_settings.cache_clear()
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{alice_item_id}/analyze",
                headers=alice_headers,
            ).status_code,
            503,
        )

        # Missing image returns 404 when VISION_ENABLED=true
        os.environ["VISION_ENABLED"] = "true"
        get_settings.cache_clear()
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{no_img_id}/analyze",
                headers=alice_headers,
            ).status_code,
            404,
        )

        # Missing checkpoint (unconfigured or nonexistent file) returns 503 safely
        missing_ckpt_res = self.client.post(
            f"/wardrobe/items/{alice_item_id}/analyze",
            headers=alice_headers,
        )
        self.assertEqual(missing_ckpt_res.status_code, 503)

        os.environ["VISION_CHECKPOINT_PATH"] = str(Path(self._tmpdir.name) / "nonexistent.pth")
        get_settings.cache_clear()
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{alice_item_id}/analyze",
                headers=alice_headers,
            ).status_code,
            503,
        )

        # Explicit null option rejected with 422
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{alice_item_id}/analyze",
                headers=alice_headers,
                json={"apply_suggestions": None},
            ).status_code,
            422,
        )

        # Dependency and inference errors map to 503 cleanly
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(side_effect=VisionCheckpointError("checkpoint corrupt")),
        ):
            self.assertEqual(
                self.client.post(
                    f"/wardrobe/items/{alice_item_id}/analyze",
                    headers=alice_headers,
                ).status_code,
                503,
            )

        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(side_effect=VisionDependencyError("torch missing")),
        ):
            self.assertEqual(
                self.client.post(
                    f"/wardrobe/items/{alice_item_id}/analyze",
                    headers=alice_headers,
                ).status_code,
                503,
            )

        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(side_effect=VisionInferenceError("bad tensor")),
        ):
            self.assertEqual(
                self.client.post(
                    f"/wardrobe/items/{alice_item_id}/analyze",
                    headers=alice_headers,
                ).status_code,
                503,
            )

    def test_analyze_wardrobe_image_persists_embedding_upserts_and_applies_suggestions(self) -> None:
        alice_headers = self._register_and_login("alice-vis-ok@example.com", "Alice")
        alice_item = self._create_item_with_image(alice_headers, name="Indigo Jacket")
        item_id = alice_item["id"]

        vec_v1 = [0.025] * EMBEDDING_DIMENSION
        vec_v2 = [0.05] * EMBEDDING_DIMENSION

        mock_result_1 = {
            "category": "jacket",
            "predicted_category": "jacket",
            "confidence": 0.88,
            "is_uncertain": False,
            "color": "navy",
            "color_palette_names": ["navy", "charcoal"],
            "dominant_hex_codes": ["#1A2A52", "#363E46"],
            "embedding": vec_v1,
            "classification_details": {
                "backbone": "mobilenet_v3_large",
                "has_trained_head": True,
                "top_predictions": [
                    {"category": "jacket", "confidence": 0.88},
                    {"category": "shirt", "confidence": 0.08},
                ],
            },
        }

        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_result_1),
        ) as mock_analyze:
            res1 = self.client.post(
                f"/wardrobe/items/{item_id}/analyze",
                headers=alice_headers,
                json={"apply_suggestions": False, "include_embedding": True},
            )

        self.assertEqual(res1.status_code, 200)
        body1 = res1.json()
        self.assertEqual(body1["category"], "jacket")
        self.assertEqual(body1["color"], "navy")
        self.assertFalse(body1["applied"])
        self.assertTrue(body1["embedding_persisted"])
        self.assertEqual(body1["embedding_record"]["embedding_dim"], 2048)
        self.assertEqual(body1["embedding_record"]["model_version"], "resnet50-imagenet-v1")
        # Metadata preserved when apply_suggestions=false
        self.assertEqual(body1["item"]["category"], "outerwear")
        self.assertEqual(body1["item"]["color"], "blue")
        # Passed exact private image bytes read from LocalPrivateStorage
        self.assertEqual(mock_analyze.await_args.args[0], _VALID_PNG_BYTES)

        # Second call with apply_suggestions=true upserts embedding and updates item attributes
        mock_result_2 = dict(mock_result_1, embedding=vec_v2)
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_result_2),
        ):
            res2 = self.client.post(
                f"/wardrobe/items/{item_id}/analyze",
                headers=alice_headers,
                json={"apply_suggestions": True, "include_embedding": True},
            )

        self.assertEqual(res2.status_code, 200)
        body2 = res2.json()
        self.assertTrue(body2["applied"])
        self.assertEqual(body2["item"]["category"], "jacket")
        self.assertEqual(body2["item"]["color"], "navy")
        self.assertEqual(body2["item"]["attributes"]["vision_analysis"]["backbone"], "mobilenet_v3_large")

        with self.SessionLocal() as db:
            rows = db.scalars(
                select(ClothingItemEmbedding).where(
                    ClothingItemEmbedding.clothing_item_id == uuid.UUID(item_id)
                )
            ).all()
            self.assertEqual(len(rows), 1)
            self.assertEqual(len(rows[0].embedding), 2048)
            self.assertEqual(rows[0].embedding[0], 0.05)

        # Uncertain classification with apply_suggestions=true does NOT overwrite category with 'uncertain'
        uncertain_result = {
            "category": "uncertain",
            "predicted_category": "shirt",
            "confidence": 0.25,
            "is_uncertain": True,
            "color": "charcoal",
            "color_palette_names": ["charcoal"],
            "dominant_hex_codes": ["#363E46"],
            "embedding": None,
            "classification_details": {
                "backbone": "mobilenet_v3_large",
                "has_trained_head": True,
                "top_predictions": [{"category": "shirt", "confidence": 0.25}],
            },
        }
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=uncertain_result),
        ):
            res3 = self.client.post(
                f"/wardrobe/items/{item_id}/analyze",
                headers=alice_headers,
                json={"apply_suggestions": True, "include_embedding": False},
            )

        self.assertEqual(res3.status_code, 200)
        body3 = res3.json()
        self.assertTrue(body3["is_uncertain"])
        self.assertFalse(body3["embedding_persisted"])
        self.assertEqual(body3["item"]["category"], "jacket")
        self.assertEqual(body3["item"]["color"], "charcoal")

        # Non-image PATCH preserves existing embedding and cached vision_analysis while keeping custom keys
        res_name = self.client.patch(
            f"/wardrobe/items/{item_id}",
            headers=alice_headers,
            json={"name": "Updated Jacket"},
        )
        self.assertEqual(res_name.status_code, 200)
        self.assertIn("vision_analysis", res_name.json()["attributes"])
        with self.SessionLocal() as db:
            self.assertEqual(
                len(
                    db.scalars(
                        select(ClothingItemEmbedding).where(
                            ClothingItemEmbedding.clothing_item_id == uuid.UUID(item_id)
                        )
                    ).all()
                ),
                1,
            )

        # Add a custom attribute alongside vision_analysis, then replace uploaded image via POST /image
        with self.SessionLocal() as db:
            db_item = db.get(ClothingItem, uuid.UUID(item_id))
            assert db_item is not None
            attrs = dict(db_item.attributes or {})
            attrs["fit"] = "tailored"
            db_item.attributes = attrs
            db.commit()

        # Replacing uploaded image via POST /image deletes stale embedding and stale vision_analysis transactionally
        res_reupload = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("new.png", _VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(res_reupload.status_code, 200)
        self.assertEqual(res_reupload.json()["attributes"], {"fit": "tailored"})
        with self.SessionLocal() as db:
            self.assertEqual(
                len(
                    db.scalars(
                        select(ClothingItemEmbedding).where(
                            ClothingItemEmbedding.clothing_item_id == uuid.UUID(item_id)
                        )
                    ).all()
                ),
                0,
            )

        # Re-analyze (applying suggestions) then remove custom attr and clear image_url via PATCH -> clears both embedding & vision_analysis
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_result_1),
        ):
            reanalyze_res = self.client.post(
                f"/wardrobe/items/{item_id}/analyze",
                headers=alice_headers,
                json={"apply_suggestions": True, "include_embedding": True},
            )
            self.assertEqual(reanalyze_res.status_code, 200)
            self.assertIn("vision_analysis", reanalyze_res.json()["item"]["attributes"])

        clear_res = self.client.patch(
            f"/wardrobe/items/{item_id}",
            headers=alice_headers,
            json={"image_url": None},
        )
        self.assertEqual(clear_res.status_code, 200)
        self.assertEqual(clear_res.json()["attributes"], {"fit": "tailored"})
        with self.SessionLocal() as db:
            self.assertEqual(
                len(
                    db.scalars(
                        select(ClothingItemEmbedding).where(
                            ClothingItemEmbedding.clothing_item_id == uuid.UUID(item_id)
                        )
                    ).all()
                ),
                0,
            )

        # When vision_analysis was the only attribute key, replacing image collapses attributes cleanly to None
        self.assertEqual(
            self.client.patch(
                f"/wardrobe/items/{item_id}",
                headers=alice_headers,
                json={"attributes": None},
            ).status_code,
            200,
        )
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{item_id}/image",
                headers=alice_headers,
                files={"file": ("new2.png", _VALID_PNG_BYTES, "image/png")},
            ).status_code,
            200,
        )
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_result_1),
        ):
            self.assertEqual(
                self.client.post(
                    f"/wardrobe/items/{item_id}/analyze",
                    headers=alice_headers,
                    json={"apply_suggestions": True, "include_embedding": True},
                ).status_code,
                200,
            )
        collapse_res = self.client.patch(
            f"/wardrobe/items/{item_id}",
            headers=alice_headers,
            json={"image_url": None},
        )
        self.assertEqual(collapse_res.status_code, 200)
        self.assertIsNone(collapse_res.json()["attributes"])

    def test_services_export_and_analyze_rate_limit(self) -> None:
        from app.services import VisionCheckpointError as ExportedCheckpointErr
        from app.services import analyze_wardrobe_item_image as exported_analyze

        self.assertIs(ExportedCheckpointErr, VisionCheckpointError)
        self.assertIs(exported_analyze, analyze_wardrobe_item_image)

        alice_headers = self._register_and_login("alice-vis-rl@example.com", "Alice")
        alice_item = self._create_item_with_image(alice_headers)
        limiter.reset()
        for _ in range(20):
            res = self.client.post(
                f"/wardrobe/items/{alice_item['id']}/analyze",
                headers=alice_headers,
            )
            self.assertEqual(res.status_code, 503)
        limited = self.client.post(
            f"/wardrobe/items/{alice_item['id']}/analyze",
            headers=alice_headers,
        )
        self.assertEqual(limited.status_code, 429)

    def test_get_wardrobe_item_embedding_status_security_version_and_metadata(self) -> None:
        alice_headers = self._register_and_login("alice-emb-get@example.com", "Alice")
        bob_headers = self._register_and_login("bob-emb-get@example.com", "Bob")
        alice_item = self._create_item_with_image(alice_headers)
        item_id = alice_item["id"]

        # Unauthenticated request rejected with 401
        self.assertEqual(
            self.client.get(f"/wardrobe/items/{item_id}/embedding").status_code,
            401,
        )

        # Missing item and foreign item rejected with 404
        self.assertEqual(
            self.client.get(
                f"/wardrobe/items/{uuid.uuid4()}/embedding",
                headers=alice_headers,
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.get(
                f"/wardrobe/items/{item_id}/embedding",
                headers=bob_headers,
            ).status_code,
            404,
        )

        # Missing embedding returns graceful 200 status even when VISION_ENABLED=false
        os.environ["VISION_ENABLED"] = "false"
        get_settings.cache_clear()
        missing_res = self.client.get(
            f"/wardrobe/items/{item_id}/embedding",
            headers=alice_headers,
        )
        self.assertEqual(missing_res.status_code, 200)
        missing_body = missing_res.json()
        self.assertEqual(
            set(missing_body.keys()),
            {"item_id", "exists", "model_version", "embedding_dim", "extracted_at"},
        )
        self.assertEqual(missing_body["item_id"], item_id)
        self.assertFalse(missing_body["exists"])
        self.assertEqual(missing_body["model_version"], "resnet50-imagenet-v1")
        self.assertIsNone(missing_body["embedding_dim"])
        self.assertIsNone(missing_body["extracted_at"])

        # Persist an embedding via /analyze and verify metadata response never exposes vector
        os.environ["VISION_ENABLED"] = "true"
        get_settings.cache_clear()
        mock_analysis = {
            "category": "outerwear",
            "predicted_category": "outerwear",
            "confidence": 0.94,
            "is_uncertain": False,
            "color": "blue",
            "color_palette_names": ["blue"],
            "dominant_hex_codes": ["#204080"],
            "embedding": [0.123] * EMBEDDING_DIMENSION,
            "classification_details": {
                "backbone": "mobilenet_v3_large",
                "has_trained_head": True,
                "top_predictions": [{"category": "outerwear", "confidence": 0.94}],
            },
        }
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_analysis),
        ):
            analyze_res = self.client.post(
                f"/wardrobe/items/{item_id}/analyze",
                headers=alice_headers,
            )
        self.assertEqual(analyze_res.status_code, 200)
        expected_extracted_at = analyze_res.json()["embedding_record"]["extracted_at"]

        present_res = self.client.get(
            f"/wardrobe/items/{item_id}/embedding",
            headers=alice_headers,
        )
        self.assertEqual(present_res.status_code, 200)
        present_body = present_res.json()
        self.assertNotIn("embedding", present_body)
        self.assertEqual(present_body["item_id"], item_id)
        self.assertTrue(present_body["exists"])
        self.assertEqual(present_body["model_version"], "resnet50-imagenet-v1")
        self.assertEqual(present_body["embedding_dim"], 2048)
        self.assertEqual(present_body["extracted_at"], expected_extracted_at)

        # Lookup strictly checks configured VISION_EMBEDDING_MODEL_VERSION
        os.environ["VISION_EMBEDDING_MODEL_VERSION"] = "resnet50-v2"
        get_settings.cache_clear()
        v2_missing = self.client.get(
            f"/wardrobe/items/{item_id}/embedding",
            headers=alice_headers,
        )
        self.assertEqual(v2_missing.status_code, 200)
        self.assertFalse(v2_missing.json()["exists"])
        self.assertEqual(v2_missing.json()["model_version"], "resnet50-v2")
        self.assertIsNone(v2_missing.json()["embedding_dim"])
        self.assertIsNone(v2_missing.json()["extracted_at"])

        # Persisting a v2 embedding makes v2 return exists=True
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_analysis),
        ):
            self.assertEqual(
                self.client.post(
                    f"/wardrobe/items/{item_id}/analyze",
                    headers=alice_headers,
                ).status_code,
                200,
            )
        v2_present = self.client.get(
            f"/wardrobe/items/{item_id}/embedding",
            headers=alice_headers,
        )
        self.assertEqual(v2_present.status_code, 200)
        self.assertTrue(v2_present.json()["exists"])
        self.assertEqual(v2_present.json()["model_version"], "resnet50-v2")
        self.assertEqual(v2_present.json()["embedding_dim"], 2048)

        # Replacing image invalidates embeddings -> GET returns exists=False
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{item_id}/image",
                headers=alice_headers,
                files={"file": ("replaced.png", _VALID_PNG_BYTES, "image/png")},
            ).status_code,
            200,
        )
        cleared_res = self.client.get(
            f"/wardrobe/items/{item_id}/embedding",
            headers=alice_headers,
        )
        self.assertEqual(cleared_res.status_code, 200)
        self.assertFalse(cleared_res.json()["exists"])

        # Inactive user rejected with 403
        with self.SessionLocal() as db:
            db_item = db.get(ClothingItem, uuid.UUID(item_id))
            assert db_item is not None
            owner = db.get(User, db_item.user_id)
            assert owner is not None
            owner.is_active = False
            db.commit()
        self.assertEqual(
            self.client.get(
                f"/wardrobe/items/{item_id}/embedding",
                headers=alice_headers,
            ).status_code,
            403,
        )

        # OpenAPI documents the endpoint and schema without exposing vector field
        openapi = self.client.get("/openapi.json")
        self.assertEqual(openapi.status_code, 200)
        spec = openapi.json()
        self.assertIn("/wardrobe/items/{item_id}/embedding", spec["paths"])
        status_schema = spec["components"]["schemas"]["ClothingItemEmbeddingStatusResponse"]
        self.assertNotIn("embedding", status_schema["properties"])

    def test_analyze_preview_and_resnet50_checkpoint_and_patch_vision_sync(self) -> None:
        from pathlib import Path
        from app.services.vision_integration import resolve_checkpoint_path

        # 1. Explicit resnet50 backbone switches off mobilenet_v3_large.pth to resnet50.pth when present
        os.environ["VISION_ENABLED"] = "true"
        os.environ["VISION_CHECKPOINT_PATH"] = "ml/weights/mobilenet_v3_large.pth"
        get_settings.cache_clear()
        mobilenet_resolved = resolve_checkpoint_path(None, backbone="mobilenet_v3_large")
        self.assertEqual(Path(mobilenet_resolved).name, "mobilenet_v3_large.pth")
        if (Path(mobilenet_resolved).parent / "resnet50.pth").is_file():
            resnet_resolved = resolve_checkpoint_path(None, backbone="resnet50")
            self.assertEqual(Path(resnet_resolved).name, "resnet50.pth")

        alice_headers = self._register_and_login("alice-preview@example.com", "Alice")
        mock_preview = {
            "category": "jeans",
            "predicted_category": "jeans",
            "confidence": 0.87,
            "is_uncertain": False,
            "color": "navy",
            "color_palette_names": ["navy", "blue"],
            "dominant_hex_codes": ["#1F3A5F", "#3B82F6"],
            "classification_details": {
                "category": "jeans",
                "predicted_category": "jeans",
                "confidence": 0.87,
                "is_uncertain": False,
                "backbone": "mobilenet_v3_large",
                "has_trained_head": True,
                "top_predictions": [{"category": "jeans", "confidence": 0.87}],
            },
        }
        with patch(
            "app.api.routes.wardrobe.analyze_wardrobe_item_image",
            new=AsyncMock(return_value=mock_preview),
        ):
            preview_res = self.client.post(
                "/wardrobe/analyze-preview",
                headers=alice_headers,
                files={"file": ("jeans.png", _VALID_PNG_BYTES, "image/png")},
            )
        self.assertEqual(preview_res.status_code, 200)
        p_body = preview_res.json()
        self.assertEqual(p_body["category"], "jeans")
        self.assertEqual(p_body["color_palette_names"], ["navy", "blue"])
        self.assertEqual(p_body["dominant_hex_codes"], ["#1F3A5F", "#3B82F6"])

        # 2. Updating category/color via PATCH syncs attributes["vision_analysis"]
        created = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={
                "name": "Denim",
                "category": "shirt",
                "color": "black",
                "attributes": {
                    "vision_analysis": {
                        "category": "shirt",
                        "color": "black",
                        "is_uncertain": True,
                    }
                },
            },
        )
        self.assertEqual(created.status_code, 201)
        item_id = created.json()["id"]

        patched = self.client.patch(
            f"/wardrobe/items/{item_id}",
            headers=alice_headers,
            json={"category": "jeans", "color": "navy"},
        )
        self.assertEqual(patched.status_code, 200)
        patched_body = patched.json()
        self.assertEqual(patched_body["category"], "jeans")
        self.assertEqual(patched_body["attributes"]["vision_analysis"]["category"], "jeans")
        self.assertEqual(patched_body["attributes"]["vision_analysis"]["color"], "navy")
        self.assertFalse(patched_body["attributes"]["vision_analysis"]["is_uncertain"])
