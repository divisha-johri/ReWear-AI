import io
import os
import secrets
import tempfile
import unittest
import uuid
from collections.abc import Generator
from pathlib import Path
from unittest.mock import AsyncMock, patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event
from sqlalchemy.exc import IntegrityError, OperationalError
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.api.routes.wardrobe import get_storage_backend
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.clothing_item import ClothingItem
from app.models.clothing_item_embedding import ClothingItemEmbedding
from app.services.storage import LocalPrivateStorage, detect_image_format

# Minimal valid decodable 1x1 images for upload validation and retrieval tests
VALID_PNG_BYTES = (
    b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDATx\x9cc\xe0\x12\x91"
    b"\x03\x00\x00h\x00=T\x08\xa3\xf7\x00\x00\x00\x00IEND\xaeB`\x82"
)
VALID_JPEG_BYTES = (
    b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
    b"\xff\xdb\x00C\x00\x08\x06\x06\x07\x06\x05\x08\x07\x07\x07\t\t\x08\n"
    b"\x0c\x14\r\x0c\x0b\x0b\x0c\x19\x12\x13\x0f\x14\x1d\x1a\x1f\x1e\x1d"
    b"\x1a\x1c\x1c $.' \",#\x1c\x1c(7),01444\x1f'9=82<.342\xff\xdb\x00C"
    b"\x01\t\t\t\x0c\x0b\x0c\x18\r\r\x182!\x1c!2222222222222222222222222"
    b"2222222222222222222222222\xff\xc0\x00\x11\x08\x00\x01\x00\x01\x03"
    b"\x01\"\x00\x02\x11\x01\x03\x11\x01\xff\xc4\x00\x1f\x00\x00\x01\x05"
    b"\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x01\x02\x03"
    b"\x04\x05\x06\x07\x08\t\n\x0b\xff\xc4\x00\xb5\x10\x00\x02\x01\x03\x03"
    b"\x02\x04\x03\x05\x05\x04\x04\x00\x00\x01}\x01\x02\x03\x00\x04\x11\x05"
    b"\x12!1A\x06\x13Qa\x07\"q\x142\x81\x91\xa1\x08#B\xb1\xc1\x15R\xd1\xf0"
    b"$3br\x82\t\n\x16\x17\x18\x19\x1a&'()*456789:CDEFGHIJSTUVWXYZcdefghij"
    b"stuvwxyz\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94\x95\x96\x97\x98"
    b"\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6\xb7"
    b"\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6"
    b"\xd7\xd8\xd9\xda\xe1\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf1\xf2\xf3"
    b"\xf4\xf5\xf6\xf7\xf8\xf9\xfa\xff\xc4\x00\x1f\x01\x00\x03\x01\x01\x01"
    b"\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x01\x02\x03\x04\x05"
    b"\x06\x07\x08\t\n\x0b\xff\xc4\x00\xb5\x11\x00\x02\x01\x02\x04\x04\x03"
    b"\x04\x07\x05\x04\x04\x00\x01\x02w\x00\x01\x02\x03\x11\x04\x05!1\x06"
    b"\x12AQ\x07aq\x13\"2\x81\x08\x14B\x91\xa1\xb1\xc1\t#3R\xf0\x15br\xd1"
    b"\n\x16$4\xe1%\xf1\x17\x18\x19\x1a&'()*56789:CDEFGHIJSTUVWXYZcdefghij"
    b"stuvwxyz\x82\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94\x95\x96\x97"
    b"\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6"
    b"\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5"
    b"\xd6\xd7\xd8\xd9\xda\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf2\xf3\xf4"
    b"\xf5\xf6\xf7\xf8\xf9\xfa\xff\xda\x00\x0c\x03\x01\x00\x02\x11\x03\x11"
    b"\x00?\x00\xf1\x1a(\xa2\xb62?\xff\xd9"
)
VALID_WEBP_BYTES = (
    b"RIFF.\x00\x00\x00WEBPVP8 \"\x00\x00\x00p\x01\x00\x9d\x01*\x01\x00\x01"
    b"\x00\x01@&%\x94\x02t\x01@\x00\x00\xfe\xfc7\x81W\xf7\xd4\xe8>+\xe0\x00\x00"
)


