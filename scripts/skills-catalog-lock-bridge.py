# SPDX-License-Identifier: Apache-2.0
"""Rebuild a v3-Catalog/v4-Lock bridge from a protected Git snapshot."""

import argparse
from dataclasses import dataclass, replace
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile

READER_DIRECTORY = str(Path(__file__).resolve().parents[1] / "consumer/bootstrap")
sys.path.insert(0, READER_DIRECTORY)
from central_lock import (ADMISSION, CATALOG, LOCK, PROJECTIONS, SHA, TOOL,
                          Rejected, digest, fields, matches, parse, read_bridge, require, unique_index)


PLAN = "catalog/skills-catalog-lock-scope-plan.json"
PLAN_FIELDS = ("schemaVersion", "expectedParent", "activationEpoch", "repositories")
PAYLOAD_FIELDS = ("catalogId", "catalogSha256", "projectionContractSha256", "sources", "skills")
PINS = "catalog/skills-catalog.sources.json"
PIN_FIELDS = ("requestedRef", "requestedRefType", "resolvedCommit", "resolvedVersion")
REMOTE_MAIN = "refs/remotes/origin/main"
BRIDGE_SCRIPT = "scripts/skills-catalog-lock-bridge.py"
VALIDATOR_FILES = (
    BRIDGE_SCRIPT,
    "consumer/bootstrap/central_lock.py",
    "scripts/Build-SkillsCatalogPayload.ps1",
    "scripts/skills-catalog-contract.psm1",
    "scripts/skills-source-retrieval.psm1",
    "scripts/skills-source-acquisition.psm1",
    "scripts/safe-zip.psm1",
)
JSON_SPACE = re.compile(r"[ \t\r\n]*")


def encode(value):
    return (json.dumps(value, ensure_ascii=False, allow_nan=False,
                       sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")


def read(path, reason):
    require(path.is_file(), reason)
    try:
        return path.read_bytes()
    except OSError:
        raise Rejected(reason) from None


def identify(repo, *args, reason, fetch=False):
    env = {key: value for key, value in os.environ.items() if not key.upper().startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_NO_LAZY_FETCH="1",
               GIT_TERMINAL_PROMPT="0")
    protocols = ["-c", "protocol.allow=never"]
    if fetch:
        protocols += ["-c", "protocol.https.allow=always", "-c", "protocol.ssh.allow=always",
                      "-c", "protocol.file.allow=always"]
    try:
        result = subprocess.run(
            ["git", "--no-replace-objects", "-c", f"safe.directory={repo.resolve().as_posix()}",
             *protocols, "-C", str(repo), *args],
            env=env, capture_output=True, timeout=60,
        )
    except (OSError, subprocess.SubprocessError):
        raise Rejected(reason) from None
    require(result.returncode == 0, reason)
    return result.stdout


def blob_id(repo, commit, path, reason, *, optional=False):
    entry = identify(repo, "ls-tree", "-z", commit, "--", path, reason=reason)
    if optional and not entry:
        return None
    match = re.fullmatch(rb"100644 blob ([0-9a-f]{40})\t" + re.escape(path.encode()) + rb"\x00", entry)
    require(match, reason)
    return match[1].decode("ascii")


def git_blob(repo, commit, path, reason, *, optional=False):
    object_id = blob_id(repo, commit, path, reason, optional=optional)
    if object_id is None:
        return None
    return identify(repo, "cat-file", "blob", object_id, reason=reason)


def validate_pins(pins_raw, lock, reason):
    pins = parse(pins_raw, reason)
    require(fields(pins, "schemaVersion", "catalogId", "sources")
            and type(pins["schemaVersion"]) is int and pins["schemaVersion"] == 1
            and pins["catalogId"] == lock.get("catalogId"), reason)
    by_id = unique_index(pins["sources"], ("id", *PIN_FIELDS), reason)
    require(isinstance(lock.get("sources"), list), reason)
    rows = {}
    for row in lock["sources"]:
        require(isinstance(row, dict) and isinstance(row.get("id"), str)
                and row["id"] not in rows and all(key in row for key in PIN_FIELDS), reason)
        rows[row["id"]] = row
    require(by_id.keys() == rows.keys(), reason)
    for key, row in rows.items():
        require(all(row[field] == by_id[key][field] for field in PIN_FIELDS), reason)


def validate_row(row):
    require(row is None or (fields(row, "centralCommit", "status")
                            and matches(SHA, row["centralCommit"])
                            and row["status"] in ("eligible", "quarantined")), "invalid-plan-row")


def apply_scope(repo, parent, initial, plan, ci):
    epoch = plan["activationEpoch"]
    require(fields(epoch, "before", "after") and epoch["before"] == ci["activationEpoch"],
            "activation-epoch-prior-value-mismatch")
    require(epoch["after"] == epoch["before"], "activation-epoch-change-not-supported")
    changes = plan["repositories"]
    require(isinstance(changes, list), "invalid-plan-scope")
    if initial:
        require(len(changes) == 4, "incomplete-initial-scope")

    rows = ci["repositories"].copy()
    seen = set()
    selected = set()
    for change in changes:
        require(fields(change, "repositoryId", "before", "after")
                and type(change["repositoryId"]) is int and change["repositoryId"] > 0, "invalid-plan-row")
        key = str(change["repositoryId"])
        require(key not in seen, "duplicate-plan-repository-id")
        seen.add(key)
        before, after = change["before"], change["after"]
        validate_row(before)
        validate_row(after)
        require(rows.get(key) == before, "row-prior-value-mismatch")
        require(not initial or after is not None, "incomplete-initial-scope")
        require(before != after, "empty-row-change")
        if after is None:
            del rows[key]
        else:
            selected.add(after["centralCommit"])
            rows[key] = after
    require(rows or not ci["repositories"], "cannot-empty-existing-v4-mapping")
    for tool in sorted(selected):
        actual = identify(repo, "rev-parse", "--verify", f"{tool}^{{commit}}", reason="tool-not-on-main")
        require(actual.decode("ascii").strip() == tool, "tool-not-on-main")
        identify(repo, "merge-base", "--is-ancestor", tool, parent, reason="tool-not-on-main")
        for entry in (TOOL, ADMISSION):
            blob_id(repo, tool, entry, "tool-entry-unavailable")
    ci["repositories"] = rows


def write_candidate(path, raw):
    path.parent.mkdir(parents=True, exist_ok=True)
    stream = tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False)
    temp = Path(stream.name)
    try:
        with stream:
            stream.write(raw)
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)




