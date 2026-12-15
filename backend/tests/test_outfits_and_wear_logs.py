import os
import secrets
import unittest
import uuid
from collections.abc import Generator
from datetime import datetime, timezone
from unittest.mock import MagicMock

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event, select
from sqlalchemy.dialects import postgresql, sqlite
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app
from app.models.clothing_item import ClothingItem
from app.models.user import User
from app.models.wear_log import WearLog
from app.services.wear_tracking import (
    _build_locked_items_query,
    _supports_row_locking,
    sync_clothing_items_wear_stats,
)


class OutfitsAndWearLogsTests(unittest.TestCase):
    """End-to-end tests for Outfit Management and Wear Tracking APIs."""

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
        Base.metadata.drop_all(bind=self.engine)
        self.engine.dispose()

        if self._prev_secret is None:
            os.environ.pop("JWT_SECRET_KEY", None)
        else:
            os.environ["JWT_SECRET_KEY"] = self._prev_secret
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
        return user_id, {"Authorization": f"Bearer {login.json()['access_token']}"}

    def _create_item(
        self,
        headers: dict[str, str],
        *,
        name: str,
        category: str,
    ) -> dict:
        res = self.client.post(
            "/wardrobe/items",
            headers=headers,
            json={"name": name, "category": category},
        )
        self.assertEqual(res.status_code, 201)
        return res.json()

    def test_outfit_crud_with_multiple_items(self) -> None:
        alice_id, alice_headers = self._register_and_login("alice@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="White Oxford Shirt", category="tops")
        pants = self._create_item(alice_headers, name="Navy Chinos", category="bottoms")
        shoes = self._create_item(alice_headers, name="Brown Loafers", category="shoes")

        create_res = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={
                "name": "Smart Workday",
                "description": "Clean office combination",
                "occasion": "work",
                "season": "spring",
                "is_favourite": True,
                "items": [
                    {"clothing_item_id": shoes["id"], "role": "footwear", "sort_order": 2},
                    {"clothing_item_id": shirt["id"], "role": "base", "sort_order": 0},
                    {"clothing_item_id": pants["id"], "role": "bottom", "sort_order": 1},
                ],
            },
        )
        self.assertEqual(create_res.status_code, 201)
        created = create_res.json()
        self.assertEqual(created["user_id"], alice_id)
        self.assertEqual(created["name"], "Smart Workday")
        self.assertTrue(created["is_favorite"])
        self.assertEqual(
            [item["clothing_item_id"] for item in created["items"]],
            [shirt["id"], pants["id"], shoes["id"]],
        )
        self.assertEqual(created["items"][0]["clothing_item"]["name"], "White Oxford Shirt")

        outfit_id = created["id"]

        # List and filter outfits
        list_res = self.client.get("/outfits?occasion=WORK&is_favorite=true", headers=alice_headers)
        self.assertEqual(list_res.status_code, 200)
        self.assertEqual(len(list_res.json()), 1)
        self.assertEqual(list_res.json()[0]["id"], outfit_id)

        # Get single outfit
        get_res = self.client.get(f"/outfits/{outfit_id}", headers=alice_headers)
        self.assertEqual(get_res.status_code, 200)
        self.assertEqual(len(get_res.json()["items"]), 3)

        # Update metadata and replace items via clothing_item_ids
        patch_res = self.client.patch(
            f"/outfits/{outfit_id}",
            headers=alice_headers,
            json={
                "name": "Casual Friday",
                "occasion": "casual",
                "is_favorite": False,
                "clothing_item_ids": [shirt["id"], pants["id"]],
            },
        )
        self.assertEqual(patch_res.status_code, 200)
        updated = patch_res.json()
        self.assertEqual(updated["name"], "Casual Friday")
        self.assertFalse(updated["is_favorite"])
        self.assertEqual(
            [item["clothing_item_id"] for item in updated["items"]],
            [shirt["id"], pants["id"]],
        )

        # Delete outfit
        del_res = self.client.delete(f"/outfits/{outfit_id}", headers=alice_headers)
        self.assertEqual(del_res.status_code, 204)
        self.assertEqual(
            self.client.get(f"/outfits/{outfit_id}", headers=alice_headers).status_code,
            404,
        )

    def test_cross_user_protection_for_outfits_and_wear_logs(self) -> None:
        _, alice_headers = self._register_and_login("alice@example.com", "Alice")
        _, bob_headers = self._register_and_login("bob@example.com", "Bob")

        alice_item = self._create_item(alice_headers, name="Alice Blazer", category="outerwear")
        bob_item = self._create_item(bob_headers, name="Bob Hoodie", category="tops")

        # Bob cannot create an outfit containing Alice's clothing item
        cross_create = self.client.post(
            "/outfits",
            headers=bob_headers,
            json={
                "name": "Stolen Look",
                "clothing_item_ids": [bob_item["id"], alice_item["id"]],
            },
        )
        self.assertEqual(cross_create.status_code, 404)
        self.assertEqual(self.client.get("/outfits", headers=bob_headers).json(), [])

        # Alice creates a valid outfit and wear log
        alice_outfit = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={"name": "Alice Office", "clothing_item_ids": [alice_item["id"]]},
        ).json()
        alice_log = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={"clothing_item_id": alice_item["id"], "occasion": "work"},
        ).json()

        # Bob cannot attach Alice's item to his outfit via PATCH
        bob_outfit = self.client.post(
            "/outfits",
            headers=bob_headers,
            json={"name": "Bob Casual", "clothing_item_ids": [bob_item["id"]]},
        ).json()
        self.assertEqual(
            self.client.patch(
                f"/outfits/{bob_outfit['id']}",
                headers=bob_headers,
                json={"clothing_item_ids": [alice_item["id"]]},
            ).status_code,
            404,
        )

        # Bob cannot view, update, or delete Alice's outfit
        self.assertEqual(
            self.client.get(f"/outfits/{alice_outfit['id']}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.patch(
                f"/outfits/{alice_outfit['id']}",
                headers=bob_headers,
                json={"name": "Hijacked"},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/outfits/{alice_outfit['id']}", headers=bob_headers).status_code,
            404,
        )

        # Bob cannot log Alice's item or outfit, nor access Alice's wear logs
        self.assertEqual(
            self.client.post(
                "/wear-logs",
                headers=bob_headers,
                json={"clothing_item_id": alice_item["id"]},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.post(
                "/wear-logs",
                headers=bob_headers,
                json={"outfit_id": alice_outfit["id"]},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.get(f"/wear-logs/{alice_log['id']}", headers=bob_headers).status_code,
            404,
        )
        self.assertEqual(
            self.client.patch(
                f"/wear-logs/{alice_log['id']}",
                headers=bob_headers,
                json={"notes": "Hijack attempt"},
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.delete(f"/wear-logs/{alice_log['id']}", headers=bob_headers).status_code,
            404,
        )

    def test_wear_logging_updates_counts_and_maintains_consistency_on_edit_and_delete(self) -> None:
        _, alice_headers = self._register_and_login("alice@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="Linen Shirt", category="tops")
        jeans = self._create_item(alice_headers, name="Blue Jeans", category="bottoms")

        outfit = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={"name": "Weekend Casual", "clothing_item_ids": [shirt["id"], jeans["id"]]},
        ).json()

        day1 = datetime(2026, 6, 1, 9, 0, tzinfo=timezone.utc)
        day2 = datetime(2026, 6, 5, 14, 30, tzinfo=timezone.utc)
        day3 = datetime(2026, 6, 10, 18, 0, tzinfo=timezone.utc)

        # 1. Log individual shirt on day2
        log1 = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={
                "clothing_item_id": shirt["id"],
                "worn_at": day2.isoformat(),
                "occasion": "brunch",
                "weather_condition": "sunny",
                "temperature_c": 24.5,
                "notes": "Great fit",
            },
        )
        self.assertEqual(log1.status_code, 201)
        log1_data = log1.json()
        self.assertEqual(log1_data["temperature_c"], 24.5)

        shirt_after_log1 = self.client.get(
            f"/wardrobe/items/{shirt['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(shirt_after_log1["wear_count"], 1)
        self.assertTrue(shirt_after_log1["last_worn_at"].startswith("2026-06-05T14:30:00"))

        # 2. Backdated wear log on day1 increments count without overwriting newer last_worn_at
        log2 = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={"clothing_item_id": shirt["id"], "worn_at": day1.isoformat()},
        )
        self.assertEqual(log2.status_code, 201)
        shirt_after_log2 = self.client.get(
            f"/wardrobe/items/{shirt['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(shirt_after_log2["wear_count"], 2)
        self.assertTrue(shirt_after_log2["last_worn_at"].startswith("2026-06-05T14:30:00"))

        # 3. Log full outfit on day3 updates both shirt and jeans
        log3 = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={
                "outfit_id": outfit["id"],
                "worn_at": day3.isoformat(),
                "occasion": "dinner",
            },
        )
        self.assertEqual(log3.status_code, 201)
        shirt_after_log3 = self.client.get(
            f"/wardrobe/items/{shirt['id']}",
            headers=alice_headers,
        ).json()
        jeans_after_log3 = self.client.get(
            f"/wardrobe/items/{jeans['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(shirt_after_log3["wear_count"], 3)
        self.assertTrue(shirt_after_log3["last_worn_at"].startswith("2026-06-10T18:00:00"))
        self.assertEqual(jeans_after_log3["wear_count"], 1)
        self.assertTrue(jeans_after_log3["last_worn_at"].startswith("2026-06-10T18:00:00"))

        # 4. Edit log1 from shirt -> jeans on day3+1h; counts and last_worn_at stay consistent
        day4 = datetime(2026, 6, 12, 10, 0, tzinfo=timezone.utc)
        edit_res = self.client.patch(
            f"/wear-logs/{log1_data['id']}",
            headers=alice_headers,
            json={"clothing_item_id": jeans["id"], "worn_at": day4.isoformat()},
        )
        self.assertEqual(edit_res.status_code, 200)
        shirt_after_edit = self.client.get(
            f"/wardrobe/items/{shirt['id']}",
            headers=alice_headers,
        ).json()
        jeans_after_edit = self.client.get(
            f"/wardrobe/items/{jeans['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(shirt_after_edit["wear_count"], 2)
        self.assertEqual(jeans_after_edit["wear_count"], 2)
        self.assertTrue(jeans_after_edit["last_worn_at"].startswith("2026-06-12T10:00:00"))

        # 5. Delete log3 (outfit wear on day3): shirt drops to 1 (day1), jeans drops to 1 (day4)
        self.assertEqual(
            self.client.delete(f"/wear-logs/{log3.json()['id']}", headers=alice_headers).status_code,
            204,
        )
        shirt_after_del = self.client.get(
            f"/wardrobe/items/{shirt['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(shirt_after_del["wear_count"], 1)
        self.assertTrue(shirt_after_del["last_worn_at"].startswith("2026-06-01T09:00:00"))

        # 6. Delete remaining log on shirt -> count 0 and last_worn_at None
        self.assertEqual(
            self.client.delete(f"/wear-logs/{log2.json()['id']}", headers=alice_headers).status_code,
            204,
        )
        shirt_empty = self.client.get(
            f"/wardrobe/items/{shirt['id']}",
            headers=alice_headers,
        ).json()
        self.assertEqual(shirt_empty["wear_count"], 0)
        self.assertIsNone(shirt_empty["last_worn_at"])

        # 7. Listing, filtering, pagination, and validation on GET /wear-logs and GET /outfits
        logs_list = self.client.get("/wear-logs", headers=alice_headers)
        self.assertEqual(logs_list.status_code, 200)
        self.assertEqual(len(logs_list.json()), 1)
        by_item = self.client.get(
            f"/wear-logs?clothing_item_id={jeans['id']}",
            headers=alice_headers,
        )
        self.assertEqual(by_item.status_code, 200)
        self.assertEqual(len(by_item.json()), 1)
        by_other_item = self.client.get(
            f"/wear-logs?clothing_item_id={shirt['id']}",
            headers=alice_headers,
        )
        self.assertEqual(by_other_item.status_code, 200)
        self.assertEqual(by_other_item.json(), [])
        by_occasion = self.client.get("/wear-logs?occasion=BRUNCH", headers=alice_headers)
        self.assertEqual(by_occasion.status_code, 200)
        self.assertEqual(len(by_occasion.json()), 1)
        paginated_logs = self.client.get("/wear-logs?skip=1&limit=1", headers=alice_headers)
        self.assertEqual(paginated_logs.status_code, 200)
        self.assertEqual(paginated_logs.json(), [])
        self.assertEqual(
            self.client.get("/wear-logs?limit=201", headers=alice_headers).status_code,
            422,
        )
        self.assertEqual(
            self.client.get("/outfits?limit=201", headers=alice_headers).status_code,
            422,
        )
        single_log = self.client.get(f"/wear-logs/{log1_data['id']}", headers=alice_headers)
        self.assertEqual(single_log.status_code, 200)

    def test_deleting_outfit_reconciles_outfit_wear_logs(self) -> None:
        _, alice_headers = self._register_and_login("alice@example.com", "Alice")
        coat = self._create_item(alice_headers, name="Trench Coat", category="outerwear")
        outfit = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={"name": "Rainy Commute", "clothing_item_ids": [coat["id"]]},
        ).json()

        self.assertEqual(
            self.client.post(
                "/wear-logs",
                headers=alice_headers,
                json={"outfit_id": outfit["id"]},
            ).status_code,
            201,
        )
        self.assertEqual(
            self.client.get(f"/wardrobe/items/{coat['id']}", headers=alice_headers).json()["wear_count"],
            1,
        )

        # Deleting outfit must succeed cleanly and keep wear_count consistent
        self.assertEqual(
            self.client.delete(f"/outfits/{outfit['id']}", headers=alice_headers).status_code,
            204,
        )
        coat_after = self.client.get(f"/wardrobe/items/{coat['id']}", headers=alice_headers).json()
        self.assertEqual(coat_after["wear_count"], 0)
        self.assertIsNone(coat_after["last_worn_at"])

    def test_unauthenticated_requests_rejected_and_openapi_registered(self) -> None:
        fake_id = "00000000-0000-0000-0000-000000000001"
        self.assertEqual(
            self.client.post("/outfits", json={"name": "Look"}).status_code,
            401,
        )
        self.assertEqual(self.client.get("/outfits").status_code, 401)
        self.assertEqual(self.client.get(f"/outfits/{fake_id}").status_code, 401)
        self.assertEqual(
            self.client.patch(f"/outfits/{fake_id}", json={"name": "New"}).status_code,
            401,
        )
        self.assertEqual(self.client.delete(f"/outfits/{fake_id}").status_code, 401)

        self.assertEqual(
            self.client.post("/wear-logs", json={"clothing_item_id": fake_id}).status_code,
            401,
        )
        self.assertEqual(self.client.get("/wear-logs").status_code, 401)
        self.assertEqual(self.client.get(f"/wear-logs/{fake_id}").status_code, 401)
        self.assertEqual(
            self.client.patch(f"/wear-logs/{fake_id}", json={"notes": "Unauth"}).status_code,
            401,
        )
        self.assertEqual(self.client.delete(f"/wear-logs/{fake_id}").status_code, 401)

        openapi_paths = self.client.get("/openapi.json").json()["paths"]
        self.assertIn("/outfits", openapi_paths)
        self.assertIn("/outfits/{outfit_id}", openapi_paths)
        self.assertIn("/wear-logs", openapi_paths)
        self.assertIn("/wear-logs/{log_id}", openapi_paths)

    def test_patch_outfit_and_wear_log_reject_explicit_null_non_nullable_fields(self) -> None:
        _, alice_headers = self._register_and_login("alice-patch-null@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="Poplin Shirt", category="tops")
        outfit = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={
                "name": "Office Smart",
                "description": "Crisp weekday look",
                "is_favorite": True,
                "clothing_item_ids": [shirt["id"]],
            },
        ).json()

        for payload in ({"name": None}, {"is_favorite": None}, {"is_favourite": None}):
            res = self.client.patch(
                f"/outfits/{outfit['id']}",
                headers=alice_headers,
                json=payload,
            )
            self.assertEqual(res.status_code, 422)

        clear_outfit = self.client.patch(
            f"/outfits/{outfit['id']}",
            headers=alice_headers,
            json={"description": None},
        )
        self.assertEqual(clear_outfit.status_code, 200)
        self.assertIsNone(clear_outfit.json()["description"])
        self.assertEqual(clear_outfit.json()["name"], "Office Smart")
        self.assertTrue(clear_outfit.json()["is_favorite"])

        wear_log = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={
                "clothing_item_id": shirt["id"],
                "worn_at": "2026-06-01T09:00:00Z",
                "notes": "Morning commute",
            },
        ).json()

        for payload in (
            {"worn_at": None},
            {"clothing_item_id": None, "outfit_id": None},
            {"clothing_item_id": None},
        ):
            res = self.client.patch(
                f"/wear-logs/{wear_log['id']}",
                headers=alice_headers,
                json=payload,
            )
            self.assertEqual(res.status_code, 422)

        clear_log = self.client.patch(
            f"/wear-logs/{wear_log['id']}",
            headers=alice_headers,
            json={"notes": None},
        )
        self.assertEqual(clear_log.status_code, 200)
        self.assertIsNone(clear_log.json()["notes"])
        self.assertTrue(clear_log.json()["worn_at"].startswith("2026-06-01T09:00:00"))

        # POST /wear-logs accepts explicit worn_at: null and defaults to UTC now
        before_create = datetime.now(timezone.utc)
        null_worn_at_post = self.client.post(
            "/wear-logs",
            headers=alice_headers,
            json={"clothing_item_id": shirt["id"], "worn_at": None},
        )
        after_create = datetime.now(timezone.utc)
        self.assertEqual(null_worn_at_post.status_code, 201)
        returned_worn_at = datetime.fromisoformat(null_worn_at_post.json()["worn_at"])
        if returned_worn_at.tzinfo is None:
            returned_worn_at = returned_worn_at.replace(tzinfo=timezone.utc)
        self.assertGreaterEqual(returned_worn_at, before_create.replace(microsecond=0))
        self.assertLessEqual(returned_worn_at, after_create)

        # Extreme out-of-range worn_at timestamps rejected with 422 on POST and PATCH
        for bad_ts in ("1969-12-31T23:59:59Z", "0001-01-01T00:00:00Z", "2101-01-01T00:00:00Z"):
            self.assertEqual(
                self.client.post(
                    "/wear-logs",
                    headers=alice_headers,
                    json={"clothing_item_id": shirt["id"], "worn_at": bad_ts},
                ).status_code,
                422,
            )
            self.assertEqual(
                self.client.patch(
                    f"/wear-logs/{wear_log['id']}",
                    headers=alice_headers,
                    json={"worn_at": bad_ts},
                ).status_code,
                422,
            )

        # Whitespace-only Outfit name rejected (422) and valid padded name trimmed
        self.assertEqual(
            self.client.post(
                "/outfits",
                headers=alice_headers,
                json={"name": "   "},
            ).status_code,
            422,
        )
        self.assertEqual(
            self.client.patch(
                f"/outfits/{outfit['id']}",
                headers=alice_headers,
                json={"name": "  \t  "},
            ).status_code,
            422,
        )
        trimmed_outfit = self.client.patch(
            f"/outfits/{outfit['id']}",
            headers=alice_headers,
            json={"name": "  Trimmed Outfit  "},
        )
        self.assertEqual(trimmed_outfit.status_code, 200)
        self.assertEqual(trimmed_outfit.json()["name"], "Trimmed Outfit")

    def test_deleting_item_resyncs_sibling_items_for_cascade_deleted_dual_target_wear_logs(self) -> None:
        _uid, alice_headers = self._register_and_login("alice-sibling-sync@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="Shirt", category="tops")
        jeans = self._create_item(alice_headers, name="Jeans", category="bottoms")

        outfit = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={"name": "Combo", "clothing_item_ids": [shirt["id"], jeans["id"]]},
        ).json()

        t_solo = "2026-05-01T09:00:00Z"
        t_dual = "2026-06-10T12:00:00Z"
        # One solo log on jeans and one dual-target log on shirt + outfit
        self.assertEqual(
            self.client.post(
                "/wear-logs",
                headers=alice_headers,
                json={"clothing_item_id": jeans["id"], "worn_at": t_solo},
            ).status_code,
            201,
        )
        self.assertEqual(
            self.client.post(
                "/wear-logs",
                headers=alice_headers,
                json={"clothing_item_id": shirt["id"], "outfit_id": outfit["id"], "worn_at": t_dual},
            ).status_code,
            201,
        )

        jeans_before = self.client.get(f"/wardrobe/items/{jeans['id']}", headers=alice_headers).json()
        self.assertEqual(jeans_before["wear_count"], 2)
        self.assertTrue(jeans_before["last_worn_at"].startswith("2026-06-10T12:00:00"))

        # Deleting shirt cascades the dual-target wear log; sibling jeans must resync cleanly to 1 wear
        self.assertEqual(
            self.client.delete(f"/wardrobe/items/{shirt['id']}", headers=alice_headers).status_code,
            204,
        )
        jeans_after = self.client.get(f"/wardrobe/items/{jeans['id']}", headers=alice_headers).json()
        self.assertEqual(jeans_after["wear_count"], 1)
        self.assertTrue(jeans_after["last_worn_at"].startswith("2026-05-01T09:00:00"))

    def test_wear_stat_sync_uses_ordered_for_update_on_postgresql_and_works_on_sqlite(self) -> None:
        user_id = uuid.uuid4()
        smaller_id = uuid.UUID("00000000-0000-0000-0000-000000000001")
        larger_id = uuid.UUID("00000000-0000-0000-0000-000000000002")

        # SQLite test session disables FOR UPDATE while PostgreSQL dialect enables it
        with self.SessionLocal() as sqlite_db:
            self.assertFalse(_supports_row_locking(sqlite_db))
            sqlite_stmt = _build_locked_items_query(
                user_id=user_id,
                ordered_item_ids=[smaller_id, larger_id],
                use_for_update=False,
            )
            sqlite_sql = str(sqlite_stmt.compile(dialect=sqlite.dialect()))
            self.assertIn("ORDER BY clothing_items.id ASC", sqlite_sql)
            self.assertNotIn("FOR UPDATE", sqlite_sql)

        # PostgreSQL dialect emits ordered SELECT ... FOR UPDATE before WearLog read
        pg_bind = MagicMock()
        pg_bind.dialect = postgresql.dialect()
        pg_db = MagicMock(spec=Session)
        pg_db.get_bind.return_value = pg_bind
        self.assertTrue(_supports_row_locking(pg_db))

        mock_item = MagicMock(spec=ClothingItem, id=smaller_id)
        pg_db.scalars.return_value.all.return_value = [mock_item]
        pg_db.execute.return_value.all.return_value = []

        # Pass IDs in reverse order to verify deterministic lock ordering
        sync_clothing_items_wear_stats(pg_db, user_id=user_id, item_ids=[larger_id, smaller_id])

        pg_db.scalars.assert_called_once()
        pg_db.execute.assert_called_once()
        locked_stmt = pg_db.scalars.call_args.args[0]
        self.assertTrue(locked_stmt.get_execution_options().get("populate_existing"))
        pg_sql = str(locked_stmt.compile(dialect=postgresql.dialect()))
        self.assertIn("ORDER BY clothing_items.id ASC", pg_sql)
        self.assertTrue(pg_sql.rstrip().endswith("FOR NO KEY UPDATE"))

        in_values = locked_stmt.compile(dialect=postgresql.dialect()).params["id_1"]
        self.assertEqual(in_values, [smaller_id, larger_id])

    def test_wear_stat_sync_transaction_rollback_and_cross_session_consistency(self) -> None:
        with self.SessionLocal() as setup_db:
            user = User(email="concurrency@example.com", password_hash="dummy-test-hash")
            setup_db.add(user)
            setup_db.flush()
            item = ClothingItem(user_id=user.id, name="Oxford Shirt", category="tops")
            setup_db.add(item)
            setup_db.commit()
            user_id = user.id
            item_id = item.id

        t1 = datetime(2026, 7, 1, 9, 0, tzinfo=timezone.utc)
        t2 = datetime(2026, 7, 5, 18, 0, tzinfo=timezone.utc)

        # 1. Rolled-back transaction must leave wear_count and last_worn_at untouched
        with self.SessionLocal() as db_rollback:
            db_rollback.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t1))
            db_rollback.flush()
            sync_clothing_items_wear_stats(db_rollback, user_id=user_id, item_ids=[item_id])
            db_rollback.rollback()

        with self.SessionLocal() as verify_db:
            clean_item = verify_db.scalar(select(ClothingItem).where(ClothingItem.id == item_id))
            assert clean_item is not None
            self.assertEqual(clean_item.wear_count, 0)
            self.assertIsNone(clean_item.last_worn_at)

        # 2. Session A caches item in identity map; Session B commits a wear log;
        #    Session A adds another wear log and syncs -> populate_existing reconciles both logs.
        session_a = self.SessionLocal()
        try:
            cached_item = session_a.scalar(select(ClothingItem).where(ClothingItem.id == item_id))
            assert cached_item is not None
            self.assertEqual(cached_item.wear_count, 0)

            with self.SessionLocal() as session_b:
                session_b.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t2))
                session_b.flush()
                sync_clothing_items_wear_stats(session_b, user_id=user_id, item_ids=[item_id])
                session_b.commit()

            session_a.add(WearLog(user_id=user_id, clothing_item_id=item_id, worn_at=t1))
            session_a.flush()
            sync_clothing_items_wear_stats(session_a, user_id=user_id, item_ids=[item_id])
            session_a.commit()
        finally:
            session_a.close()

        with self.SessionLocal() as final_db:
            refreshed = final_db.scalar(select(ClothingItem).where(ClothingItem.id == item_id))
            assert refreshed is not None
            self.assertEqual(refreshed.wear_count, 2)
            self.assertIsNotNone(refreshed.last_worn_at)
            assert refreshed.last_worn_at is not None
            last_worn = (
                refreshed.last_worn_at.replace(tzinfo=timezone.utc)
                if refreshed.last_worn_at.tzinfo is None
                else refreshed.last_worn_at.astimezone(timezone.utc)
            )
            self.assertEqual(last_worn, t2)

    def test_outfit_slot_conflict_rejects_dress_with_bottom_422(self) -> None:
        _, alice_headers = self._register_and_login("alice-slot@example.com", "Alice")
        dress_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Black Dress", "category": "dress"},
        )
        self.assertEqual(dress_res.status_code, 201)
        jeans_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "Blue Jeans", "category": "jeans"},
        )
        self.assertEqual(jeans_res.status_code, 201)
        shirt_res = self.client.post(
            "/wardrobe/items",
            headers=alice_headers,
            json={"name": "White Shirt", "category": "shirt"},
        )
        self.assertEqual(shirt_res.status_code, 201)

        dress_id = dress_res.json()["id"]
        jeans_id = jeans_res.json()["id"]
        shirt_id = shirt_res.json()["id"]

        bad_create = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={
                "name": "Invalid Dress + Jeans",
                "clothing_item_ids": [dress_id, jeans_id],
            },
        )
        self.assertEqual(bad_create.status_code, 422)

        good_create = self.client.post(
            "/outfits",
            headers=alice_headers,
            json={
                "name": "Shirt + Jeans",
                "clothing_item_ids": [shirt_id, jeans_id],
            },
        )
        self.assertEqual(good_create.status_code, 201)
        outfit_id = good_create.json()["id"]

        bad_patch = self.client.patch(
            f"/outfits/{outfit_id}",
            headers=alice_headers,
            json={"clothing_item_ids": [dress_id, jeans_id]},
        )
        self.assertEqual(bad_patch.status_code, 422)
