"""Offline gate behavior. Fixtures are not hardware deployment evidence."""

from copy import deepcopy
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "agent_run", ROOT / "scripts/agent_run.py"
)
ledger = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ledger)


class AgentRunTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "run"
        self.config = {
            "goal": "e2e",
            "accuracy": {
                "dataset": "gsm8k",
                "sample_count": 1319,
                "threshold_percent": 90,
                "baseline_percent": 91,
                "max_drop_pp": 1,
            },
        }
        ledger.initialize(self.root, self.config)
        (self.root / "evidence/fixture.txt").write_text(
            "SIMULATED FIXTURE ONLY", encoding="utf-8"
        )

    def result(self, phase, **changes):
        result = {
            "status": "passed",
            "execution": "hardware",
            "evidence": ["evidence/fixture.txt"],
            "checks": dict.fromkeys(ledger.CHECKS.get(phase, ()), True),
            "metrics": {},
        }
        if phase == "P2":
            result["metrics"] = {"marker": "AFD_OPS_OK"}
        if phase == "P5":
            result["metrics"] = {
                "dataset": "gsm8k",
                "sample_count": 1319,
                "accuracy_percent": 91,
            }
        if phase == "P6":
            result["metrics"] = {
                "profiling_enabled": False,
                "streaming": False,
                "failed_requests": 0,
                "total_token_throughput": 1000,
            }
        result.update(changes)
        return result

    def advance(self, last):
        for p in list(ledger.PHASES)[: last + 1]:
            ledger.record(self.root, p, self.result(p))

    def test_accuracy_failure_blocks_performance_and_partial_report(self):
        self.advance(4)
        low = self.result("P5")
        low["metrics"]["accuracy_percent"] = 89
        with self.assertRaisesRegex(ValueError, "below"):
            ledger.record(self.root, "P5", low)
        low["status"] = "failed"
        self.assertFalse(ledger.record(self.root, "P5", low))
        with self.assertRaisesRegex(ValueError, "upstream"):
            ledger.record(self.root, "P6", self.result("P6"))
        self.assertFalse(ledger.report(self.root))
        self.assertIn(
            "INCOMPLETE", (self.root / "report.md").read_text(encoding="utf-8")
        )

    def test_retry_keeps_failure_and_allows_performance_only_after_accuracy_pass(self):
        self.advance(4)
        ledger.record(self.root, "P5", self.result("P5", status="failed"))
        ledger.record(self.root, "P5", self.result("P5"))
        ledger.record(self.root, "P6", self.result("P6"))
        self.assertTrue(ledger.report(self.root))
        self.assertEqual(len(list((self.root / "results").glob("P5-*.json"))), 2)

    def test_profiling_contamination_and_nonstreaming_latency_are_rejected(self):
        self.advance(5)
        for field, value in (
            ("profiling_enabled", True),
            ("ttft_ms", 123),
            ("failed_requests", 1),
            ("total_token_throughput", float("nan")),
        ):
            with self.subTest(field=field):
                result = self.result("P6")
                result["metrics"][field] = value
                with self.assertRaises(ValueError):
                    ledger.record(self.root, "P6", result)

    def test_missing_threshold_wrong_sample_count_and_baseline_drop_are_rejected(self):
        for policy, metrics in (
            ({"threshold_percent": None}, {}),
            ({}, {"sample_count": 10}),
            ({"baseline_percent": 95}, {}),
        ):
            with self.subTest(policy=policy, metrics=metrics):
                config = deepcopy(self.config)
                config["accuracy"].update(policy)
                result = self.result("P5")
                result["metrics"].update(metrics)
                with self.assertRaises(ValueError):
                    ledger.validate_pass("P5", result, config)

    def test_changed_config_cannot_reuse_gates(self):
        config = dict(self.config, deployment={"quant_mode": 4})
        ledger.write_json(self.root / "config.json", config)
        with self.assertRaisesRegex(ValueError, "config changed"):
            ledger.record(self.root, "P0", self.result("P0"))

    def test_evidence_must_exist_inside_run(self):
        for evidence in (
            ["missing.log"],
            ["../outside.txt"],
            [str(self.root / "evidence/fixture.txt")],
        ):
            with self.subTest(evidence=evidence):
                with self.assertRaises(ValueError):
                    ledger.record(self.root, "P0", self.result("P0", evidence=evidence))

    def test_simulation_cannot_pass_and_marker_does_not_replace_op_checks(self):
        with self.assertRaisesRegex(ValueError, "simulation"):
            ledger.record(self.root, "P0", self.result("P0", execution="simulation"))
        self.advance(1)
        with self.assertRaisesRegex(ValueError, "required_libraries_loaded"):
            result = self.result("P2")
            result["checks"]["required_libraries_loaded"] = False
            ledger.record(self.root, "P2", result)

    def test_existing_run_is_never_reinitialized(self):
        with self.assertRaises(FileExistsError):
            ledger.initialize(self.root, self.config)
        self.assertTrue((self.root / "config.json").is_file())

    def test_credentials_are_rejected(self):
        for value in (
            {"api_key": "not-for-storage"},
            {"url": "https://u:p@example.org"},
            {"notes": "Bearer do-not-store"},
        ):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ValueError, "credential"):
                    ledger.safe_metadata(value)

    def test_later_pass_prevents_replacing_upstream_evidence(self):
        self.advance(2)
        with self.assertRaisesRegex(ValueError, "later gates"):
            ledger.record(self.root, "P1", self.result("P1"))

    def test_lock_excludes_parallel_writers(self):
        with ledger.locked(self.root):
            with self.assertRaisesRegex(ValueError, "locked"):
                with ledger.locked(self.root):
                    self.fail("second writer entered")
        self.assertFalse((self.root / ".ledger.lock").exists())


if __name__ == "__main__":
    unittest.main()
