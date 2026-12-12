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

    def test_streaming_metrics_need_response_evidence_and_complete_request_counts(self):
        policy = {"performance": {"streaming": True, "request_count": 128}}
        result = self.result("P6")
        with self.assertRaisesRegex(ValueError, "non-streaming"):
            ledger.validate_pass("P6", result, policy)
        result["metrics"].update(
            streaming=True,
            ttft_ms=20,
            tpot_ms=3,
            request_count=128,
            success_requests=128,
        )
        with self.assertRaisesRegex(ValueError, "observed"):
            ledger.validate_pass("P6", result, policy)
        result["checks"]["streaming_observed"] = True
        ledger.validate_pass("P6", result, policy)
        for field, value in (
            ("success_requests", 127),
            ("request_count", 129),
            ("tpot_ms", None),
            ("ttft_ms", float("nan")),
        ):
            bad = deepcopy(result)
            bad["metrics"][field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                ledger.validate_pass("P6", bad, policy)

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

    def comparison_run(self, score=90, baseline=95, drop=None, policy_baseline=None):
        self.config["accuracy"].update(
            baseline_percent=policy_baseline,
            max_drop_pp=drop,
            comparison_feature="deployment.quant_mode",
        )
        self.root = self.root.parent / "comparison"
        ledger.initialize(self.root, self.config)
        (self.root / "evidence/fixture.txt").write_text("SIMULATED", encoding="utf-8")
        self.advance(4)
        prior = self.result("P5")
        prior["metrics"]["accuracy_percent"] = baseline
        ledger.write_json(self.root / "evidence/baseline.json", prior)
        result = self.result("P5")
        result["metrics"]["accuracy_percent"] = score
        result["checks"]["single_feature_comparison"] = True
        result["baseline_result"] = "evidence/baseline.json"
        result["evidence"].append("evidence/baseline.json")
        return result, prior

    def test_baseline_without_drop_limit_reports_pp_without_inventing_a_loss_gate(self):
        result, _ = self.comparison_run(score=90, baseline=95)
        result["metrics"].update(baseline_accuracy_percent=1, accuracy_delta_pp=999)
        self.assertTrue(ledger.record(self.root, "P5", result))
        actual = ledger.load(self.root / "metrics.json")["P5"]
        self.assertEqual(actual["baseline_accuracy_percent"], 95)
        self.assertEqual(actual["accuracy_delta_pp"], -5)
        self.assertEqual(actual["comparison_feature"], "deployment.quant_mode")
        ledger.record(self.root, "P6", self.result("P6"))
        self.assertTrue(ledger.report(self.root))
        self.assertIn("-5.00 pp", (self.root / "report.md").read_text(encoding="utf-8"))

    def test_user_accuracy_floor_and_percent_range_remain_enforced(self):
        config = deepcopy(self.config)
        config["accuracy"].update(baseline_percent=None, max_drop_pp=None)
        for score in (90, 100):
            result = self.result("P5")
            result["metrics"]["accuracy_percent"] = score
            ledger.validate_pass("P5", result, config)
        for score in (89.99, 100.01):
            result["metrics"]["accuracy_percent"] = score
            with self.subTest(score=score), self.assertRaises(ValueError):
                ledger.validate_pass("P5", result, config)

    def test_feature_comparison_requires_baseline_evidence_and_setup_review(self):
        result, _ = self.comparison_run()
        for mutation in ("missing_baseline", "missing_check", "unlisted_evidence"):
            changed = deepcopy(result)
            if mutation == "missing_baseline":
                del changed["baseline_result"]
            elif mutation == "missing_check":
                del changed["checks"]["single_feature_comparison"]
            else:
                changed["evidence"].remove(changed["baseline_result"])
            with self.subTest(mutation=mutation), self.assertRaises(ValueError):
                ledger.record(self.root, "P5", changed)
        self.assertEqual(list((self.root / "results").glob("P5-*.json")), [])

    def test_baseline_must_be_qualified_and_use_the_same_accuracy_workload(self):
        result, prior = self.comparison_run()
        for where, key, value in (
            ("result", "execution", "simulation"),
            ("result", "status", "failed"),
            ("metrics", "dataset", "other-dataset"),
            ("metrics", "sample_count", 10),
            ("metrics", "accuracy_percent", 89),
            ("metrics", "accuracy_percent", 101),
        ):
            changed = deepcopy(prior)
            target = changed if where == "result" else changed["metrics"]
            target[key] = value
            ledger.write_json(self.root / "evidence/baseline.json", changed)
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                ledger.record(self.root, "P5", result)

    def test_an_explicit_loss_limit_still_blocks_and_failed_result_keeps_delta(self):
        result, _ = self.comparison_run(score=90, baseline=95, drop=1)
        with self.assertRaisesRegex(ValueError, "baseline drop"):
            ledger.record(self.root, "P5", result)
        result["status"] = "failed"
        self.assertFalse(ledger.record(self.root, "P5", result))
        self.assertEqual(
            ledger.load(self.root / "metrics.json")["P5"]["accuracy_delta_pp"], -5
        )

    def test_configured_baseline_must_match_the_actual_evidence(self):
        result, _ = self.comparison_run(policy_baseline=94, baseline=95)
        with self.assertRaisesRegex(ValueError, "does not match baseline evidence"):
            ledger.record(self.root, "P5", result)

    def test_blocked_accuracy_can_preserve_diagnostics_without_a_score(self):
        self.advance(4)
        result = self.result("P5", status="blocked", metrics={})
        self.assertFalse(ledger.record(self.root, "P5", result))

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

    def test_initialization_adopts_only_precollected_logs_and_evidence(self):
        root = self.root.parent / "staged"
        (root / "evidence").mkdir(parents=True)
        (root / "logs").mkdir()
        (root / "evidence/p0.txt").write_text("preserve", encoding="utf-8")
        ledger.initialize(root, self.config)
        self.assertEqual((root / "evidence/p0.txt").read_text(), "preserve")
        self.assertTrue((root / "state.json").is_file())
        occupied = self.root.parent / "occupied"
        occupied.mkdir()
        (occupied / "config.json").write_text("keep", encoding="utf-8")
        with self.assertRaises(FileExistsError):
            ledger.initialize(occupied, self.config)
        self.assertEqual((occupied / "config.json").read_text(), "keep")

    def test_downstream_blocked_can_be_recorded_but_never_passes_upstream(self):
        ledger.record(self.root, "P0", self.result("P0", status="failed"))
        self.assertFalse(
            ledger.record(
                self.root, "P6", self.result("P6", status="blocked", metrics={})
            )
        )
        state = ledger.load(self.root / "state.json")
        self.assertIn("P0", state["phases"]["P6"]["blocked_by"])
        self.assertFalse(ledger.report(self.root))
        self.assertIn("blocked", (self.root / "report.md").read_text())
        with self.assertRaisesRegex(ValueError, "upstream"):
            ledger.record(self.root, "P6", self.result("P6"))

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