@dataclass(frozen=True)
class Snapshot:
    catalog: bytes
    pins: bytes
    lock: bytes | None
    plan: bytes | None = None


@dataclass(frozen=True)
class Baseline:
    repository: Path
    commit: str
    snapshot: Snapshot
    powershell: str


def consumer_section(raw):
    # The caller strictly parsed the full document, including duplicate keys.
    # Locate the value in the original UTF-8 instead of serializing it again.
    text = raw.decode("utf-8")
    decoder = json.JSONDecoder()
    index = JSON_SPACE.match(text).end() + 1
    while text[index := JSON_SPACE.match(text, index).end()] != "}":
        key, index = decoder.raw_decode(text, index)
        start = JSON_SPACE.match(text, JSON_SPACE.match(text, index).end() + 1).end()
        _, index = decoder.raw_decode(text, start)
        if key == "consumerCi":
            return text[start:index].encode("utf-8")
        index = JSON_SPACE.match(text, index).end()
        if text[index] != ",":
            break
        index += 1
    return None


def lock_document(raw, reason):
    doc = parse(raw, reason)
    require(isinstance(doc, dict) and type(doc.get("schemaVersion")) is int
            and doc["schemaVersion"] in (3, 4), reason)
    section_keys = {key for key in doc if key.casefold() == "consumerci"}
    require(section_keys == ({"consumerCi"} if doc["schemaVersion"] == 4 else set()), reason)
    return doc


def read_baseline(snapshot, doc):
    if doc["schemaVersion"] == 3:
        require(fields(doc, "schemaVersion", *PAYLOAD_FIELDS), "invalid-base-lock")
        bridged = {**doc, "schemaVersion": 4, "catalogSchemaVersion": 3,
                   "consumerCi": {"activationEpoch": None, "repositories": {}}}
        read_bridge(encode(bridged), snapshot.catalog)
    else:
        read_bridge(snapshot.lock, snapshot.catalog)
    validate_pins(snapshot.pins, doc, "base-source-pins-mismatch")


