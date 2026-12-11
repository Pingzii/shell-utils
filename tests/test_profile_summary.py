"""Behavior checks for offline kernel summaries; no model, profiler or NPU needed."""

import csv
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "summarize_profile", ROOT / "scripts/summarize_profile.py"
)
summary = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(summary)
HEADERS = [
    "Name",
    "Start Time(us)",
    "Duration(us)",
    "Stream ID",
    "Input Shapes",
    "Input Data Types",
    "Accelerator Core",
    "Device ID",
]


class ProfileSummaryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def csv(self, rows, name="kernels.csv", headers=HEADERS):
        path = self.root / name
        with path.open("w", encoding="utf-8-sig", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(headers)
            writer.writerows(rows)
        return path

    def event(
        self,
        name="MatMul",
        start=0,
        duration=10,
        stream="18",
        shape="8;4096",
        dtype="BF16",
        core="AI_CORE",
        device="0",
    ):
        return [name, start, duration, stream, shape, dtype, core, device]

    def test_concurrent_streams_use_union_instead_of_summing_wall_time(self):
        path = self.csv(
            [
                self.event(start=0, duration=10),
                self.event(start=5, duration=10, stream="61"),
                self.event(start=20, duration=5),
            ]
        )
        result = summary.summarize(path)
        timing = result["intervals"]
        self.assertEqual(timing["covered_kernel_union_us"], 20)
        self.assertEqual(timing["summed_complete_kernel_us"], 25)
        self.assertEqual(timing["uncovered_us"], 5)
        self.assertEqual(timing["coverage_percent"], 80)
        self.assertEqual(
            timing["largest_uncovered_intervals"],
            [{"start_us": 15, "end_us": 20, "duration_us": 5}],
        )
        self.assertEqual(result["operators"][0]["p50_us"], 10)
        self.assertEqual(result["operators"][0]["source_line_ranges"], [[2, 4]])

    def test_window_clips_coverage_but_not_complete_kernel_latency(self):
        path = self.csv(
            [
                self.event(start=0, duration=10),
                self.event(start=7, duration=2),
                self.event(start=11, duration=10),
                self.event(
                    start=100, duration=100
                ),  # capture outside the requested step
            ]
        )
        result = summary.summarize(path, (5, 15))
        self.assertEqual(result["counts"]["boundary_crossing_kernels"], 2)
        self.assertEqual(result["counts"]["complete_kernels"], 1)
        self.assertEqual(result["operators"][0]["p50_us"], 2)
        self.assertEqual(result["intervals"]["covered_kernel_union_us"], 9)
        self.assertEqual(result["intervals"]["uncovered_us"], 1)
        with self.assertRaisesRegex(ValueError, "no complete kernels"):
            summary.summarize(path, (30, 40))

    def test_shape_dtype_and_core_are_not_merged(self):
        result = summary.summarize(
            self.csv(
                [
                    self.event(),
                    self.event(shape="16;4096"),
                    self.event(dtype="FP8"),
                    self.event(core="MIX_AIC"),
                ]
            )
        )
        self.assertEqual(len(result["operators"]), 4)

    def test_step_selection_uses_local_tags_and_rejects_missing_step_ids(self):
        path = self.csv(
            [
                self.event(start=0, duration=10) + ["197"],
                self.event(start=20, duration=5) + ["198"],
                self.event(start=3, duration=2) + [""],
            ],
            headers=HEADERS + ["Step Id"],
        )
        selected = summary.summarize(path, step="197")
        self.assertEqual(selected["counts"]["complete_kernels"], 1)
        self.assertEqual(selected["window"]["span_us"], 10)
        self.assertEqual(selected["window"]["step_id"], "197")
        self.assertIn("untagged", selected["limitations"][-1])
        missing = self.csv([self.event()], name="ffn.csv")
        with self.assertRaisesRegex(ValueError, "no Step Id"):
            summary.summarize(missing, step="197")
        with self.assertRaisesRegex(ValueError, "no tagged kernels"):
            summary.summarize(path, step="999")

    def test_raw_source_locations_survive_bom_blank_and_multiline_csv_rows(self):
        path = self.csv([[], self.event(name="first\nsecond"), self.event()])
        result = summary.summarize(path)
        by_name = {op["name"]: op for op in result["operators"]}
        self.assertEqual(by_name["first\nsecond"]["source_line_ranges"], [[3, 4]])
        self.assertEqual(by_name["MatMul"]["source_line_ranges"], [[5, 5]])
        self.assertEqual(
            result["source"]["sha256"],
            summary.hashlib.sha256(path.read_bytes()).hexdigest(),
        )

    def test_comparison_preserves_missing_groups_and_unequal_counts(self):
        baseline = summary.summarize(
            self.csv(
                [
                    self.event(duration=10),
                    self.event(duration=20),
                    self.event(name="old"),
                ],
                "before.csv",
            )
        )
        candidate = summary.summarize(
            self.csv(
                [
                    self.event(duration=12),
                    self.event(name="new"),
                ],
                "after.csv",
            )
        )
        by_name = {op["name"]: op for op in summary.compare(candidate, baseline)}
        self.assertAlmostEqual(by_name["MatMul"]["p50_delta_percent"], -20)
        self.assertEqual(by_name["MatMul"]["candidate"]["count"], 1)
        self.assertEqual(by_name["MatMul"]["baseline"]["count"], 2)
        self.assertEqual(by_name["old"]["status"], "baseline_only")
        self.assertIsNone(by_name["old"]["total_delta_us"])
        self.assertIsNone(by_name["new"]["p50_delta_percent"])

    def test_invalid_rows_units_and_aggregate_tables_fail_explicitly(self):
        for value in ("nan", "inf", "-1", "not a number", ""):
            with self.subTest(value=value), self.assertRaises(ValueError):
                summary.summarize(self.csv([self.event(duration=value)]))
        for headers in (
            ["Name", "Start Time(ms)", "Duration(ms)", "Stream ID"],
            ["Name", "Count", "Total Time(us)", "Average Time(us)"],
            ["Name", "Start Time(us)", "Duration(us)", "Duration (us)", "Stream ID"],
        ):
            with self.subTest(headers=headers), self.assertRaises(ValueError):
                summary.summarize(self.csv([], headers=headers))
        with self.assertRaisesRegex(ValueError, "malformed CSV"):
            summary.summarize(self.csv([self.event()[:-1]]))
        with self.assertRaisesRegex(ValueError, "multiple devices"):
            summary.summarize(self.csv([self.event(), self.event(device="1")]))

    def test_cli_generates_reports_offline_and_never_overwrites(self):
        path = self.csv([self.event()])
        before = path.read_bytes()
        output = self.root / "report"
        command = [
            sys.executable,
            str(ROOT / "scripts/summarize_profile.py"),
            str(path),
            "--baseline",
            str(path),
            "--output",
            str(output),
        ]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads((output / "summary.json").read_text(encoding="utf-8"))
        self.assertEqual(data["comparison"][0]["p50_delta_percent"], 0)
        self.assertIn(
            "not device", (output / "analysis.md").read_text(encoding="utf-8")
        )
        saved = (output / "summary.json").read_bytes()
        again = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(again.returncode, 1)
        self.assertEqual((output / "summary.json").read_bytes(), saved)
        self.assertEqual(path.read_bytes(), before)

    def test_bad_comparison_window_or_input_creates_no_report(self):
        path = self.csv([self.event()])
        for extra in (
            ["--baseline", str(path), "--window", "0", "10"],
            ["--window", "10", "0"],
            ["--window", "nan", "10"],
            ["--window", "0", "0"],
        ):
            output = self.root / "absent"
            command = [
                sys.executable,
                str(ROOT / "scripts/summarize_profile.py"),
                str(path),
                "--output",
                str(output),
                *extra,
            ]
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
