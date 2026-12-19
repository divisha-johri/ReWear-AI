import os
import secrets
import shutil
import tempfile
import unittest
import uuid
from collections.abc import Generator
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event, select
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.core.security import create_access_token, decode_access_token, verify_password
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.clothing_item import ClothingItem
from app.models.clothing_item_embedding import ClothingItemEmbedding
from app.models.outfit import Outfit
from app.models.outfit_item import OutfitItem
from app.models.purchase_check import PurchaseCheck
from app.models.recommendation import Recommendation
from app.models.usage_prediction import UsagePrediction
from app.models.user import User
from app.models.wear_log import WearLog
from app.services.storage import LocalPrivateStorage

_VALID_PNG_BYTES = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
    b"\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\xc9\xfe\x92\xef"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class AuthModuleTests(unittest.TestCase):
    """End-to-end tests for authentication endpoints and security helpers."""

    def setUp(self) -> None:
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        self._prev_algo = os.environ.get("JWT_ALGORITHM")
        self._prev_expire = os.environ.get("ACCESS_TOKEN_EXPIRE_MINUTES")
        self._prev_media_dir = os.environ.get("MEDIA_STORAGE_DIR")
        self._media_tmpdir = tempfile.TemporaryDirectory()

        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["JWT_ALGORITHM"] = "HS256"
        os.environ["ACCESS_TOKEN_EXPIRE_MINUTES"] = "30"
        os.environ["MEDIA_STORAGE_DIR"] = self._media_tmpdir.name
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
        Base.metadata.drop_all(bind=self.engine)
        self.engine.dispose()
        self._media_tmpdir.cleanup()

        for key, prev_val in [
            ("JWT_SECRET_KEY", self._prev_secret),
            ("JWT_ALGORITHM", self._prev_algo),
            ("ACCESS_TOKEN_EXPIRE_MINUTES", self._prev_expire),
            ("MEDIA_STORAGE_DIR", self._prev_media_dir),
        ]:
            if prev_val is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = prev_val
        get_settings.cache_clear()

    def test_existing_endpoints_preserved(self) -> None:
        root_res = self.client.get("/")
        self.assertEqual(root_res.status_code, 200)
        self.assertEqual(root_res.json(), {"message": "ReWear AI backend is running"})

        health_res = self.client.get("/health")
        self.assertEqual(health_res.status_code, 200)
        self.assertEqual(health_res.json(), {"status": "ok"})

    def test_register_hashes_password_with_argon2_and_hides_hash(self) -> None:
        raw_password = "StrongPassword!123"
        res = self.client.post(
            "/auth/register",
            json={
                "email": "Divisha@Example.com",
                "full_name": "Divisha Johri",
                "password": raw_password,
            },
        )
        self.assertEqual(res.status_code, 201)
        data = res.json()
        self.assertEqual(data["email"], "divisha@example.com")
        self.assertEqual(data["full_name"], "Divisha Johri")
        self.assertTrue(data["is_active"])
        self.assertNotIn("password", data)
        self.assertNotIn("password_hash", data)

        with self.SessionLocal() as db:
            user = db.scalar(select(User).where(User.email == "divisha@example.com"))
            self.assertIsNotNone(user)
            assert user is not None
            self.assertIsNotNone(user.password_hash)
            assert user.password_hash is not None
            self.assertTrue(user.password_hash.startswith("$argon2"))
            self.assertNotEqual(user.password_hash, raw_password)
            self.assertTrue(verify_password(raw_password, user.password_hash))

    def test_register_duplicate_email_rejected(self) -> None:
        payload = {
            "email": "alice@example.com",
            "full_name": "Alice",
            "password": "ValidPassword123",
        }
        first = self.client.post("/auth/register", json=payload)
        self.assertEqual(first.status_code, 201)

        duplicate = self.client.post(
            "/auth/register",
            json={
                "email": "ALICE@example.com",
                "full_name": "Alice Duplicate",
                "password": "AnotherPassword123",
            },
        )
        self.assertEqual(duplicate.status_code, 409)

    def test_register_input_validation(self) -> None:
        short_pw = self.client.post(
            "/auth/register",
            json={"email": "bob@example.com", "full_name": "Bob", "password": "short"},
        )
        self.assertEqual(short_pw.status_code, 422)

        bad_email = self.client.post(
            "/auth/register",
            json={"email": "not-an-email", "full_name": "Bob", "password": "ValidPassword123"},
        )
        self.assertEqual(bad_email.status_code, 422)

    def test_login_and_get_me_success(self) -> None:
        register_res = self.client.post(
            "/auth/register",
            json={
                "email": "claire@example.com",
                "full_name": "Claire",
                "password": "MySecurePassword!99",
            },
        )
        self.assertEqual(register_res.status_code, 201)

        login_res = self.client.post(
            "/auth/login",
            json={
                "email": "Claire@Example.com",
                "password": "MySecurePassword!99",
            },
        )
        self.assertEqual(login_res.status_code, 200)
        token_data = login_res.json()
        self.assertEqual(token_data["token_type"], "bearer")
        self.assertEqual(token_data["expires_in"], 1800)
        self.assertTrue(token_data["access_token"])

        me_res = self.client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {token_data['access_token']}"},
        )
        self.assertEqual(me_res.status_code, 200)
        me_data = me_res.json()
        self.assertEqual(me_data["email"], "claire@example.com")
        self.assertEqual(me_data["full_name"], "Claire")
        self.assertNotIn("password", me_data)
        self.assertNotIn("password_hash", me_data)

    def test_login_incorrect_password_and_unknown_user(self) -> None:
        self.client.post(
            "/auth/register",
            json={
                "email": "dan@example.com",
                "full_name": "Dan",
                "password": "CorrectPassword!1",
            },
        )

        wrong_pw = self.client.post(
            "/auth/login",
            json={"email": "dan@example.com", "password": "WrongPassword!1"},
        )
        self.assertEqual(wrong_pw.status_code, 401)

        unknown_user = self.client.post(
            "/auth/login",
            json={"email": "nobody@example.com", "password": "CorrectPassword!1"},
        )
        self.assertEqual(unknown_user.status_code, 401)

    def test_protected_route_rejects_invalid_and_expired_tokens(self) -> None:
        register_res = self.client.post(
            "/auth/register",
            json={
                "email": "eva@example.com",
                "full_name": "Eva",
                "password": "EvaPassword!123",
            },
        )
        user_id = register_res.json()["id"]

        # Missing token
        missing = self.client.get("/auth/me")
        self.assertEqual(missing.status_code, 401)

        # Malformed token
        malformed = self.client.get(
            "/auth/me",
            headers={"Authorization": "Bearer not.a.valid.jwt"},
        )
        self.assertEqual(malformed.status_code, 401)

        # Wrong token type
        wrong_type = create_access_token(user_id, extra_claims={"type": "refresh"})
        wrong_type_res = self.client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {wrong_type}"},
        )
        self.assertEqual(wrong_type_res.status_code, 401)

        # Expired token
        expired_token = create_access_token(user_id, expires_delta=timedelta(seconds=-5))
        expired_res = self.client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {expired_token}"},
        )
        self.assertEqual(expired_res.status_code, 401)

        # Malformed or invalid token version claims rejected with 401
        for bad_tv in ("1", "0", -1, None, True, False, 1.5, [0], {"tv": 0}):
            with self.subTest(bad_tv=bad_tv):
                bad_tv_token = create_access_token(user_id, extra_claims={"tv": bad_tv})
                bad_tv_res = self.client.get(
                    "/auth/me",
                    headers={"Authorization": f"Bearer {bad_tv_token}"},
                )
                self.assertEqual(bad_tv_res.status_code, 401)

    def test_inactive_user_rejected(self) -> None:
        register_res = self.client.post(
            "/auth/register",
            json={
                "email": "inactive@example.com",
                "full_name": "Inactive User",
                "password": "InactivePassword!1",
            },
        )
        user_id = register_res.json()["id"]
        token = create_access_token(user_id)

        with self.SessionLocal() as db:
            user = db.get(User, uuid.UUID(user_id))
            assert user is not None
            user.is_active = False
            db.commit()

        login_res = self.client.post(
            "/auth/login",
            json={"email": "inactive@example.com", "password": "InactivePassword!1"},
        )
        self.assertEqual(login_res.status_code, 403)

        me_res = self.client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {token}"},
        )
        self.assertEqual(me_res.status_code, 403)

        patch_me_res = self.client.patch(
            "/auth/me",
            headers={"Authorization": f"Bearer {token}"},
            json={"full_name": "Should Fail"},
        )
        self.assertEqual(patch_me_res.status_code, 403)

    def test_patch_me_updates_profile_ignores_server_fields_and_enforces_validation(self) -> None:
        reg_alice = self.client.post(
            "/auth/register",
            json={
                "email": "alice-profile@example.com",
                "full_name": "Alice Original",
                "password": "AlicePassword!123",
            },
        )
        self.assertEqual(reg_alice.status_code, 201)
        alice_id = reg_alice.json()["id"]

        reg_bob = self.client.post(
            "/auth/register",
            json={
                "email": "bob-profile@example.com",
                "full_name": "Bob Original",
                "password": "BobPassword!123",
            },
        )
        self.assertEqual(reg_bob.status_code, 201)
        bob_id = reg_bob.json()["id"]

        alice_login = self.client.post(
            "/auth/login",
            json={"email": "alice-profile@example.com", "password": "AlicePassword!123"},
        )
        alice_headers = {"Authorization": f"Bearer {alice_login.json()['access_token']}"}

        bob_login = self.client.post(
            "/auth/login",
            json={"email": "bob-profile@example.com", "password": "BobPassword!123"},
        )
        bob_headers = {"Authorization": f"Bearer {bob_login.json()['access_token']}"}

        # Unauthenticated PATCH /auth/me -> 401
        self.assertEqual(
            self.client.patch("/auth/me", json={"full_name": "No Auth"}).status_code,
            401,
        )

        # Valid partial update + attempt to mutate server-managed fields (is_active, id, password_hash)
        update_res = self.client.patch(
            "/auth/me",
            headers=alice_headers,
            json={
                "id": bob_id,
                "is_active": False,
                "password_hash": "tampered-hash",
                "full_name": "  Alice Updated  ",
                "style_preferences": {"styles": ["minimal"], "preferred_colors": ["navy", "beige"]},
                "climate_zone": "  temperate  ",
            },
        )
        self.assertEqual(update_res.status_code, 200)
        updated = update_res.json()
        self.assertEqual(updated["id"], alice_id)
        self.assertTrue(updated["is_active"])
        self.assertEqual(updated["full_name"], "Alice Updated")
        self.assertEqual(
            updated["style_preferences"],
            {"styles": ["minimal"], "preferred_colors": ["navy", "beige"]},
        )
        self.assertEqual(updated["climate_zone"], "temperate")
        self.assertNotIn("password_hash", updated)

        # Same-user normalized email update succeeds; Bob's profile stays isolated
        same_email_res = self.client.patch(
            "/auth/me",
            headers=alice_headers,
            json={"email": "  ALICE-PROFILE@Example.COM "},
        )
        self.assertEqual(same_email_res.status_code, 200)
        self.assertEqual(same_email_res.json()["email"], "alice-profile@example.com")

        # Email update to Bob's email (case-insensitive) -> 409 Conflict
        dup_email_res = self.client.patch(
            "/auth/me",
            headers=alice_headers,
            json={"email": "BOB-PROFILE@example.com"},
        )
        self.assertEqual(dup_email_res.status_code, 409)

        # Email update to unused email -> normalized and usable for login
        new_email_res = self.client.patch(
            "/auth/me",
            headers=alice_headers,
            json={"email": "  Alice.New@Example.com  "},
        )
        self.assertEqual(new_email_res.status_code, 200)
        self.assertEqual(new_email_res.json()["email"], "alice.new@example.com")

        relogin = self.client.post(
            "/auth/login",
            json={"email": "alice.new@example.com", "password": "AlicePassword!123"},
        )
        self.assertEqual(relogin.status_code, 200)

        # Reject explicit null or invalid format for email -> 422
        for bad_payload in (
            {"email": None},
            {"email": "not-an-email"},
            {"email": "   "},
            {"full_name": "x" * 121},
            {"climate_zone": "y" * 101},
        ):
            self.assertEqual(
                self.client.patch("/auth/me", headers=alice_headers, json=bad_payload).status_code,
                422,
            )

        # Clearing nullable fields works cleanly
        clear_res = self.client.patch(
            "/auth/me",
            headers=alice_headers,
            json={"full_name": None, "style_preferences": None, "climate_zone": "   "},
        )
        self.assertEqual(clear_res.status_code, 200)
        cleared = clear_res.json()
        self.assertIsNone(cleared["full_name"])
        self.assertIsNone(cleared["style_preferences"])
        self.assertIsNone(cleared["climate_zone"])

        # Bob's profile remains completely unmodified
        bob_me = self.client.get("/auth/me", headers=bob_headers)
        self.assertEqual(bob_me.status_code, 200)
        self.assertEqual(bob_me.json()["full_name"], "Bob Original")
        self.assertEqual(bob_me.json()["email"], "bob-profile@example.com")

    def test_change_password_validation_security_and_rate_limit(self) -> None:
        reg = self.client.post(
            "/auth/register",
            json={
                "email": "alice-pw@example.com",
                "full_name": "Alice PW",
                "password": "OldPassword!123",
            },
        )
        self.assertEqual(reg.status_code, 201)
        user_id = reg.json()["id"]

        login = self.client.post(
            "/auth/login",
            json={"email": "alice-pw@example.com", "password": "OldPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        headers = {"Authorization": f"Bearer {login.json()['access_token']}"}

        # Unauthenticated rejected
        self.assertEqual(
            self.client.post(
                "/auth/change-password",
                json={"current_password": "OldPassword!123", "new_password": "NewPassword!456"},
            ).status_code,
            401,
        )

        # Reuse of current password rejected (422)
        self.assertEqual(
            self.client.post(
                "/auth/change-password",
                headers=headers,
                json={"current_password": "OldPassword!123", "new_password": "OldPassword!123"},
            ).status_code,
            422,
        )

        # Weak new password rejected (422)
        self.assertEqual(
            self.client.post(
                "/auth/change-password",
                headers=headers,
                json={"current_password": "OldPassword!123", "new_password": "short"},
            ).status_code,
            422,
        )

        # Wrong current_password rejected cleanly with 400 and preserves token_version
        wrong_res = self.client.post(
            "/auth/change-password",
            headers=headers,
            json={"current_password": "WrongPassword!999", "new_password": "NewPassword!456"},
        )
        self.assertEqual(wrong_res.status_code, 400)
        with self.SessionLocal() as db:
            db_user = db.get(User, uuid.UUID(user_id))
            assert db_user is not None
            self.assertEqual(db_user.token_version, 0)
        self.assertEqual(self.client.get("/auth/me", headers=headers).status_code, 200)

        # Successful password change hashes with Argon2, increments token_version, and invalidates old tokens
        ok_res = self.client.post(
            "/auth/change-password",
            headers=headers,
            json={"current_password": "OldPassword!123", "new_password": "NewPassword!456"},
        )
        self.assertEqual(ok_res.status_code, 200)
        self.assertEqual(ok_res.json(), {"message": "Password updated successfully"})

        with self.SessionLocal() as db:
            db_user = db.get(User, uuid.UUID(user_id))
            assert db_user is not None
            self.assertTrue(db_user.password_hash.startswith("$argon2"))
            self.assertTrue(verify_password("NewPassword!456", db_user.password_hash))
            self.assertEqual(db_user.token_version, 1)

        # Old token must be rejected immediately with 401
        self.assertEqual(self.client.get("/auth/me", headers=headers).status_code, 401)
        self.assertEqual(
            self.client.post(
                "/auth/change-password",
                headers=headers,
                json={"current_password": "NewPassword!456", "new_password": "AnotherPassword!789"},
            ).status_code,
            401,
        )

        self.assertEqual(
            self.client.post(
                "/auth/login",
                json={"email": "alice-pw@example.com", "password": "OldPassword!123"},
            ).status_code,
            401,
        )
        new_login = self.client.post(
            "/auth/login",
            json={"email": "alice-pw@example.com", "password": "NewPassword!456"},
        )
        self.assertEqual(new_login.status_code, 200)
        new_token = new_login.json()["access_token"]
        self.assertEqual(decode_access_token(new_token)["tv"], 1)
        new_headers = {"Authorization": f"Bearer {new_token}"}
        self.assertEqual(self.client.get("/auth/me", headers=new_headers).status_code, 200)

        # Rate limit (5/minute) triggers 429 on 6th active request
        limiter.reset()
        for _ in range(5):
            r = self.client.post(
                "/auth/change-password",
                headers=new_headers,
                json={"current_password": "WrongPassword!999", "new_password": "AnotherPassword!789"},
            )
            self.assertEqual(r.status_code, 400)
        self.assertEqual(
            self.client.post(
                "/auth/change-password",
                headers=new_headers,
                json={"current_password": "WrongPassword!999", "new_password": "AnotherPassword!789"},
            ).status_code,
            429,
        )

        # Inactive user blocked with 403
        limiter.reset()
        with self.SessionLocal() as db:
            db_user = db.get(User, uuid.UUID(user_id))
            assert db_user is not None
            db_user.is_active = False
            db.commit()
        self.assertEqual(
            self.client.post(
                "/auth/change-password",
                headers=new_headers,
                json={"current_password": "NewPassword!456", "new_password": "AnotherPassword!789"},
            ).status_code,
            403,
        )

    def test_password_change_invalidates_all_sessions_while_profile_update_preserves_them(self) -> None:
        reg = self.client.post(
            "/auth/register",
            json={
                "email": "tv-lifecycle@example.com",
                "full_name": "TV Lifecycle",
                "password": "FirstPassword!123",
            },
        )
        self.assertEqual(reg.status_code, 201)
        user_id = reg.json()["id"]

        # Two concurrent sessions issued at token_version=0
        login_one = self.client.post(
            "/auth/login",
            json={"email": "tv-lifecycle@example.com", "password": "FirstPassword!123"},
        )
        login_two = self.client.post(
            "/auth/login",
            json={"email": "tv-lifecycle@example.com", "password": "FirstPassword!123"},
        )
        self.assertEqual(login_one.status_code, 200)
        self.assertEqual(login_two.status_code, 200)
        token_one = login_one.json()["access_token"]
        token_two = login_two.json()["access_token"]
        self.assertEqual(decode_access_token(token_one)["tv"], 0)
        self.assertEqual(decode_access_token(token_two)["tv"], 0)

        headers_one = {"Authorization": f"Bearer {token_one}"}
        headers_two = {"Authorization": f"Bearer {token_two}"}

        # Legacy token without explicit tv claim works while token_version == 0
        import jwt as pyjwt

        settings = get_settings()
        legacy_token = pyjwt.encode(
            {
                "sub": user_id,
                "type": "access",
                "iat": datetime.now(timezone.utc),
                "exp": datetime.now(timezone.utc) + timedelta(minutes=15),
            },
            os.environ["JWT_SECRET_KEY"],
            algorithm=settings.JWT_ALGORITHM,
        )
        legacy_headers = {"Authorization": f"Bearer {legacy_token}"}
        self.assertEqual(self.client.get("/auth/me", headers=legacy_headers).status_code, 200)

        # Ordinary profile update does not increment token_version or invalidate sessions
        patch_res = self.client.patch(
            "/auth/me",
            headers=headers_one,
            json={"full_name": "Updated Name", "climate_zone": "temperate"},
        )
        self.assertEqual(patch_res.status_code, 200)
        with self.SessionLocal() as db:
            db_user = db.get(User, uuid.UUID(user_id))
            assert db_user is not None
            self.assertEqual(db_user.token_version, 0)
        self.assertEqual(self.client.get("/auth/me", headers=headers_one).status_code, 200)
        self.assertEqual(self.client.get("/auth/me", headers=headers_two).status_code, 200)
        self.assertEqual(self.client.get("/auth/me", headers=legacy_headers).status_code, 200)

        # Password change on session 1 invalidates session 1, session 2, and legacy v0 token
        pw_res = self.client.post(
            "/auth/change-password",
            headers=headers_one,
            json={"current_password": "FirstPassword!123", "new_password": "SecondPassword!456"},
        )
        self.assertEqual(pw_res.status_code, 200)

        for stale_headers in (headers_one, headers_two, legacy_headers):
            self.assertEqual(self.client.get("/auth/me", headers=stale_headers).status_code, 401)
            self.assertEqual(self.client.get("/wardrobe/items", headers=stale_headers).status_code, 401)

        # Fresh login with new password issues token_version=1 and works normally
        fresh_login = self.client.post(
            "/auth/login",
            json={"email": "tv-lifecycle@example.com", "password": "SecondPassword!456"},
        )
        self.assertEqual(fresh_login.status_code, 200)
        fresh_token = fresh_login.json()["access_token"]
        self.assertEqual(decode_access_token(fresh_token)["tv"], 1)
        fresh_headers = {"Authorization": f"Bearer {fresh_token}"}
        me_res = self.client.get("/auth/me", headers=fresh_headers)
        self.assertEqual(me_res.status_code, 200)
        self.assertEqual(me_res.json()["full_name"], "Updated Name")

        # Second password change increments token_version to 2 and invalidates v1 token
        pw_res_2 = self.client.post(
            "/auth/change-password",
            headers=fresh_headers,
            json={"current_password": "SecondPassword!456", "new_password": "ThirdPassword!789"},
        )
        self.assertEqual(pw_res_2.status_code, 200)
        self.assertEqual(self.client.get("/auth/me", headers=fresh_headers).status_code, 401)
        with self.SessionLocal() as db:
            db_user = db.get(User, uuid.UUID(user_id))
            assert db_user is not None
            self.assertEqual(db_user.token_version, 2)

        login_v2 = self.client.post(
            "/auth/login",
            json={"email": "tv-lifecycle@example.com", "password": "ThirdPassword!789"},
        )
        self.assertEqual(login_v2.status_code, 200)
        self.assertEqual(decode_access_token(login_v2.json()["access_token"])["tv"], 2)
        self.assertEqual(
            self.client.get(
                "/auth/me",
                headers={"Authorization": f"Bearer {login_v2.json()['access_token']}"},
            ).status_code,
            200,
        )

    def _seed_full_user_graph(self, email: str, password: str) -> tuple[uuid.UUID, dict[str, str], Path, Path]:
        reg = self.client.post(
            "/auth/register",
            json={"email": email, "full_name": email.split("@")[0], "password": password},
        )
        self.assertEqual(reg.status_code, 201)
        uid = uuid.UUID(reg.json()["id"])

        login = self.client.post("/auth/login", json={"email": email, "password": password})
        self.assertEqual(login.status_code, 200)
        headers = {"Authorization": f"Bearer {login.json()['access_token']}"}

        # Upload wardrobe item image via API
        item_res = self.client.post(
            "/wardrobe/items",
            headers=headers,
            json={"name": "Indigo Shirt", "category": "shirt"},
        )
        self.assertEqual(item_res.status_code, 201)
        item_id = uuid.UUID(item_res.json()["id"])

        upload_res = self.client.post(
            f"/wardrobe/items/{item_id}/image",
            headers=headers,
            files={"file": ("shirt.png", _VALID_PNG_BYTES, "image/png")},
        )
        self.assertEqual(upload_res.status_code, 200)
        item_ref = upload_res.json()["image_url"]

        storage = LocalPrivateStorage(Path(self._media_tmpdir.name))
        item_path = storage.resolve_reference(item_ref)
        check_id = uuid.uuid4()
        check_ref = storage.save_purchase_check_image(
            user_id=uid,
            check_id=check_id,
            data=_VALID_PNG_BYTES,
            extension=".png",
        )
        check_path = storage.resolve_reference(check_ref)

        with self.SessionLocal() as db:
            db.add(
                ClothingItemEmbedding(
                    user_id=uid,
                    clothing_item_id=item_id,
                    model_name="resnet50",
                    model_version="resnet50-imagenet-v1",
                    embedding_dim=2048,
                    embedding=[0.01] * 2048,
                    source_image_ref=item_ref,
                )
            )
            outfit = Outfit(user_id=uid, name="Daily Look")
            db.add(outfit)
            db.flush()
            db.add(OutfitItem(user_id=uid, outfit_id=outfit.id, clothing_item_id=item_id))
            db.add(WearLog(user_id=uid, clothing_item_id=item_id, outfit_id=outfit.id))
            db.add(WearLog(user_id=uid, outfit_id=outfit.id))
            db.add(
                Recommendation(
                    user_id=uid,
                    outfit_id=outfit.id,
                    recommendation_type="outfit",
                    title="Saved Look",
                    status="saved",
                )
            )
            db.add(
                UsagePrediction(
                    user_id=uid,
                    clothing_item_id=item_id,
                    prediction_horizon_days=30,
                    predicted_wears=4.0,
                )
            )
            db.add(
                PurchaseCheck(
                    id=check_id,
                    user_id=uid,
                    item_name="Candidate Jacket",
                    category="jacket",
                    image_url=check_ref,
                    verdict="unique",
                    redundancy_score=0.2,
                )
            )
            db.commit()

        return uid, headers, item_path, check_path

    def test_delete_me_confirmation_cascade_storage_cleanup_and_error_safety(self) -> None:
        alice_id, alice_headers, alice_item_path, alice_check_path = self._seed_full_user_graph(
            "alice-del@example.com",
            "AlicePassword!123",
        )
        bob_id, bob_headers, bob_item_path, bob_check_path = self._seed_full_user_graph(
            "bob-del@example.com",
            "BobPassword!123",
        )

        self.assertTrue(alice_item_path.is_file())
        self.assertTrue(alice_check_path.is_file())
        self.assertTrue(bob_item_path.is_file())
        self.assertTrue(bob_check_path.is_file())

        # 1. Unauthenticated and invalid confirmation / wrong password rejected safely
        self.assertEqual(
            self.client.request(
                "DELETE",
                "/auth/me",
                json={"password": "AlicePassword!123", "confirm": True},
            ).status_code,
            401,
        )
        self.assertEqual(
            self.client.request(
                "DELETE",
                "/auth/me",
                headers=alice_headers,
                json={"password": "AlicePassword!123", "confirm": False},
            ).status_code,
            422,
        )
        self.assertEqual(
            self.client.request(
                "DELETE",
                "/auth/me",
                headers=alice_headers,
                json={"password": "WrongPassword!999", "confirm": True},
            ).status_code,
            400,
        )

        # 2. DB commit failure preserves Alice's user, child rows, and private images
        with patch.object(Session, "commit", side_effect=OperationalError("DELETE", {}, Exception("db lock"))):
            with self.assertRaises(OperationalError):
                self.client.request(
                    "DELETE",
                    "/auth/me",
                    headers=alice_headers,
                    json={"password": "AlicePassword!123", "confirm": True},
                )
        self.assertTrue(alice_item_path.is_file())
        self.assertTrue(alice_check_path.is_file())
        with self.SessionLocal() as db:
            self.assertIsNotNone(db.get(User, alice_id))

        # 3. Successful deletion cascades all dependent DB rows and deletes Alice's stored images only
        del_res = self.client.request(
            "DELETE",
            "/auth/me",
            headers=alice_headers,
            json={"password": "AlicePassword!123", "confirm": True},
        )
        self.assertEqual(del_res.status_code, 204)

        self.assertFalse(alice_item_path.exists())
        self.assertFalse(alice_check_path.exists())
        self.assertFalse((Path(self._media_tmpdir.name) / "users" / str(alice_id)).exists())

        # Bob's files and DB records remain completely intact
        self.assertTrue(bob_item_path.is_file())
        self.assertTrue(bob_check_path.is_file())

        with self.SessionLocal() as db:
            self.assertIsNone(db.get(User, alice_id))
            for model_cls in (
                ClothingItem,
                ClothingItemEmbedding,
                Outfit,
                OutfitItem,
                WearLog,
                Recommendation,
                UsagePrediction,
                PurchaseCheck,
            ):
                self.assertEqual(
                    db.scalars(select(model_cls).where(model_cls.user_id == alice_id)).all(),
                    [],
                )
                expected_bob_count = 2 if model_cls is WearLog else 1
                self.assertEqual(
                    len(db.scalars(select(model_cls).where(model_cls.user_id == bob_id)).all()),
                    expected_bob_count,
                )

        # Deleted user's token and credentials no longer authenticate
        self.assertEqual(self.client.get("/auth/me", headers=alice_headers).status_code, 401)
        self.assertEqual(
            self.client.post(
                "/auth/login",
                json={"email": "alice-del@example.com", "password": "AlicePassword!123"},
            ).status_code,
            401,
        )

        # 4. Post-commit filesystem cleanup OSError logs warning without turning 204 into 500
        with (
            patch.object(shutil, "rmtree", side_effect=PermissionError("locked dir")),
            self.assertLogs("app.services.storage", level="WARNING") as log_ctx,
        ):
            bob_del = self.client.request(
                "DELETE",
                "/auth/me",
                headers=bob_headers,
                json={"password": "BobPassword!123", "confirm": True},
            )
        self.assertEqual(bob_del.status_code, 204)
        self.assertTrue(any("Failed to remove private storage directory" in msg for msg in log_ctx.output))
        with self.SessionLocal() as db:
            self.assertIsNone(db.get(User, bob_id))

    def test_patch_me_gender_preference_lifecycle(self) -> None:
        self.client.post(
            "/auth/register",
            json={"email": "gender-life@example.com", "full_name": "Original Name", "password": "Password!123"},
        )
        token = self.client.post(
            "/auth/login",
            json={"email": "gender-life@example.com", "password": "Password!123"},
        ).json()["access_token"]
        headers = {"Authorization": f"Bearer {token}"}

        # 1. Updating gender_preference independently
        res1 = self.client.patch("/auth/me", headers=headers, json={"gender_preference": "female"})
        self.assertEqual(res1.status_code, 200)
        self.assertEqual(res1.json()["gender_preference"], "female")
        self.assertEqual(res1.json()["style_preferences"], {"gender_preference": "female"})

        # 3. Updating style_preferences independently preserves gender_preference
        res2 = self.client.patch(
            "/auth/me",
            headers=headers,
            json={"style_preferences": {"styles": ["minimal"]}},
        )
        self.assertEqual(res2.status_code, 200)
        self.assertEqual(res2.json()["gender_preference"], "female")
        self.assertEqual(
            res2.json()["style_preferences"],
            {"styles": ["minimal"], "gender_preference": "female"},
        )

        # Updating style_preferences to null independently also preserves gender_preference
        res2b = self.client.patch("/auth/me", headers=headers, json={"style_preferences": None})
        self.assertEqual(res2b.status_code, 200)
        self.assertEqual(res2b.json()["gender_preference"], "female")
        self.assertEqual(res2b.json()["style_preferences"], {"gender_preference": "female"})

        # 5. Omitting both fields preserves both
        res3 = self.client.patch("/auth/me", headers=headers, json={"full_name": "Renamed User"})
        self.assertEqual(res3.status_code, 200)
        self.assertEqual(res3.json()["full_name"], "Renamed User")
        self.assertEqual(res3.json()["gender_preference"], "female")
        self.assertEqual(res3.json()["style_preferences"], {"gender_preference": "female"})

        # 4. Updating both fields together
        res4 = self.client.patch(
            "/auth/me",
            headers=headers,
            json={"style_preferences": {"styles": ["streetwear"]}, "gender_preference": "male"},
        )
        self.assertEqual(res4.status_code, 200)
        self.assertEqual(res4.json()["gender_preference"], "male")
        self.assertEqual(
            res4.json()["style_preferences"],
            {"styles": ["streetwear"], "gender_preference": "male"},
        )

        # 2. Explicitly clearing gender_preference via null preserves remaining style_preferences
        res5 = self.client.patch("/auth/me", headers=headers, json={"gender_preference": None})
        self.assertEqual(res5.status_code, 200)
        self.assertIsNone(res5.json()["gender_preference"])
        self.assertEqual(res5.json()["style_preferences"], {"styles": ["streetwear"]})

        # Explicitly clearing both style_preferences and gender_preference clears everything
        res6 = self.client.patch(
            "/auth/me",
            headers=headers,
            json={"style_preferences": None, "gender_preference": None},
        )
        self.assertEqual(res6.status_code, 200)
        self.assertIsNone(res6.json()["gender_preference"])
        self.assertIsNone(res6.json()["style_preferences"])
