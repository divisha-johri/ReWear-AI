import base64
import io
import os
import secrets
import tempfile
import time
import unittest
import uuid
from collections.abc import Generator
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from PIL import Image, ImageDraw
from sqlalchemy import create_engine, event
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import Settings, get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.services.try_on_integration import (
    TryOnExecutionError,
    TryOnTimeoutError,
    generate_try_on_preview,
)


def _make_person_png(size: tuple[int, int] = (240, 360)) -> bytes:
    w, h = size
    img = Image.new("RGB", (w, h), (240, 238, 232))
    draw = ImageDraw.Draw(img)
    cx = w // 2
    draw.ellipse((cx - 22, 24, cx + 22, 68), fill=(210, 175, 150))
    draw.rectangle((cx - 45, 76, cx + 45, 188), fill=(85, 90, 105))
    draw.rectangle((cx - 34, 188, cx + 34, 315), fill=(50, 55, 70))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


def _make_garment_png(size: tuple[int, int] = (180, 180)) -> bytes:
    w, h = size
    img = Image.new("RGB", (w, h), (252, 252, 252))
    draw = ImageDraw.Draw(img)
    draw.rectangle((25, 25, w - 25, 72), fill=(185, 45, 55))
    draw.rectangle((50, 35, w - 50, h - 25), fill=(185, 45, 55))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


