# SPDX-License-Identifier: Apache-2.0
"""Exercise the Lock generator with real local commits and candidate-owned scope plans."""

import argparse
import ast
import copy
import errno
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
GENERATOR = ROOT / "scripts/update-skills-catalog-lock.ps1"
BRIDGE = "scripts/skills-catalog-lock-bridge.py"
LOCK = "catalog/skills-catalog-lock.json"
CATALOG = "catalog/skills-catalog.json"
PLAN = "catalog/skills-catalog-lock-scope-plan.json"
INSTALL_SMOKE = "syp101-production-smoke.yml"


def encode(doc):
    return (json.dumps(doc, sort_keys=True, ensure_ascii=False, separators=(",", ":")) + "\n").encode()


def legacy_bytes(doc):
    root_keys = ("schemaVersion", "catalogId", "catalogSha256", "projectionContractSha256")
    source_keys = ("id", "repository", "requestedRef", "requestedRefType", "resolvedCommit",
                   "resolvedVersion", "archiveSha256")
    skill_keys = ("id", "sourceId", "sourcePath", "contentSha256")
    ordered = {key: doc[key] for key in root_keys}
    for name, keys in (("sources", source_keys), ("skills", skill_keys)):
        ordered[name] = [{key: row[key] for key in keys} for row in sorted(doc[name], key=lambda row: row["id"])]
    return (json.dumps(ordered, ensure_ascii=False, separators=(",", ":")) + "\n").encode()


def sha256(raw):
    return hashlib.sha256(raw).hexdigest()


WORKFLOW_STEPS = (
    ("syp86-production-lock.yml", "Validate checked-in lock"),
    (INSTALL_SMOKE, "Check production lock"),
)


def assert_workflow_triggers(test, workflow, raw):
    trigger_block = re.search(r"(?m)^on:\s*\n((?:^[ \t]+.*\n|^\n)+)", raw)
    test.assertIsNotNone(trigger_block, workflow)
    events = dict(re.findall(r"(?m)^  ([a-z_]+):[^\S\n]*\n((?:^    .*\n)*)", trigger_block[1]))
    test.assertIn("workflow_dispatch", events, workflow)
    for event in ("push", "pull_request_target" if workflow.startswith("syp86") else "pull_request"):
        test.assertIn(event, events, workflow)
        branches = re.fullmatch(r"    branches:\n((?:      - [\w/-]+\n)+)", events[event])
        test.assertIsNotNone(branches, (workflow, event))
        expected = "      - syp-101\n      - main\n" if workflow == INSTALL_SMOKE and event == "push" else "      - main\n"
        test.assertEqual(branches[1], expected, (workflow, event))
    test.assertRegex(raw, r"(?m)^  group: .*github\.event\.pull_request\.number.*$")
    test.assertRegex(raw, r"(?m)^  cancel-in-progress: true$")


def production_workflow_entries(test):
    for workflow, step in WORKFLOW_STEPS:
        raw = (ROOT / ".github/workflows" / workflow).read_text(encoding="utf-8")
        assert_workflow_triggers(test, workflow, raw)
        step_pattern = rf"(?m)^      - name: {step}\n(?:^        .*\n)*?^        run: \|\n"
        block = re.search(step_pattern + r"((?:^          .*\n)+)", raw)
        test.assertIsNotNone(block, workflow)
        step_text = re.search(rf"(?ms)^      - name: {step}\n(.*?)(?=^      - |\Z)", raw)[1]
        test.assertNotRegex(step_text, r"(?m)^        if:")
        if workflow == INSTALL_SMOKE:
            test.assertIn("& ./scripts/update-skills-catalog-lock.ps1 -Check -SmokeCheck\n", step_text)
            test.assertNotIn("Stage protected lock validator", raw)
        else:
            test.assertIn("workflow_dispatch:\n    inputs:\n      candidate_sha:", raw)
            test.assertIn("github.ref == 'refs/heads/main' && github.ref_protected", raw)
            test.assertIn("github.workflow_sha == github.sha", raw)
            test.assertIn("DISPATCH_CANDIDATE_SHA: ${{ inputs.candidate_sha }}", step_text)
        yield workflow, "\n".join(line[10:] for line in block[1].splitlines())


