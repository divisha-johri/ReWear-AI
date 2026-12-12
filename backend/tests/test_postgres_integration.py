from __future__ import annotations

import os
import threading
import time
from collections.abc import Generator
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path

import pytest
from alembic import command
from alembic.config import Config as AlembicConfig
from sqlalchemy import Engine, inspect, select, text
from sqlalchemy.engine import URL, make_url
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, sessionmaker

import app.models  # noqa: F401
from app.core.config import get_settings
from app.db.session import create_db_engine, create_session_factory
from app.models import (
    ClothingItem,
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
