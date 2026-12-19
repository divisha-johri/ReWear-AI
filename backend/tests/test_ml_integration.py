import asyncio
import json
import os
import secrets
import subprocess
import sys
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from app.core.config import Settings, get_settings
from app.services.ml_integration import (
    MLDependencyError,
    MLInferenceError,
    MLServiceDisabledError,
    predict_usage,
    recommend_outfits,
    score_purchase_compatibility,
)


class MLIntegrationTests(unittest.IsolatedAsyncioTestCase):
    """Unit tests for the pure-Python backend ML integration service."""

    def setUp(self) -> None:
        self._prev_ml_enabled = os.environ.get("ML_ENABLED")
        self._prev_secret = os.environ.get("JWT_SECRET_KEY")
        os.environ["JWT_SECRET_KEY"] = secrets.token_hex(32)
        os.environ.pop("ML_ENABLED", None)
        get_settings.cache_clear()

    def tearDown(self) -> None:
        if self._prev_ml_enabled is None:
            os.environ.pop("ML_ENABLED", None)
        else:
            os.environ["ML_ENABLED"] = self._prev_ml_enabled

        if self._prev_secret is None:
            os.environ.pop("JWT_SECRET_KEY", None)
        else:
            os.environ["JWT_SECRET_KEY"] = self._prev_secret
        get_settings.cache_clear()

    def _run_isolated_probe(self, script: str) -> dict[str, object]:
        backend_dir = Path(__file__).resolve().parents[1]
        env = os.environ.copy()
        env["JWT_SECRET_KEY"] = secrets.token_hex(32)
        env["VISION_ENABLED"] = "false"
        env.pop("ML_ENABLED", None)

        result = subprocess.run(
            [sys.executable, "-c", script],
            cwd=str(backend_dir),
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(
            result.returncode,
            0,
            f"Isolated ML probe failed:\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}",
        )
        return json.loads(result.stdout.strip().splitlines()[-1])

    def test_ml_enabled_defaults_to_false_and_no_heavy_vision_imports_on_startup(self) -> None:
        settings = Settings(_env_file=None)
        self.assertFalse(settings.ML_ENABLED)

        probe = (
            "import json, sys\n"
            "from fastapi.testclient import TestClient\n"
            "from app.core.config import Settings\n"
            "assert Settings(_env_file=None).ML_ENABLED is False\n"
            "import app.main\n"
            "with TestClient(app.main.app) as client:\n"
            "    response = client.get('/')\n"
            "    assert response.status_code == 200, response.text\n"
            "heavy = [m for m in ('torch', 'torchvision', 'cv2', 'PIL') if m in sys.modules]\n"
            "print(json.dumps({'loaded_heavy': heavy}))\n"
        )
        payload = self._run_isolated_probe(probe)
        self.assertEqual(payload["loaded_heavy"], [])

    async def test_disabled_configuration_blocks_all_ml_calls_without_importing(self) -> None:
        disabled_settings = Settings(_env_file=None, ML_ENABLED=False)

        with patch("app.services.ml_integration.importlib.import_module") as mock_import:
            with self.assertRaises(MLServiceDisabledError):
                await recommend_outfits([], [], settings=disabled_settings)
            with self.assertRaises(MLServiceDisabledError):
                await predict_usage("user-1", [], [], settings=disabled_settings)
            with self.assertRaises(MLServiceDisabledError):
                await score_purchase_compatibility({}, [], settings=disabled_settings)

        mock_import.assert_not_called()

    async def test_ml_functions_run_in_worker_threadpool_and_forward_arguments(self) -> None:
        enabled_settings = Settings(_env_file=None, ML_ENABLED=True)
        caller_thread_id = threading.get_ident()
        observed_threads: list[int] = []

        def fake_recommend(items, wear_logs, **kwargs):
            observed_threads.append(threading.get_ident())
            return [{"item_ids": ["a", "b"], "score": 0.91, "occasion": kwargs["occasion"]}]

        def fake_predict(user_id, items, wear_logs, **kwargs):
            observed_threads.append(threading.get_ident())
            return {"user_id": user_id, "mode": kwargs["mode"], "predictions": []}

        def fake_score(candidate, wardrobe, **kwargs):
            observed_threads.append(threading.get_ident())
            return {"compatibility_score": 0.84, "top_matching_outfits": []}

        fake_module = SimpleNamespace(
            recommend_outfits_from_records=MagicMock(side_effect=fake_recommend),
            predict_usage_from_records=MagicMock(side_effect=fake_predict),
            score_purchase_compatibility=MagicMock(side_effect=fake_score),
        )

        with patch("app.services.ml_integration.importlib.import_module", return_value=fake_module):
            recs = await recommend_outfits(
                [{"id": "a"}],
                [],
                occasion="work",
                top_k=5,
                settings=enabled_settings,
            )
            preds = await predict_usage(
                "user-1",
                [{"id": "a"}],
                [],
                mode="baseline",
                settings=enabled_settings,
            )
            compat = await score_purchase_compatibility(
                {"name": "Blazer"},
                [{"id": "a"}],
                top_k=2,
                settings=enabled_settings,
            )

        self.assertEqual(recs, [{"item_ids": ["a", "b"], "score": 0.91, "occasion": "work"}])
        self.assertEqual(preds, {"user_id": "user-1", "mode": "baseline", "predictions": []})
        self.assertEqual(compat, {"compatibility_score": 0.84, "top_matching_outfits": []})
        self.assertEqual(len(observed_threads), 3)
        for worker_tid in observed_threads:
            self.assertNotEqual(worker_tid, caller_thread_id)

    async def test_missing_dependency_and_inference_failures_raise_structured_errors(self) -> None:
        enabled_settings = Settings(_env_file=None, ML_ENABLED=True)

        with patch(
            "app.services.ml_integration.importlib.import_module",
            side_effect=ModuleNotFoundError("No module named 'ml.service'"),
        ):
            with self.assertRaises(MLDependencyError):
                await recommend_outfits([], [], settings=enabled_settings)

        incomplete_module = SimpleNamespace()
        with patch("app.services.ml_integration.importlib.import_module", return_value=incomplete_module):
            with self.assertRaises(MLDependencyError):
                await predict_usage("user-1", [], [], settings=enabled_settings)

        failing_module = SimpleNamespace(
            score_purchase_compatibility=MagicMock(side_effect=ValueError("bad candidate"))
        )
        with patch("app.services.ml_integration.importlib.import_module", return_value=failing_module):
            with self.assertRaises(MLInferenceError):
                await score_purchase_compatibility({}, [], settings=enabled_settings)

    async def test_real_pure_python_ml_service_runs_without_heavy_vision_imports(self) -> None:
        probe = (
            "import asyncio, json, sys\n"
            "from app.core.config import Settings\n"
            "from app.services.ml_integration import (\n"
            "    predict_usage, recommend_outfits, score_purchase_compatibility\n"
            ")\n"
            "async def main():\n"
            "    enabled_settings = Settings(_env_file=None, ML_ENABLED=True)\n"
            "    items = [\n"
            "        {'id': 'top-1', 'name': 'White Shirt', 'category': 'shirt', 'color': 'white'},\n"
            "        {'id': 'bot-1', 'name': 'Blue Jeans', 'category': 'jeans', 'color': 'blue'},\n"
            "    ]\n"
            "    recs = await recommend_outfits(items, [], occasion='casual', top_k=2, settings=enabled_settings)\n"
            "    preds = await predict_usage('u-1', items, [], mode='baseline', settings=enabled_settings)\n"
            "    compat = await score_purchase_compatibility(\n"
            "        {'name': 'Navy Jacket', 'category': 'jacket', 'color': 'navy'},\n"
            "        items,\n"
            "        top_k=2,\n"
            "        settings=enabled_settings,\n"
            "    )\n"
            "    heavy = [m for m in ('torch', 'torchvision', 'cv2', 'PIL') if m in sys.modules]\n"
            "    return {\n"
            "        'recs_is_list': isinstance(recs, list),\n"
            "        'recs_count': len(recs),\n"
            "        'preds_mode': preds.get('mode'),\n"
            "        'has_compat': 'compatibility_score' in compat,\n"
            "        'loaded_heavy': heavy,\n"
            "    }\n"
            "print(json.dumps(asyncio.run(main())))\n"
        )
        payload = await asyncio.to_thread(self._run_isolated_probe, probe)
        self.assertTrue(payload["recs_is_list"])
        self.assertGreaterEqual(payload["recs_count"], 1)
        self.assertEqual(payload["preds_mode"], "baseline")
        self.assertTrue(payload["has_compat"])
        self.assertEqual(payload["loaded_heavy"], [])
