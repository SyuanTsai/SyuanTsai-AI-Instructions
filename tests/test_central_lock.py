# SPDX-License-Identifier: Apache-2.0
"""Local tests for the reader, admission and selected-tool process boundary."""

from copy import deepcopy
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "consumer/bootstrap"))
import central_lock as reader


def raw(value):
    return (json.dumps(value) + "\n").encode()


CATALOG = (ROOT / "catalog/examples/skills-catalog-v3.example.json").read_bytes()
SAMPLE = json.loads((ROOT / "catalog/examples/skills-catalog-lock-v4.example.json").read_bytes())


def commit(root):
    subprocess.run(["git", "-C", str(root), "add", "-A"], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(root), "-c", "user.name=Test fixture", "-c",
                    "user.email=fixture@example.test", "commit", "-qm", "Fixture"],
                   check=True, capture_output=True)
    return reader.revision(root, "HEAD", "missing-fixture-commit")


def write(root, path, contents):
    dest = root / path
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(contents)


class Contract(unittest.TestCase):
    def read(self, document=None, catalog=CATALOG):
        return reader.read_bridge(raw(document or SAMPLE), catalog)

    # Scenario: Valid bridge bytes and a document-final LF.
    # Purpose: Keep original v3 payload bindings under the v4 wrapper.
    def test_UnitT10_valid_bridge(self):
        self.assertEqual(self.read(), SAMPLE)
        production = ROOT / "catalog"
        lock = json.loads((production / "skills-catalog-lock.json").read_bytes())
        lock.update(schemaVersion=4, catalogSchemaVersion=3, consumerCi=SAMPLE["consumerCi"])
        self.assertEqual(self.read(lock, (production / "skills-catalog.json").read_bytes()), lock)

    # Scenario: Bad encoding, duplicate keys, unknown fields, or invalid row syntax.
    # Purpose: Ensure every row is strictly checked, even if the reader selects another repository.
    def test_UnitT20_every_row_and_raw_json(self):
        source = raw(SAMPLE)
        for invalid in (
            b"\xff" + source,
            b"\xef\xbb\xbf" + source,
            source.replace(b'"consumerCi":', b'"consumerCi":{},"consumerCi":'),
            source.replace(b'"eligible"', b'"quarantined","status":"eligible"'),
            source.replace(b'"quarantined"', b'"eligible","status":"quarantined"'),
            source.replace(b'"2":', b'"2":{},"2":'),
            source.replace(b'"eligible"', b'"\\ud800"'),
        ):
            with self.subTest(invalid=invalid[:40]), self.assertRaises(reader.Rejected):
                reader.read_bridge(invalid, CATALOG)
        for key in ("1", "2"):
            for value in ("a" * 40 + "\n", "a" * 40 + "\r\n", "a" * 40 + " ",
                          "A" * 40, "a" * 39, "a" * 41, 40, None):
                document = deepcopy(SAMPLE)
                document["consumerCi"]["repositories"][key]["centralCommit"] = value
                with self.subTest(key=key, value=value), self.assertRaises(reader.Rejected):
                    self.read(document)
        for invalid in ("0", "01", 1, "1\n", True):
            document = deepcopy(SAMPLE)
            document["consumerCi"]["activationEpoch"] = invalid
            with self.subTest(epoch=invalid), self.assertRaises(reader.Rejected):
                self.read(document)
        document = deepcopy(SAMPLE)
        document["consumerCi"]["repositories"]["2"]["unknown"] = 0
        with self.assertRaises(reader.Rejected):
            self.read(document)

    # Scenario: Changed Catalog bytes have the matching Lock hash.
    # Purpose: Reject structurally or semantically invalid content independently of SHA-256.
    def test_UnitT30_invalid_catalog_with_a_matching_hash(self):
        for group, key, value in (
            ("compatibility", "platforms", []),
            ("compatibility", "platforms", ["Moon"]),
            ("compatibility", "shells", [1]),
            ("compatibility", "requiredCapabilities", [{"kind": "binary", "id": "foo", "state": "available"}]),
            ("compatibility", "unknown", True),
            ("source", "sourceId", "missing"),
        ):
            catalog = json.loads(CATALOG)
            catalog["skills"][0][group][key] = value
            lock = deepcopy(SAMPLE)
            lock["catalogSha256"] = reader.digest(raw(catalog))
            with self.subTest(key=key, value=value), self.assertRaises(reader.Rejected):
                self.read(lock, raw(catalog))
        for invalid in ("no-such-skill", json.loads(CATALOG)["skills"][0]["id"]):
            catalog = json.loads(CATALOG)
            catalog["skills"][0]["dependencies"] = [{"skillId": invalid, "type": "hard"}]
            lock = deepcopy(SAMPLE)
            lock["catalogSha256"] = reader.digest(raw(catalog))
            with self.assertRaises(reader.Rejected):
                self.read(lock, raw(catalog))

    # Scenario: Matching source URLs and digests can still name a normalized empty repository.
    # Purpose: Reject invalid repository names consistently with the central reader.
    def test_UnitT35_rejects_missing_repository_names_after_normalization(self):
        for name, valid in ((".", False), ("..", False), (".git", False),
                            ("repo.git", True), (".github", True)):
            catalog = json.loads(CATALOG)
            lock = deepcopy(SAMPLE)
            url = f"https://github.com/example/{name}/"
            catalog["sources"][0]["repository"] = lock["sources"][0]["repository"] = url
            lock["catalogSha256"] = reader.digest(raw(catalog))
            with self.subTest(url=url):
                if valid:
                    self.assertEqual(self.read(lock, raw(catalog)), lock)
                else:
                    with self.assertRaisesRegex(reader.Rejected, "invalid-catalog-binding"):
                        self.read(lock, raw(catalog))

    # Scenario: GitHub temporarily lacks a merge SHA, eventually returns it, or the tuple drifts.
    # Purpose: Permit only two refreshes of the exact open PR.
    def test_UnitT40_only_two_retries_on_the_same_tuple(self):
        base, head, merge = ("a" * 40, "b" * 40, "c" * 40)
        pending = {"number": 10, "state": "open", "base": {"ref": "main", "repo": {"id": 1},
                   "sha": base}, "head": {"sha": head, "repo": {"id": 1}}, "merge_commit_sha": None}
        event = {"number": 10, "pull_request": pending}
        ready = {**pending, "merge_commit_sha": merge}
        moved_repo = {**ready, "head": {**ready["head"], "repo": {"id": 2}}}
        for responses, error in (([pending, ready], None), ([pending, pending, ready], None),
                                 ([pending] * 3, "invalid-pull-request"),
                                 ([moved_repo], "stale-pull-request"),
                                 ([pending, moved_repo], "stale-pull-request"),
                                 ([pending, {**pending, "head": moved_repo["head"]}], "stale-pull-request"),
                                 ([pending, {**ready, "head": {**ready["head"], "sha": "d" * 40}}],
                                  "stale-pull-request"),
                                 ([pending, {**ready, "head": {**ready["head"], "repo": None}}],
                                  "invalid-pull-request")):
            with patch.object(reader, "github", side_effect=responses) as request, patch.object(reader.time, "sleep"):
                if error:
                    with self.assertRaisesRegex(reader.Rejected, error):
                        reader.read_pull_tuple("example/repo", "", 1, event, base, (0, 0))
                else:
                    result = reader.read_pull_tuple("example/repo", "", 1, event, base, (0, 0))
                    self.assertEqual(result["candidateCommit"], merge)
                    self.assertEqual(result["headRepositoryId"], 1)
                self.assertEqual(request.call_count, len(responses))
        invalid_event = {"number": 10, "pull_request": {**pending, "head": {"sha": head, "repo": {"id": True}}}}
        with patch.object(reader, "github") as request, self.assertRaisesRegex(reader.Rejected, "stale-pull-request"):
            reader.read_pull_tuple("example/repo", "", 1, invalid_event, base, (0, 0))
        request.assert_not_called()