class VirtualTryOnApiTests(unittest.TestCase):
    """Security, ownership, privacy, and contract tests for POST /try-on."""

    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        self._prev_env = {
            "JWT_SECRET_KEY": os.environ.get("JWT_SECRET_KEY"),
            "MEDIA_STORAGE_DIR": os.environ.get("MEDIA_STORAGE_DIR"),
            "TRY_ON_ENABLED": os.environ.get("TRY_ON_ENABLED"),
            "TRY_ON_ENGINE": os.environ.get("TRY_ON_ENGINE"),
            "TRY_ON_MAX_IMAGE_DIMENSION": os.environ.get("TRY_ON_MAX_IMAGE_DIMENSION"),
            "TRY_ON_TIMEOUT_SECONDS": os.environ.get("TRY_ON_TIMEOUT_SECONDS"),
            "MAX_IMAGE_UPLOAD_BYTES": os.environ.get("MAX_IMAGE_UPLOAD_BYTES"),
        }
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["MEDIA_STORAGE_DIR"] = self._tmpdir.name
        os.environ["TRY_ON_ENABLED"] = "true"
        os.environ["TRY_ON_ENGINE"] = "pose_composite"
        os.environ["TRY_ON_MAX_IMAGE_DIMENSION"] = "1024"
        os.environ["TRY_ON_TIMEOUT_SECONDS"] = "30.0"
        os.environ.pop("MAX_IMAGE_UPLOAD_BYTES", None)
        get_settings.cache_clear()
        limiter.reset()

        self.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )

        @event.listens_for(self.engine, "connect")
        def _enable_sqlite_fk(dbapi_connection, _connection_record) -> None:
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

    def _register_and_login(self, email: str) -> dict[str, str]:
        reg = self.client.post(
            "/auth/register",
            json={"email": email, "password": "StrongPassword!123", "full_name": "Tester"},
        )
        self.assertEqual(reg.status_code, 201)
        login = self.client.post(
            "/auth/login",
            json={"email": email, "password": "StrongPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        token = login.json()["access_token"]
        return {"Authorization": f"Bearer {token}"}

    def _stored_files(self) -> list[str]:
        root = Path(self._tmpdir.name)
        if not root.exists():
            return []
        return sorted(str(p) for p in root.rglob("*") if p.is_file())

    def test_authentication_and_consent_required(self) -> None:
        person_png = _make_person_png()
        garment_png = _make_garment_png()

        unauth = self.client.post(
            "/try-on",
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "true"},
        )
        self.assertEqual(unauth.status_code, 401)

        headers = self._register_and_login("consent@example.com")
        no_consent = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "false"},
        )
        self.assertEqual(no_consent.status_code, 400)
        self.assertIn("consent", no_consent.json()["detail"].lower())

        omitted_consent = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
        )
        self.assertEqual(omitted_consent.status_code, 400)

    def test_valid_direct_garment_upload_and_no_permanent_storage(self) -> None:
        headers = self._register_and_login("direct@example.com")
        person_png = _make_person_png()
        garment_png = _make_garment_png()

        res = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("shirt.png", garment_png, "image/png"),
            },
            data={"consent": "true", "garment_category": "shirt"},
        )
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.headers.get("cache-control"), "private, no-store")
        self.assertEqual(res.headers.get("x-content-type-options"), "nosniff")

        body = res.json()
        self.assertEqual(body["engine_name"], "pose_composite")
        self.assertFalse(body["is_generative"])
        self.assertEqual(body["mime_type"], "image/png")
        self.assertEqual(body["garment_source"], "uploaded_image")
        self.assertIsNone(body["wardrobe_item_id"])
        self.assertEqual((body["width"], body["height"]), (240, 360))
        self.assertGreaterEqual(body["processing_duration_ms"], 0.0)
        self.assertIn("non-generative", body["disclaimer"].lower())
        self.assertTrue(any("non-generative" in w.lower() for w in body["warnings"]))
        self.assertTrue(body["image_data_uri"].startswith("data:image/png;base64,"))

        decoded_bytes = base64.b64decode(body["image_data_uri"].split(",", 1)[1])
        with Image.open(io.BytesIO(decoded_bytes)) as preview:
            self.assertEqual(preview.size, (240, 360))

        # No person or uploaded garment file written to permanent storage.
        self.assertEqual(self._stored_files(), [])

    def test_wardrobe_item_ownership_and_missing_item_checks(self) -> None:
        headers_a = self._register_and_login("owner@example.com")
        headers_b = self._register_and_login("other@example.com")

        # User A creates an item with an image and one without an image.
        item_with_img = self.client.post(
            "/wardrobe/items",
            headers=headers_a,
            json={"name": "Blue Denim Jacket", "category": "jacket"},
        )
        self.assertEqual(item_with_img.status_code, 201)
        item_id = item_with_img.json()["id"]

        upload = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=headers_a,
            files={"file": ("jacket.png", _make_garment_png(), "image/png")},
        )
        self.assertEqual(upload.status_code, 200)
        files_before = self._stored_files()
        self.assertEqual(len(files_before), 1)

        item_no_img = self.client.post(
            "/wardrobe/items",
            headers=headers_a,
            json={"name": "No Photo Shirt", "category": "shirt"},
        )
        self.assertEqual(item_no_img.status_code, 201)
        no_img_id = item_no_img.json()["id"]

        person_png = _make_person_png()

        # Owner succeeds with wardrobe item ID; no additional files created (person photo stays in memory).
        ok_res = self.client.post(
            "/try-on",
            headers=headers_a,
            files={"person_image": ("person.png", person_png, "image/png")},
            data={"garment_item_id": item_id, "consent": "true"},
        )
        self.assertEqual(ok_res.status_code, 200)
        ok_body = ok_res.json()
        self.assertEqual(ok_body["garment_source"], "wardrobe_item")
        self.assertEqual(ok_body["wardrobe_item_id"], item_id)
        self.assertNotIn("local://", ok_res.text)
        self.assertNotIn(self._tmpdir.name, ok_res.text)
        self.assertEqual(self._stored_files(), files_before)

        # Foreign user gets 404.
        foreign = self.client.post(
            "/try-on",
            headers=headers_b,
            files={"person_image": ("person.png", person_png, "image/png")},
            data={"garment_item_id": item_id, "consent": "true"},
        )
        self.assertEqual(foreign.status_code, 404)

        # Missing UUID gets 404.
        missing = self.client.post(
            "/try-on",
            headers=headers_a,
            files={"person_image": ("person.png", person_png, "image/png")},
            data={"garment_item_id": str(uuid.uuid4()), "consent": "true"},
        )
        self.assertEqual(missing.status_code, 404)

        # Owned item without stored image gets 404.
        no_img = self.client.post(
            "/try-on",
            headers=headers_a,
            files={"person_image": ("person.png", person_png, "image/png")},
            data={"garment_item_id": no_img_id, "consent": "true"},
        )
        self.assertEqual(no_img.status_code, 404)

    def test_ambiguous_garment_sources_and_invalid_inputs_rejected(self) -> None:
        headers = self._register_and_login("validation@example.com")
        person_png = _make_person_png()
        garment_png = _make_garment_png()

        # Both wardrobe item and direct upload -> 400
        both = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"garment_item_id": str(uuid.uuid4()), "consent": "true"},
        )
        self.assertEqual(both.status_code, 400)

        # Neither garment source -> 400
        neither = self.client.post(
            "/try-on",
            headers=headers,
            files={"person_image": ("person.png", person_png, "image/png")},
            data={"consent": "true"},
        )
        self.assertEqual(neither.status_code, 400)

        # Invalid UUID -> 422
        bad_uuid = self.client.post(
            "/try-on",
            headers=headers,
            files={"person_image": ("person.png", person_png, "image/png")},
            data={"garment_item_id": "not-a-uuid", "consent": "true"},
        )
        self.assertEqual(bad_uuid.status_code, 422)

        # Invalid MIME type -> 415
        bad_mime = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("notes.txt", b"hello", "text/plain"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "true"},
        )
        self.assertEqual(bad_mime.status_code, 415)

        # Corrupt image with PNG MIME -> 400
        corrupt = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("corrupt.png", b"\x89PNG\r\n\x1a\nbad-body", "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "true"},
        )
        self.assertEqual(corrupt.status_code, 400)

        # Oversized upload -> 413
        os.environ["MAX_IMAGE_UPLOAD_BYTES"] = "128"
        get_settings.cache_clear()
        oversized = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "true"},
        )
        self.assertEqual(oversized.status_code, 413)
        os.environ.pop("MAX_IMAGE_UPLOAD_BYTES", None)
        get_settings.cache_clear()

        # Unsupported category -> 422
        bad_cat = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "true", "garment_category": "automobile"},
        )
        self.assertEqual(bad_cat.status_code, 422)

    def test_disabled_engine_execution_failure_and_timeout_handling(self) -> None:
        headers = self._register_and_login("errors@example.com")
        person_png = _make_person_png()
        garment_png = _make_garment_png()

        # 1. Disabled by TRY_ON_ENABLED=false -> 503
        os.environ["TRY_ON_ENABLED"] = "false"
        get_settings.cache_clear()
        disabled = self.client.post(
            "/try-on",
            headers=headers,
            files={
                "person_image": ("person.png", person_png, "image/png"),
                "garment_image": ("garment.png", garment_png, "image/png"),
            },
            data={"consent": "true"},
        )
        self.assertEqual(disabled.status_code, 503)

        os.environ["TRY_ON_ENABLED"] = "true"
        get_settings.cache_clear()

        # 2. Execution failure -> 503
        with patch(
            "app.api.routes.try_on.generate_try_on_preview",
            side_effect=TryOnExecutionError("Local worker failed"),
        ):
            failed = self.client.post(
                "/try-on",
                headers=headers,
                files={
                    "person_image": ("person.png", person_png, "image/png"),
                    "garment_image": ("garment.png", garment_png, "image/png"),
                },
                data={"consent": "true"},
            )
        self.assertEqual(failed.status_code, 503)

        # 3. Route maps TryOnTimeoutError -> 504
        with patch(
            "app.api.routes.try_on.generate_try_on_preview",
            side_effect=TryOnTimeoutError("Timed out"),
        ):
            timed_out = self.client.post(
                "/try-on",
                headers=headers,
                files={
                    "person_image": ("person.png", person_png, "image/png"),
                    "garment_image": ("garment.png", garment_png, "image/png"),
                },
                data={"consent": "true"},
            )
        self.assertEqual(timed_out.status_code, 504)

    def test_rate_limiting_and_openapi_registration(self) -> None:
        openapi = self.client.get("/openapi.json")
        self.assertEqual(openapi.status_code, 200)
        self.assertIn("/try-on", openapi.json()["paths"])

        headers = self._register_and_login("ratelimit@example.com")
        person_png = _make_person_png()
        garment_png = _make_garment_png()

        canned_payload = {
            "image_data_uri": "data:image/png;base64,iVBORw0KGgo=",
            "mime_type": "image/png",
            "engine_name": "pose_composite",
            "processing_duration_ms": 1.5,
            "is_generative": False,
            "width": 240,
            "height": 360,
            "warnings": ["Preview only."],
        }
        with patch("app.api.routes.try_on.generate_try_on_preview", return_value=canned_payload):
            for _ in range(10):
                ok = self.client.post(
                    "/try-on",
                    headers=headers,
                    files={
                        "person_image": ("person.png", person_png, "image/png"),
                        "garment_image": ("garment.png", garment_png, "image/png"),
                    },
                    data={"consent": "true"},
                )
                self.assertEqual(ok.status_code, 200)

            limited = self.client.post(
                "/try-on",
                headers=headers,
                files={
                    "person_image": ("person.png", person_png, "image/png"),
                    "garment_image": ("garment.png", garment_png, "image/png"),
                },
                data={"consent": "true"},
            )
            self.assertEqual(limited.status_code, 429)


class TryOnIntegrationServiceTests(unittest.IsolatedAsyncioTestCase):
    """Async wrapper tests verifying threadpool offloading and real timeout behavior."""

    async def test_service_raises_timeout_error_when_worker_exceeds_deadline(self) -> None:
        settings = Settings(
            _env_file=None,
            JWT_SECRET_KEY=secrets.token_hex(32),
            TRY_ON_ENABLED=True,
            TRY_ON_TIMEOUT_SECONDS=1.0,
        )

        def _slow_worker(**_kwargs):
            time.sleep(0.25)
            return {}

        with patch("app.services.try_on_integration._run_try_on_sync", side_effect=_slow_worker):
            with self.assertRaises(TryOnTimeoutError):
                await generate_try_on_preview(
                    person_image_bytes=b"abc",
                    garment_image_bytes=b"def",
                    settings=settings,
                    timeout_seconds=0.05,
                )