def applicable_plan(raw, base):
    if raw is None:
        return None
    plan = parse(raw, "invalid-plan")
    require(fields(plan, *PLAN_FIELDS) and type(plan["schemaVersion"]) is int
            and plan["schemaVersion"] == 1 and matches(SHA, plan["expectedParent"]), "invalid-plan")
    return plan if plan["expectedParent"] == base else None


def rebuild_payload(base, catalog, pins, proposed):
    require(all(key in base for key in PAYLOAD_FIELDS), "invalid-base-lock")
    lock = {key: base[key] for key in PAYLOAD_FIELDS}
    if proposed is not None:
        validate_pins(pins, proposed, "candidate-source-pins-mismatch")
    validate_pins(pins, lock, "source-reacquisition-not-supported")

    reason = "invalid-catalog-binding"
    doc = parse(catalog, "invalid-catalog")
    require(isinstance(doc, dict), reason)
    catalog_sources = unique_index(doc.get("sources"), ("id", "repository"), reason)
    require({key: row["repository"] for key, row in catalog_sources.items()}
            == {row["id"]: row.get("repository") for row in lock["sources"]},
            "source-reacquisition-not-supported")
    projections = unique_index(doc.get("projections"), ("id", "scope", "root"), reason)
    require(all(PROJECTIONS.get(key) == (row["scope"], row["root"])
                for key, row in projections.items()), reason)
    skills = unique_index(doc.get("skills"),
                          ("id", "group", "source", "profiles", "compatibility", "dependencies", "lifecycle"),
                          reason)
    active = set()
    for key, skill in skills.items():
        require(isinstance(skill["lifecycle"], dict), reason)
        if skill["lifecycle"].get("status") != "removed":
            active.add(key)
    skill_fields = ("id", "sourceId", "sourcePath", "contentSha256")
    prior_skills = unique_index(lock["skills"], skill_fields, "invalid-base-lock")
    require(active <= prior_skills.keys(), "skill-lock-row-addition-not-supported")
    if proposed is not None:
        selected_skills = unique_index(proposed.get("skills"), skill_fields, "invalid-lock")
        require(all(selected_skills[key]["contentSha256"] == prior_skills[key]["contentSha256"]
                    for key in selected_skills.keys() & prior_skills.keys()), "skill-hash-update-not-supported")
        source_fields = ("id", "repository", *PIN_FIELDS, "archiveSha256")
        selected_sources = unique_index(proposed.get("sources"), source_fields, "invalid-lock")
        require(all(row == selected_sources[row["id"]] for row in lock["sources"]),
                "source-reacquisition-not-supported")
    lock["skills"] = [row for row in lock["skills"] if row["id"] in active]
    canonical = "".join(f"{key}\t{row['scope']}\t{row['root']}\n"
                        for key, row in sorted(projections.items()))
    lock.update(catalogSha256=digest(catalog), projectionContractSha256=digest(canonical.encode("utf-8")))
    return lock


def legacy_bytes(powershell, snapshot, payload):
    # Use the v3 serializer with trusted carry-forward rows. It never acquires an archive here.
    with tempfile.TemporaryDirectory(prefix="catalog-payload-") as folder:
        root = Path(folder)
        catalog, pins, prior, output = (root / name for name in ("catalog.json", "pins.json", "prior.json", "lock.json"))
        catalog.write_bytes(snapshot.catalog)
        pins.write_bytes(snapshot.pins)
        prior.write_bytes(encode({"schemaVersion": 3, **payload}))
        result = subprocess.run(
            [powershell, "-NoProfile", "-NonInteractive", "-File",
             str(Path(__file__).with_name("Build-SkillsCatalogPayload.ps1")),
             "-CatalogPath", str(catalog), "-SourcePinsPath", str(pins),
             "-BaseLockPath", str(prior), "-OutputPath", str(output)],
            capture_output=True, timeout=60,
        )
        require(result.returncode == 0, "legacy-lock-invalid")
        return read(output, "legacy-lock-invalid")