class GitHubAdmission(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="cl-api-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.base, self.source, self.head, self.merge = (letter * 40 for letter in "abcd")
        self.consumer = "example/consumer"
        self.central = "example/central"
        self.config = self.root / "config/central-lock-binding.json"
        write(self.root, "config/central-lock-binding.json", raw({
            "consumerRepositoryId": 1, "centralRepositoryId": 2, "centralRepository": self.central,
        }))
        self.env = {
            "GITHUB_EVENT_NAME": "pull_request_target", "GITHUB_EVENT_PATH": str(self.root / "event.json"),
            "GITHUB_SHA": self.base, "GITHUB_WORKFLOW_SHA": self.base, "GITHUB_REF": reader.MAIN,
            "GITHUB_REPOSITORY": self.consumer, "GITHUB_RUN_ID": "100", "GITHUB_RUN_ATTEMPT": "1",
            "GITHUB_WORKFLOW_REF": f"{self.consumer}/.github/workflows/central-lock.yml@{reader.MAIN}",
            "CENTRAL_LOCK_EVENT_REPOSITORY_ID": "1", "CENTRAL_LOCK_PUBLISHER_APP_ID": "3",
            "CENTRAL_LOCK_CONSUMER_TOKEN": "fixture-consumer", "CENTRAL_LOCK_READ_TOKEN": "fixture-central",
        }
        self.pull = {"number": 10, "state": "open", "merge_commit_sha": self.merge,
                     "base": {"ref": "main", "repo": {"id": 1}, "sha": self.base},
                     "head": {"repo": {"id": 1}, "sha": self.head}}
        self.consumer_path = f"repos/{self.consumer}"
        self.central_path = f"repos/{self.central}"
        self.pull_path = f"{self.consumer_path}/pulls/10"
        self.responses = {
            self.consumer_path: {"id": 1, "private": False, "default_branch": "main"},
            self.central_path: {"id": 2, "private": False, "default_branch": "main"},
            f"{self.consumer_path}/branches/main": {"protected": True, "commit": {"sha": self.base}},
            f"{self.central_path}/branches/main": {"protected": True, "commit": {"sha": self.source}},
            self.pull_path: deepcopy(self.pull),
        }
        self.enterContext(patch.object(reader, "CHECKOUT", self.root))
        self.enterContext(patch.object(reader, "revision", return_value=self.base))
        self.prepare = self.enterContext(patch.object(reader, "prepare"))
        self.github = self.enterContext(patch.object(reader, "github", side_effect=self.github_response))

    def github_response(self, path, token):
        self.assertEqual(token, self.env["CENTRAL_LOCK_READ_TOKEN" if path.startswith(self.central_path)
                                        else "CENTRAL_LOCK_CONSUMER_TOKEN"])
        return self.responses[path]

    def prepare_event(self):
        event = self.env["GITHUB_EVENT_NAME"]
        if event == "pull_request_target":
            payload = {"number": 10, "pull_request": self.pull}
        elif event == "push":
            payload = {"before": self.head, "after": self.base}
        else:
            payload = {}
        write(self.root, "event.json", raw(payload))
        with patch.dict(os.environ, self.env):
            return reader.prepare_github(self.root / "prepared")

    # Scenario: Both repositories are public or private and the event uses protected main.
    # Purpose: Admit each trusted event with the same exact GitHub binding regardless of visibility.
    def test_UnitT51_admits_protected_events_regardless_of_visibility(self):
        for private in (False, True):
            for event, canonical, base, candidate in (
                ("push", "push", self.head, self.base),
                ("workflow_dispatch", "workflow_dispatch", self.base, self.base),
                ("pull_request_target", "pull_request", self.base, self.merge),
            ):
                with self.subTest(private=private, event=event):
                    self.responses[self.consumer_path]["private"] = private
                    self.responses[self.central_path]["private"] = private
                    self.env["GITHUB_EVENT_NAME"] = event
                    self.prepare.reset_mock()
                    self.assertIs(self.prepare_event(), self.prepare.return_value)
                    self.prepare.assert_called_once()
                    binding = self.prepare.call_args.args[2]
                    self.assertEqual(binding["canonicalEvent"], canonical)
                    self.assertEqual(binding["baseCommit"], base)
                    self.assertEqual(binding["candidateCommit"], candidate)
                    self.assertEqual(self.prepare.call_args.kwargs["expected_source"], self.source)
                    if event == "pull_request_target":
                        self.assertEqual(binding["headRepositoryId"], 1)

    # Scenario: The protected probe reads both public repositories.
    # Purpose: Allow public identities through the probe while binding the expected central commit.
    def test_UnitT52_probes_public_repositories(self):
        with patch.dict(os.environ, self.env):
            result = reader.probe_github(self.config, self.consumer, self.source, "3", self.root / "probe")
        self.assertIs(result, self.prepare.return_value)
        self.prepare.assert_called_once()
        self.assertEqual(self.prepare.call_args.args[2]["canonicalEvent"], "probe")
        self.assertEqual(self.prepare.call_args.kwargs["expected_source"], self.source)

    # Scenario: A public fork retains its upstream binding and receives a PR from that upstream.
    # Purpose: Reject a PR whose head matches the binding but differs from the event repository before using a token.
    def test_UnitT50_rejects_upstream_head_with_copied_binding_before_github_access(self):
        self.env["CENTRAL_LOCK_EVENT_REPOSITORY_ID"] = "4"
        self.responses[self.consumer_path]["id"] = 4

        for base_id, reason in ((4, "fork-pull-request"), (1, "consumer-identity-mismatch")):
            with self.subTest(base_id=base_id):
                self.pull["base"]["repo"]["id"] = base_id
                with self.assertRaisesRegex(reader.Rejected, f"^{reason}$"):
                    self.prepare_event()
                self.github.assert_not_called()

    # Scenario: A public repository receives a PR whose head repository is unknown or different.
    # Purpose: Reject before any authenticated GitHub API read.
    def test_UnitT53_rejects_untrusted_event_heads_before_github_access(self):
        for head_repo in ({"repo": {"id": 2}}, {"repo": None}, {}, {"repo": {"id": "1"}},
                          {"repo": {"id": True}}):
            with self.subTest(head_repo=head_repo):
                self.pull["head"] = {"sha": self.head, **head_repo}
                with self.assertRaisesRegex(reader.Rejected, "^fork-pull-request$"):
                    self.prepare_event()
                self.github.assert_not_called()
                self.prepare.assert_not_called()

    # Scenario: The payload is same-repository but GitHub returns a different or invalid live head.
    # Purpose: Reject every untrusted live tuple before selecting central authority.
    def test_UnitT54_rejects_untrusted_live_heads(self):
        for head_repo, reason in (({"repo": {"id": 2}}, "stale-pull-request"),
                                  ({"repo": None}, "invalid-pull-request"),
                                  ({}, "invalid-pull-request"),
                                  ({"repo": {"id": "1"}}, "invalid-pull-request"),
                                  ({"repo": {"id": True}}, "invalid-pull-request")):
            with self.subTest(head_repo=head_repo):
                self.responses[self.pull_path]["head"] = {"sha": self.head, **head_repo}
                self.github.reset_mock()
                with self.assertRaisesRegex(reader.Rejected, f"^{reason}$"):
                    reader.pull_tuple(self.responses[self.pull_path], 1)
                with self.assertRaisesRegex(reader.Rejected, f"^{reason}$"):
                    self.prepare_event()
                self.assertEqual([call.args[0] for call in self.github.call_args_list],
                                 [self.consumer_path, f"{self.consumer_path}/branches/main", self.pull_path])
                self.prepare.assert_not_called()

    # Scenario: A public repository has an identity, protected branch, or workflow ref mismatch.
    # Purpose: Require the same trust evidence from public repositories as from private ones.
    def test_UnitT55_rejects_untrusted_public_contexts(self):
        for data, key, value, reason in (
            (self.env, "GITHUB_REF", "refs/heads/topic", "untrusted-workflow-context"),
            (self.env, "CENTRAL_LOCK_EVENT_REPOSITORY_ID", "9", "consumer-identity-mismatch"),
            (self.responses[self.consumer_path], "id", 9, "consumer-identity-mismatch"),
            (self.responses[self.central_path], "id", 9, "central-identity-mismatch"),
            (self.responses[f"{self.consumer_path}/branches/main"], "protected", False, "consumer-main-mismatch"),
            (self.responses[f"{self.central_path}/branches/main"], "protected", False, "central-main-unprotected"),
        ):
            with self.subTest(reason=reason), patch.dict(data, {key: value}):
                with self.assertRaisesRegex(reader.Rejected, f"^{reason}$"):
                    self.prepare_event()
                self.prepare.assert_not_called()


class FrozenAttempt(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="cl-", dir=os.getenv("CENTRAL_LOCK_TEST_TMP"))
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.central = self.root / "central"
        self.central.mkdir()
        reader.git(self.central, "init", "-q", "-b", "main", "--template=")
        reader.git(self.central, "config", "core.autocrlf", "false")
        for path in (*reader.TOOL_PATHS, reader.ADMISSION, reader.DRIVER):
            if path in ("scripts", "docs/standards"):
                continue
            write(self.central, path, (ROOT / path).read_bytes())
        write(self.central, "docs/standards/fixture.txt", b"Fixture")
        # Keep the real Python entrypoint and archive protocol. Substitute the PowerShell driver
        # with a deterministic, credential-free behavioral probe; no external tools are acquired.
        write(self.central, reader.DRIVER, b"""param($AttemptPath,$BaseRoot,$CandidateRoot,$WorkRoot)
$ErrorActionPreference='Stop'
if ($env:CENTRAL_LOCK_READ_TOKEN -or $env:CENTRAL_LOCK_CONSUMER_TOKEN -or $env:GH_TOKEN -or $env:GITHUB_OUTPUT) { exit 41 }
$attempt = Get-Content -Raw -LiteralPath $AttemptPath | ConvertFrom-Json
$authority = Join-Path $PSScriptRoot '../..'
if ((git -C $authority rev-parse --verify 'HEAD^{commit}') -cne $attempt.centralCommit) { exit 45 }
if ((git -C $authority rev-parse --verify 'HEAD^{tree}') -cne $attempt.toolTree) { exit 45 }
if ((git -C $authority config --local --get-all remote.origin.url) -cne $attempt.centralOrigin) { exit 45 }
git -C $authority diff --quiet $attempt.centralCommit --
if ($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath (Join-Path $authority 'unrelated.txt'))) { exit 45 }
foreach ($check in @('repository-contract','skill-validator','skill-tools')) {
    & pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot ("$check.ps1")) -CandidateRoot $CandidateRoot
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
""")
        for check in reader.CONTEXTS:
            write(self.central, f"scripts/consumer/{check}.ps1", (
                "param($CandidateRoot)\n"
                f"if ((Get-Content (Join-Path $CandidateRoot 'result.txt')) -eq '{check}') {{ exit 43 }}\n"
                "exit 0\n"
            ).encode())
        write(self.central, "unrelated.txt", b"Outside the approved tool paths")
        self.tool = commit(self.central)
        self.tree = reader.git(self.central, "rev-parse", f"{self.tool}^{{tree}}").decode().strip()
        self.document = deepcopy(SAMPLE)
        self.document["consumerCi"]["repositories"]["1"]["centralCommit"] = self.tool
        self.state = {
            "schemaVersion": 1, "centralRepositoryId": 100,
            "activation": {"state": "never-activated", "epoch": None, "lockRevision": None,
                           "mandatoryRepositories": []},
            "policy": {"c04": {"authorId": 1, "approverId": 2, "authorityPromotion": "b" * 64,
                               "enforcementBinding": "c" * 64},
                       "designatedApproverId": 2,
                       "repositories": {"1": {"repository": "example/consumer",
                                              "events": ["push", "pull_request"], "publisherAppId": 300}}},
            "security": {"revokedCommits": []}, "pause": {"global": False, "repositories": [], "skills": []},
            "qualification": {self.tool: {"tree": self.tree, "interface": reader.TOOL_INTERFACE,
                              "platformReceipts": dict.fromkeys(reader.PLATFORMS.values(), "d" * 64)}},
        }
        self.binding = {"consumerRepositoryId": 1, "centralRepositoryId": 100,
                        "centralOrigin": "https://github.com/example/authority.git",
                        "consumerRepository": "example/consumer", "publisherAppId": 300,
                        "canonicalEvent": "push", "event": "push", "attempt": "1"}

    def publish_fixture(self, name="prepare", **options):
        write(self.central, reader.CATALOG, CATALOG)
        write(self.central, reader.LOCK, raw(self.document))
        write(self.central, "consumer/central-lock-admission.json", raw(self.state))
        rev = commit(self.central)
        target = self.root / name
        return target, reader.prepare(self.central, target, self.binding, expected_source=rev, **options)

    def bind_activation(self, epoch):
        self.document["consumerCi"]["activationEpoch"] = epoch
        self.state["activation"] = {"state": "active", "epoch": epoch,
                                    "lockRevision": reader.digest(raw(self.document)),
                                    "mandatoryRepositories": ["1"]}

    def make_candidate(self, result):
        base = self.root / "base"
        candidate = self.root / "candidate"
        base.mkdir()
        reader.git(base, "init", "-q", "-b", "main", "--template=")
        write(base, "result.txt", b"passed")
        self.binding["baseCommit"] = commit(base)
        candidate.mkdir()
        reader.git(candidate, "clone", "-q", "--no-local", str(base), ".", local=True)
        write(candidate, "result.txt", result.encode())
        self.binding["candidateCommit"] = commit(candidate) if result != "passed" else self.binding["baseCommit"]
        self.binding["headCommit"] = self.binding["candidateCommit"]
        return base, candidate

    # Scenario: Real entrypoint executes three fixture children on the current platform.
    # Purpose: Bind the actual selected tree and ensure no credentials reach the gate.
    def test_InterT10_runs_frozen_selected_entrypoint(self):
        base, candidate = self.make_candidate("passed")
        bundle, checksum = self.publish_fixture()
        runner = reader.PLATFORMS[reader.platform.system()]
        with patch.dict(os.environ, {key: "mock-value" for key in
                        ("CENTRAL_LOCK_READ_TOKEN", "CENTRAL_LOCK_CONSUMER_TOKEN", "GH_TOKEN", "GITHUB_OUTPUT")}):
            leg = reader.execute(bundle, checksum, self.binding, self.root / "leg.json", runner, base, candidate)
        self.assertEqual(leg["centralCommit"], self.tool)
        self.assertEqual(leg["checks"], dict.fromkeys(reader.CONTEXTS, "success"))
        self.assertEqual(leg["toolTree"], self.tree)

    # Scenario: Each check fails in its own attempt and a missing platform cannot aggregate.
    # Purpose: Never write a successful leg based only on the artifact shape.
    def test_InterT20_refuses_failed_checks_and_missing_legs(self):
        base, candidate = self.make_candidate("repository-contract")
        runner = reader.PLATFORMS[reader.platform.system()]
        for index, check in enumerate(reader.CONTEXTS):
            if index:
                write(candidate, "result.txt", check.encode())
                self.binding["candidateCommit"] = self.binding["headCommit"] = commit(candidate)
                self.state["policy"]["c04"]["authorityPromotion"] = str(index) * 64
            bundle, checksum = self.publish_fixture(f"prepare-{index}")
            output = self.root / "leg.json"
            with self.assertRaisesRegex(reader.Rejected, "tool-check-failed"):
                reader.execute(bundle, checksum, self.binding, output, runner, base, candidate)
            self.assertFalse(output.exists())
            with self.assertRaises(FileNotFoundError):
                reader.aggregate(bundle, checksum, self.binding, self.root, self.root / "summary.json")

    # Scenario: The designated approver is also the author of the C04 record.
    # Purpose: Admit approval by the designated GitHub user even when they authored the change.
    def test_InterT25_admits_designated_approver_as_author(self):
        policy = self.state["policy"]
        policy["c04"]["authorId"] = policy["designatedApproverId"]

        bundle, _ = self.publish_fixture()

        receipt = json.loads((bundle / "prepare.json").read_bytes())
        self.assertEqual(receipt["selectedCentralCommit"], self.tool)

    # Scenario: The protected C04 policy has an invalid approver, designation, or evidence digest.
    # Purpose: Reject each invalid policy through the real admission entrypoint.
    def test_InterT26_rejects_invalid_c04_policies(self):
        valid_policy = self.state["policy"]
        cases = (
            ("different-approver", {}, {"approverId": 3}),
            ("missing-designation", {}, {}),
            ("zero-designation", {"designatedApproverId": 0}, {}),
            ("boolean-designation", {"designatedApproverId": True}, {"approverId": 1}),
            ("string-designation", {"designatedApproverId": "2"}, {}),
            ("invalid-authority-promotion", {}, {"authorityPromotion": "z" * 64}),
            ("invalid-enforcement-binding", {}, {"enforcementBinding": "z" * 64}),
        )
        for name, policy_updates, record_updates in cases:
            with self.subTest(case=name):
                policy = {**valid_policy, **policy_updates,
                          "c04": {**valid_policy["c04"], **record_updates}}
                if name == "missing-designation":
                    del policy["designatedApproverId"]
                self.state["policy"] = policy
                with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
                    self.publish_fixture(name)

    # Scenario: Verify succeeds before the row is quarantined or the tool is revoked.
    # Purpose: Force report to use the reread snapshot and reject inactive or inconsistent epochs.
    def test_InterT30_rechecks_controls_at_report_time(self):
        bundle, _ = self.publish_fixture()
        frozen = reader.parse((bundle / "prepare.json").read_bytes(), "fixture-receipt")
        self.document["consumerCi"]["repositories"]["1"]["status"] = "quarantined"
        with self.assertRaisesRegex(reader.Rejected, "quarantined"):
            self.publish_fixture("report-quarantined", expected_receipt=frozen)
        self.document["consumerCi"]["repositories"]["1"]["status"] = "eligible"
        self.state["security"]["revokedCommits"] = [self.tool]
        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            self.publish_fixture("report-revoked", expected_receipt=frozen)
        self.state["security"]["revokedCommits"] = []
        self.document["consumerCi"]["activationEpoch"] = "1"
        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            self.publish_fixture("report-stale-epoch")
        self.state["activation"] = {"state": "active", "epoch": "1",
                                    "lockRevision": reader.digest(raw(self.document)),
                                    "mandatoryRepositories": ["1"]}
        admitted, _ = self.publish_fixture("report-active", probe=True)
        self.assertEqual(json.loads((admitted / "prepare.json").read_bytes())["activationEpoch"], "1")
        self.assertFalse((admitted / "check.py").exists())
        self.document["consumerCi"]["activationEpoch"] = None
        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            self.publish_fixture("report-null-after-activation")


    # Scenario: Thousands of protected main commits change policy before first activation.
    # Purpose: Admit the first epoch through prepare's real 60-second entrypoint.
    def test_InterT35_admits_first_activation_after_long_policy_history(self):
        self.publish_fixture("pre-activation")
        controls = "consumer/central-lock-admission.json"
        history = bytearray(b"feature done\n")
        for index in range(2500):
            self.state["policy"]["c04"]["authorId"] = index + 3
            proof = raw(self.state)
            history.extend(
                b"commit refs/heads/main\n"
                b"committer Fixture <fixture@example.test> 1700000000 +0000\n"
                b"data 6\npolicy\n"
            )
            if index == 0:
                history.extend(b"from refs/heads/main^0\n")
            history.extend(f"M 100644 inline {controls}\ndata {len(proof)}\n".encode())
            history.extend(proof + b"\n")
        reader.git(self.central, "fast-import", "--quiet", stdin=bytes(history) + b"done\n")
        reader.git(self.central, "reset", "--hard", "HEAD")

        self.document["consumerCi"]["activationEpoch"] = "1"
        self.state["activation"] = {"state": "active", "epoch": "1",
                                    "lockRevision": reader.digest(raw(self.document)),
                                    "mandatoryRepositories": ["1"]}
        bundle, _ = self.publish_fixture("first-activation")
        self.assertEqual(json.loads((bundle / "prepare.json").read_bytes())["activationEpoch"], "1")


    # Scenario: C05 proof lands one commit before its matching Lock on central main.
    # Purpose: Admit the repaired snapshot and descendants while recording the effective epoch.
    def test_InterT37_admits_activation_when_lock_follows_proof(self):
        self.publish_fixture("pre-activation")
        inactive = deepcopy(self.state["activation"])
        self.document["consumerCi"]["activationEpoch"] = "1"
        self.state["activation"] = {"state": "active", "epoch": "1",
                                    "lockRevision": reader.digest(raw(self.document)),
                                    "mandatoryRepositories": ["1"]}
        controls = "consumer/central-lock-admission.json"
        write(self.central, controls, raw(self.state))
        pending = commit(self.central)
        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            reader.prepare(self.central, self.root / "proof-only", self.binding, expected_source=pending)

        repaired, _ = self.publish_fixture("matching-lock")
        self.assertEqual(json.loads((repaired / "prepare.json").read_bytes())["activationEpoch"], "1")
        write(self.central, "unrelated.txt", b"After activation")
        descendant, _ = self.publish_fixture("after-matching-lock")
        self.assertEqual(json.loads((descendant / "prepare.json").read_bytes())["activationEpoch"], "1")

        self.document["consumerCi"]["activationEpoch"] = None
        self.state["activation"] = inactive
        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            self.publish_fixture("rollback-after-matching-lock")


    # Scenario: Higher epoch proof revisions disagree with the Lock or its mandatory rows.
    # Purpose: Reject each mismatched candidate without raising the effective epoch.
    def test_InterT38_ignores_unmatched_higher_epochs_in_history(self):
        self.document["consumerCi"]["activationEpoch"] = "1"
        self.state["activation"] = {"state": "active", "epoch": "1",
                                    "lockRevision": reader.digest(raw(self.document)),
                                    "mandatoryRepositories": ["1"]}
        self.publish_fixture("active-1")
        effective_lock = deepcopy(self.document)
        effective_proof = self.state["activation"]

        for name in ("epoch", "digest", "mandatory"):
            with self.subTest(mismatch=name):
                self.document = deepcopy(effective_lock)
                if name != "epoch":
                    self.document["consumerCi"]["activationEpoch"] = "2"
                self.state["activation"] = {
                    "state": "active", "epoch": "2",
                    "lockRevision": (effective_proof["lockRevision"] if name == "digest"
                                     else reader.digest(raw(self.document))),
                    "mandatoryRepositories": ["1", "2"] if name == "mandatory" else ["1"],
                }
                with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
                    self.publish_fixture(f"mismatched-{name}")

        self.document = effective_lock
        self.state["activation"] = effective_proof
        bundle, _ = self.publish_fixture("still-active-1")
        self.assertEqual(json.loads((bundle / "prepare.json").read_bytes())["activationEpoch"], "1")


    # Scenario: Both the Lock and its matching proof are reverted on central main.
    # Purpose: Reject a coherent rollback even after a subsequent unrelated commit.
    def test_InterT40_rejects_rollback_of_lock_and_activation_proof(self):
        self.publish_fixture("pre-activation")
        inactive = deepcopy(self.state["activation"])

        def activate(epoch):
            self.document["consumerCi"]["activationEpoch"] = epoch
            self.state["activation"] = {"state": "active", "epoch": epoch,
                                        "lockRevision": reader.digest(raw(self.document)),
                                        "mandatoryRepositories": ["1"]}

        activate("9")
        self.publish_fixture("active-9")
        earlier = deepcopy(self.state["activation"])
        activate("10")
        self.publish_fixture("active-10")
        for name, proof in (("rollback-null", inactive), ("rollback-9", earlier)):
            with self.subTest(epoch=proof["epoch"]):
                self.document["consumerCi"]["activationEpoch"] = proof["epoch"]
                self.state["activation"] = proof
                with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
                    self.publish_fixture(name)
                write(self.central, "unrelated.txt", name.encode())
                with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
                    self.publish_fixture(f"{name}-descendant")
        activate("11")
        self.publish_fixture("active-11")

    # Scenario: The Lock changes another repository row and the proof uses the new digest.
    # Purpose: Bind the full Lock, including rows outside the current repository, to its epoch.
    def test_InterT41_rejects_rewritten_lock_with_same_epoch(self):
        self.bind_activation("10")
        self.publish_fixture("active-10")
        row = self.document["consumerCi"]["repositories"]["2"]
        original_commit = row["centralCommit"]
        self.assertNotEqual(original_commit, self.tool)
        row["centralCommit"] = self.tool
        self.bind_activation("10")

        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            self.publish_fixture("rewritten-10")

        row["centralCommit"] = original_commit
        self.bind_activation("10")
        self.publish_fixture("restored-10")

    # Scenario: After activation with a newer qualified tool, select the prior qualified tool.
    # Purpose: Require a new epoch for a tool rollback even when both tools are eligible.
    def test_InterT42_rejects_tool_rollback_with_same_epoch(self):
        self.publish_fixture("old-tool")
        write(self.central, "scripts/consumer/skill-tools.ps1", b"exit 0\n")
        new_tool = commit(self.central)
        new_tree = reader.git(self.central, "rev-parse", f"{new_tool}^{{tree}}").decode().strip()
        self.state["qualification"][new_tool] = {**self.state["qualification"][self.tool], "tree": new_tree}
        row = self.document["consumerCi"]["repositories"]["1"]
        row["centralCommit"] = new_tool
        self.bind_activation("10")
        self.publish_fixture("new-tool")

        row["centralCommit"] = self.tool
        self.bind_activation("10")
        with self.assertRaisesRegex(reader.Rejected, "admission-denied"):
            self.publish_fixture("rollback-tool")

    # Scenario: An unrelated file changes after the Lock and proof have activated.
    # Purpose: Preserve admission when the same epoch retains the same Lock bytes.
    def test_InterT43_admits_unchanged_lock_in_same_epoch(self):
        self.bind_activation("10")
        self.publish_fixture("active-10")
        write(self.central, "unrelated.txt", b"After activation")

        bundle, _ = self.publish_fixture("unchanged-10")
        receipt = json.loads((bundle / "prepare.json").read_bytes())
        self.assertEqual(receipt["activationEpoch"], "10")
        self.assertEqual(receipt["lockRevision"], self.state["activation"]["lockRevision"])

    # Scenario: The Lock and proof change together at the next epoch.
    # Purpose: Allow a new epoch to bind a different valid Lock.
    def test_InterT44_admits_changed_lock_in_next_epoch(self):
        self.bind_activation("10")
        self.publish_fixture("active-10")
        self.document["consumerCi"]["repositories"]["2"]["centralCommit"] = self.tool
        self.bind_activation("11")

        bundle, _ = self.publish_fixture("active-11")
        receipt = json.loads((bundle / "prepare.json").read_bytes())
        self.assertEqual(receipt["activationEpoch"], "11")
        self.assertEqual(receipt["lockRevision"], self.state["activation"]["lockRevision"])


class Workflow(unittest.TestCase):
    # Scenario: The protected launcher starts admission and platform tool entrypoints.
    # Purpose: Share runner cache location with the tool while keeping admission isolated.
    def test_UnitT08_passes_the_runner_cache_location_only_to_the_platform_tool(self):
        script = b'import json, os; print(json.dumps({"runner": os.environ.get("RUNNER_TEMP")}))'
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, {"RUNNER_TEMP": temp}):
            root = Path(temp)
            admission = reader.run_entrypoint(script, {}, root, (), reason="fixture", timeout=10)
            tool = reader.run_entrypoint(script, {}, root, (), reason="fixture", timeout=10,
                                         use_runner_cache=True)
        self.assertEqual(admission, {"runner": None})
        self.assertEqual(tool, {"runner": temp})

    # Scenario: Windows checks out the base and candidate before the isolated reader runs.
    # Purpose: Keep plain LF blobs clean even when the runner defaults to CRLF.
    def test_UnitT10_configures_lf_before_cutover_checkouts(self):
        workflow = (ROOT / "consumer/workflows/central-lock.yml").read_text(encoding="utf-8")
        check = re.search(r"(?ms)^  check:\n(.*?)(?=^  \w+:\n)", workflow)
        self.assertIsNotNone(check)
        steps = check[1].split("\n      - ")
        checkouts = {path: index for index, step in enumerate(steps)
                     if step.startswith("uses: actions/checkout@")
                     for path in re.findall(r"(?m)^          path: (base|candidate)$", step)}
        self.assertEqual(checkouts.keys(), {"base", "candidate"})
        setup = re.compile(r"(?m)^        shell: pwsh\n        run: \|\n"
                           r"          git config --global core\.autocrlf false\n"
                           r"          git config --global core\.eol lf$")
        self.assertTrue(any(setup.search(step) for step in steps[:min(checkouts.values())]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
