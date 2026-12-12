# ReWear AI Backend Testing Guide

## 1. Standard Unit & API Tests (SQLite)

The standard backend test suite runs in-memory against SQLite and does **not** require PostgreSQL or `POSTGRES_TEST_DATABASE_URL` to be configured.

From `backend/` in WSL Ubuntu:

```bash
source .venv/bin/activate
python -m pytest tests -v -m "not postgres"
```

Running `python -m pytest tests -v` without `POSTGRES_TEST_DATABASE_URL` runs all standard unit/API tests and skips tests marked `postgres`.

---

## 2. PostgreSQL Integration Tests

PostgreSQL integration tests live in `tests/test_postgres_integration.py` and are marked with `@pytest.mark.postgres` (registered in `backend/pytest.ini`).

### Safety Guards

These tests run destructive Alembic `downgrade base` / `upgrade head` cycles, so `resolve_postgres_test_database_url()` enforces strict safeguards before running any test:

- Requires `POSTGRES_TEST_DATABASE_URL` to be explicitly set (never falls back to `DATABASE_URL` or `.env`).
- Requires a `postgresql` backend URL whose database name contains `test` (e.g. `rewear_ai_test`).
- Refuses execution if the host, port, and database match the configured development `DATABASE_URL`.

### Provisioning a Dedicated Test Database (Example in WSL PostgreSQL)

Create a separate test database owned by your PostgreSQL role:

```sql
CREATE DATABASE rewear_ai_test OWNER rewear_user;
```

### Running the PostgreSQL Integration Suite

Export `POSTGRES_TEST_DATABASE_URL` and run the `postgres` marker:

```bash
cd /mnt/c/Users/Divisha\ Johri/Downloads/ai\ wardrobe/backend
source .venv/bin/activate
export POSTGRES_TEST_DATABASE_URL="postgresql+psycopg://<DB_USER>:<DB_PASSWORD>@localhost:5432/rewear_ai_test"
python -m pytest tests -v -m postgres
```

To run **both** standard unit tests and PostgreSQL integration tests together:

```bash
python -m pytest tests -v
```

### Covered PostgreSQL Scenarios

1. Live PostgreSQL connectivity and dialect check.
2. Full Alembic `downgrade base` -> `upgrade head` -> `alembic check` parity across all 8 schema tables.
3. PostgreSQL enforcement of unique constraints, check constraints, foreign keys, composite ownership foreign keys, and cascade deletes.
4. Real two-session `SELECT ... FOR UPDATE` blocking behavior and 6-thread concurrent wear-stat synchronization for `sync_clothing_items_wear_stats()`.
5. Transaction rollback isolation verifying rolled-back `WearLog` rows are excluded from concurrent `sync_clothing_items_wear_stats()` runs.