class WardrobeApiTests(unittest.TestCase):
    """End-to-end tests for Wardrobe CRUD, filtering, security, and private image uploads."""

    def setUp(self) -> None:
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        self._prev_max_bytes = os.environ.get("MAX_IMAGE_UPLOAD_BYTES")

        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["MAX_IMAGE_UPLOAD_BYTES"] = "1024"
        get_settings.cache_clear()
        limiter.reset()

        self._temp_dir = tempfile.TemporaryDirectory()
        self.storage = LocalPrivateStorage(Path(self._temp_dir.name))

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
        app.dependency_overrides[get_storage_backend] = lambda: self.storage
        self.client = TestClient(app)

    def tearDown(self) -> None:
        self.client.close()
        app.dependency_overrides.clear()
        Base.metadata.drop_all(bind=self.engine)
        self.engine.dispose()
        self._temp_dir.cleanup()

        for key, prev_val in [
            ("JWT_SECRET_KEY", self._prev_secret),
            ("MAX_IMAGE_UPLOAD_BYTES", self._prev_max_bytes),
        ]:
            if prev_val is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = prev_val
        get_settings.cache_clear()

    def _register_and_login(self, email: str, full_name: str) -> tuple[str, dict[str, str]]:
        reg = self.client.post(
            "/auth/register",
            json={
                "email": email,
                "full_name": full_name,
                "password": "StrongPassword!123",
            },
        )
        self.assertEqual(reg.status_code, 201)
        user_id = reg.json()["id"]

        login = self.client.post(
            "/auth/login",
            json={"email": email, "password": "StrongPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        token = login.json()["access_token"]
        return user_id, {"Authorization": f"Bearer {token}"}

    def _set_item_image_url_in_db(self, item_id: str, value: str | None) -> None:
        with self.SessionLocal() as db:
            db_item = db.get(ClothingItem, uuid.UUID(item_id))
            assert db_item is not None
            db_item.image_url = value
            db.commit()

    def test_add_get_update_delete_clothing_item(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice@example.com", "Alice")
        bob_id, _ = self._register_and_login("bob@example.com", "Bob")

        # Even if client passes another user's user_id, server must derive user_id from JWT
        create_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={
                "user_id": bob_id,
                "name": "Camel Wool Coat",
                "category": "outerwear",
                "subcategory": "coat",
                "color": "camel",
                "brand": "COS",
                "size": "M",
                "season": "winter",
                "material": "wool",
                "purchase_price": "249.99",
                "purchase_date": "2026-10-12",
                "image_url": "https://cdn.example.com/coat.jpg",
                "attributes": {"fit": "relaxed", "warmth": "high"},
            },
        )
        self.assertEqual(create_res.status_code, 201)
        created = create_res.json()
        self.assertEqual(created["user_id"], alice_id)
        self.assertEqual(created["name"], "Camel Wool Coat")
        self.assertEqual(created["color"], "camel")
        self.assertEqual(created["purchase_price"], "249.99")
        self.assertEqual(created["attributes"], {"fit": "relaxed", "warmth": "high"})

        item_id = created["id"]

        # Retrieve single item
        get_res = self.client.get(f"/wardrobe/items/{item_id}", headers=alice_headers)
        self.assertEqual(get_res.status_code, 200)
        self.assertEqual(get_res.json()["id"], item_id)

        # Partial update
        patch_res = self.client.patch(
            f"/wardrobe/items/{item_id}",
            headers=alice_headers,
            json={
                "name": "Tailored Camel Wool Coat",
                "color": "tan",
                "attributes": {"fit": "tailored"},
            },
        )
        self.assertEqual(patch_res.status_code, 200)
        updated = patch_res.json()
        self.assertEqual(updated["name"], "Tailored Camel Wool Coat")
        self.assertEqual(updated["color"], "tan")
        self.assertEqual(updated["brand"], "COS")
        self.assertEqual(updated["attributes"], {"fit": "tailored"})

        # Disallowed or spoofed server-managed image_url schemes rejected with 422
        for bad_url in (
            "local://users/123/items/456/fake.png",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:image/png;base64,AAAA",
            "/relative/path.png",
            "https://",
        ):
            self.assertEqual(
                self.client.post(
                    "/wardrobe/items",
                    headers=alice_headers,
                    json={"name": "Bad URL", "category": "tops", "image_url": bad_url},
                ).status_code,
                422,
            )
            self.assertEqual(
                self.client.patch(
                    f"/wardrobe/items/{item_id}",
                    headers=alice_headers,
                    json={"image_url": bad_url},
                ).status_code,
                422,
            )

        # Whitespace-only required name/category rejected with 422; valid padded strings stripped
        for bad_payload in (
            {"name": "   ", "category": "tops"},
            {"name": "Shirt", "category": "  \t "},
        ):
            self.assertEqual(
                self.client.post("/wardrobe/items", headers=alice_headers, json=bad_payload).status_code,
                422,
            )
        for bad_patch in ({"name": "   "}, {"category": "   "}):
            self.assertEqual(
                self.client.patch(
                    f"/wardrobe/items/{item_id}",
                    headers=alice_headers,
                    json=bad_patch,
                ).status_code,
                422,
            )
        trimmed = self.client.patch(
            f"/wardrobe/items/{item_id}",
            headers=alice_headers,
            json={"name": "  Trimmed Coat  ", "category": "  outerwear  "},
        )
        self.assertEqual(trimmed.status_code, 200)
        self.assertEqual(trimmed.json()["name"], "Trimmed Coat")
        self.assertEqual(trimmed.json()["category"], "outerwear")

        # Delete item
        del_res = self.client.delete(f"/wardrobe/items/{item_id}", headers=alice_headers)
        self.assertEqual(del_res.status_code, 204)

        missing_res = self.client.get(f"/wardrobe/items/{item_id}", headers=alice_headers)
        self.assertEqual(missing_res.status_code, 404)

    def test_list_and_filter_wardrobe_items(self) -> None:
        _, alice_headers = self._register_and_login("alice@example.com", "Alice")
        _, bob_headers = self._register_and_login("bob@example.com", "Bob")

        items = [
            {"name": "Navy Blazer", "category": "outerwear", "color": "navy", "season": "spring"},
            {"name": "White Linen Shirt", "category": "tops", "color": "white", "season": "summer"},
            {"name": "Navy Chinos", "category": "bottoms", "color": "navy", "season": "spring"},
        ]
        for item in items:
            res = self.client.post("/wardrobe/items", headers=alice_headers, json=item)
            self.assertEqual(res.status_code, 201)

        # Bob creates an item with same attributes; must never appear in Alice's listing
        bob_res = self.client.post(
            "/wardrobe/items",
            headers=bob_headers,
            json={"name": "Bob Navy Blazer", "category": "outerwear", "color": "navy", "season": "spring"},
        )
        self.assertEqual(bob_res.status_code, 201)

        all_alice = self.client.get("/wardrobe/items", headers=alice_headers)
        self.assertEqual(all_alice.status_code, 200)
        self.assertEqual(len(all_alice.json()), 3)

        by_category = self.client.get("/wardrobe/items?category=Outerwear", headers=alice_headers)
        self.assertEqual(by_category.status_code, 200)
        self.assertEqual([i["name"] for i in by_category.json()], ["Navy Blazer"])

        by_colour = self.client.get("/wardrobe/items?colour=NAVY", headers=alice_headers)
        self.assertEqual(by_colour.status_code, 200)
        self.assertEqual(len(by_colour.json()), 2)

        by_season_and_color = self.client.get(
            "/wardrobe/items?season=Summer&color=white",
            headers=alice_headers,
        )
        self.assertEqual(by_season_and_color.status_code, 200)
        self.assertEqual([i["name"] for i in by_season_and_color.json()], ["White Linen Shirt"])

    def test_image_upload_replacement_cleanup_and_delete_cleanup(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice@example.com", "Alice")
        create_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Silk Scarf", "category": "accessories"},
        )
        item_id = create_res.json()["id"]

        # Upload first image with traversal filename; server ignores client filename
        upload1 = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("../../etc/passwd.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload1.status_code, 200)
        ref1 = upload1.json()["image_url"]
        self.assertTrue(ref1.startswith(f"local://users/{alice_id}/items/{item_id}/"))
        self.assertTrue(ref1.endswith(".png"))
        self.assertNotIn("passwd", ref1)

        path1 = self.storage.resolve_reference(ref1)
        self.assertTrue(path1.is_file())
        self.assertTrue(path1.is_relative_to(self.storage.base_dir))

        # Upload replacement JPEG; old PNG must be safely removed
        upload2 = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("scarf.jpg", VALID_JPEG_BYTES, "image/jpeg")},
        )
        self.assertEqual(upload2.status_code, 200)
        ref2 = upload2.json()["image_url"]
        self.assertNotEqual(ref1, ref2)
        self.assertTrue(ref2.endswith(".jpg"))
        self.assertFalse(path1.exists())

        path2 = self.storage.resolve_reference(ref2)
        self.assertTrue(path2.is_file())

        # Deleting the item also cleans up the stored image
        del_res = self.client.delete(f"/wardrobe/items/{item_id}", headers=alice_headers)
        self.assertEqual(del_res.status_code, 204)
        self.assertFalse(path2.exists())

    def test_image_upload_validation_and_path_traversal_guard(self) -> None:
        _, alice_headers = self._register_and_login("alice@example.com", "Alice")
        create_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Denim Jacket", "category": "outerwear"},
        )
        item_id = create_res.json()["id"]

        # Unsupported MIME type
        bad_mime = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("script.txt", b"hello", "text/plain")},
        )
        self.assertEqual(bad_mime.status_code, 415)

        # Spoofed MIME type (non-image content pretending to be PNG)
        spoofed = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("evil.png", b"<html>alert(1)</html>", "image/png")},
        )
        self.assertEqual(spoofed.status_code, 400)

        # Signature mismatch (JPEG bytes declared as PNG)
        mismatch = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("fake.png", VALID_JPEG_BYTES, "image/png")},
        )
        self.assertEqual(mismatch.status_code, 400)

        # Empty file
        empty = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("empty.png", b"", "image/png")},
        )
        self.assertEqual(empty.status_code, 400)

        # Oversized file (> 1024 test limit)
        oversized = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("big.webp", VALID_WEBP_BYTES + (b"\x00" * 1100), "image/webp")},
        )
        self.assertEqual(oversized.status_code, 413)

        # Valid WebP succeeds
        ok_webp = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("jacket.webp", VALID_WEBP_BYTES, "image/webp")},
        )
        self.assertEqual(ok_webp.status_code, 200)

        # Path traversal guard on storage resolver
        with self.assertRaises(ValueError):
            self.storage.resolve_reference("local://../../secret.txt")

    def test_unauthenticated_requests_rejected(self) -> None:
        fake_id = "00000000-0000-0000-0000-000000000001"
        self.assertEqual(
            self.client.post("/wardrobe/items", json={"name": "Tee", "category": "tops"}).status_code,
            401,
        )
        self.assertEqual(self.client.get("/wardrobe/items").status_code, 401)
        self.assertEqual(self.client.get(f"/wardrobe/items/{fake_id}").status_code, 401)
        self.assertEqual(
            self.client.patch(f"/wardrobe/items/{fake_id}", json={"name": "New"}).status_code,
            401,
        )
        self.assertEqual(self.client.delete(f"/wardrobe/items/{fake_id}").status_code, 401)
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{fake_id}/image",
                files={"file": ("a.png", VALID_PNG_BYTES, "image/png")},
            ).status_code,
            401,
        )
        self.assertEqual(
            self.client.get(f"/wardrobe/items/{fake_id}/image").status_code,
            401,
        )

    def test_cross_user_access_returns_404(self) -> None:
        _, alice_headers = self._register_and_login("alice@example.com", "Alice")
        _, bob_headers = self._register_and_login("bob@example.com", "Bob")

        create_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Alice Trench Coat", "category": "outerwear"},
        )
        item_id = create_res.json()["id"]

        self.assertEqual(
            self.client.get(f"/wardrobe/items/{item_id}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.patch(
                f"/wardrobe/items/{item_id}",
                headers=bob_headers,
                json={"name": "Hijacked"},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/wardrobe/items/{item_id}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.post(
                f"/wardrobe/items/{item_id}/image",
                headers=bob_headers,
                files={"file": ("a.png", VALID_PNG_BYTES, "image/png")},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.get(
                f"/wardrobe/items/{item_id}/image",
                headers=bob_headers,
            ).status_code,
            404,
        )

        # Verify Alice's item remains intact
        alice_item = self.client.get(f"/wardrobe/items/{item_id}", headers=alice_headers)
        self.assertEqual(alice_item.status_code, 200)
        self.assertEqual(alice_item.json()["name"], "Alice Trench Coat")

    def test_swagger_openapi_docs_include_wardrobe_endpoints(self) -> None:
        docs_res = self.client.get("/docs")
        self.assertEqual(docs_res.status_code, 200)

        openapi_res = self.client.get("/openapi.json")
        self.assertEqual(openapi_res.status_code, 200)
        paths = openapi_res.json()["paths"]
        self.assertIn("/wardrobe/items", paths)
        self.assertIn("/wardrobe/items/{item_id}", paths)
        self.assertIn("/wardrobe/items/{item_id}/image", paths)
        self.assertIn("get", paths["/wardrobe/items/{item_id}/image"])
        self.assertIn("post", paths["/wardrobe/items/{item_id}/image"])

    def test_server_managed_wear_stats_cannot_be_manipulated_via_wardrobe_api(self) -> None:
        _, alice_headers = self._register_and_login("alice-stats@example.com", "Alice")

        create_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={
                "name": "White Tee",
                "category": "tops",
                "wear_count": 50,
                "last_worn_at": "2026-01-01T00:00:00Z",
            },
        )
        self.assertEqual(create_res.status_code, 201)
        created = create_res.json()
        self.assertEqual(created["wear_count"], 0)
        self.assertIsNone(created["last_worn_at"])

        wear_res = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={"clothing_item_id": created["id"], "worn_at": "2026-05-01T10:00:00Z"},
        )
        self.assertEqual(wear_res.status_code, 201)

        patch_res = self.client.patch(
            f"/wardrobe/items/{created['id']}",
            headers=alice_headers,
            json={
                "brand": "COS",
                "wear_count": 999,
                "last_worn_at": None,
            },
        )
        self.assertEqual(patch_res.status_code, 200)
        patched = patch_res.json()
        self.assertEqual(patched["brand"], "COS")
        self.assertEqual(patched["wear_count"], 1)
        self.assertIsNotNone(patched["last_worn_at"])
        self.assertTrue(patched["last_worn_at"].startswith("2026-05-01T10:00:00"))

    def test_patch_wardrobe_item_rejects_explicit_null_non_nullable_fields(self) -> None:
        _, alice_headers = self._register_and_login("alice-null@example.com", "Alice")
        created = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Denim Jacket", "category": "outerwear", "color": "indigo"},
        ).json()

        for payload in ({"name": None}, {"category": None}, {"is_archived": None}):
            res = self.client.patch(
                f"/wardrobe/items/{created['id']}",
                headers=alice_headers,
                json=payload,
            )
            self.assertEqual(res.status_code, 422)

        clear_res = self.client.patch(
            f"/wardrobe/items/{created['id']}",
            headers=alice_headers,
            json={"color": None},
        )
        self.assertEqual(clear_res.status_code, 200)
        cleared = clear_res.json()
        self.assertIsNone(cleared["color"])
        self.assertEqual(cleared["name"], "Denim Jacket")
        self.assertEqual(cleared["category"], "outerwear")
        self.assertFalse(cleared["is_archived"])

    def test_private_image_retrieval_and_safety_checks(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice-img@example.com", "Alice")
        _, bob_headers = self._register_and_login("bob-img@example.com", "Bob")

        alice_item = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Silk Scarf", "category": "accessories"},
        ).json()
        item_id = alice_item["id"]

        # Item without stored image -> 404
        missing_initial = self.client.get(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
        )
        self.assertEqual(missing_initial.status_code, 404)

        # Nonexistent item -> 404
        self.assertEqual(
            self.client.get(
                "/wardrobe/items/00000000-0000-0000-0000-000000000099/image",
                headers=alice_headers,
            ).status_code,
            404,
        )

        # Upload PNG, JPEG, WebP and verify owner retrieval returns valid sanitized bytes and MIME type
        from PIL import Image

        for filename, payload, expected_mime, expected_format in (
            ("scarf.png", VALID_PNG_BYTES, "image/png", "PNG"),
            ("scarf.jpg", VALID_JPEG_BYTES, "image/jpeg", "JPEG"),
            ("scarf.webp", VALID_WEBP_BYTES, "image/webp", "WEBP"),
        ):
            upload = self.client.post(
                f"/wardrobe/items/{item_id}/image",
                headers=alice_headers,
                files={"file": (filename, payload, expected_mime)},
            )
            self.assertEqual(upload.status_code, 200)

            res = self.client.get(
                f"/wardrobe/items/{item_id}/image",
                headers=alice_headers,
            )
            self.assertEqual(res.status_code, 200)
            self.assertEqual(res.headers["content-type"], expected_mime)
            self.assertEqual(res.headers.get("x-content-type-options"), "nosniff")
            self.assertEqual(detect_image_format(res.content)[0], expected_mime)
            with Image.open(io.BytesIO(res.content)) as decoded:
                self.assertEqual(decoded.format, expected_format)
                self.assertEqual(decoded.size, (1, 1))
                self.assertEqual(len(decoded.getexif()), 0)
            # Ensure private filesystem paths are never leaked in headers
            header_dump = " ".join(f"{k}:{v}" for k, v in res.headers.items())
            self.assertNotIn(str(self.storage.base_dir), header_dump)

        # Cross-user retrieval of an existing uploaded image -> 404
        self.assertEqual(
            self.client.get(
                f"/wardrobe/items/{item_id}/image",
                headers=bob_headers,
            ).status_code,
            404,
        )

        # Bob uploads his own image; Alice cannot access it by forging Bob's local:// reference
        bob_item = self.client.post(
            "/wardrobe/items",
            headers=bob_headers,
            json={"name": "Bob Hat", "category": "accessories"},
        ).json()
        bob_upload = self.client.post(
            f"/wardrobe/items/{bob_item['id']}/image",
            headers=bob_headers,
            files={"file": ("hat.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(bob_upload.status_code, 200)
        bob_ref = bob_upload.json()["image_url"]

        # Create a secret file outside base_dir to verify traversal cannot read it
        secret_file = self.storage.base_dir.parent / "secret.png"
        secret_file.write_bytes(VALID_PNG_BYTES)

        for bad_ref in (
            "local://../secret.png",
            "local://../../secret.png",
            "local://",
            "https://cdn.example.com/external.png",
            bob_ref,
        ):
            self._set_item_image_url_in_db(item_id, bad_ref)
            bad_res = self.client.get(
                f"/wardrobe/items/{item_id}/image",
                headers=alice_headers,
            )
            self.assertEqual(bad_res.status_code, 404)
            self.assertNotIn(str(self.storage.base_dir), bad_res.text)

        # Non-image bytes inside storage -> 404; missing file on disk -> 404
        reupload = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("clean.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(reupload.status_code, 200)
        stored_path = self.storage.resolve_reference(reupload.json()["image_url"])

        stored_path.write_bytes(b"corrupted-not-an-image")
        self.assertEqual(
            self.client.get(f"/wardrobe/items/{item_id}/image", headers=alice_headers).status_code,
            404,
        )

        stored_path.unlink()
        self.assertEqual(
            self.client.get(f"/wardrobe/items/{item_id}/image", headers=alice_headers).status_code,
            404,
        )

        # Directory reference inside item folder -> 404
        for dir_ref in (
            f"local://users/{alice_id}/items/{item_id}",
            f"local://users/{alice_id}/items/{item_id}/",
        ):
            self._set_item_image_url_in_db(item_id, dir_ref)
            self.assertEqual(
                self.client.get(f"/wardrobe/items/{item_id}/image", headers=alice_headers).status_code,
                404,
            )

        # Symlink inside item folder pointing outside base_dir -> 404
        symlink_path = stored_path.parent / "escape.png"
        os.symlink(secret_file, symlink_path)
        self._set_item_image_url_in_db(
            item_id,
            f"local://users/{alice_id}/items/{item_id}/escape.png",
        )
        symlink_res = self.client.get(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
        )
        self.assertEqual(symlink_res.status_code, 404)
        self.assertNotIn(str(self.storage.base_dir), symlink_res.text)

    def test_patch_image_url_cleanup_and_safety(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice-cleanup@example.com", "Alice")
        bob_id, bob_headers = self._register_and_login("bob-cleanup@example.com", "Bob")

        item1 = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Cashmere Sweater", "category": "tops"},
        ).json()
        item1_id = item1["id"]

        item2 = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Silk Skirt", "category": "bottoms"},
        ).json()
        item2_id = item2["id"]

        bob_item = self.client.post(
            "/wardrobe/items",
            headers=bob_headers,
            json={"name": "Bob Jacket", "category": "outerwear"},
        ).json()
        bob_item_id = bob_item["id"]

        # Upload initial images for Alice's item1, Alice's item2, and Bob's item
        upload1 = self.client.post(
            f"/wardrobe/items/{item1_id}/image",
            headers=alice_headers,
            files={"file": ("sweater.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload1.status_code, 200)
        ref1 = upload1.json()["image_url"]
        path1 = self.storage.resolve_reference(ref1)
        self.assertTrue(path1.is_file())

        upload_item2 = self.client.post(
            f"/wardrobe/items/{item2_id}/image",
            headers=alice_headers,
            files={"file": ("skirt.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload_item2.status_code, 200)
        ref_item2 = upload_item2.json()["image_url"]
        path_item2 = self.storage.resolve_reference(ref_item2)

        upload_bob = self.client.post(
            f"/wardrobe/items/{bob_item_id}/image",
            headers=bob_headers,
            files={"file": ("jacket.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload_bob.status_code, 200)
        ref_bob = upload_bob.json()["image_url"]
        path_bob = self.storage.resolve_reference(ref_bob)

        # 1. PATCH without image_url keeps existing file intact
        no_img_patch = self.client.patch(
            f"/wardrobe/items/{item1_id}",
            headers=alice_headers,
            json={"brand": "Uniqlo"},
        )
        self.assertEqual(no_img_patch.status_code, 200)
        self.assertTrue(path1.is_file())

        # 2. PATCH attempting to submit local:// directly returns 422 and keeps existing file intact
        same_img_patch = self.client.patch(
            f"/wardrobe/items/{item1_id}",
            headers=alice_headers,
            json={"image_url": ref1},
        )
        self.assertEqual(same_img_patch.status_code, 422)
        self.assertTrue(path1.is_file())

        # 3. Failed validation or DB commit failure preserves old file
        bad_patch = self.client.patch(
            f"/wardrobe/items/{item1_id}",
            headers=alice_headers,
            json={"name": None, "image_url": None},
        )
        self.assertEqual(bad_patch.status_code, 422)
        self.assertTrue(path1.is_file())

        with patch.object(
            Session,
            "commit",
            side_effect=OperationalError("COMMIT", {}, Exception("simulated commit failure")),
        ):
            with self.assertRaises(OperationalError):
                self.client.patch(
                    f"/wardrobe/items/{item1_id}",
                    headers=alice_headers,
                    json={"image_url": None},
                )
        self.assertTrue(path1.is_file())
        self.assertEqual(
            self.client.get(f"/wardrobe/items/{item1_id}", headers=alice_headers).json()["image_url"],
            ref1,
        )

        # 4. PATCH to null cleans up old local:// file after DB commit
        clear_patch = self.client.patch(
            f"/wardrobe/items/{item1_id}",
            headers=alice_headers,
            json={"image_url": None},
        )
        self.assertEqual(clear_patch.status_code, 200)
        self.assertIsNone(clear_patch.json()["image_url"])
        self.assertFalse(path1.exists())

        # 5. Re-upload then PATCH to external URL cleans up old local:// file
        upload2 = self.client.post(
            f"/wardrobe/items/{item1_id}/image",
            headers=alice_headers,
            files={"file": ("sweater.jpg", VALID_JPEG_BYTES, "image/jpeg")},
        )
        self.assertEqual(upload2.status_code, 200)
        ref2 = upload2.json()["image_url"]
        path2 = self.storage.resolve_reference(ref2)
        self.assertTrue(path2.is_file())

        ext_patch = self.client.patch(
            f"/wardrobe/items/{item1_id}",
            headers=alice_headers,
            json={"image_url": "https://cdn.example.com/sweater.jpg"},
        )
        self.assertEqual(ext_patch.status_code, 200)
        self.assertEqual(ext_patch.json()["image_url"], "https://cdn.example.com/sweater.jpg")
        self.assertFalse(path2.exists())

        # 6. Storage-level cleanup with server-managed local:// replacement deletes old, preserves new
        upload3 = self.client.post(
            f"/wardrobe/items/{item1_id}/image",
            headers=alice_headers,
            files={"file": ("v3.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload3.status_code, 200)
        ref3 = upload3.json()["image_url"]
        path3 = self.storage.resolve_reference(ref3)

        upload4 = self.client.post(
            f"/wardrobe/items/{item1_id}/image",
            headers=alice_headers,
            files={"file": ("v4.jpg", VALID_JPEG_BYTES, "image/jpeg")},
        )
        self.assertEqual(upload4.status_code, 200)
        new_local_path = self.storage.resolve_reference(upload4.json()["image_url"])
        self.assertFalse(path3.exists())
        self.assertTrue(new_local_path.is_file())

        # 7. Clearing or replacing a cross-user or cross-item local:// ref must NEVER delete their file
        for foreign_ref in (ref_bob, ref_item2):
            self._set_item_image_url_in_db(item1_id, foreign_ref)
            self.assertEqual(
                self.client.patch(
                    f"/wardrobe/items/{item1_id}",
                    headers=alice_headers,
                    json={"image_url": None},
                ).status_code,
                200,
            )
            self.assertTrue(path_bob.is_file())
            self.assertTrue(path_item2.is_file())

        # 8. Post-commit OSError during storage cleanup logs warning and does not fail request with 500
        upload5 = self.client.post(
            f"/wardrobe/items/{item1_id}/image",
            headers=alice_headers,
            files={"file": ("v5.png", VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload5.status_code, 200)
        with (
            patch.object(Path, "unlink", side_effect=PermissionError("locked")),
            self.assertLogs("app.services.storage", level="WARNING") as log_ctx,
        ):
            clear_err_res = self.client.patch(
                f"/wardrobe/items/{item1_id}",
                headers=alice_headers,
                json={"image_url": None},
            )
        self.assertEqual(clear_err_res.status_code, 200)
        self.assertIsNone(clear_err_res.json()["image_url"])
        self.assertTrue(any("Failed to remove private image file" in msg for msg in log_ctx.output))

    def test_upload_image_sanitizes_metadata_preserves_orientation_alpha_and_blocks_bombs(self) -> None:
        from PIL import Image, PngImagePlugin

        os.environ["MAX_IMAGE_UPLOAD_BYTES"] = str(5 * 1024 * 1024)
        get_settings.cache_clear()
        _uid, alice_headers = self._register_and_login("alice-exif@example.com", "Alice")
        item_id = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Silk Blouse", "category": "shirt"},
        ).json()["id"]

        # 1. JPEG with EXIF Orientation=6 (rotated 90 deg CW: raw 2x4 -> transposed 4x2) + GPS tag
        raw_jpeg_img = Image.new("RGB", (2, 4), (120, 40, 200))
        exif = raw_jpeg_img.getexif()
        exif[0x0112] = 6  # Orientation: Rotate 270 CW
        exif[0x010F] = "SecretPhoneMaker"
        exif[0x8825] = {2: (37.0, 46.0, 0.0)}  # GPSInfo IFD
        jpeg_buf = io.BytesIO()
        raw_jpeg_img.save(jpeg_buf, format="JPEG", exif=exif.tobytes())
        jpeg_with_exif = jpeg_buf.getvalue()
        self.assertGreater(len(Image.open(io.BytesIO(jpeg_with_exif)).getexif()), 0)

        res_jpeg = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("photo.jpg", jpeg_with_exif, "image/jpeg")},
        )
        self.assertEqual(res_jpeg.status_code, 200)
        fetched_jpeg = self.client.get(f"/wardrobe/items/{item_id}/image", headers=alice_headers)
        self.assertEqual(fetched_jpeg.status_code, 200)
        with Image.open(io.BytesIO(fetched_jpeg.content)) as stored_jpeg:
            self.assertEqual(stored_jpeg.format, "JPEG")
            self.assertEqual(stored_jpeg.size, (4, 2))
            self.assertEqual(len(stored_jpeg.getexif()), 0)
            self.assertNotIn("exif", stored_jpeg.info)
            self.assertNotIn(b"SecretPhoneMaker", fetched_jpeg.content)

        # 2. PNG with alpha channel and tEXt metadata preserves alpha and strips text chunks
        png_info = PngImagePlugin.PngInfo()
        png_info.add_text("Author", "PrivateGPSLocation")
        png_buf = io.BytesIO()
        Image.new("RGBA", (3, 2), (10, 20, 30, 128)).save(png_buf, format="PNG", pnginfo=png_info)
        res_png = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("alpha.png", png_buf.getvalue(), "image/png")},
        )
        self.assertEqual(res_png.status_code, 200)
        fetched_png = self.client.get(f"/wardrobe/items/{item_id}/image", headers=alice_headers)
        with Image.open(io.BytesIO(fetched_png.content)) as stored_png:
            self.assertEqual(stored_png.format, "PNG")
            self.assertEqual(stored_png.mode, "RGBA")
            self.assertEqual(stored_png.getpixel((0, 0))[3], 128)
            self.assertNotIn("Author", stored_png.info)
            self.assertNotIn(b"PrivateGPSLocation", fetched_png.content)

        # 3. Malformed / truncated magic-byte payload returns 400
        malformed_png = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15c4"
        bad_res = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("broken.png", malformed_png, "image/png")},
        )
        self.assertEqual(bad_res.status_code, 400)

        # 4. Decompression-bomb / oversized pixel dimension (> 25M pixels) rejected before decoding
        import struct
        import zlib

        ihdr_data = struct.pack(">IIBBBBB", 6000, 6000, 8, 2, 0, 0, 0)
        ihdr_chunk = (
            struct.pack(">I", len(ihdr_data))
            + b"IHDR"
            + ihdr_data
            + struct.pack(">I", zlib.crc32(b"IHDR" + ihdr_data) & 0xFFFFFFFF)
        )
        bomb_png = b"\x89PNG\r\n\x1a\n" + ihdr_chunk + b"\x00\x00\x00\x00IEND\xaeB`\x82"
        bomb_res = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=alice_headers,
            files={"file": ("bomb.png", bomb_png, "image/png")},
        )
        self.assertEqual(bomb_res.status_code, 400)

    def test_analyze_wardrobe_embedding_integrity_error_race_retries_cleanly(self) -> None:
        os.environ["VISION_ENABLED"] = "true"
        get_settings.cache_clear()
        try:
            _uid, alice_headers = self._register_and_login("alice-emb-race@example.com", "Alice")
            item = self.client.post(
                "/wardrobe/items",
                headers=alice_headers,
                json={"name": "Denim Jacket", "category": "outerwear"},
            ).json()
            item_id = item["id"]
            self.assertEqual(
                self.client.post(
                    f"/wardrobe/items/{item_id}/image",
                    headers=alice_headers,
                    files={"file": ("jacket.png", VALID_PNG_BYTES, "image/png")},
                ).status_code,
                200,
            )

            vec_winner = [0.01] * 2048
            vec_loser = [0.02] * 2048
            analysis_payload = {
                "category": "jacket",
                "predicted_category": "jacket",
                "confidence": 0.91,
                "is_uncertain": False,
                "color": "indigo",
                "color_palette_names": ["indigo"],
                "dominant_hex_codes": ["#203050"],
                "embedding": vec_loser,
                "classification_details": {
                    "backbone": "resnet50",
                    "has_trained_head": True,
                    "top_predictions": [],
                },
            }

            orig_commit = Session.commit
            race_triggered = False

            def _racing_commit(session_self: Session) -> None:
                nonlocal race_triggered
                if not race_triggered:
                    pending_embs = [
                        obj for obj in session_self.new if isinstance(obj, ClothingItemEmbedding)
                    ]
                    if pending_embs:
                        race_triggered = True
                        pending = pending_embs[0]
                        # Simulate a concurrent worker inserting the same (item, model_version) row first.
                        with self.SessionLocal() as competitor_db:
                            competitor_db.add(
                                ClothingItemEmbedding(
                                    user_id=pending.user_id,
                                    clothing_item_id=pending.clothing_item_id,
                                    model_name="resnet50",
                                    model_version=pending.model_version,
                                    embedding_dim=2048,
                                    embedding=vec_winner,
                                    source_image_ref=pending.source_image_ref,
                                )
                            )
                            competitor_db.commit()
                        raise IntegrityError("INSERT INTO clothing_item_embeddings", {}, Exception("unique"))
                return orig_commit(session_self)

            with (
                patch(
                    "app.api.routes.wardrobe.analyze_wardrobe_item_image",
                    new=AsyncMock(return_value=analysis_payload),
                ),
                patch.object(Session, "commit", new=_racing_commit),
            ):
                res = self.client.post(
                    f"/wardrobe/items/{item_id}/analyze",
                    headers=alice_headers,
                    json={"include_embedding": True, "apply_suggestions": True},
                )

            self.assertTrue(race_triggered)
            self.assertEqual(res.status_code, 200)
            body = res.json()
            self.assertTrue(body["embedding_persisted"])
            self.assertTrue(body["applied"])
            self.assertEqual(body["item"]["category"], "jacket")
            with self.SessionLocal() as verify_db:
                from sqlalchemy import select

                rows = verify_db.scalars(
                    select(ClothingItemEmbedding).where(
                        ClothingItemEmbedding.clothing_item_id == uuid.UUID(item_id)
                    )
                ).all()
                self.assertEqual(len(rows), 1)
                self.assertAlmostEqual(float(rows[0].embedding[0]), 0.02, places=5)
        finally:
            os.environ.pop("VISION_ENABLED", None)
            get_settings.cache_clear()