def rebuild(baseline, candidate, plan, base, original_section, *, repair):
    snapshot = baseline.snapshot
    proposed = lock_document(candidate.lock, "invalid-lock") if candidate.lock is not None else None
    proposed_section = consumer_section(candidate.lock) if proposed is not None else original_section
    initial = base["schemaVersion"] == 3

    if repair:
        require(proposed_section == original_section, "protected-tip-invalid")
    elif not plan:
        if not initial and proposed is not None:
            require(proposed["schemaVersion"] == 4, "legacy-downgrade")
        require(proposed_section == original_section, "scope-plan-required")
        require(not initial or proposed is None or proposed["schemaVersion"] != 4, "scope-plan-required")

    if not initial and proposed is not None:
        require(proposed["schemaVersion"] == 4, "legacy-downgrade")
    if not initial:
        require(original_section is not None, "invalid-base-lock")
    payload = rebuild_payload(base, candidate.catalog, candidate.pins, proposed)
    ci = {"activationEpoch": None, "repositories": {}} if initial else base["consumerCi"]
    # Reuse the bridge schema and binding checks for both versions.
    checked = {"schemaVersion": 4, "catalogSchemaVersion": 3, **payload, "consumerCi": ci}
    read_bridge(encode(checked), candidate.catalog)
    if plan:
        apply_scope(baseline.repository, baseline.commit, initial, plan, ci)
    if initial and not plan:
        return legacy_bytes(baseline.powershell, candidate, payload)

    expected = encode(checked)
    read_bridge(expected, candidate.catalog)
    if not plan or repair:
        require(consumer_section(expected) == original_section, "candidate-bytes-mismatch")
    if not repair:
        require(ci["activationEpoch"] is None or expected == snapshot.lock, "active-lock-rewrite-not-supported")
    return expected


def validate_transition(baseline, candidate, raw_plan):
    """Verify one selected transition and return exactly the validated Lock bytes."""
    snapshot = baseline.snapshot
    base = lock_document(snapshot.lock, "protected-tip-invalid")
    original_section = consumer_section(snapshot.lock)
    try:
        read_baseline(snapshot, base)
    except Rejected:
        repair = True
    else:
        repair = False
    plan = applicable_plan(raw_plan, baseline.commit)
    require(not repair or plan is None, "plan-not-allowed-in-repair")
    try:
        expected = rebuild(baseline, candidate, plan, base, original_section, repair=repair)
        if candidate.lock is None:
            candidate = replace(candidate, lock=expected)
        require(candidate.lock == expected, "candidate-bytes-mismatch")
        return candidate.lock
    except Rejected:
        if repair:
            raise Rejected("protected-tip-invalid") from None
        raise


def resolve_commit(repo, ref, reason):
    actual = identify(repo, "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}", reason=reason)
    return actual.decode("ascii").strip()


def protected_tip(repo):
    fetched = identify(
        repo, "fetch", "--no-tags", "--no-recurse-submodules", "--no-auto-maintenance",
        "--no-write-fetch-head", "--porcelain", "--verbose", "origin", "+refs/heads/main:" + REMOTE_MAIN,
        reason="protected-main-fetch-failed", fetch=True,
    )
    # Bind to this fetch's update, even if another process advances the tracking ref.
    pattern = rb"[*+= ] [0-9a-f]{40} ([0-9a-f]{40}) " + REMOTE_MAIN.encode("ascii") + rb"\n?"
    match = re.fullmatch(pattern, fetched)
    require(match, "protected-main-unavailable")
    return exact_commit(repo, match[1].decode("ascii"), "protected-main-unavailable")


def exact_commit(repo, sha, reason):
    require(matches(SHA, sha) and sha != "0" * 40
            and resolve_commit(repo, sha, reason) == sha, reason)
    return sha


