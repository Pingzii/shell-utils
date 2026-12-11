"""Offline profiler orchestration/analysis tests; no actual model or NPU import."""

import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "parse_profiles", ROOT / "scripts/parse_profiles.py"
)
parser = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(parser)
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")


def artifact(trace, name="trace_view.json", content="{}"):
    path = trace / "ASCEND_PROFILER_OUTPUT" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


class ParseProfileTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for side in ("attn", "ffn"):
            for rank in range(2):
                (self.root / "run" / side / f"rank{rank}_ascend_pt").mkdir(parents=True)

    def test_complete_outputs_do_not_import_npu_or_reanalyse(self):
        for trace in self.root.rglob("*_ascend_pt"):
            artifact(trace)
        with (
            patch.dict(sys.modules, {"torch_npu": None}),
            patch.object(parser, "analyse_trace") as analyse,
        ):
            result = parser.process(self.root, expected_traces=2)
        self.assertTrue(result["complete"])
        analyse.assert_not_called()

    def test_analysis_progress_marks_start_and_finish_without_polluting_summary(self):
        messages = []
        with patch.object(
            parser, "analyse_trace", side_effect=lambda path: artifact(path)
        ):
            result = parser.process(self.root, progress=messages.append)
        self.assertTrue(result["complete"])
        self.assertEqual(sum(message.startswith("ANALYSE ") for message in messages), 4)
        self.assertEqual(
            sum(message.startswith("ANALYSED ") for message in messages), 4
        )

    def test_missing_side_and_wrong_trace_count_fail_completeness(self):
        for trace in self.root.rglob("*_ascend_pt"):
            artifact(trace)
        shutil.rmtree(self.root / "run/ffn")
        result = parser.process(self.root, expected_traces=3, check_only=True)
        self.assertFalse(result["complete"])
        self.assertTrue(all(g["errors"] for g in result["groups"]))

    def test_empty_and_missing_collections_are_not_success(self):
        for path in (self.root / "absent", self.root / "empty"):
            if path.name == "empty":
                path.mkdir()
            self.assertFalse(parser.process(path)["complete"])
        self.assertFalse(parser.process(self.root, check_only=True)["complete"])

    def test_analyse_return_without_output_and_exceptions_are_failures(self):
        for outcome in (
            lambda path: None,
            lambda path: (_ for _ in ()).throw(RuntimeError("bad trace")),
        ):
            with (
                self.subTest(outcome=outcome),
                patch.object(parser, "analyse_trace", side_effect=outcome),
            ):
                result = parser.process(self.root)
                self.assertFalse(result["complete"])
                self.assertTrue(
                    all(
                        t["status"] == "failed"
                        for g in result["groups"]
                        for t in g["traces"]
                    )
                )

    def test_analysed_success_requires_all_requested_artifacts(self):
        def analyse(path):
            artifact(path)
            artifact(path, "kernel_details.csv", "Name,Duration\na2e,1\n")

        required = (
            "ASCEND_PROFILER_OUTPUT/trace_view.json",
            "ASCEND_PROFILER_OUTPUT/kernel_details.csv",
        )
        with patch.object(parser, "analyse_trace", side_effect=analyse):
            result = parser.process(self.root, expected_traces=2, required=required)
        self.assertTrue(result["complete"])
        self.assertEqual(
            sum(
                t["status"] == "analysed" for g in result["groups"] for t in g["traces"]
            ),
            4,
        )

    def test_zero_length_trace_is_not_ready(self):
        for trace in self.root.rglob("*_ascend_pt"):
            artifact(trace, content="")
        self.assertFalse(parser.process(self.root, check_only=True)["complete"])

    def test_single_run_and_direct_trace_layouts(self):
        for trace in self.root.rglob("*_ascend_pt"):
            artifact(trace)
        self.assertTrue(
            parser.process(self.root / "run", layout="run", expected_traces=2)[
                "complete"
            ]
        )
        self.assertTrue(
            parser.process(self.root / "run/attn", layout="traces", expected_traces=2)[
                "complete"
            ]
        )

    def test_check_only_cli_never_needs_torch_and_preserves_existing_summary(self):
        summary = self.root / "summary.json"
        result = subprocess.run(
            [
                sys.executable,
                str(ROOT / "scripts/parse_profiles.py"),
                str(self.root),
                "--check-only",
                "--summary",
                str(summary),
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 1)
        self.assertFalse(json.loads(summary.read_text(encoding="utf-8"))["complete"])
        before = summary.read_bytes()
        result = subprocess.run(
            [
                sys.executable,
                str(ROOT / "scripts/parse_profiles.py"),
                str(self.root),
                "--check-only",
                "--summary",
                str(summary),
            ],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2)
        self.assertEqual(summary.read_bytes(), before)


@unittest.skipUnless(BASH, "Git Bash or Bash is required")
class ProfileLaunchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = dict(os.environ, AFD_PROF_ROOT=(self.root / "traces").as_posix())
        self.serve = self.root / "scenario-serve.sh"
        self.serve.write_text("exit 0\n", encoding="utf-8", newline="\n")
        self.serve_arg = " --serve-script " + shlex.quote(self.serve.as_posix())

    def bash(self, code):
        return subprocess.run(
            [BASH, "-c", code],
            cwd=ROOT,
            env=self.env,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=15,
        )

    def test_source_exports_requested_role_without_filesystem_effects(self):
        for script, prefix in (("attn", "ATTENTION"), ("ffn", "FFN")):
            with self.subTest(script=script):
                result = self.bash(
                    f'source scripts/prof_env_{script}.sh same_run && printf "%s" "$AFD_NPU_{prefix}_PROFILER_DIR"'
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(result.stdout.endswith(f"/same_run/{script}"))
        self.assertFalse((self.root / "traces").exists())

    def test_print_handles_aliases_and_creates_no_output(self):
        for role, side in (("a", "attn"), ("attention", "attn"), ("f", "ffn")):
            result = self.bash(
                f"bash scripts/afd_prof_run.sh {role} same_run --print" + self.serve_arg
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(f"Role={side}", result.stdout)
            self.assertIn(f"/same_run/{side}", result.stdout)
        self.assertFalse((self.root / "traces").exists())

    def test_invalid_name_unknown_flag_and_unbounded_schedule_are_rejected(self):
        for args in ("attn ../escape --print", "attn run --typo", "npu run --print"):
            result = self.bash("bash scripts/afd_prof_run.sh " + args + self.serve_arg)
            self.assertEqual(result.returncode, 2)
        self.env["PROF_ACTIVE"] = "0"
        self.assertEqual(
            self.bash(
                "bash scripts/afd_prof_run.sh attn run --print" + self.serve_arg
            ).returncode,
            2,
        )
        self.assertFalse((self.root / "traces").exists())

    def test_no_scenario_launcher_never_falls_back_to_a_model_default(self):
        for options in ("", " --print"):
            result = self.bash("bash scripts/afd_prof_run.sh attn run" + options)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn("--serve-script is required", result.stderr)
        self.assertFalse((self.root / "traces").exists())

    def test_exec_preserves_exit_status_arguments_and_cannot_reuse_role_directory(self):
        fake = self.root / "fake-serve.sh"
        fake.write_text(
            'printf "ACTIVE=%s ARG=%s\\n" "$AFD_NPU_ATTENTION_PROFILER_ACTIVE" "$1"\nexit 23\n',
            encoding="utf-8",
            newline="\n",
        )
        command = f"bash scripts/afd_prof_run.sh attn run --serve-script {shlex.quote(fake.as_posix())} -- --enforce-eager"
        result = self.bash(command)
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertIn("ACTIVE=10 ARG=--enforce-eager", result.stdout)
        marker = self.root / "traces/run/attn/existing.txt"
        marker.write_text("keep", encoding="utf-8")
        result = self.bash(command)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(marker.read_text(encoding="utf-8"), "keep")


if __name__ == "__main__":
    unittest.main()
