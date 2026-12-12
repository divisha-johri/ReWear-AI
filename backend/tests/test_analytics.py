import os
import secrets
import unittest
from collections.abc import Generator
from datetime import datetime, timedelta, timezone

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, event
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.core.config import get_settings
from app.core.rate_limit import limiter
from app.db.base import Base
from app.db.session import get_db
from app.main import app


class AnalyticsApiTests(unittest.TestCase):
    """End-to-end tests for all 6 authenticated analytics endpoints."""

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

    def _register_and_login(self, email: str, full_name: str) -> dict[str, str]:
        reg = self.client.post(
            "/auth/register",
            json={
                "email": email,
                "full_name": full_name,
                "password": "StrongPassword!123",
            },
        )
        self.assertEqual(reg.status_code, 201)
        login = self.client.post(
            "/auth/login",
            json={"email": email, "password": "StrongPassword!123"},
        )
        self.assertEqual(login.status_code, 200)
        return {"Authorization": f"Bearer {login.json()['access_token']}"}

    def _create_item(self, headers: dict[str, str], **payload) -> dict:
        res = self.client.post("/wardrobe/items", headers=headers, json=payload)
        self.assertEqual(res.status_code, 201)
        return res.json()

    def _create_outfit(self, headers: dict[str, str], name: str, item_ids: list[str], **extra) -> dict:
        res = self.client.post(
            "/outfits",
            headers=headers,
            json={"name": name, "clothing_item_ids": item_ids, **extra},
        )
        self.assertEqual(res.status_code, 201)
        return res.json()

    def _log_wear(self, headers: dict[str, str], **payload) -> dict:
        res = self.client.post("/wear-logs", headers=headers, json=payload)
        self.assertEqual(res.status_code, 201)
        return res.json()

    def test_empty_analytics_and_unauthenticated_rejection(self) -> None:
        endpoints = [
            "/analytics/overview",
            "/analytics/wardrobe-distribution",
            "/analytics/wear-frequency",
            "/analytics/unused-items",
            "/analytics/outfit-usage",
            "/analytics/wardrobe-utilization",
        ]
        for path in endpoints:
            self.assertEqual(self.client.get(path).status_code, 401)

        alice_headers = self._register_and_login("alice@example.com", "Alice")

        overview = self.client.get("/analytics/overview", headers=alice_headers).json()
        self.assertEqual(overview["total_wardrobe_items"], 0)
        self.assertEqual(overview["total_outfits"], 0)
        self.assertEqual(overview["total_wear_logs"], 0)
        self.assertIsNone(overview["most_worn_item"])
        self.assertIsNone(overview["least_worn_item"])

        freq = self.client.get("/analytics/wear-frequency", headers=alice_headers).json()
        self.assertEqual(freq["total_wears"], 0)
        self.assertEqual(freq["months"], [])

        util = self.client.get("/analytics/wardrobe-utilization", headers=alice_headers).json()
        self.assertEqual(util["total_items"], 0)
        self.assertEqual(util["worn_items"], 0)
        self.assertEqual(util["unworn_items"], 0)
        self.assertEqual(util["utilization_percentage"], 0.0)

    def test_overview_distribution_and_utilization_with_user_isolation(self) -> None:
        alice_headers = self._register_and_login("alice@example.com", "Alice")
        bob_headers = self._register_and_login("bob@example.com", "Bob")

        shirt = self._create_item(
            alice_headers,
            name="White Tee",
            category="Tops",
            color="White",
            season="Summer",
        )
        blazer = self._create_item(
            alice_headers,
            name="Navy Blazer",
            category="outerwear",
            color="navy",
            season="spring",
        )
        scarf = self._create_item(
            alice_headers,
            name="Wool Scarf",
            category="accessories",
            color=None,
            season=None,
        )
        # Archived item excluded from default analytics
        self._create_item(
            alice_headers,
            name="Old Coat",
            category="outerwear",
            color="black",
            season="winter",
            is_archived=True,
        )

        # Bob's data must never leak into Alice's analytics
        bob_item = self._create_item(
            bob_headers,
            name="Bob Jacket",
            category="outerwear",
            color="green",
            season="fall",
        )
        self._log_wear(bob_headers, clothing_item_id=bob_item["id"])

        outfit = self._create_outfit(alice_headers, "Spring Look", [shirt["id"], blazer["id"]])

        # Log shirt 2 times directly, blazer 1 time
        self._log_wear(alice_headers, clothing_item_id=shirt["id"])
        self._log_wear(alice_headers, clothing_item_id=shirt["id"])
        self._log_wear(alice_headers, clothing_item_id=blazer["id"])

        overview = self.client.get("/analytics/overview", headers=alice_headers).json()
        self.assertEqual(overview["total_wardrobe_items"], 3)
        self.assertEqual(overview["total_outfits"], 1)
        self.assertEqual(overview["total_wear_logs"], 3)
        self.assertEqual(overview["most_worn_item"]["id"], shirt["id"])
        self.assertEqual(overview["most_worn_item"]["wear_count"], 2)
        self.assertEqual(overview["least_worn_item"]["id"], scarf["id"])
        self.assertEqual(overview["least_worn_item"]["wear_count"], 0)
        self.assertEqual(outfit["id"], outfit["id"])

        dist = self.client.get("/analytics/wardrobe-distribution", headers=alice_headers).json()
        self.assertEqual(dist["total_items"], 3)
        self.assertEqual(
            {b["label"]: b["count"] for b in dist["by_category"]},
            {"accessories": 1, "outerwear": 1, "tops": 1},
        )
        self.assertEqual(
            {b["label"]: b["count"] for b in dist["by_color"]},
            {"navy": 1, "unspecified": 1, "white": 1},
        )
        self.assertEqual(
            {b["label"]: b["count"] for b in dist["by_season"]},
            {"spring": 1, "summer": 1, "unspecified": 1},
        )

        util = self.client.get("/analytics/wardrobe-utilization", headers=alice_headers).json()
        self.assertEqual(util["total_items"], 3)
        self.assertEqual(util["worn_items"], 2)
        self.assertEqual(util["unworn_items"], 1)
        self.assertEqual(util["utilization_percentage"], 66.67)

    def test_wear_frequency_chronological_and_year_filter(self) -> None:
        alice_headers = self._register_and_login("alice@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="Oxford Shirt", category="tops")

        self._log_wear(
            alice_headers,
            clothing_item_id=shirt["id"],
            worn_at=datetime(2025, 11, 15, 9, 0, tzinfo=timezone.utc).isoformat(),
        )
        self._log_wear(
            alice_headers,
            clothing_item_id=shirt["id"],
            worn_at=datetime(2026, 2, 10, 10, 0, tzinfo=timezone.utc).isoformat(),
        )
        self._log_wear(
            alice_headers,
            clothing_item_id=shirt["id"],
            worn_at=datetime(2026, 2, 20, 10, 0, tzinfo=timezone.utc).isoformat(),
        )
        self._log_wear(
            alice_headers,
            clothing_item_id=shirt["id"],
            worn_at=datetime(2026, 5, 1, 10, 0, tzinfo=timezone.utc).isoformat(),
        )

        # Year-filtered: all 12 months for 2026 in chronological order
        freq_2026 = self.client.get("/analytics/wear-frequency?year=2026", headers=alice_headers).json()
        self.assertEqual(freq_2026["year"], 2026)
        self.assertEqual(freq_2026["total_wears"], 3)
        self.assertEqual(len(freq_2026["months"]), 12)
        self.assertEqual(
            [m["period"] for m in freq_2026["months"]],
            [f"2026-{m:02d}" for m in range(1, 13)],
        )
        counts_2026 = {m["period"]: m["wear_count"] for m in freq_2026["months"]}
        self.assertEqual(counts_2026["2026-01"], 0)
        self.assertEqual(counts_2026["2026-02"], 2)
        self.assertEqual(counts_2026["2026-03"], 0)
        self.assertEqual(counts_2026["2026-05"], 1)

        # Unfiltered: 2025-11 through 2026-05 inclusive with zero-wear months filled
        freq_all = self.client.get("/analytics/wear-frequency", headers=alice_headers).json()
        self.assertIsNone(freq_all["year"])
        self.assertEqual(freq_all["total_wears"], 4)
        self.assertEqual(
            [(m["period"], m["wear_count"]) for m in freq_all["months"]],
            [
                ("2025-11", 1),
                ("2025-12", 0),
                ("2026-01", 0),
                ("2026-02", 2),
                ("2026-03", 0),
                ("2026-04", 0),
                ("2026-05", 1),
            ],
        )

    def test_unused_items_days_threshold_and_pagination(self) -> None:
        alice_headers = self._register_and_login("alice@example.com", "Alice")
        now = datetime.now(timezone.utc)

        never1 = self._create_item(alice_headers, name="Never Worn 1", category="tops")
        never2 = self._create_item(alice_headers, name="Never Worn 2", category="tops")
        stale = self._create_item(alice_headers, name="Stale Coat", category="outerwear")
        recent = self._create_item(alice_headers, name="Recent Jeans", category="bottoms")

        self._log_wear(
            alice_headers,
            clothing_item_id=stale["id"],
            worn_at=(now - timedelta(days=45)).isoformat(),
        )
        self._log_wear(
            alice_headers,
            clothing_item_id=recent["id"],
            worn_at=(now - timedelta(days=3)).isoformat(),
        )

        # Without days -> only never-worn items
        never_only = self.client.get("/analytics/unused-items", headers=alice_headers).json()
        self.assertEqual(never_only["total"], 2)
        self.assertEqual([i["id"] for i in never_only["items"]], [never1["id"], never2["id"]])

        # With days=30 & pagination -> never1, never2, stale (3 total)
        page1 = self.client.get(
            "/analytics/unused-items?days=30&skip=0&limit=2",
            headers=alice_headers,
        ).json()
        self.assertEqual(page1["total"], 3)
        self.assertEqual(len(page1["items"]), 2)
        self.assertEqual([i["id"] for i in page1["items"]], [never1["id"], never2["id"]])

        page2 = self.client.get(
            "/analytics/unused-items?days=30&skip=2&limit=2",
            headers=alice_headers,
        ).json()
        self.assertEqual(page2["total"], 3)
        self.assertEqual([i["id"] for i in page2["items"]], [stale["id"]])

        # Excluding never-worn items when days=30 -> only stale
        stale_only = self.client.get(
            "/analytics/unused-items?days=30&include_never_worn=false",
            headers=alice_headers,
        ).json()
        self.assertEqual(stale_only["total"], 1)
        self.assertEqual([i["id"] for i in stale_only["items"]], [stale["id"]])

    def test_outfit_usage_and_openapi_docs(self) -> None:
        alice_headers = self._register_and_login("alice@example.com", "Alice")
        shirt = self._create_item(alice_headers, name="Shirt", category="tops")
        pants = self._create_item(alice_headers, name="Pants", category="bottoms")

        work_outfit = self._create_outfit(
            alice_headers,
            "Work Uniform",
            [shirt["id"], pants["id"]],
            occasion="work",
            is_favorite=True,
        )
        dinner_outfit = self._create_outfit(
            alice_headers,
            "Dinner Look",
            [shirt["id"]],
            occasion="dinner",
        )
        unused_outfit = self._create_outfit(
            alice_headers,
            "Unused Look",
            [pants["id"]],
        )

        t1 = datetime(2026, 4, 1, 9, 0, tzinfo=timezone.utc)
        t2 = datetime(2026, 4, 10, 9, 0, tzinfo=timezone.utc)
        t3 = datetime(2026, 4, 5, 19, 0, tzinfo=timezone.utc)

        self._log_wear(alice_headers, outfit_id=work_outfit["id"], worn_at=t1.isoformat())
        self._log_wear(alice_headers, outfit_id=work_outfit["id"], worn_at=t2.isoformat())
        self._log_wear(alice_headers, outfit_id=dinner_outfit["id"], worn_at=t3.isoformat())

        usage = self.client.get("/analytics/outfit-usage", headers=alice_headers).json()
        self.assertEqual(usage["total_outfits"], 3)
        self.assertEqual(
            [(o["outfit_id"], o["wear_count"]) for o in usage["outfits"]],
            [
                (work_outfit["id"], 2),
                (dinner_outfit["id"], 1),
                (unused_outfit["id"], 0),
            ],
        )
        self.assertTrue(usage["outfits"][0]["last_worn_at"].startswith("2026-04-10T09:00:00"))
        self.assertTrue(usage["outfits"][1]["last_worn_at"].startswith("2026-04-05T19:00:00"))
        self.assertIsNone(usage["outfits"][2]["last_worn_at"])

        # Verify OpenAPI schema exposes all 6 analytics routes and formula doc without savings claims
        openapi = self.client.get("/openapi.json").json()
        paths = openapi["paths"]
        for route in [
            "/analytics/overview",
            "/analytics/wardrobe-distribution",
            "/analytics/wear-frequency",
            "/analytics/unused-items",
            "/analytics/outfit-usage",
            "/analytics/wardrobe-utilization",
        ]:
            self.assertIn(route, paths)

        util_desc = paths["/analytics/wardrobe-utilization"]["get"]["description"].lower()
        self.assertIn("worn_items / total_items", util_desc)
        self.assertIn("no environmental or financial savings", util_desc)