def workflow_endpoints(repo, checkout, explicit_candidate, authority):
    event = os.environ.get("GITHUB_EVENT_NAME")
    ref = os.environ.get("GITHUB_REF")
    if event != "push":
        require(os.environ.get("GITHUB_SHA") == checkout, "candidate-commit-mismatch")
    if event == "workflow_dispatch":
        candidate = exact_commit(repo, explicit_candidate, "candidate-commit-unavailable") if explicit_candidate else checkout
        return protected_tip(repo), candidate
    require(explicit_candidate is None, "candidate-commit-mismatch")
    reason = "invalid-workflow-event"
    event_path = os.environ.get("GITHUB_EVENT_PATH")
    require(event_path, reason)
    payload = parse(read(Path(event_path), reason), reason)
    require(isinstance(payload, dict) and isinstance(payload.get("repository"), dict), reason)
    repository_id = payload["repository"].get("id")
    require(type(repository_id) is int and repository_id > 0
            and str(repository_id) == os.environ.get("GITHUB_REPOSITORY_ID"), reason)

    if event == "push":
        require(ref == payload.get("ref") == "refs/heads/main"
                and os.environ.get("GITHUB_REF_PROTECTED") == "true"
                and all(payload.get(key) is False for key in ("created", "deleted", "forced")),
                "invalid-protected-push-event")
        before = exact_commit(repo, payload.get("before"), "protected-push-base-unavailable")
        after = exact_commit(repo, payload.get("after"), "protected-push-after-unavailable")
        require(os.environ.get("GITHUB_SHA") == after and before != after
                and checkout == (before if authority else after), "candidate-commit-mismatch")
        identify(repo, "merge-base", "--is-ancestor", before, after, reason="invalid-protected-push-event")
        return before, after

    require(event in ("pull_request", "pull_request_target"), reason)
    pr = payload.get("pull_request")
    require(isinstance(pr, dict) and isinstance(pr.get("head"), dict) and isinstance(pr.get("base"), dict), reason)
    number = payload.get("number")
    base = pr["base"]
    head = pr["head"].get("sha")
    require(type(number) is int and number > 0 and base.get("ref") == "main"
            and isinstance(base.get("repo"), dict) and base["repo"].get("id") == repository_id
            and matches(SHA, head) and head != "0" * 40, "invalid-pull-request-event")
    if event == "pull_request_target":
        require(ref == "refs/heads/main" and checkout == base.get("sha"), "candidate-commit-mismatch")
        # Fetch the immutable event object when absent. The PR ref may already point at a later run.
        try:
            exact_commit(repo, head, "candidate-commit-unavailable")
        except Rejected:
            identify(repo, "fetch", "--no-tags", "--no-recurse-submodules", "--no-auto-maintenance",
                     "--no-write-fetch-head", "origin", head, reason="candidate-commit-unavailable", fetch=True)
    else:
        require(ref == f"refs/pull/{number}/merge", "invalid-pull-request-event")
        actual_head = resolve_commit(repo, f"{checkout}^2", "candidate-commit-unavailable")
        require(actual_head == head and resolve_commit(repo, f"{checkout}^1", "candidate-commit-unavailable")
                == base.get("sha"), "candidate-commit-mismatch")
    return protected_tip(repo), exact_commit(repo, head, "candidate-commit-unavailable")


def smoke_workflow_check():
    event = os.environ.get("GITHUB_EVENT_NAME")
    return os.environ.get("GITHUB_ACTIONS") == "true" and (
        event in ("pull_request", "workflow_dispatch")
        or (event == "push" and os.environ.get("GITHUB_REF") == "refs/heads/main")
    )


def committed_snapshot(repo, commit, *, protected=False):
    reason = "protected-tip-invalid"
    return Snapshot(
        git_blob(repo, commit, CATALOG, reason if protected else "candidate-catalog-unavailable"),
        git_blob(repo, commit, PINS, reason if protected else "candidate-source-pins-mismatch"),
        git_blob(repo, commit, LOCK, reason if protected else "candidate-lock-unavailable"),
        None if protected else git_blob(repo, commit, PLAN, "invalid-plan", optional=True),
    )


def working_tree_snapshot(args):
    pins = args.source_pins or args.catalog.with_name(Path(PINS).name)
    plan = args.repository / PLAN
    require(not plan.is_symlink() and plan.resolve().is_relative_to(args.repository.resolve()), "invalid-plan")
    for path in (args.catalog, pins, plan):
        require(args.output.resolve() != path.resolve()
                and not (args.output.exists() and path.exists() and args.output.samefile(path)), "output-aliases-input")
    require(not args.output.is_symlink(), "invalid-output-path")
    return Snapshot(
        read(args.catalog, "candidate-catalog-unavailable"),
        read(pins, "candidate-source-pins-mismatch"),
        read(args.output, "candidate-lock-unavailable") if os.path.lexists(args.output) else None,
        read(plan, "invalid-plan") if os.path.lexists(plan) else None,
    )