class ScopePlan(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args]).decode().strip()

    def commit(self, *parents, root=False, with_fixture_email=False):
        self.git("add", ".")
        email = "fixture@example.test" if with_fixture_email else ""
        identity = ("-c", "user.name=Fixture", "-c", f"user.email={email}",
                    "-c", "commit.gpgSign=false")
        if parents or root:
            return self.git(*identity, "commit-tree", self.git("write-tree"), "-m", "Fixture", *parents)
        self.git(*identity, "commit", "--allow-empty", "-qm", "Fixture")
        return self.git("rev-parse", "HEAD")

    def protect(self, commit):
        subprocess.run(["git", "--git-dir", str(self.origin), "fetch", "--quiet", "--no-tags",
                        "--no-auto-maintenance", str(self.repo), f"+{commit}:refs/heads/main"], check=True)

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="lock-scope-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.repo = self.root / "central"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main", "--template=")
        self.git("config", "core.autocrlf", "false")
        (self.repo / "catalog").mkdir()
        (self.repo / "consumer").mkdir()
        for name in ("central-lock-check.py", "central-lock-admission.py"):
            (self.repo / "consumer" / name).write_bytes(b"# fixture\n")
        for path in (BRIDGE, GENERATOR.relative_to(ROOT), "consumer/bootstrap/central_lock.py",
                     "scripts/Build-SkillsCatalogPayload.ps1", "scripts/skills-catalog-contract.psm1",
                     "scripts/skills-source-retrieval.psm1", "scripts/skills-source-acquisition.psm1",
                     "scripts/safe-zip.psm1"):
            target = self.repo / path
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, target)
        self.catalog = self.repo / CATALOG
        self.catalog.write_bytes((ROOT / "catalog/examples/skills-catalog-v3.example.json").read_bytes())
        self.base_lock = self.repo / LOCK
        base = json.loads((ROOT / "catalog/examples/skills-catalog-lock-v4.example.json").read_bytes())
        del base["catalogSchemaVersion"], base["consumerCi"]
        base["schemaVersion"] = 3
        base["catalogSha256"] = sha256(self.catalog.read_bytes())
        self.base_lock.write_bytes(legacy_bytes(base))
        self.pins = self.repo / "catalog/skills-catalog.sources.json"
        sources = [{key: row[key] for key in (
            "id", "requestedRef", "requestedRefType", "resolvedCommit", "resolvedVersion",
        )} for row in base["sources"]]
        self.pins.write_bytes(encode({"schemaVersion": 1, "catalogId": base["catalogId"], "sources": sources}))
        self.selected = self.commit()
        self.origin = self.root / "protected.git"
        subprocess.run(["git", "init", "-q", "--bare", "--template=", str(self.origin)],
                       check=True, capture_output=True)
        self.git("remote", "add", "origin", str(self.origin))
        self.protect(self.selected)
        self.output = self.root / "candidate.json"
        self.plan_path = self.repo / PLAN
        self.row = {"centralCommit": self.selected, "status": "eligible"}
        self.plan = self.make_plan([
            {"repositoryId": key, "before": None, "after": self.row.copy()} for key in range(11, 15)
        ])
        self.write_plan()

    def make_plan(self, rows):
        return {
            "schemaVersion": 1,
            "expectedParent": self.git("rev-parse", "HEAD"),
            "activationEpoch": {"before": None, "after": None},
            "repositories": rows,
        }

    def write_plan(self):
        self.plan_path.write_bytes(encode(self.plan))

    def invoke(self, script, *parameters, env=None):
        if env is None:
            env = {name: value for name, value in os.environ.items() if not name.startswith("GITHUB_")}
        return subprocess.run(
            ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(script), *map(str, parameters)],
            capture_output=True, encoding="utf-8", errors="replace", timeout=90,
            cwd=self.repo, env=env,
        )

    def assert_verdict(self, result, code):
        message = result.stdout + result.stderr
        verdicts = re.findall(r'catalog-lock-verdict (\{[^\r\n]+\})', message)
        expected = {"accepted": code == "ok", "code": code}
        self.assertEqual([json.loads(verdict) for verdict in verdicts], [expected], message)
        self.assertEqual(result.returncode == 0, expected["accepted"], message)
        return message

    def generate(self, *switches, error=None, env=None, committed=False):
        if not committed:
            if self.output != self.base_lock:
                switches = ("-OutputPath", self.output, *switches)
            elif "-Check" in switches:
                switches += ("-CheckWorkingTree",)
        result = self.invoke(GENERATOR, "-BridgeRepositoryPath", self.repo, *switches, env=env)
        if error and "Python 3.12" in error:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
            return result.stderr
        return self.assert_verdict(result, error or "ok")

    def initialize(self):
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        current = self.commit()
        self.protect(current)
        return current

    def quarantine(self):
        changed = {**self.row, "status": "quarantined"}
        self.plan = self.make_plan([{"repositoryId": 11, "before": self.row.copy(), "after": changed}])
        self.write_plan()

    # Scenario: A v3 Lock and a complete initialization plan are ready for generation.
    # Purpose: Verify the exact payload and reject a destination with unapplied Lock bytes.
    def test_InterT10_preserves_payload_and_rebuilds_exact_bytes(self):
        self.output.write_bytes(self.base_lock.read_bytes())
        self.generate(error="candidate-bytes-mismatch")
        self.assertEqual(self.output.read_bytes(), self.base_lock.read_bytes())
        self.output.unlink()
        self.generate()
        raw = self.output.read_bytes()
        output = json.loads(raw)
        original = json.loads(self.base_lock.read_bytes())
        self.assertEqual(output.pop("consumerCi"), {
            "activationEpoch": None, "repositories": {str(key): self.row for key in range(11, 15)},
        })
        self.assertEqual(output.pop("catalogSchemaVersion"), 3)
        output["schemaVersion"] = 3
        self.assertEqual(output, original)
        self.assertEqual(self.catalog.read_bytes(), (ROOT / "catalog/examples/skills-catalog-v3.example.json").read_bytes())
        self.generate("-Check")
        self.generate()
        self.assertEqual(self.output.read_bytes(), raw)
        self.output.write_bytes(raw.replace(b"\n", b"\r\n"))
        self.generate("-Check", error="candidate-bytes-mismatch")

    def test_InterT25_binds_initialization_to_exact_candidate_catalog_bytes(self):
        with self.catalog.open("ab") as stream:
            stream.write(b" ")
        self.generate()
        expected = json.loads(self.output.read_bytes())
        self.assertEqual(expected["catalogSha256"], sha256(self.catalog.read_bytes()))
        self.generate("-Check")
        self.catalog.write_bytes(self.catalog.read_bytes() + b"\n")
        self.generate("-Check", error="candidate-bytes-mismatch")

    def test_InterT27_refuses_inconsistent_protected_source_pins(self):
        pins = json.loads(self.pins.read_bytes())
        pins["sources"][0]["resolvedVersion"] = "different"
        self.pins.write_bytes(encode(pins))
        self.protect(self.commit())
        self.plan = self.make_plan(self.plan["repositories"])
        self.write_plan()
        self.git("checkout", "-q", "--detach")
        self.generate(error="plan-not-allowed-in-repair")
        self.plan_path.unlink()
        self.generate(error="protected-tip-invalid")

    # Scenario: A candidate commit changes resolvedCommit and keeps its Catalog and rebuilt Lock.
    # Purpose: Check the candidate pins independently of the protected parent's verified pins.
    def test_InterT28_refuses_candidate_source_pin_drift(self):
        self.generate()
        candidate_lock = self.output.read_bytes()
        self.base_lock.write_bytes(candidate_lock)
        self.git("checkout", "-q", "--detach")
        candidate = self.commit()
        self.output = self.base_lock
        self.generate("-Check", committed=True)
        pins = json.loads(self.pins.read_bytes())
        correct_pins = self.pins.read_bytes()
        pins["sources"][0]["resolvedCommit"] = "f" * 40
        self.pins.write_bytes(encode(pins))
        drifted = self.commit("-p", self.selected)
        self.git("update-ref", "--no-deref", "HEAD", drifted, candidate)
        self.assertEqual(self.git("diff", "--name-only", candidate, "HEAD"),
                         "catalog/skills-catalog.sources.json")
        self.assertEqual(self.git("rev-parse", "refs/heads/main"), self.selected)
        self.generate("-Check", error="candidate-source-pins-mismatch")
        self.generate("-Check", committed=True, error="candidate-source-pins-mismatch")
        self.pins.write_bytes(correct_pins)
        self.generate("-Check", committed=True, error="candidate-source-pins-mismatch")

    def test_InterT30_refuses_a_missing_plan(self):
        self.generate()
        self.plan_path.unlink()
        self.generate("-Check", error="scope-plan-required")

    def test_InterT32_refuses_an_incomplete_initial_plan(self):
        self.plan["repositories"].pop()
        self.write_plan()
        self.generate(error="incomplete-initial-scope")

    def test_InterT35_refuses_a_wrong_prior_value(self):
        self.plan["repositories"][0]["before"] = self.row
        self.write_plan()
        self.generate(error="row-prior-value-mismatch")

    def test_InterT40_refuses_unscoped_add_delete_and_edit(self):
        self.generate()
        original = json.loads(self.output.read_bytes())
        self.base_lock.write_bytes(self.output.read_bytes())
        self.protect(self.commit())
        changed = {**self.row, "status": "quarantined"}
        self.plan = self.make_plan([{"repositoryId": 11, "before": self.row, "after": changed}])
        self.write_plan()
        self.output.unlink()
        self.generate()
        expected = json.loads(self.output.read_bytes())
        self.assertEqual(expected["consumerCi"]["repositories"], {
            **original["consumerCi"]["repositories"], "11": changed,
        })
        self.generate("-Check")
        for mutation in ("add", "delete", "edit"):
            with self.subTest(mutation=mutation):
                candidate = copy.deepcopy(expected)
                rows = candidate["consumerCi"]["repositories"]
                if mutation == "add":
                    rows["99"] = self.row
                elif mutation == "delete":
                    del rows["12"]
                else:
                    rows["12"] = changed
                self.output.write_bytes(encode(candidate))
                self.generate("-Check", error="candidate-bytes-mismatch")
                self.generate(error="candidate-bytes-mismatch")
                self.assertEqual(self.output.read_bytes(), encode(candidate))

    def test_InterT50_refuses_epoch_changes_even_in_a_sealed_bridge_plan(self):
        self.plan["activationEpoch"]["after"] = "1"
        self.write_plan()
        self.generate(error="activation-epoch-change-not-supported")

    def test_InterT55_refuses_an_unplanned_candidate_epoch_change(self):
        self.generate()
        candidate = json.loads(self.output.read_bytes())
        candidate["consumerCi"]["activationEpoch"] = "1"
        self.output.write_bytes(encode(candidate))
        self.generate("-Check", error="candidate-bytes-mismatch")

    # Scenario: Main advances from v3 to v4, then publishes a separate quarantine plan.
    # Purpose: Each step uses only its own candidate's plan.
    def test_InterT61_accepts_adjacent_plans(self):
        v4 = self.initialize()
        self.quarantine()
        self.assertEqual(self.plan["expectedParent"], v4)
        self.output.unlink()
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        quarantined = self.commit()
        self.generate("-Check", committed=True)
        self.protect(quarantined)
        self.generate("-Check", committed=True)

    def test_InterT63_accepts_a_legacy_baseline_whose_parent_has_no_lock(self):
        legacy = self.base_lock.read_bytes()
        self.base_lock.unlink()
        before_lock = self.commit(root=True)
        self.base_lock.write_bytes(legacy)
        first_lock = self.commit("-p", before_lock)
        self.git("checkout", "-q", "--detach", first_lock)
        self.protect(first_lock)
        self.plan = self.make_plan([
            {"repositoryId": key, "before": None, "after": {**self.row, "centralCommit": first_lock}}
            for key in range(11, 15)
        ])
        self.write_plan()
        self.generate()
        self.generate("-Check")

    # Scenario: An approved candidate tree is committed directly to main's tip or atop a prep commit.
    # Purpose: Bind committed approval to the exact first parent, including without the CI flag.
    # Scenario: An initialization plan names an earlier tip.
    # Purpose: A stale plan cannot initialize a v4 Lock.
    def test_InterT64_rejects_stale_initialization(self):
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        candidate = self.commit("-p", self.selected)
        (self.repo / "advance").touch()
        self.base_lock.write_bytes(self.git("show", f"{self.selected}:{LOCK}").encode() + b"\n")
        advanced = self.commit()
        self.protect(advanced)
        self.generate("-Check", "-CandidateCommit", candidate, committed=True,
                      error="scope-plan-required")

    # Scenario: PATH places a Python 3.11 fixture before two compatible Python commands.
    # Purpose: Probe and skip the older version, then run the bridge with the first compatible one.
    def test_InterT66_uses_one_default_python_from_path(self):
        for path in os.get_exec_path():
            # Let Windows apply PATHEXT to a command name, including on a 3.11 test host.
            candidate = shutil.which("python", path=path.strip('"'))
            if candidate is None:
                continue
            probe = subprocess.run(
                [candidate, "-I", "-S", "-c", "import sys; sys.exit(sys.version_info < (3, 12))"],
                capture_output=True, timeout=10,
            )
            if probe.returncode == 0:
                compatible = candidate
                break
        else:
            self.fail("InterT66 needs a Python 3.12+ executable on PATH.")

        launcher = self.root / "python-launcher.py"
        launcher.write_text(
            "from pathlib import Path\n"
            "import subprocess\n"
            "import sys\n"
            "version, marker, *args = sys.argv[1:]\n"
            "with Path(marker).open('a', encoding='ascii') as log:\n"
            "    print(args[0], file=log)\n"
            "if args[:3] == ['-I', '-S', '-c']:\n"
            "    sys.version_info = tuple(map(int, version.split('.')))\n"
            "    exec(args[3])\n"
            "else:\n"
            "    assert version == '3.12', args\n"
            "    sys.exit(subprocess.call([sys.executable, *args]))\n",
            encoding="utf-8",
        )
        directories = [self.root / name for name in ("python-old", "python-first", "python-second")]
        for directory, version in zip(directories, ("3.11", "3.12", "3.12"), strict=True):
            directory.mkdir()
            command = [compatible, str(launcher), version, str(directory / "invoked")]
            if os.name == "nt":
                (directory / "python.cmd").write_text(f"@echo off\n{subprocess.list2cmdline(command)} %*\n")
            else:
                wrapper = directory / "python"
                wrapper.write_text(f'#!/bin/sh\nexec {shlex.join(command)} "$@"\n')
                wrapper.chmod(0o755)
        # Retain PowerShell and Git while controlling the available Python commands.
        executable_names = ("python.exe", "python.cmd", "python.bat") if os.name == "nt" else ("python",)
        other_paths = [path for path in os.get_exec_path()
                       if not any(os.path.lexists(Path(path.strip('"')) / name) for name in executable_names)]
        cases = (
            ("3.11 then 3.12", directories, (["-I", "-I"], ["-I", "-B", "-I", "-B"], []), None),
            ("3.11 only", directories[:1], (["-I", "-I"], [], []),
             "Skills Catalog protected checks require Python 3.12 or later."),
            ("3.12 only", directories[1:2], ([], ["-I", "-B", "-I", "-B"], []), None),
        )
        for case, search_paths, expected, error in cases:
            with self.subTest(path=case):
                for directory in directories:
                    (directory / "invoked").unlink(missing_ok=True)
                env = {**os.environ, "PATH": os.pathsep.join([*map(str, search_paths), *other_paths])}
                self.generate(env=env, error=error)
                self.generate("-Check", env=env, error=error)
                for directory, entries in zip(directories, expected, strict=True):
                    marker = directory / "invoked"
                    self.assertEqual(marker.read_text().splitlines() if marker.exists() else [], entries)

    # Scenario: Current remote main and the local main branch disagree about the Lock version.
    # Purpose: Committed checks use the remote tip and refuse an endpoint downgrade.
    def test_InterT67_rejects_downgrade_and_ignores_local_main(self):
        v3 = self.base_lock.read_bytes()
        v4 = self.initialize()
        self.base_lock.write_bytes(v3)
        self.plan_path.unlink()
        candidate = self.commit()
        self.git("update-ref", "refs/heads/main", candidate)
        self.generate("-Check", committed=True, error="legacy-downgrade")
        self.protect(self.selected)
        self.generate("-Check", committed=True)
        self.protect(v4)
        self.generate("-Check", committed=True, error="legacy-downgrade")

    # Scenario: A plain committed check runs with inherited CI push metadata.
    # Purpose: A local check always binds to current protected main.
    def test_InterT67_keeps_current_protected_base_with_inherited_ci_metadata(self):
        lock = self.base_lock.read_bytes()
        candidate = self.snapshot_commit(self.selected, lock, readme="candidate fixture\n")
        current = self.snapshot_commit(self.selected, lock, readme="protected main fixture\n")
        self.protect(current)
        self.git("checkout", "-q", "-f", "--detach", candidate)
        env = {name: value for name, value in os.environ.items() if not name.startswith("GITHUB_")}
        env.update(GITHUB_ACTIONS="true", GITHUB_EVENT_NAME="push")
        cases = (
            ("inherited CI metadata", ("-Check",), "refs/heads/main"),
            ("legacy branch smoke", ("-Check", "-SmokeCheck"), "refs/heads/syp-101"),
        )
        for label, switches, ref in cases:
            with self.subTest(case=label):
                message = self.generate(*switches, committed=True, env={**env, "GITHUB_REF": ref})
                self.assertIn(f"lockSourceCommit={current} ", message)
                self.assertIn(f"candidateCommit={candidate} ", message)

    # Scenario: A committed candidate changes a row using a plan bound to the previous main.
    # Purpose: Local checks use current main and reject the stale plan even with an event hint.
    def test_InterT67_rejects_a_plan_for_the_previous_protected_tip(self):
        previous = self.initialize()
        initial_lock = self.base_lock.read_bytes()
        self.quarantine()
        stale_plan = self.plan
        current = self.snapshot_commit(previous, initial_lock, readme="current main fixture\n")
        proposed = json.loads(initial_lock)
        proposed["consumerCi"]["repositories"]["11"]["status"] = "quarantined"
        candidate = self.snapshot_commit(current, encode(proposed), plan=stale_plan)
        self.protect(current)

        # Observe the actual validation base. The fake event route fails if selected.
        fixture_bridge = self.repo / BRIDGE
        source = fixture_bridge.read_text(encoding="utf-8")
        validation = "    plan = applicable_plan(raw_plan, baseline.commit)\n"
        event_route = "def workflow_endpoints(repo, checkout, explicit_candidate, authority):\n"
        self.assertIn(validation, source)
        self.assertIn(event_route, source)
        source = source.replace(validation, '    print(f"fixtureBase={baseline.commit}")\n' + validation, 1)
        source = source.replace(
            event_route,
            event_route + '    if os.environ.get("W20_FIXTURE_EVENT_BASE"):\n'
            '        raise Rejected("fixture-event-route-selected")\n',
            1,
        )
        fixture_bridge.write_text(source, encoding="utf-8")

        env = {name: value for name, value in os.environ.items()
               if not name.startswith("GITHUB_") and name != "W20_FIXTURE_EVENT_BASE"}
        hinted_env = {**env, "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "push",
                      "GITHUB_REF": "refs/heads/main", "W20_FIXTURE_EVENT_BASE": previous}
        for label, check_env in (("no event", env), ("untrusted event hint", hinted_env)):
            with self.subTest(case=label):
                self.assertEqual(self.git("rev-parse", "HEAD"), candidate)
                result = self.invoke(self.repo / GENERATOR.relative_to(ROOT), "-Check", env=check_env)
                message = self.assert_verdict(result, "scope-plan-required")
                self.assertEqual(re.findall(r"(?m)^fixtureBase=(\w+)\r?$", message), [current])

    # Scenario: Committed and working snapshots disagree about each validator input in turn.
    # Purpose: A dirty working tree cannot mask invalid committed Catalog, pins, or Lock bytes.
    def test_InterT67_checks_committed_inputs_independently_of_working_tree(self):
        valid = self.initialize()
        for path, mutate, code in (
            (self.base_lock, lambda raw: raw.replace(b'"activationEpoch":null', b'"activationEpoch":"1"'),
             "scope-plan-required"),
            (self.catalog, lambda raw: raw + b" ", "candidate-bytes-mismatch"),
            (self.pins, lambda raw: raw.replace(b'"resolvedCommit":"', b'"resolvedCommit":"0', 1),
             "candidate-source-pins-mismatch"),
        ):
            with self.subTest(path=path.name):
                self.git("checkout", "-q", "-f", "--detach", valid)
                original = path.read_bytes()
                path.write_bytes(mutate(original))
                stale = self.commit()
                path.write_bytes(original)
                self.generate("-Check", committed=True, error=code)
                self.output = self.base_lock
                self.generate("-Check")

    def snapshot_commit(self, base, lock, *, catalog=None, pins=None, plan=None, readme=None):
        self.git("checkout", "-q", "-f", "--detach", base)
        self.base_lock.write_bytes(lock)
        if readme is not None:
            (self.repo / "README.md").write_text(readme, encoding="utf-8")
        if catalog is not None:
            self.catalog.write_bytes(catalog)
        if pins is not None:
            self.pins.write_bytes(pins)
        if plan is None:
            self.plan_path.unlink(missing_ok=True)
        else:
            self.plan_path.write_bytes(encode(plan))
        return self.commit()

    def install_workflow_entrypoints(self):
        self.workflow_commands = {}
        for workflow, command in production_workflow_entries(self):
            script = self.root / f"{workflow}.ps1"
            script.write_text(command + "\n", encoding="utf-8")
            self.workflow_commands[workflow] = script

    def run_workflows(self, event, base, candidate, code, *, before=None, only=None, pr_ref_head=None,
                      dispatch_ref="refs/heads/main", push_fields=None, push_protected=True):
        for workflow, script in self.workflow_commands.items():
            if only is not None and workflow != only:
                continue
            with self.subTest(workflow=workflow, event=event):
                self.git("checkout", "-q", "-f", "--detach", candidate)
                checkout = candidate
                payload = {"repository": {"id": 99, "private": False}}
                name = event
                ref = "refs/heads/main"
                dispatch_candidate = ""
                if event == "workflow_dispatch" and workflow.startswith("syp86"):
                    checkout = base
                    ref = dispatch_ref
                    dispatch_candidate = candidate if candidate != base else ""
                    self.git("checkout", "-q", "-f", "--detach", checkout)
                if event == "push":
                    payload.update(ref=ref, before=before if before is not None else base, after=candidate,
                                   deleted=False, forced=False, created=False)
                    payload.update(push_fields or {})
                    ref = payload["ref"]
                    if workflow.startswith("syp86"):
                        checkout = base
                        self.git("checkout", "-q", "-f", "--detach", checkout)
                if event == "pull_request":
                    number = 51
                    payload.update(number=number, pull_request={
                        "head": {"sha": candidate}, "base": {"ref": "main", "repo": {"id": 99}, "sha": base},
                    })
                    if workflow.startswith("syp86"):
                        name = "pull_request_target"
                        checkout = base
                        current = pr_ref_head or candidate
                        subprocess.run(["git", "--git-dir", str(self.origin), "fetch", "--quiet",
                                        str(self.repo), f"+{current}:refs/pull/{number}/head"], check=True)
                    else:
                        ref = f"refs/pull/{number}/merge"
                        checkout = self.commit("-p", base, "-p", candidate)
                    self.git("checkout", "-q", "-f", "--detach", checkout)
                event_path = self.root / "event.json"
                event_path.write_bytes(encode(payload))
                env = {**os.environ, "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": name, "GITHUB_REF": ref,
                       "GITHUB_SHA": candidate if event == "push" else checkout, "GITHUB_EVENT_PATH": str(event_path),
                       "GITHUB_REPOSITORY_ID": "99",
                       "GITHUB_REF_PROTECTED": "true" if push_protected else "false",
                       "GITHUB_WORKFLOW_SHA": checkout, "DISPATCH_CANDIDATE_SHA": dispatch_candidate}
                message = self.assert_verdict(self.invoke(script, env=env), code)
                if code == "ok":
                    self.assertIn(f"lockSourceCommit={base}", message)
                    self.assertIn(f"candidateCommit={candidate}", message)

    def compare_entries(self, base, candidate, code, *, workflow_event="workflow_dispatch"):
        self.protect(base)
        self.git("checkout", "-q", "-f", "--detach", candidate)
        raw = self.base_lock.read_bytes()
        self.output = self.base_lock
        for switches, committed in (((), False), (("-Check",), False), (("-Check",), True)):
            self.generate(*switches, committed=committed, error=code if code != "ok" else None)
            self.assertEqual(self.base_lock.read_bytes(), raw)
        self.output = self.root / "alternate.json"
        self.output.write_bytes(raw)
        self.generate("-Check", error=code if code != "ok" else None)
        self.assertEqual(self.output.read_bytes(), raw)
        self.run_workflows(workflow_event, base, candidate, code)

    # Scenario: The candidate supplies a valid plan but leaves main's Lock bytes untouched.
    # Purpose: Existing Lock bytes get the same rejection in generation and every check mode.
    def test_InterT65_rejects_an_unapplied_quarantine_at_every_entrypoint(self):
        self.install_workflow_entrypoints()
        v4 = self.initialize()
        self.quarantine()
        candidate = self.commit()
        self.compare_entries(v4, candidate, "candidate-bytes-mismatch", workflow_event="pull_request")
        self.generate(error="candidate-bytes-mismatch")
        self.assertEqual(self.output.read_bytes(), self.base_lock.read_bytes())

    # Scenario: A stale Catalog digest is corrected while a current plan gives an incorrect prior row.
    # Purpose: The repair exception preserves the original section without ignoring a current plan.
    def test_InterT73_rejects_a_repair_with_an_incorrect_current_plan(self):
        self.install_workflow_entrypoints()
        v4 = self.initialize()
        correct = self.base_lock.read_bytes()
        stale = self.snapshot_commit(v4, encode({**json.loads(correct), "catalogSha256": "0" * 64}))
        self.quarantine()
        self.plan["expectedParent"] = stale
        wrong_prior = copy.deepcopy(self.plan)
        wrong_prior["repositories"][0]["before"]["status"] = "quarantined"
        invalid = self.snapshot_commit(stale, correct, plan=wrong_prior)
        self.compare_entries(stale, invalid, "plan-not-allowed-in-repair", workflow_event="pull_request")
        self.snapshot_commit(stale, correct, plan=self.plan)
        self.output = self.root / "repair.json"
        self.generate(error="plan-not-allowed-in-repair")
        self.assertFalse(self.output.exists())

    # Scenario: A PR and its main push carry a verifier that rejects a previously valid candidate.
    # Purpose: SYP86 runs the prior verifier for each event while Smoke exercises the new rule.
    def test_InterT74_pr_workflows_exercise_both_validator_versions(self):
        self.install_workflow_entrypoints()
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        bridge = self.repo / BRIDGE
        raw = bridge.read_bytes().replace(b"\r\n", b"\n")
        marker = b"def validate_transition(baseline, candidate, raw_plan):\n"
        self.assertIn(marker, raw)
        bridge.write_bytes(raw.replace(marker, marker + b'    raise Rejected("fixture-schema-check")\n', 1))
        candidate = self.commit()
        self.git("checkout", "-q", "-f", "--detach", candidate)
        self.assert_verdict(self.invoke(self.repo / GENERATOR.relative_to(ROOT), "-Check"), "fixture-schema-check")
        self.run_workflows("pull_request", self.selected, candidate, "ok",
                           only="syp86-production-lock.yml")
        self.run_workflows("pull_request", self.selected, candidate, "fixture-schema-check",
                           only=INSTALL_SMOKE)
        self.run_workflows("push", self.selected, candidate, "ok", only="syp86-production-lock.yml")
        self.run_workflows("push", self.selected, candidate, "fixture-schema-check", only=INSTALL_SMOKE)

    # Scenario: A manually selected candidate changes the PowerShell entry point itself.
    # Purpose: Only protected main supplies executable files to the SYP86 diagnostic.
    def test_InterT75_manual_dispatch_reads_candidate_without_running_its_entrypoint(self):
        self.install_workflow_entrypoints()
        self.plan_path.unlink()
        (self.repo / GENERATOR.relative_to(ROOT)).write_text("throw 'candidate entry point ran'\n", encoding="utf-8")
        candidate = self.commit()
        self.run_workflows("workflow_dispatch", self.selected, candidate, "ok",
                           only="syp86-production-lock.yml")
        self.run_workflows("workflow_dispatch", self.selected, candidate, "invalid-protected-dispatch-event",
                           only="syp86-production-lock.yml", dispatch_ref="refs/heads/feature")

    # Scenario: Main advances after the event with a new verifier and the same Lock bytes.
    # Purpose: A successful verdict must bind the verified base to the rule version used for that event.
    def test_InterT75_rejects_event_when_main_advances_with_new_verifier(self):
        self.install_workflow_entrypoints()
        self.plan_path.unlink()
        candidate = self.commit()
        self.git("checkout", "-q", "-f", "--detach", self.selected)
        bridge = self.repo / BRIDGE
        raw = bridge.read_text(encoding="utf-8")
        marker = "def validate_transition(baseline, candidate, raw_plan):\n"
        self.assertIn(marker, raw)
        bridge.write_text(raw.replace(marker, marker + '    raise Rejected("fixture-new-main-rule")\n', 1),
                          encoding="utf-8")
        latest = self.commit()
        self.protect(latest)
        self.run_workflows("pull_request", self.selected, candidate, "protected-base-stale")
        self.run_workflows("workflow_dispatch", self.selected, candidate, "protected-base-stale",
                           only="syp86-production-lock.yml")
        self.run_workflows("pull_request", latest, candidate, "fixture-new-main-rule",
                           only="syp86-production-lock.yml")

    # Scenario: The tool is introduced while the v3 Lock and absence of a plan are unchanged.
    # Purpose: Smoke verifies the first PR before the protected workflow has been deployed.
    def test_InterT76_install_smoke_self_checks_the_tool_pr_on_v3(self):
        self.install_workflow_entrypoints()
        pristine = self.base_lock.read_bytes()
        candidate = self.snapshot_commit(self.selected, pristine)
        self.git("rm", BRIDGE)
        base = self.commit(root=True)
        self.protect(base)
        self.run_workflows("pull_request", base, candidate, "ok", only=INSTALL_SMOKE)

    # Scenario: A second commit moves the PR ref while the first event's head is still available.
    # Purpose: Each run uses its own event SHA while concurrency cancels superseded runs.
    def test_InterT77_verifies_the_event_head_after_the_pr_ref_moves(self):
        self.install_workflow_entrypoints()
        pristine = self.base_lock.read_bytes()
        candidate = self.snapshot_commit(self.selected, pristine, readme="first\n")
        later = self.snapshot_commit(candidate, pristine, readme="second\n")
        self.run_workflows("pull_request", self.selected, candidate, "ok", pr_ref_head=later)

    # Scenario: Protected main has advanced past a push event with independently varied metadata.
    # Purpose: Both workflow entrypoints validate the event and never substitute the newer main.
    def test_InterT78_validates_protected_push_metadata_at_both_entries(self):
        self.install_workflow_entrypoints()
        base = self.selected
        lock = self.base_lock.read_bytes()
        candidate = self.snapshot_commit(base, lock, readme="push candidate fixture\n")
        current = self.snapshot_commit(candidate, lock, readme="later protected main fixture\n")
        self.protect(current)

        invalid = "invalid-protected-push-event"
        cases = (
            ("protected main", {}, True, "ok"),
            ("nearby branch", {"ref": "refs/heads/main2"}, True, invalid),
            ("case-variant branch", {"ref": "refs/heads/Main"}, True, invalid),
            ("case-variant ref", {"ref": "REFS/HEADS/MAIN"}, True, invalid),
            ("unprotected main", {}, False, invalid),
            ("forced push", {"forced": True}, True, invalid),
            ("created ref", {"created": True}, True, invalid),
            ("deleted ref", {"deleted": True}, True, invalid),
            ("unavailable before", {"before": "f" * 40}, True, "protected-push-base-unavailable"),
            ("unavailable after", {"after": "e" * 40}, True, "protected-push-after-unavailable"),
        )
        for label, payload, protected, verdict in cases:
            with self.subTest(case=label):
                self.run_workflows("push", base, candidate, verdict,
                                   push_fields=payload, push_protected=protected)

    # Scenario: Both production workflow commands and all local entry modes see the same snapshots.
    # Purpose: Enforce identical verdicts for legal and illegal one-step Lock transitions.
    def test_InterT68_entrypoint_matrix(self):
        self.install_workflow_entrypoints()
        v3 = self.selected
        v3_raw = self.base_lock.read_bytes()
        first_plan = copy.deepcopy(self.plan)
        self.generate()
        v4_raw = self.output.read_bytes()
        v4 = self.snapshot_commit(v3, v4_raw, plan=first_plan)
        v4_doc = json.loads(v4_raw)
        v4_catalog = self.catalog.read_bytes()
        self.quarantine()
        scope = copy.deepcopy(self.plan)
        isolated = copy.deepcopy(v4_doc)
        isolated["consumerCi"]["repositories"]["11"]["status"] = "quarantined"
        isolated_raw = encode(isolated)
        isolated_commit = self.snapshot_commit(v4, isolated_raw, plan=scope)
        stale = {**scope, "expectedParent": v3}
        wrong_prior = copy.deepcopy(scope)
        wrong_prior["repositories"][0]["before"]["status"] = "quarantined"
        outside = copy.deepcopy(isolated)
        outside["consumerCi"]["repositories"]["12"]["status"] = "quarantined"
        epoch = copy.deepcopy(isolated)
        epoch["consumerCi"]["activationEpoch"] = "1"
        empty = copy.deepcopy(v4_doc)
        empty["consumerCi"]["repositories"] = {}
        updated_catalog = v4_catalog + b" "
        updated = {**v4_doc, "catalogSha256": sha256(updated_catalog)}
        v3_stale_raw = legacy_bytes({**json.loads(v3_raw), "catalogSha256": "0" * 64})
        stale_v3 = self.snapshot_commit(v3, v3_stale_raw)
        v4_stale_raw = encode({**v4_doc, "catalogSha256": "0" * 64})
        stale_v4 = self.snapshot_commit(v4, v4_stale_raw)
        repair_v4_catalog = v4_catalog + b"\n"
        repair_v4 = encode({**v4_doc, "catalogSha256": sha256(repair_v4_catalog)})
        wrong_version = self.snapshot_commit(v4, encode({**v4_doc, "schemaVersion": 3}))
        ambiguous_version = self.snapshot_commit(
            v4, encode({**v4_doc, "schemaVersion": 3}).replace(b'"consumerCi":', b'"ConsumerCi":'),
        )
        cases = (
            ("initialize", v3, v4, "ok"),
            ("quarantine", v4, isolated_commit, "ok"),
            ("catalog only", v4, self.snapshot_commit(v4, encode(updated), catalog=updated_catalog), "ok"),
            ("missing scope", v4, self.snapshot_commit(v4, isolated_raw), "scope-plan-required"),
            ("wrong prior", v4, self.snapshot_commit(v4, isolated_raw, plan=wrong_prior), "row-prior-value-mismatch"),
            ("stale plan changed row", v4, self.snapshot_commit(v4, isolated_raw, plan=stale), "scope-plan-required"),
            ("stale plan unchanged row", v4, self.snapshot_commit(v4, v4_raw, plan=stale), "ok"),
            ("outside scope", v4, self.snapshot_commit(v4, encode(outside), plan=scope), "candidate-bytes-mismatch"),
            ("unlisted epoch", v4, self.snapshot_commit(v4, encode(epoch), plan=scope), "candidate-bytes-mismatch"),
            ("stale v3 initialization", stale_v3, v4, "protected-tip-invalid"),
            ("v3 repair", stale_v3, self.snapshot_commit(stale_v3, v3_raw), "ok"),
            ("v4 repair", stale_v4, self.snapshot_commit(stale_v4, repair_v4, catalog=repair_v4_catalog), "ok"),
            ("v4 repair changes raw section", stale_v4,
             self.snapshot_commit(stale_v4, repair_v4.replace(b'"repositories":{', b'"repositories": {'),
                                  catalog=repair_v4_catalog), "protected-tip-invalid"),
            ("mixed schema version requires manual handling", wrong_version,
             self.snapshot_commit(wrong_version, v4_raw), "protected-tip-invalid"),
            ("v4 version repair changes a row", wrong_version,
             self.snapshot_commit(wrong_version, isolated_raw), "protected-tip-invalid"),
            ("v4 version repair changes raw section", wrong_version,
             self.snapshot_commit(wrong_version, v4_raw.replace(b'"repositories":{', b'"repositories": {')),
             "protected-tip-invalid"),
            ("v4 version repair cannot guess section identity", ambiguous_version,
             self.snapshot_commit(ambiguous_version, v4_raw), "protected-tip-invalid"),
            ("missing initial rows", v3, self.snapshot_commit(v3, encode(empty), plan=first_plan),
             "candidate-bytes-mismatch"),
            ("no initial plan", v3, self.snapshot_commit(v3, v4_raw), "scope-plan-required"),
        )
        for label, base, candidate, code in cases:
            with self.subTest(case=label):
                self.compare_entries(base, candidate, code)
        self.protect(v3)
        self.run_workflows("pull_request", v3, v4, "ok")
        self.protect(v4)
        self.run_workflows("pull_request", v4, isolated_commit, "ok")
        self.run_workflows("pull_request", v4, self.snapshot_commit(v4, isolated_raw), "scope-plan-required")

        # Run after main has advanced again. Each push still uses its original endpoints.
        later = self.snapshot_commit(isolated_commit, isolated_raw, plan=scope, readme="README-only push\n")
        self.assertEqual(self.git("diff", "--name-only", isolated_commit, later), "README.md")
        self.protect(later)
        self.run_workflows("push", v3, v4, "ok")
        self.run_workflows("push", v4, isolated_commit, "ok")
        self.run_workflows("push", isolated_commit, later, "ok")
        self.run_workflows("push", v3, v4, "protected-push-base-unavailable", before="0" * 40)
        self.run_workflows("push", v3, v4, "protected-push-base-unavailable", before="f" * 40)

        # A valid plan in the final v3 candidate must be applied even when a preceding
        # commit in the same push also had no Lock change.
        unapplied = self.snapshot_commit(self.snapshot_commit(v3, v3_raw), v3_raw, plan=first_plan)
        self.run_workflows("push", v3, unapplied, "candidate-bytes-mismatch")
        self.protect(v3)
        self.run_workflows("workflow_dispatch", v3, unapplied, "candidate-bytes-mismatch")
        self.run_workflows("workflow_dispatch", v3, v4, "ok")
        self.protect(v4)
        downgrade = self.snapshot_commit(v4, v3_raw)
        self.run_workflows("push", v4, downgrade, "legacy-downgrade")
        self.run_workflows("workflow_dispatch", v4, downgrade, "legacy-downgrade")
        pins = json.loads(self.pins.read_bytes())
        pins["sources"][0]["resolvedCommit"] = "f" * 40
        wrong_pins = self.snapshot_commit(v4, v4_raw, pins=encode(pins))
        self.run_workflows("push", v4, wrong_pins, "candidate-source-pins-mismatch")
        self.run_workflows("workflow_dispatch", v4, wrong_pins, "candidate-source-pins-mismatch")
        self.git("remote", "set-url", "origin", str(self.root / "missing.git"))
        self.run_workflows("workflow_dispatch", v4, v4, "protected-main-fetch-failed")

    # Scenario: Candidate inputs request a new source, a new immutable hash or a previously absent row.
    # Purpose: Keep the supported carry-forward contract explicit and reject unsupported refreshes.
    def test_InterT69_rejects_unsupported_source_and_skill_changes(self):
        v4 = self.initialize()
        raw = self.base_lock.read_bytes()
        lock = json.loads(raw)
        pins = json.loads(self.pins.read_bytes())
        pins["sources"][0]["resolvedVersion"] = "different"
        changed_source = copy.deepcopy(lock)
        for row in changed_source["sources"]:
            if row["id"] == pins["sources"][0]["id"]:
                row["resolvedVersion"] = "different"
        changed_hash = copy.deepcopy(lock)
        changed_hash["skills"][0]["contentSha256"] = "f" * 64
        catalog = json.loads(self.catalog.read_bytes())
        added = copy.deepcopy(catalog["skills"][0])
        added.update(id="new-fixture-skill", profiles=[], dependencies=[])
        added["source"]["sourcePath"] = "skills/new-fixture-skill"
        catalog["skills"].append(added)
        for candidate, code in (
            (self.snapshot_commit(v4, encode(changed_source), pins=encode(pins)), "source-reacquisition-not-supported"),
            (self.snapshot_commit(v4, encode(changed_hash)), "skill-hash-update-not-supported"),
            (self.snapshot_commit(v4, raw, catalog=encode(catalog)), "skill-lock-row-addition-not-supported"),
        ):
            with self.subTest(code=code):
                self.git("checkout", "-q", "-f", "--detach", candidate)
                self.generate("-Check", committed=True, error=code)
                self.output = self.base_lock
                self.generate("-Check", error=code)
        self.git("checkout", "-q", "-f", "--detach", v4)
        self.output = self.catalog
        self.generate(error="output-aliases-input")

    # Scenario: The same complete plan accompanies both a full and an empty initialization Lock.
    # Purpose: Require every listed row in the candidate before publication.
    def test_InterT70_requires_the_complete_initialization(self):
        self.generate()
        raw = self.output.read_bytes()
        self.base_lock.write_bytes(raw)
        self.generate("-Check", "-CandidateCommit", self.commit("-p", self.selected), committed=True)
        incomplete = json.loads(raw)
        incomplete["consumerCi"]["repositories"] = {}
        self.base_lock.write_bytes(encode(incomplete))
        self.generate("-Check", "-CandidateCommit", self.commit("-p", self.selected),
                      committed=True, error="candidate-bytes-mismatch")
        self.output = self.base_lock
        self.generate(error="candidate-bytes-mismatch")

    # Scenario: A candidate with reformatted pins becomes the direct successor of protected main.
    # Purpose: Accept the same pin values before publication and on restart.
    def test_InterT71_reconciles_reformatted_source_pins(self):
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        pins = self.pins.read_bytes()
        reformatted = (json.dumps(json.loads(pins), indent=2) + "\n").encode()
        self.assertNotEqual(reformatted, pins)
        self.pins.write_bytes(reformatted)
        candidate = self.commit("-p", self.selected)
        self.git("update-ref", "--no-deref", "HEAD", candidate, self.selected)
        self.generate("-Check", committed=True)
        self.git("update-ref", "refs/heads/main", candidate, self.selected)
        self.protect(candidate)
        self.generate("-Check", committed=True)
        self.generate()

    # Scenario: A direct successor carries the candidate Lock but changes a source commit.
    # Purpose: Reject changed pin values both before publication and on restart.
    def test_InterT72_rejects_changed_source_pins_during_reconciliation(self):
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        pins = json.loads(self.pins.read_bytes())
        pins["sources"][0]["resolvedCommit"] = "f" * 40
        self.pins.write_bytes(encode(pins))
        candidate = self.commit("-p", self.selected)
        self.git("update-ref", "--no-deref", "HEAD", candidate, self.selected)
        self.generate("-Check", committed=True, error="candidate-source-pins-mismatch")
        self.git("update-ref", "refs/heads/main", candidate, self.selected)
        self.protect(candidate)
        self.generate("-Check", committed=True, error="protected-tip-invalid")
        self.generate(error="protected-tip-invalid")

    def test_InterT75_refuses_to_empty_a_full_v4_baseline(self):
        self.generate()
        self.base_lock.write_bytes(self.output.read_bytes())
        self.protect(self.commit())
        self.plan = self.make_plan([
            {"repositoryId": key, "before": self.row, "after": None} for key in range(11, 15)
        ])
        self.write_plan()
        self.generate(error="cannot-empty-existing-v4-mapping")
        self.assertEqual(self.output.read_bytes(), self.base_lock.read_bytes())

    def test_InterT80_refuses_a_tool_without_both_entrypoints(self):
        (self.repo / "consumer/central-lock-admission.py").unlink()
        tool = self.commit()
        self.protect(tool)
        self.plan = self.make_plan([
            {"repositoryId": key, "before": None, "after": {**self.row, "centralCommit": tool}}
            for key in range(11, 15)
        ])
        self.write_plan()
        self.git("checkout", "-q", "--detach")
        self.generate(error="tool-entry-unavailable")

    # Scenario: A Catalog-only edit follows a verified v4 parent and has no scope plan.
    # Purpose: Independently rebuild the Catalog binding and preserve the whole consumer section.
    def test_InterT85_catalog_only_update_carries_the_full_v4_section(self):
        self.generate()
        original = json.loads(self.output.read_bytes())
        self.base_lock.write_bytes(self.output.read_bytes())
        protected_v4 = self.commit()
        self.protect(protected_v4)
        self.git("checkout", "-q", "--detach")
        catalog = json.loads(self.catalog.read_bytes())
        catalog["profiles"][0]["description"] = "Updated profile description"
        self.catalog.write_bytes(encode(catalog))
        self.generate(error="candidate-bytes-mismatch")
        self.assertEqual(self.base_lock.read_bytes(), self.output.read_bytes())
        self.output.unlink()
        self.generate()
        expected = {**original, "catalogSha256": sha256(self.catalog.read_bytes())}
        self.assertEqual(self.output.read_bytes(), encode(expected))
        self.base_lock.write_bytes(self.output.read_bytes())
        self.output = self.base_lock
        self.commit()
        self.assertEqual(self.git("rev-parse", "refs/heads/main"), protected_v4)
        self.generate("-Check", committed=True)
        for change in ("add", "delete", "edit", "epoch"):
            with self.subTest(change=change):
                candidate = copy.deepcopy(expected)
                ci = candidate["consumerCi"]
                if change == "add":
                    ci["repositories"]["99"] = self.row
                elif change == "delete":
                    del ci["repositories"]["11"]
                elif change == "edit":
                    ci["repositories"]["11"]["status"] = "quarantined"
                else:
                    ci["activationEpoch"] = "1"
                self.output.write_bytes(encode(candidate))
                self.generate("-Check", error="scope-plan-required")
                self.generate(error="scope-plan-required")
                self.assertEqual(self.output.read_bytes(), encode(candidate))

    # Scenario: A quarantined row is restored using the pre-quarantine Lock or plan.
    # Purpose: Reject stale restores through generation, committed checks and both worktree forms.
    def test_InterT83_cannot_restore_a_pre_quarantine_baseline(self):
        self.initialize()
        eligible = self.base_lock.read_bytes()
        self.quarantine()
        self.output.unlink()
        quarantined = self.initialize()
        self.generate("-Check", committed=True)
        self.base_lock.write_bytes(eligible)
        restore = self.commit()
        self.generate("-Check", committed=True, error="scope-plan-required")
        self.generate("-Check", "-CandidateCommit", quarantined, committed=True)
        self.output = self.base_lock
        self.generate("-Check", error="scope-plan-required")
        self.generate(error="scope-plan-required")
        self.assertEqual(self.output.read_bytes(), eligible)
        self.assertNotEqual(restore, quarantined)

    # Scenario: The already published current tip carries a stale plan and an unchanged Lock.
    # Purpose: Validate current state and leave exact bytes in place on restart.
    def test_InterT84_current_tip_does_not_reapply_its_old_plan(self):
        self.initialize()
        self.output = self.base_lock
        raw = self.output.read_bytes()
        self.generate("-Check", committed=True)
        self.generate("-Check")
        self.generate()
        self.assertEqual(self.output.read_bytes(), raw)

    # Scenario: The Catalog removes one Skill and clears its profile memberships.
    # Purpose: Reuse immutable rows for remaining Skills without keeping the removed Skill in the Lock.
    def test_InterT86_catalog_removal_reuses_only_remaining_skill_rows(self):
        self.generate()
        original = json.loads(self.output.read_bytes())
        self.base_lock.write_bytes(self.output.read_bytes())
        protected = self.commit()
        self.protect(protected)
        self.git("checkout", "-q", "--detach")
        self.output = self.base_lock

        catalog = json.loads(self.catalog.read_bytes())
        skill = catalog["skills"][0]
        skill["lifecycle"]["status"] = "removed"
        self.catalog.write_bytes(encode(catalog))
        self.generate(error="invalid-catalog-binding")
        skill["profiles"] = []
        for profile in catalog["profiles"]:
            profile["includes"] = [key for key in profile["includes"] if key != skill["id"]]
        self.catalog.write_bytes(encode(catalog))
        self.generate(error="candidate-bytes-mismatch")
        self.output = self.root / "removal.json"
        self.generate()
        expected = {**original, "catalogSha256": sha256(self.catalog.read_bytes()),
                    "skills": [row for row in original["skills"] if row["id"] != skill["id"]]}
        self.assertEqual(self.output.read_bytes(), encode(expected))
        self.base_lock.write_bytes(self.output.read_bytes())
        self.output = self.base_lock
        self.commit()
        self.generate("-Check", committed=True)

        self.output.write_bytes(encode({**expected, "skills": original["skills"]}))
        incorrect = self.commit("-p", protected)
        self.git("update-ref", "--no-deref", "HEAD", incorrect)
        self.output.write_bytes(encode(expected))
        self.generate("-Check", committed=True, error="candidate-bytes-mismatch")

    # Scenario: The candidate presents v4 bytes with no applicable initialization plan.
    # Purpose: A file can never supply its own scope authority.
    def test_InterT87_no_plan_cannot_initialize_v4(self):
        self.generate()
        self.plan_path.unlink()
        self.generate("-Check", error="scope-plan-required")

    # Scenario: Main already has an active epoch bound to its Lock revision.
    # Purpose: Preserve an active Lock and reject a same-epoch rewrite.
    def test_InterT89_no_plan_cannot_rewrite_an_active_lock(self):
        self.initialize()
        lock = json.loads(self.base_lock.read_bytes())
        lock["consumerCi"]["activationEpoch"] = "1"
        self.base_lock.write_bytes(encode(lock))
        self.protect(self.commit())
        self.output = self.base_lock
        self.generate("-Check", committed=True)
        self.generate()
        self.catalog.write_bytes(self.catalog.read_bytes() + b" ")
        self.generate(error="active-lock-rewrite-not-supported")

    # Scenario: The original plan is rebound to a v4 tip without adjusting its null prior values.
    # Purpose: Independently verify all prior rows even when the plan names the correct tip.
    def test_InterT90_initialization_cannot_reapply_to_a_v4_base(self):
        self.initialize()
        self.generate()
        self.plan = self.make_plan(self.plan["repositories"])
        self.write_plan()
        self.generate(error="row-prior-value-mismatch")

    # Scenario: The remote stops responding while a tracking ref remains available.
    # Purpose: Manual and local validation reject stale tracking refs.
    def test_InterT91_fetch_failure_does_not_reuse_a_valid_tracking_ref(self):
        self.generate()
        self.assertEqual(self.git("rev-parse", "refs/remotes/origin/main"), self.selected)
        self.base_lock.write_bytes(self.output.read_bytes())
        self.commit()
        self.git("remote", "set-url", "origin", str(self.root / "missing-remote.git"))
        self.generate(error="protected-main-fetch-failed")
        self.generate("-Check", committed=True, error="protected-main-fetch-failed")

    def test_InterT92_initial_statuses_come_from_the_approved_plan(self):
        self.plan["repositories"][0]["after"]["status"] = "quarantined"
        self.write_plan()
        result = self.generate()
        self.assertIn(f"lockSourceCommit={self.selected}", result)
        self.assertEqual(json.loads(self.output.read_bytes())["consumerCi"]["repositories"]["11"]["status"],
                         "quarantined")
        self.base_lock.write_bytes(self.output.read_bytes())
        self.commit()
        self.generate("-Check", committed=True)



