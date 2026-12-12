from __future__ import annotations

import os
import secrets
import threading
import time
import uuid
from collections.abc import Generator
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path

import pytest
from alembic import command
from alembic.config import Config as AlembicConfig
from fastapi.testclient import TestClient
from sqlalchemy import Engine, inspect, select, text
from sqlalchemy.engine import URL, make_url
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, sessionmaker

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.session import create_db_engine, create_session_factory, get_db
from app.main import app
from app.models import (
    ClothingItem,
    ClothingItemEmbedding,
    Outfit,
    OutfitItem,
    PurchaseCheck,
    Recommendation,
    UsagePrediction,
    User,
    WearLog,
)
from app.services.wear_tracking import sync_clothing_items_wear_stats

_BACKEND_ROOT = Path(__file__).resolve().parents[1]
_ALEMBIC_INI = _BACKEND_ROOT / "alembic.ini"
POSTGRES_TEST_ENV_VAR = "POSTGRES_TEST_DATABASE_URL"


def _normalized_pg_target(raw_url: str) -> tuple[str, int, str]:
    parsed: URL = make_url(raw_url)
    return (
        (parsed.host or "localhost").lower(),
        parsed.port or 5432,
        (parsed.database or "").lower(),
    )


def resolve_postgres_test_database_url() -> str:
    """Resolve and strictly validate a dedicated PostgreSQL test database URL."""
    raw_test_url = (os.environ.get(POSTGRES_TEST_ENV_VAR) or "").strip()
    if not raw_test_url:
        pytest.skip(
            f"Set {POSTGRES_TEST_ENV_VAR} to a dedicated PostgreSQL test database "
            "to run PostgreSQL integration tests."
        )

    parsed_test = make_url(raw_test_url)
    if parsed_test.get_backend_name() != "postgresql":
        raise RuntimeError(
            f"{POSTGRES_TEST_ENV_VAR} must use a PostgreSQL URL, got backend {parsed_test.get_backend_name()!r}."
        )

    db_name = (parsed_test.database or "").strip()
    if not db_name or "test" not in db_name.lower():
        raise RuntimeError(
            f"{POSTGRES_TEST_ENV_VAR} database name ({db_name!r}) must contain 'test' "
            "to prevent destructive operations on non-test databases."
        )

    get_settings.cache_clear()
    dev_url = (os.environ.get("DATABASE_URL") or get_settings().DATABASE_URL).strip()
    if dev_url:
        try:
            if _normalized_pg_target(raw_test_url) == _normalized_pg_target(dev_url):
                raise RuntimeError(
                    f"Refusing to run destructive PostgreSQL integration tests against "
                    f"the configured development database ({db_name!r})."
                )
        except Exception as exc:
            if isinstance(exc, RuntimeError):
                raise

    return raw_test_url


def _make_alembic_config() -> AlembicConfig:
    cfg = AlembicConfig(str(_ALEMBIC_INI))
    cfg.set_main_option("script_location", str(_BACKEND_ROOT / "migrations"))
    return cfg