def validate_with_protected_code(baseline, candidate):
    reason = "protected-validator-unavailable"
    with tempfile.TemporaryDirectory(prefix="catalog-validator-") as directory:
        root = Path(directory)
        for path in VALIDATOR_FILES:
            target = root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(git_blob(baseline.repository, baseline.commit, path, reason))

        # Give the protected script its own reader, even though the launcher imported one.
        search_path = sys.path[:]
        reader = sys.modules.pop("central_lock")
        sys.path.remove(READER_DIRECTORY)
        try:
            validator = runpy.run_path(str(root / BRIDGE_SCRIPT))
            try:
                return validator["validate_transition"](baseline, candidate, candidate.plan)
            except validator["Rejected"] as error:
                raise Rejected(str(error)) from None
        except (ImportError, KeyError, SyntaxError):
            raise Rejected(reason) from None
        finally:
            sys.path[:] = search_path
            sys.modules["central_lock"] = reader


def run(args):
    repo = args.repository
    if args.base_lock:
        require(args.base_lock.resolve() != args.output.resolve(), "base-lock-output-alias")
        raise Rejected("explicit-base-lock-not-supported")
    require(not args.source_archive, "source-reacquisition-not-supported")
    require(not args.check_working_tree or args.check, "working-tree-check-requires-check")
    committed = args.check and not (args.check_working_tree or args.explicit_output_path)
    require(not args.workflow_check or committed, "workflow-check-requires-commit")
    require(not committed or not (args.explicit_catalog or args.source_pins), "committed-check-reads-head")
    require(committed or args.candidate_commit is None, "candidate-commit-requires-committed-check")
    checkout = resolve_commit(repo, "HEAD", "candidate-commit-unavailable")
    if args.workflow_check or (committed and smoke_workflow_check()):
        base, head = workflow_endpoints(repo, checkout, args.candidate_commit, args.workflow_check)
    else:
        base = protected_tip(repo)
        head = exact_commit(repo, args.candidate_commit, "candidate-commit-unavailable") if args.candidate_commit else checkout
    baseline = Baseline(repo, base, committed_snapshot(repo, base, protected=True), args.powershell)
    candidate = committed_snapshot(repo, head) if committed else working_tree_snapshot(args)
    if args.check:
        require(candidate.lock is not None, "candidate-lock-unavailable")

    # Only a missing destination requests generation. Existing bytes are always a candidate.
    if args.workflow_check and os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch":
        verified = validate_with_protected_code(baseline, candidate)
    else:
        verified = validate_transition(baseline, candidate, candidate.plan)
    require(resolve_commit(repo, "HEAD", "candidate-commit-unavailable") == checkout, "candidate-head-changed")
    if not args.check and candidate.lock != verified:
        require(working_tree_snapshot(args) == candidate, "candidate-working-tree-changed")
        write_candidate(args.output, verified)
    source = f"candidateCommit={head}" if committed else f"workingTreeHead={head}"
    tree = identify(repo, "rev-parse", f"{head}^{{tree}}", reason="candidate-commit-unavailable").decode("ascii").strip()
    print(f"lockSourceCommit={base} baseLockRevision={digest(baseline.snapshot.lock)} "
          f"{source} tree={tree} lockRevision={digest(verified)}")


def emit_verdict(accepted, code, stream):
    print("catalog-lock-verdict " + json.dumps({"accepted": accepted, "code": code}), file=stream)


def main():
    parser = argparse.ArgumentParser(description=__doc__, add_help=False)
    for name in ("repository", "catalog", "output"):
        parser.add_argument(name, type=Path)
    for name in ("base-lock", "source-pins"):
        parser.add_argument(f"--{name}", type=Path)
    parser.add_argument("--candidate-commit")
    parser.add_argument("--powershell", default="pwsh")
    parser.add_argument("--source-archive", action="store_true")
    for name in ("workflow-check", "explicit-output-path", "explicit-catalog", "check", "check-working-tree"):
        parser.add_argument(f"--{name}", action="store_true")
    try:
        run(parser.parse_args())
        emit_verdict(True, "ok", sys.stdout)
        return 0
    except Rejected as error:
        reason = str(error)
    except (OSError, subprocess.SubprocessError, ValueError, RuntimeError):
        reason = "bridge-io-or-format-error"
    emit_verdict(False, reason.split(":", 1)[0], sys.stderr)
    print(reason, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
