import os
import secrets
import unittest
import uuid
from collections.abc import Generator
from datetime import timedelta

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event, select
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.core.security import create_access_token, verify_password
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.user import User


class AuthModuleTests(unittest.TestCase):
    """End-to-end tests for authentication endpoints and security helpers."""

    def setUp(self) -> None:
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        self._prev_algo = os.environ.get("JWT_ALGORITHM")
        self._prev_expire = os.environ.get("ACCESS_TOKEN_EXPIRE_MINUTES")

        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ["JWT_ALGORITHM"] = "HS256"
        os.environ["ACCESS_TOKEN_EXPIRE_MINUTES"] = "30"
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

        for key, prev_val in [
            ("JWT_SECRET_KEY", self._prev_secret),
            ("JWT_ALGORITHM", self._prev_algo),
            ("ACCESS_TOKEN_EXPIRE_MINUTES", self._prev_expire),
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