def _clean_schema_for_test_db(test_url: str, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("DATABASE_URL", test_url)
    get_settings.cache_clear()
    cfg = _make_alembic_config()
    command.downgrade(cfg, "base")
    command.upgrade(cfg, "head")


@pytest.fixture
def pg_test_url() -> str:
    return resolve_postgres_test_database_url()


@pytest.fixture
def pg_engine(pg_test_url: str) -> Generator[Engine, None, None]:
    engine = create_db_engine(pg_test_url)
    try:
        yield engine
    finally:
        engine.dispose()


@pytest.fixture
def pg_migrated_session_factory(
    pg_test_url: str,
    pg_engine: Engine,
    monkeypatch: pytest.MonkeyPatch,
) -> Generator[sessionmaker[Session], None, None]:
    _clean_schema_for_test_db(pg_test_url, monkeypatch)
    session_factory = create_session_factory(pg_engine)
    yield session_factory
    get_settings.cache_clear()


@pytest.mark.postgres
def test_postgres_connectivity(pg_engine: Engine) -> None:
    """Verify live connection and PostgreSQL dialect against the dedicated test DB."""
    assert pg_engine.dialect.name == "postgresql"
    with pg_engine.connect() as conn:
        row = conn.execute(text("SELECT 1, current_database(), version();")).one()
    assert row[0] == 1
    assert "test" in row[1].lower()
    assert "PostgreSQL" in row[2]


def test_postgres_test_url_safety_guards(monkeypatch: pytest.MonkeyPatch) -> None:
    """Verify destructive PostgreSQL test runner guards without touching any database."""
    monkeypatch.delenv(POSTGRES_TEST_ENV_VAR, raising=False)
    with pytest.raises(pytest.skip.Exception):
        resolve_postgres_test_database_url()

    monkeypatch.setenv(POSTGRES_TEST_ENV_VAR, "sqlite:///./temp_test.db")
    with pytest.raises(RuntimeError, match="PostgreSQL URL"):
        resolve_postgres_test_database_url()

    monkeypatch.setenv(POSTGRES_TEST_ENV_VAR, "postgresql+psycopg://localhost:5432/rewear_ai")
    with pytest.raises(RuntimeError, match="must contain 'test'"):
        resolve_postgres_test_database_url()

    monkeypatch.setenv("DATABASE_URL", "postgresql+psycopg://localhost:5432/shared_test_db")
    monkeypatch.setenv(POSTGRES_TEST_ENV_VAR, "postgresql+psycopg://localhost:5432/shared_test_db")
    get_settings.cache_clear()
    try:
        with pytest.raises(RuntimeError, match="development database"):
            resolve_postgres_test_database_url()
    finally:
        get_settings.cache_clear()


@pytest.mark.postgres
def test_postgres_alembic_migration_upgrade_downgrade_and_check(
    pg_test_url: str,
    pg_engine: Engine,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Verify Alembic downgrade/upgrade cycle and schema parity on PostgreSQL."""
    monkeypatch.setenv("DATABASE_URL", pg_test_url)
    get_settings.cache_clear()
    cfg = _make_alembic_config()

    try:
        command.downgrade(cfg, "base")
        assert set(inspect(pg_engine).get_table_names()) <= {"alembic_version"}

        command.upgrade(cfg, "head")
        table_names = set(inspect(pg_engine).get_table_names())
        expected_tables = {
            "alembic_version",
            "users",
            "clothing_items",
            "clothing_item_embeddings",
            "outfits",
            "outfit_items",
            "wear_logs",
            "recommendations",
            "purchase_checks",
            "usage_predictions",
        }
        assert expected_tables.issubset(table_names)

        # Raises if SQLAlchemy metadata diverges from the migrated PostgreSQL schema
        command.check(cfg)
    finally:
        get_settings.cache_clear()


@pytest.mark.postgres
def test_postgres_model_constraints_foreign_keys_and_ownership(
    pg_migrated_session_factory: sessionmaker[Session],
) -> None:
    """Verify PostgreSQL check constraints, unique constraints, composite FKs, and cascades."""
    with pg_migrated_session_factory() as db:
        alice = User(email="pg-alice@example.com", password_hash="argon2-dummy-hash")
        bob = User(email="pg-bob@example.com", password_hash="argon2-dummy-hash")
        db.add_all([alice, bob])
        db.commit()

        # Duplicate email rejected
        db.add(User(email="pg-alice@example.com", password_hash="argon2-dummy-hash"))
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        alice_item = ClothingItem(
            user_id=alice.id,
            name="Wool Blazer",
            category="outerwear",
            purchase_price=Decimal("199.99"),
        )
        alice_outfit = Outfit(user_id=alice.id, name="Work Classic")
        bob_item = ClothingItem(user_id=bob.id, name="Bob Denim", category="bottoms")
        bob_outfit = Outfit(user_id=bob.id, name="Bob Casual")
        db.add_all([alice_item, alice_outfit, bob_item, bob_outfit])
        db.commit()

        # Check constraints enforced in PostgreSQL
        db.add(
            ClothingItem(
                user_id=alice.id,
                name="Bad Price",
                category="tops",
                purchase_price=Decimal("-5.00"),
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(
            Recommendation(
                user_id=alice.id,
                recommendation_type="daily_outfit",
                title="Invalid confidence",
                confidence_score=1.25,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(
            PurchaseCheck(
                user_id=alice.id,
                item_name="Duplicate Coat",
                category="outerwear",
                redundancy_score=-0.1,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        # Composite ownership FKs block cross-user references
        db.add(
            OutfitItem(
                user_id=alice.id,
                outfit_id=alice_outfit.id,
                clothing_item_id=bob_item.id,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(WearLog(user_id=alice.id, clothing_item_id=bob_item.id))
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(WearLog(user_id=alice.id, outfit_id=bob_outfit.id))
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(
            UsagePrediction(
                user_id=alice.id,
                clothing_item_id=bob_item.id,
                prediction_horizon_days=30,
                predicted_wears=3.5,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(
            ClothingItemEmbedding(
                user_id=alice.id,
                clothing_item_id=bob_item.id,
                model_name="resnet50",
                model_version="resnet50-imagenet-v1",
                embedding_dim=2048,
                embedding=[0.01] * 2048,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.add(
            ClothingItemEmbedding(
                user_id=alice.id,
                clothing_item_id=alice_item.id,
                model_name="resnet50",
                model_version="resnet50-imagenet-v1",
                embedding_dim=512,
                embedding=[0.01] * 512,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        alice_emb = ClothingItemEmbedding(
            user_id=alice.id,
            clothing_item_id=alice_item.id,
            model_name="resnet50",
            model_version="resnet50-imagenet-v1",
            embedding_dim=2048,
            embedding=[0.02] * 2048,
        )
        db.add(alice_emb)
        db.commit()

        db.add(
            ClothingItemEmbedding(
                user_id=alice.id,
                clothing_item_id=alice_item.id,
                model_name="resnet50",
                model_version="resnet50-imagenet-v1",
                embedding_dim=2048,
                embedding=[0.03] * 2048,
            )
        )
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        db.delete(alice_item)
        db.commit()
        assert (
            db.scalars(
                select(ClothingItemEmbedding).where(
                    ClothingItemEmbedding.user_id == alice.id
                )
            ).all()
            == []
        )

        # Valid target_present check constraint
        db.add(WearLog(user_id=alice.id))
        with pytest.raises(IntegrityError):
            db.commit()
        db.rollback()

        # Outfit deletion cascades outfit-only wear log cleanly without target_present error
        outfit_log = WearLog(user_id=alice.id, outfit_id=alice_outfit.id)
        db.add(outfit_log)
        db.commit()

        db.delete(alice_outfit)
        db.commit()
        assert db.scalars(select(WearLog).where(WearLog.user_id == alice.id)).all() == []


@pytest.mark.postgres
def test_postgres_two_session_row_locking_and_concurrency(
    pg_migrated_session_factory: sessionmaker[Session],
) -> None:
    """Verify SELECT ... FOR UPDATE serializes concurrent PostgreSQL wear-stat updates."""
    with pg_migrated_session_factory() as setup_db:
        user = User(email="pg-concurrent@example.com", password_hash="argon2-dummy-hash")
        setup_db.add(user)
        setup_db.flush()
        item = ClothingItem(user_id=user.id, name="Merino Crewneck", category="tops")
        setup_db.add(item)
        setup_db.commit()
        user_id = user.id
        item_id = item.id

    t1 = datetime(2026, 8, 1, 9, 0, tzinfo=timezone.utc)
    t2 = datetime(2026, 8, 5, 18, 30, tzinfo=timezone.utc)

    # Part A: Prove Session 2 blocks on Session 1's FOR UPDATE lock until Session 1 commits
    session2_started_sync = threading.Event()
    session2_finished = threading.Event()
    session2_errors: list[BaseException] = []

    session1 = pg_migrated_session_factory()
    try:
        session1.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t1))
        session1.flush()
        sync_clothing_items_wear_stats(session1, user_id=user_id, item_ids=[item_id])

        def _worker_session2() -> None:
            try:
                with pg_migrated_session_factory() as session2:
                    session2.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t2))
                    session2.flush()
                    session2_started_sync.set()
                    sync_clothing_items_wear_stats(session2, user_id=user_id, item_ids=[item_id])
                    session2.commit()
            except BaseException as exc:  # pragma: no cover - captured for assertion
                session2_errors.append(exc)
            finally:
                session2_finished.set()

        thread = threading.Thread(target=_worker_session2, daemon=True)
        thread.start()

        assert session2_started_sync.wait(timeout=5.0)
        # Allow Session 2 to reach SELECT ... FOR UPDATE and confirm it blocks on Session 1's lock
        time.sleep(0.25)
        assert not session2_finished.is_set()

        # Releasing Session 1's lock lets Session 2 see t1 and compute wear_count=2
        session1.commit()
        assert session2_finished.wait(timeout=5.0)
        thread.join(timeout=5.0)
    finally:
        session1.close()

    assert session2_errors == []
    with pg_migrated_session_factory() as verify_db:
        synced = verify_db.scalar(select(ClothingItem).where(ClothingItem.id == item_id))
        assert synced is not None
        assert synced.wear_count == 2
        assert synced.last_worn_at == t2

    # Part B: 6 concurrent threads hitting the same item simultaneously via Barrier
    worker_count = 6
    barrier = threading.Barrier(worker_count)

    def _burst_worker(idx: int) -> None:
        worn_ts = datetime(2026, 9, idx + 1, 12, 0, tzinfo=timezone.utc)
        with pg_migrated_session_factory() as worker_db:
            barrier.wait(timeout=5.0)
            worker_db.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=worn_ts))
            worker_db.flush()
            sync_clothing_items_wear_stats(worker_db, user_id=user_id, item_ids=[item_id])
            worker_db.commit()

    with ThreadPoolExecutor(max_workers=worker_count) as pool:
        futures = [pool.submit(_burst_worker, idx) for idx in range(worker_count)]
        for fut in futures:
            fut.result()

    with pg_migrated_session_factory() as final_db:
        final_item = final_db.scalar(select(ClothingItem).where(ClothingItem.id == item_id))
        assert final_item is not None
        assert final_item.wear_count == 2 + worker_count
        assert final_item.last_worn_at == datetime(2026, 9, worker_count, 12, 0, tzinfo=timezone.utc)


@pytest.mark.postgres
def test_postgres_transaction_rollback_and_blocked_reader_isolation(
    pg_migrated_session_factory: sessionmaker[Session],
) -> None:
    """Verify rolled-back sync leaves DB untouched and blocked concurrent session excludes rolled-back log."""
    with pg_migrated_session_factory() as setup_db:
        user = User(email="pg-rollback@example.com", password_hash="argon2-dummy-hash")
        setup_db.add(user)
        setup_db.flush()
        item = ClothingItem(user_id=user.id, name="Trench Coat", category="outerwear")
        setup_db.add(item)
        setup_db.commit()
        user_id = user.id
        item_id = item.id

    t_rolled_back = datetime(2026, 10, 1, 9, 0, tzinfo=timezone.utc)
    t_committed = datetime(2026, 10, 2, 10, 0, tzinfo=timezone.utc)

    started_sync = threading.Event()
    finished = threading.Event()
    errors: list[BaseException] = []

    session1 = pg_migrated_session_factory()
    try:
        session1.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t_rolled_back))
        session1.flush()
        sync_clothing_items_wear_stats(session1, user_id=user_id, item_ids=[item_id])

        def _commit_worker() -> None:
            try:
                with pg_migrated_session_factory() as session2:
                    session2.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t_committed))
                    session2.flush()
                    started_sync.set()
                    sync_clothing_items_wear_stats(session2, user_id=user_id, item_ids=[item_id])
                    session2.commit()
            except BaseException as exc:  # pragma: no cover - captured for assertion
                errors.append(exc)
            finally:
                finished.set()

        thread = threading.Thread(target=_commit_worker, daemon=True)
        thread.start()

        assert started_sync.wait(timeout=5.0)
        time.sleep(0.25)
        assert not finished.is_set()

        # Roll back Session 1 instead of committing; Session 2 must observe only its own committed log
        session1.rollback()
        assert finished.wait(timeout=5.0)
        thread.join(timeout=5.0)
    finally:
        session1.close()

    assert errors == []
    with pg_migrated_session_factory() as verify_db:
        item_after = verify_db.scalar(select(ClothingItem).where(ClothingItem.id == item_id))
        assert item_after is not None
        assert item_after.wear_count == 1
        assert item_after.last_worn_at == t_committed
        logs = verify_db.scalars(select(WearLog).where(WearLog.clothing_item_id == item_id)).all()
        assert len(logs) == 1


@pytest.mark.postgres
def test_postgres_user_deletion_cascades_all_dependent_tables(
    pg_migrated_session_factory: sessionmaker[Session],
) -> None:
    """Verify PostgreSQL ON DELETE CASCADE clears all user-owned child tables without FK violations."""
    with pg_migrated_session_factory() as db:
        alice = User(email="pg-del-alice@example.com", password_hash="argon2-dummy-hash")
        bob = User(email="pg-del-bob@example.com", password_hash="argon2-dummy-hash")
        db.add_all([alice, bob])
        db.flush()

        alice_item = ClothingItem(user_id=alice.id, name="Alice Shirt", category="shirt")
        bob_item = ClothingItem(user_id=bob.id, name="Bob Jeans", category="jeans")
        db.add_all([alice_item, bob_item])
        db.flush()

        alice_outfit = Outfit(user_id=alice.id, name="Alice Look")
        db.add(alice_outfit)
        db.flush()

        db.add_all(
            [
                ClothingItemEmbedding(
                    user_id=alice.id,
                    clothing_item_id=alice_item.id,
                    model_name="resnet50",
                    model_version="resnet50-imagenet-v1",
                    embedding_dim=2048,
                    embedding=[0.01] * 2048,
                ),
                OutfitItem(user_id=alice.id, outfit_id=alice_outfit.id, clothing_item_id=alice_item.id),
                WearLog(user_id=alice.id, clothing_item_id=alice_item.id, outfit_id=alice_outfit.id),
                WearLog(user_id=alice.id, outfit_id=alice_outfit.id),
                Recommendation(
                    user_id=alice.id,
                    outfit_id=alice_outfit.id,
                    recommendation_type="outfit",
                    title="Saved Look",
                    status="saved",
                ),
                UsagePrediction(
                    user_id=alice.id,
                    clothing_item_id=alice_item.id,
                    prediction_horizon_days=30,
                    predicted_wears=3.0,
                ),
                PurchaseCheck(
                    user_id=alice.id,
                    item_name="Candidate",
                    category="jacket",
                    verdict="unique",
                ),
            ]
        )
        db.commit()
        alice_id = alice.id
        bob_id = bob.id

    with pg_migrated_session_factory() as db:
        target = db.get(User, alice_id)
        assert target is not None
        db.delete(target)
        db.commit()

        assert db.get(User, alice_id) is None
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
            assert db.scalars(select(model_cls).where(model_cls.user_id == alice_id)).all() == []
        assert len(db.scalars(select(ClothingItem).where(ClothingItem.user_id == bob_id)).all()) == 1


@pytest.mark.postgres
def test_postgres_get_wardrobe_item_embedding_status(
    pg_migrated_session_factory: sessionmaker[Session],
) -> None:
    """Verify GET /wardrobe/items/{id}/embedding end-to-end against PostgreSQL."""
    prev_secret = os.environ.get("JWT_SECRET_KEY")
    prev_version = os.environ.get("VISION_EMBEDDING_MODEL_VERSION")

    def override_get_db() -> Generator[Session, None, None]:
        db = pg_migrated_session_factory()
        try:
            yield db
        finally:
            db.close()

    os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
    os.environ.pop("VISION_EMBEDDING_MODEL_VERSION", None)
    get_settings.cache_clear()
    limiter.reset()
    app.dependency_overrides[get_db] = override_get_db

    try:
        with TestClient(app) as client:
            for email, name in (
                ("pg-emb-alice@example.com", "Alice"),
                ("pg-emb-bob@example.com", "Bob"),
            ):
                reg = client.post(
                    "/auth/register",
                    json={"email": email, "full_name": name, "password": "StrongPassword!123"},
                )
                assert reg.status_code == 201

            alice_login = client.post(
                "/auth/login",
                json={"email": "pg-emb-alice@example.com", "password": "StrongPassword!123"},
            )
            bob_login = client.post(
                "/auth/login",
                json={"email": "pg-emb-bob@example.com", "password": "StrongPassword!123"},
            )
            alice_headers = {"Authorization": f"Bearer {alice_login.json()['access_token']}"}
            bob_headers = {"Authorization": f"Bearer {bob_login.json()['access_token']}"}

            item_res = client.post(
                "/wardrobe/items",
                headers=alice_headers,
                json={"name": "PG Coat", "category": "outerwear"},
            )
            assert item_res.status_code == 201
            item_id = item_res.json()["id"]

            # Unauthenticated and foreign access rejected cleanly
            assert client.get(f"/wardrobe/items/{item_id}/embedding").status_code == 401
            assert (
                client.get(f"/wardrobe/items/{item_id}/embedding", headers=bob_headers).status_code
                == 404
            )
            assert (
                client.get(
                    f"/wardrobe/items/{uuid.uuid4()}/embedding", headers=alice_headers
                ).status_code
                == 404
            )

            # Missing embedding returns exists=False gracefully
            missing_res = client.get(
                f"/wardrobe/items/{item_id}/embedding",
                headers=alice_headers,
            )
            assert missing_res.status_code == 200
            assert missing_res.json() == {
                "item_id": item_id,
                "exists": False,
                "model_version": "resnet50-imagenet-v1",
                "embedding_dim": None,
                "extracted_at": None,
            }

            # Insert a persisted embedding for the configured version directly in PostgreSQL
            extracted_ts = datetime(2026, 12, 13, 1, 0, tzinfo=timezone.utc)
            with pg_migrated_session_factory() as db:
                db_item = db.get(ClothingItem, uuid.UUID(item_id))
                assert db_item is not None
                db.add(
                    ClothingItemEmbedding(
                        user_id=db_item.user_id,
                        clothing_item_id=db_item.id,
                        model_name="resnet50",
                        model_version="resnet50-imagenet-v1",
                        embedding_dim=2048,
                        embedding=[0.25] * 2048,
                        extracted_at=extracted_ts,
                    )
                )
                db.commit()

            present_res = client.get(
                f"/wardrobe/items/{item_id}/embedding",
                headers=alice_headers,
            )
            assert present_res.status_code == 200
            present_body = present_res.json()
            assert "embedding" not in present_body
            assert present_body["item_id"] == item_id
            assert present_body["exists"] is True
            assert present_body["model_version"] == "resnet50-imagenet-v1"
            assert present_body["embedding_dim"] == 2048
            assert datetime.fromisoformat(present_body["extracted_at"]) == extracted_ts

            # Different configured VISION_EMBEDDING_MODEL_VERSION reports exists=False
            os.environ["VISION_EMBEDDING_MODEL_VERSION"] = "resnet50-custom-v2"
            get_settings.cache_clear()
            other_res = client.get(
                f"/wardrobe/items/{item_id}/embedding",
                headers=alice_headers,
            )
            assert other_res.status_code == 200
            assert other_res.json() == {
                "item_id": item_id,
                "exists": False,
                "model_version": "resnet50-custom-v2",
                "embedding_dim": None,
                "extracted_at": None,
            }
    finally:
        app.dependency_overrides.clear()
        limiter.reset()
        if prev_secret is None:
            os.environ.pop("JWT_SECRET_KEY", None)
        else:
            os.environ["JWT_SECRET_KEY"] = prev_secret
        if prev_version is None:
            os.environ.pop("VISION_EMBEDDING_MODEL_VERSION", None)
        else:
            os.environ["VISION_EMBEDDING_MODEL_VERSION"] = prev_version
        get_settings.cache_clear()


@pytest.mark.postgres
def test_postgres_delete_recommendation_and_usage_prediction(
    pg_migrated_session_factory: sessionmaker[Session],
) -> None:
    """Verify DELETE /recommendations/{id} and DELETE /usage-predictions/{id} on PostgreSQL."""
    prev_secret = os.environ.get("JWT_SECRET_KEY")

    def override_get_db() -> Generator[Session, None, None]:
        db = pg_migrated_session_factory()
        try:
            yield db
        finally:
            db.close()

    os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
    get_settings.cache_clear()
    limiter.reset()
    app.dependency_overrides[get_db] = override_get_db

    try:
        with TestClient(app) as client:
            for email, name in (
                ("pg-delrec-alice@example.com", "Alice"),
                ("pg-delrec-bob@example.com", "Bob"),
            ):
                assert (
                    client.post(
                        "/auth/register",
                        json={"email": email, "full_name": name, "password": "StrongPassword!123"},
                    ).status_code
                    == 201
                )

            alice_token = client.post(
                "/auth/login",
                json={"email": "pg-delrec-alice@example.com", "password": "StrongPassword!123"},
            ).json()["access_token"]
            bob_token = client.post(
                "/auth/login",
                json={"email": "pg-delrec-bob@example.com", "password": "StrongPassword!123"},
            ).json()["access_token"]
            alice_headers = {"Authorization": f"Bearer {alice_token}"}
            bob_headers = {"Authorization": f"Bearer {bob_token}"}

            item_res = client.post(
                "/wardrobe/items",
                headers=alice_headers,
                json={"name": "PG Oxford", "category": "shirt"},
            )
            assert item_res.status_code == 201
            item_id = uuid.UUID(item_res.json()["id"])

            outfit_res = client.post(
                "/outfits",
                headers=alice_headers,
                json={
                    "name": "PG Saved Outfit",
                    "items": [{"clothing_item_id": str(item_id), "role": "top", "sort_order": 0}],
                },
            )
            assert outfit_res.status_code == 201
            outfit_id = uuid.UUID(outfit_res.json()["id"])

            with pg_migrated_session_factory() as db:
                db_item = db.get(ClothingItem, item_id)
                assert db_item is not None
                rec_saved = Recommendation(
                    user_id=db_item.user_id,
                    outfit_id=outfit_id,
                    recommendation_type="outfit",
                    title="Saved Look",
                    status="saved",
                    suggested_item_ids=[str(item_id)],
                )
                rec_kept = Recommendation(
                    user_id=db_item.user_id,
                    outfit_id=outfit_id,
                    recommendation_type="outfit",
                    title="Second Linked Look",
                    status="saved",
                    suggested_item_ids=[str(item_id)],
                )
                pred_deleted = UsagePrediction(
                    user_id=db_item.user_id,
                    clothing_item_id=item_id,
                    prediction_horizon_days=30,
                    predicted_wears=4.0,
                )
                pred_kept = UsagePrediction(
                    user_id=db_item.user_id,
                    clothing_item_id=item_id,
                    prediction_horizon_days=30,
                    predicted_wears=5.0,
                )
                db.add_all([rec_saved, rec_kept, pred_deleted, pred_kept])
                db.commit()
                rec_saved_id = rec_saved.id
                rec_kept_id = rec_kept.id
                pred_deleted_id = pred_deleted.id
                pred_kept_id = pred_kept.id

            # Auth & ownership enforcement
            assert client.delete(f"/recommendations/{rec_saved_id}").status_code == 401
            assert client.delete(f"/usage-predictions/{pred_deleted_id}").status_code == 401
            assert (
                client.delete(
                    f"/recommendations/{rec_saved_id}", headers=bob_headers
                ).status_code
                == 404
            )
            assert (
                client.delete(
                    f"/usage-predictions/{pred_deleted_id}", headers=bob_headers
                ).status_code
                == 404
            )
            assert (
                client.delete(
                    f"/recommendations/{uuid.uuid4()}", headers=alice_headers
                ).status_code
                == 404
            )
            assert (
                client.delete(
                    f"/usage-predictions/{uuid.uuid4()}", headers=alice_headers
                ).status_code
                == 404
            )

            # Delete saved recommendation -> 204; saved Outfit + sibling Recommendation survive
            del_rec = client.delete(f"/recommendations/{rec_saved_id}", headers=alice_headers)
            assert del_rec.status_code == 204
            assert del_rec.content == b""
            assert (
                client.get(f"/recommendations/{rec_saved_id}", headers=alice_headers).status_code
                == 404
            )
            assert client.get(f"/outfits/{outfit_id}", headers=alice_headers).status_code == 200

            # Delete usage prediction -> 204; ClothingItem + sibling prediction survive
            del_pred = client.delete(f"/usage-predictions/{pred_deleted_id}", headers=alice_headers)
            assert del_pred.status_code == 204
            assert del_pred.content == b""
            assert (
                client.get(
                    f"/usage-predictions/{pred_deleted_id}", headers=alice_headers
                ).status_code
                == 404
            )
            assert (
                client.get(f"/wardrobe/items/{item_id}", headers=alice_headers).status_code
                == 200
            )

            # Existing cascade / SET NULL behavior remains preserved on parent deletes (and saved status resets)
            assert client.delete(f"/outfits/{outfit_id}", headers=alice_headers).status_code == 204
            with pg_migrated_session_factory() as db:
                surviving_rec = db.get(Recommendation, rec_kept_id)
                assert surviving_rec is not None
                assert surviving_rec.outfit_id is None
                assert surviving_rec.status == "accepted"

            assert (
                client.delete(f"/wardrobe/items/{item_id}", headers=alice_headers).status_code
                == 204
            )
            with pg_migrated_session_factory() as db:
                assert db.get(UsagePrediction, pred_kept_id) is None
    finally:
        app.dependency_overrides.clear()
        limiter.reset()
        if prev_secret is None:
            os.environ.pop("JWT_SECRET_KEY", None)
        else:
            os.environ["JWT_SECRET_KEY"] = prev_secret
        get_settings.cache_clear()
