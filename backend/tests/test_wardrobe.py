import os
import secrets
import tempfile
import unittest
import uuid
from collections.abc import Generator
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event
from sqlalchemy.exc import OperationalError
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
from app.services.storage import LocalPrivateStorage

# Minimal valid image headers/signatures for magic-byte validation tests
VALID_PNG_BYTES = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15c4"
VALID_JPEG_BYTES = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
VALID_WEBP_BYTES = b"RIFF\x18\x00\x00\x00WEBP" + (b"\x00" * 16)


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

        # Upload PNG, JPEG, WebP and verify owner retrieval returns exact bytes and MIME type
        for filename, payload, expected_mime in (
            ("scarf.png", VALID_PNG_BYTES, "image/png"),
            ("scarf.jpg", VALID_JPEG_BYTES, "image/jpeg"),
            ("scarf.webp", VALID_WEBP_BYTES, "image/webp"),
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
            self.assertEqual(res.content, payload)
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
