import os
import secrets
import unittest
from collections.abc import Generator
from unittest.mock import MagicMock

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import Settings, get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app, create_app


class SecurityHardeningTests(unittest.TestCase):
    """Tests for CORS, auth rate limiting, JWT startup checks, and DB health checks."""

    def setUp(self) -> None:
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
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
        get_settings.cache_clear()

    def test_cors_allows_configured_origins_and_rejects_unlisted_or_wildcard_with_credentials(self) -> None:
        # Allowed origin on preflight and GET
        preflight = self.client.options(
            "/auth/login",
            headers={
                "Origin": "http://localhost:3000",
                "Access-Control-Request-Method": "POST",
                "Access-Control-Request-Headers": "Authorization, Content-Type",
            },
        )
        self.assertEqual(preflight.status_code, 200)
        self.assertEqual(preflight.headers.get("access-control-allow-origin"), "http://localhost:3000")
        self.assertEqual(preflight.headers.get("access-control-allow-credentials"), "true")

        # Disallowed origin does not receive ACAO header
        disallowed = self.client.get("/", headers={"Origin": "https://evil.example.com"})
        self.assertEqual(disallowed.status_code, 200)
        self.assertIsNone(disallowed.headers.get("access-control-allow-origin"))

        # Custom comma-separated origins work cleanly
        custom_settings = Settings(
            _env_file=None,
            JWT_SECRET_KEY=secrets.token_hex(32),
            CORS_ALLOWED_ORIGINS="https://app.rewear.ai, https://staging.rewear.ai",
        )
        custom_app = create_app(custom_settings)
        with TestClient(custom_app) as custom_client:
            ok_res = custom_client.get("/", headers={"Origin": "https://app.rewear.ai"})
            self.assertEqual(ok_res.headers.get("access-control-allow-origin"), "https://app.rewear.ai")
            self.assertEqual(ok_res.headers.get("access-control-allow-credentials"), "true")
            blocked_res = custom_client.get("/", headers={"Origin": "http://localhost:3000"})
            self.assertIsNone(blocked_res.headers.get("access-control-allow-origin"))

        # Wildcard origin with credentials enabled must be rejected
        wildcard_settings = Settings(
            _env_file=None,
            JWT_SECRET_KEY=secrets.token_hex(32),
            CORS_ALLOWED_ORIGINS="*",
            CORS_ALLOW_CREDENTIALS=True,
        )
        with self.assertRaises(RuntimeError):
            create_app(wildcard_settings)

        # Malformed, non-list JSON, or invalid origin URLs must be rejected
        for bad_origins in (
            "[invalid-json",
            '{"origin": "https://app.rewear.ai"}',
            "[123]",
            "not-a-valid-origin",
        ):
            with self.subTest(bad_origins=bad_origins):
                bad_cors_settings = Settings(
                    _env_file=None,
                    JWT_SECRET_KEY=secrets.token_hex(32),
                    CORS_ALLOWED_ORIGINS=bad_origins,
                )
                with self.assertRaises(RuntimeError):
                    create_app(bad_cors_settings)

        # Valid JSON list origins and empty origins work as expected
        json_settings = Settings(
            _env_file=None,
            JWT_SECRET_KEY=secrets.token_hex(32),
            CORS_ALLOWED_ORIGINS='["https://mobile.rewear.ai"]',
        )
        json_app = create_app(json_settings)
        with TestClient(json_app) as json_client:
            json_res = json_client.get("/", headers={"Origin": "https://mobile.rewear.ai"})
            self.assertEqual(json_res.headers.get("access-control-allow-origin"), "https://mobile.rewear.ai")

        empty_settings = Settings(
            _env_file=None,
            JWT_SECRET_KEY=secrets.token_hex(32),
            CORS_ALLOWED_ORIGINS="   ",
        )
        self.assertEqual(empty_settings.get_cors_allowed_origins(), [])

    def test_auth_register_and_login_rate_limits(self) -> None:
        # POST /auth/register allows 5 requests per minute, rejects 6th with 429
        for idx in range(5):
            res = self.client.post(
                "/auth/register",
                json={
                    "email": f"ratelimit{idx}@example.com",
                    "full_name": "Rate Test",
                    "password": "StrongPassword!123",
                },
            )
            self.assertEqual(res.status_code, 201)

        limited_register = self.client.post(
            "/auth/register",
            headers={"Origin": "http://localhost:3000"},
            json={
                "email": "ratelimit5@example.com",
                "full_name": "Rate Test",
                "password": "StrongPassword!123",
            },
        )
        self.assertEqual(limited_register.status_code, 429)
        self.assertEqual(
            limited_register.headers.get("access-control-allow-origin"),
            "http://localhost:3000",
        )
        self.assertEqual(
            limited_register.headers.get("access-control-allow-credentials"),
            "true",
        )

        # POST /auth/login allows 10 requests per minute, rejects 11th with 429
        for _ in range(10):
            res = self.client.post(
                "/auth/login",
                json={"email": "ratelimit0@example.com", "password": "WrongPassword!1"},
            )
            self.assertEqual(res.status_code, 401)

        limited_login = self.client.post(
            "/auth/login",
            headers={"Origin": "http://localhost:3000"},
            json={"email": "ratelimit0@example.com", "password": "WrongPassword!1"},
        )
        self.assertEqual(limited_login.status_code, 429)
        self.assertEqual(
            limited_login.headers.get("access-control-allow-origin"),
            "http://localhost:3000",
        )
        self.assertEqual(
            limited_login.headers.get("access-control-allow-credentials"),
            "true",
        )

    def test_startup_rejects_missing_placeholder_or_weak_jwt_secret(self) -> None:
        invalid_secrets = [
            None,
            "",
            "   ",
            "<GENERATE_RANDOM_SECRET_KEY>",
            "changeme",
            "secret",
            "too-short-secret",
        ]
        for bad_secret in invalid_secrets:
            bad_settings = Settings(_env_file=None, JWT_SECRET_KEY=bad_secret)
            bad_app = create_app(bad_settings)
            with self.assertRaises(RuntimeError):
                with TestClient(bad_app):
                    pass

        valid_settings = Settings(_env_file=None, JWT_SECRET_KEY=secrets.token_hex(32))
        valid_app = create_app(valid_settings)
        with TestClient(valid_app) as valid_client:
            self.assertEqual(valid_client.get("/").status_code, 200)

    def test_health_endpoint_checks_database_connectivity(self) -> None:
        # Healthy overridden SQLite session
        healthy = self.client.get("/health")
        self.assertEqual(healthy.status_code, 200)
        self.assertEqual(healthy.json(), {"status": "ok"})

        # Simulate PostgreSQL unavailable / operational failure
        broken_session = MagicMock(spec=Session)
        broken_session.execute.side_effect = OperationalError(
            "SELECT 1",
            {},
            Exception("postgresql://user:secret@localhost:5432/rewear_ai connection refused"),
        )

        def override_broken_db() -> Generator[Session, None, None]:
            yield broken_session

        app.dependency_overrides[get_db] = override_broken_db
        unhealthy = self.client.get("/health")
        self.assertEqual(unhealthy.status_code, 503)
        self.assertEqual(
            unhealthy.json(),
            {"status": "unhealthy", "detail": "Database connection unavailable"},
        )
        self.assertNotIn("secret", unhealthy.text)

    def test_global_security_headers_and_production_docs_gating(self) -> None:
        # 1. Global security headers attached to API responses
        root_res = self.client.get("/")
        self.assertEqual(root_res.status_code, 200)
        self.assertEqual(root_res.headers.get("x-content-type-options"), "nosniff")
        self.assertEqual(root_res.headers.get("x-frame-options"), "DENY")
        self.assertEqual(root_res.headers.get("referrer-policy"), "no-referrer")

        # 2. Docs remain enabled outside production even when DEBUG=false
        dev_app = create_app(
            Settings(
                _env_file=None,
                JWT_SECRET_KEY=secrets.token_hex(32),
                ENVIRONMENT="development",
                DEBUG=False,
            )
        )
        with TestClient(dev_app) as dev_client:
            self.assertEqual(dev_client.get("/docs").status_code, 200)
            self.assertEqual(dev_client.get("/redoc").status_code, 200)
            self.assertEqual(dev_client.get("/openapi.json").status_code, 200)

        # 3. Docs, redoc, and openapi.json disabled when ENVIRONMENT=production and DEBUG=false
        prod_app = create_app(
            Settings(
                _env_file=None,
                JWT_SECRET_KEY=secrets.token_hex(32),
                ENVIRONMENT="production",
                DEBUG=False,
            )
        )
        with TestClient(prod_app) as prod_client:
            root_prod = prod_client.get("/")
            self.assertEqual(root_prod.status_code, 200)
            self.assertEqual(root_prod.headers.get("x-content-type-options"), "nosniff")
            self.assertEqual(prod_client.get("/docs").status_code, 404)
            self.assertEqual(prod_client.get("/redoc").status_code, 404)
            self.assertEqual(prod_client.get("/openapi.json").status_code, 404)

        # 4. Production with DEBUG=true allows docs explicitly
        prod_debug_app = create_app(
            Settings(
                _env_file=None,
                JWT_SECRET_KEY=secrets.token_hex(32),
                ENVIRONMENT="production",
                DEBUG=True,
            )
        )
        with TestClient(prod_debug_app) as prod_debug_client:
            self.assertEqual(prod_debug_client.get("/openapi.json").status_code, 200)

    def test_openapi_contract_security_and_response_codes(self) -> None:
        spec = self.client.get("/openapi.json").json()
        public_ops = {
            ("get", "/"),
            ("get", "/health"),
            ("post", "/auth/register"),
            ("post", "/auth/login"),
        }
        rate_limited_ops = {
            ("get", "/"),
            ("get", "/health"),
            ("post", "/auth/register"),
            ("post", "/auth/login"),
            ("post", "/auth/change-password"),
            ("delete", "/auth/me"),
            ("post", "/wardrobe/items/{item_id}/image"),
            ("post", "/wardrobe/items/{item_id}/analyze"),
            ("post", "/recommendations/outfits"),
            ("post", "/usage-predictions"),
            ("post", "/purchase-checks"),
        }

        discovered_ops: set[tuple[str, str]] = set()
        for path, path_item in spec["paths"].items():
            for method, op in path_item.items():
                if method.lower() not in {"get", "post", "put", "patch", "delete"}:
                    continue
                key = (method.lower(), path)
                discovered_ops.add(key)
                responses = op.get("responses", {})
                if key in public_ops:
                    self.assertNotIn("security", op)
                else:
                    self.assertIn("security", op, msg=f"Missing Bearer security in OpenAPI for {key}")
                    self.assertIn("401", responses, msg=f"Missing 401 doc for {key}")
                    self.assertIn("403", responses, msg=f"Missing 403 doc for {key}")
                if key in rate_limited_ops:
                    self.assertIn("429", responses, msg=f"Missing 429 doc for {key}")

        self.assertGreaterEqual(len(discovered_ops), 48)
        self.assertIn("409", spec["paths"]["/auth/register"]["post"]["responses"])
        self.assertIn("401", spec["paths"]["/auth/login"]["post"]["responses"])
        self.assertIn("403", spec["paths"]["/auth/login"]["post"]["responses"])

    def test_remote_image_ssrf_pinning_redirect_and_stream_limits(self) -> None:
        import io
        import socket
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch

        import httpcore2
        from PIL import Image

        from app.services.storage import LocalPrivateStorage

        png_buf = io.BytesIO()
        Image.new("RGB", (2, 2), (10, 120, 200)).save(png_buf, format="PNG")
        valid_png = png_buf.getvalue()

        with TemporaryDirectory() as tmpdir:
            storage = LocalPrivateStorage(Path(tmpdir))

            # 1. Embedded credentials rejected
            with self.assertRaises(ValueError):
                storage._read_remote_image("https://user:pass@93.184.216.34/pic.png", max_bytes=10240)

            # 2. Private, loopback, link-local, CGNAT, and IPv4-mapped IPv6 addresses rejected
            for bad_ip in ("127.0.0.1", "10.0.0.5", "169.254.169.254", "100.64.0.1", "::ffff:127.0.0.1"):
                with patch(
                    "app.services.storage.socket.getaddrinfo",
                    return_value=[(socket.AF_INET6 if ":" in bad_ip else socket.AF_INET, socket.SOCK_STREAM, 6, "", (bad_ip, 443))],
                ):
                    with self.assertRaises(ValueError):
                        storage._read_remote_image("https://cdn.example.com/item.png", max_bytes=10240)

            # Helper fake stream & client to test pinned backend and streaming guardrails
            class _FakeSocket:
                def __init__(self, peer_ip: str) -> None:
                    self._peer_ip = peer_ip

                def getpeername(self) -> tuple[str, int]:
                    return (self._peer_ip, 443)

            class _FakeNetworkStream:
                def __init__(self, peer_ip: str) -> None:
                    self._peer_ip = peer_ip
                    self.closed = False

                def get_extra_info(self, info: str):
                    return _FakeSocket(self._peer_ip) if info == "socket" else None

                def close(self) -> None:
                    self.closed = True

            # 3. DNS rebinding / unpinned peer IP rejected cleanly and stream closed
            fake_stream = _FakeNetworkStream("127.0.0.1")
            with patch(
                "app.services.storage.socket.getaddrinfo",
                return_value=[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 443))],
            ):
                class _FakeResp:
                    status_code = 200
                    headers = {}

                    def raise_for_status(self) -> None:
                        return None

                    def iter_bytes(self, chunk_size: int = 16384):
                        yield valid_png

                    def __enter__(self):
                        return self

                    def __exit__(self, *args):
                        return False

                def _invoke_connect_with_rebinding_peer(*, transport, follow_redirects, timeout, trust_env):
                    self.assertFalse(follow_redirects)
                    self.assertFalse(trust_env)
                    backend = transport._pool._network_backend
                    try:
                        with patch.object(
                            httpcore2._backends.sync.SyncBackend,
                            "connect_tcp",
                            return_value=fake_stream,
                        ):
                            backend.connect_tcp("cdn.example.com", 443)
                    except httpcore2.ConnectError as exc:
                        raise exc

                    class _NoopClient:
                        def __enter__(self):
                            return self

                        def __exit__(self, *args):
                            return False

                        def stream(self, method: str, url: str):
                            return _FakeResp()

                    return _NoopClient()

                with patch("app.services.storage.httpx2.Client", side_effect=_invoke_connect_with_rebinding_peer):
                    with self.assertRaises(ValueError):
                        storage._read_remote_image("https://cdn.example.com/item.png", max_bytes=10240)
            self.assertTrue(fake_stream.closed)

            # 4. Redirect 3xx response rejected even with public IP
            class _RedirectResp:
                status_code = 302
                headers = {"location": "http://127.0.0.1/latest/meta-data/"}

                def raise_for_status(self) -> None:
                    return None

                def iter_bytes(self, chunk_size: int = 16384):
                    return iter(())

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return False

            with (
                patch(
                    "app.services.storage.socket.getaddrinfo",
                    return_value=[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 443))],
                ),
                patch("app.services.storage.httpx2.Client") as mock_client_cls,
            ):
                mock_client = mock_client_cls.return_value.__enter__.return_value
                mock_client.stream.return_value = _RedirectResp()
                with self.assertRaises(ValueError):
                    storage._read_remote_image("https://cdn.example.com/redirect.png", max_bytes=10240)

            # 5. Streamed payload exceeding max_bytes without Content-Length aborts early
            chunks_consumed = 0

            class _OversizedStreamResp:
                status_code = 200
                headers = {}

                def raise_for_status(self) -> None:
                    return None

                def iter_bytes(self, chunk_size: int = 16384):
                    nonlocal chunks_consumed
                    for _ in range(10):
                        chunks_consumed += 1
                        yield b"x" * 600

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return False

            with (
                patch(
                    "app.services.storage.socket.getaddrinfo",
                    return_value=[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 443))],
                ),
                patch("app.services.storage.httpx2.Client") as mock_client_cls,
            ):
                mock_client = mock_client_cls.return_value.__enter__.return_value
                mock_client.stream.return_value = _OversizedStreamResp()
                with self.assertRaises(ValueError):
                    storage._read_remote_image("https://cdn.example.com/huge.png", max_bytes=1024)
            self.assertEqual(chunks_consumed, 2)

            # 6. Pinned backend connects to pinned IP while preserving original host for TLS SNI
            valid_stream = _FakeNetworkStream("93.184.216.34")
            observed_connect_targets: list[str] = []

            class _ValidResp:
                status_code = 200
                headers = {"content-length": str(len(valid_png))}

                def raise_for_status(self) -> None:
                    return None

                def iter_bytes(self, chunk_size: int = 16384):
                    yield valid_png

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return False

            with patch(
                "app.services.storage.socket.getaddrinfo",
                return_value=[(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 443))],
            ):
                def _verify_pinned_client(*, transport, follow_redirects, timeout, trust_env):
                    self.assertFalse(follow_redirects)
                    self.assertFalse(trust_env)
                    backend = transport._pool._network_backend
                    with patch.object(
                        httpcore2._backends.sync.SyncBackend,
                        "connect_tcp",
                        side_effect=lambda h, p, **kw: (observed_connect_targets.append(h), valid_stream)[1],
                    ):
                        stream_out = backend.connect_tcp("cdn.example.com", 443)
                    self.assertIs(stream_out, valid_stream)

                    class _OkClient:
                        def __enter__(self):
                            return self

                        def __exit__(self, *args):
                            return False

                        def stream(self, method: str, url: str):
                            return _ValidResp()

                    return _OkClient()

                with patch("app.services.storage.httpx2.Client", side_effect=_verify_pinned_client):
                    img_bytes, img_mime = storage._read_remote_image(
                        "https://cdn.example.com/ok.png",
                        max_bytes=10240,
                    )
            self.assertEqual(observed_connect_targets, ["93.184.216.34"])
            self.assertEqual(img_mime, "image/png")
            self.assertTrue(img_bytes.startswith(b"\x89PNG\r\n\x1a\n"))