class PublicationBoundary(unittest.TestCase):
    existing = b"existing fixture bytes"
    generated = b"validated fixture bytes"

    def publish(self, *, occupied=False, unsupported=False, check_flags=(), reject=False):
        # The snapshot and publication models are independent test doubles.
        # An occupied publication target is preloaded, never created by another process.
        output = "/fixture/output"
        temporary = "/fixture/.output.temp"
        files = {output: self.existing} if occupied else {}
        actions = []
        test = self

        class VirtualPath(PurePosixPath):
            def mkdir(self, **_options):
                test.assertEqual(str(self), "/fixture")

            def unlink(self, *, missing_ok):
                test.assertTrue(missing_ok)
                test.assertEqual(str(self), temporary)
                files.pop(str(self), None)
                actions.append("cleanup")

        class TemporaryFile:
            name = temporary

            def __enter__(self):
                return self

            def __exit__(self, *_error):
                actions.append("closed")

            def write(self, raw):
                files[self.name] = raw
                actions.append("written")

        def named_temporary_file(*, dir, prefix, delete):
            self.assertEqual(str(dir), "/fixture")
            self.assertEqual(prefix, ".output.")
            self.assertFalse(delete)
            actions.append("temporary")
            return TemporaryFile()

        def link(source, target):
            self.assertEqual((str(source), str(target)), (temporary, output))
            self.assertEqual(actions[-2:], ["written", "closed"])
            self.assertEqual(files[temporary], self.generated)
            actions.append("link")
            if unsupported:
                raise OSError(errno.ENOTSUP, "fixture does not support links")
            if output in files:
                raise FileExistsError(errno.EEXIST, "occupied fixture destination")
            files[output] = files[temporary]

        def replace(source, target):
            actions.append("replace")
            files[str(target)] = files.pop(str(source))

        class Rejected(Exception):
            pass

        def require(condition, reason):
            if not condition:
                raise Rejected(reason)

        def committed_snapshot(_repo, _commit, *, protected=False):
            lock = b"fixture baseline" if protected else self.existing if reject else self.generated
            return SimpleNamespace(lock=lock, plan=None)

        def validate(_baseline, candidate, _plan):
            require(candidate.lock in (None, self.generated), "candidate-bytes-mismatch")
            return self.generated

        stdout, stderr = io.StringIO(), io.StringIO()
        names = {"run", "write_candidate", "emit_verdict", "main"}
        nodes = [
            node for node in ast.parse((ROOT / BRIDGE).read_bytes()).body
            if isinstance(node, ast.FunctionDef) and node.name in names
        ]
        self.assertEqual({node.name for node in nodes}, names)
        context = {
            "argparse": argparse, "Path": VirtualPath, "json": json, "digest": sha256,
            "Rejected": Rejected, "require": require, "sys": SimpleNamespace(stdout=stdout, stderr=stderr),
            "print": lambda *values, file=stdout: print(*values, file=file),
            "os": SimpleNamespace(link=link, replace=replace),
            "tempfile": SimpleNamespace(NamedTemporaryFile=named_temporary_file),
            "subprocess": SimpleNamespace(SubprocessError=subprocess.SubprocessError),
            "resolve_commit": lambda *_a: "fixture-head", "protected_tip": lambda _repo: "fixture-base",
            "workflow_endpoints": lambda *_a: ("fixture-base", "fixture-head"),
            "smoke_uses_event_endpoints": lambda: True,
            "committed_snapshot": committed_snapshot,
            "working_tree_snapshot": lambda _args: SimpleNamespace(lock=None, plan=None),
            "Baseline": lambda _r, _c, snap, _p: SimpleNamespace(snapshot=snap),
            "validate_transition": validate, "identify": lambda *_a, **_k: b"fixture-tree",
        }
        exec(compile(ast.Module(body=nodes, type_ignores=[]), BRIDGE, "exec"), context)
        with patch.object(sys, "argv", ["fixture-bridge", "/fixture", "/fixture/catalog", output, *check_flags]):
            code = context["main"]()
        lines = (stdout.getvalue() + stderr.getvalue()).splitlines()
        verdicts = [json.loads(line.split(" ", 1)[1]) for line in lines if line.startswith("catalog-lock-verdict ")]
        self.assertEqual(len(verdicts), 1, lines)
        self.assertNotIn(temporary, files)
        return code, verdicts[0], files.get(output), actions

    def test_publication_preserves_destination_when_atomic_create_reports_occupied(self):
        code, verdict, raw, actions = self.publish(occupied=True)
        self.assertEqual(raw, self.existing)
        self.assertEqual((code, verdict), (1, {"accepted": False, "code": "candidate-working-tree-changed"}))
        self.assertEqual(actions, ["temporary", "written", "closed", "link", "cleanup"])

    def test_publication_creates_destination_only_after_temporary_file_is_complete(self):
        code, verdict, raw, actions = self.publish()
        self.assertEqual((code, verdict, raw), (0, {"accepted": True, "code": "ok"}, self.generated))
        self.assertEqual(actions, ["temporary", "written", "closed", "link", "cleanup"])

    def test_publication_refuses_an_unsupported_link_without_fallback(self):
        code, verdict, raw, actions = self.publish(unsupported=True)
        self.assertEqual((code, verdict, raw), (1, {"accepted": False, "code": "bridge-io-or-format-error"}, None))
        self.assertEqual(actions, ["temporary", "written", "closed", "link", "cleanup"])

    def test_committed_checks_never_publish_their_verdict(self):
        for flags in (("--check",), ("--check", "--workflow-check"), ("--check", "--smoke-check")):
            for reject in (False, True):
                with self.subTest(flags=flags, reject=reject):
                    code, verdict, raw, actions = self.publish(check_flags=flags, reject=reject)
                    expected_code = "candidate-bytes-mismatch" if reject else "ok"
                    self.assertEqual((code, verdict), (int(reject), {"accepted": not reject, "code": expected_code}))
                    self.assertIsNone(raw)
                    self.assertEqual(actions, [])

if __name__ == "__main__":
    unittest.main()
