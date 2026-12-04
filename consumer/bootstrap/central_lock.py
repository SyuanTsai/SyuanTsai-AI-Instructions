# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0
"""Freeze a protected central Lock and run its selected check."""

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import time
from urllib.error import URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener


LOCK = "catalog/skills-catalog-lock.json"
CATALOG = "catalog/skills-catalog.json"
TOOL = "consumer/central-lock-check.py"
ADMISSION = "consumer/central-lock-admission.py"
TOOL_INTERFACE = "consumer-central-lock-v1"
CONTEXTS = ("repository-contract", "skill-validator", "skill-tools")
CONTROL_REFS = ("policy", "security", "pause", "qualification", "activation")
READER = "consumer/bootstrap/central_lock.py"
DRIVER = "scripts/consumer/Invoke-CentralLockCheck.ps1"
TOOL_PATHS = (TOOL, ".gitattributes", "scripts", "docs/standards", "consumer/legacy-migration.json",
              "consumer/consumer-gate-interface.json", "consumer/schemas/consumer-gate-config-v1.schema.json",
              "consumer/schemas/consumer-legacy-migration-v1.schema.json", "consumer/workflows/central-lock.yml",
              READER, "LICENSE", "NOTICE")
MAIN = "refs/heads/main"
CHECKOUT = Path(__file__).resolve().parents[1]
SHA = re.compile(r"[0-9a-f]{40}")
DIGEST = re.compile(r"[0-9a-f]{64}")
REPO_ID = re.compile(r"[1-9][0-9]*")
SLUG = re.compile(r"[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+")
STABLE_ID = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?")
REPO_URL = re.compile(r"https://github\.com/[A-Za-z0-9_-]+/([A-Za-z0-9_.-]+)/?")
PROJECTIONS = {
    "user-agents": ("user", ".agents/skills"),
    "user-claude": ("user", ".claude/skills"),
    "user-copilot": ("user", ".copilot/skills"),
    "project-agents": ("project", ".agents/skills"),
    "project-claude": ("project", ".claude/skills"),
    "project-github": ("project", ".github/skills"),
}
PLATFORMS = {"Windows": "windows", "Linux": "ubuntu", "Darwin": "macos"}
PR_MERGE_RETRY_DELAYS = (20, 40)


class Rejected(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Rejected(reason)


def unique_object(pairs):
    result = {}
    seen = set()
    for key, value in pairs:
        folded = key.casefold()
        if folded in seen:
            raise ValueError("duplicate key")
        seen.add(folded)
        result[key] = value
    return result


def reject_constant(value):
    raise ValueError(value)


def parse(raw, reason):
    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object,
                           parse_constant=reject_constant)
        # An escaped unpaired surrogate is not a Unicode scalar value.
        json.dumps(value, ensure_ascii=False, allow_nan=False).encode("utf-8")
        return value
    except (ValueError, RecursionError):
        raise Rejected(reason) from None


def fields(obj, *names):
    return isinstance(obj, dict) and obj.keys() == set(names)


def matches(pattern, value):
    return isinstance(value, str) and bool(pattern.fullmatch(value))


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def write_json(path, data):
    with path.open("x", encoding="utf-8", newline="\n") as stream:
        json.dump(data, stream, sort_keys=True, indent=2)
        stream.write("\n")


def git(repo, *args, reason="git-command-failed", local=False, auth=None, stdin=None):
    env = {key: value for key, value in os.environ.items()
           if not key.upper().startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
               GIT_TERMINAL_PROMPT="0", GIT_NO_REPLACE_OBJECTS="1")
    if auth:
        url, token = auth
        encoded = base64.b64encode(f"x-access-token:{token}".encode()).decode("ascii")
        env.update(GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0=f"http.{url}.extraHeader",
                   GIT_CONFIG_VALUE_0=f"Authorization: Basic {encoded}")
    protocol = "file" if local else "https"
    command = ["git", "-c", "protocol.allow=never", "-c", f"protocol.{protocol}.allow=always",
               "-c", "http.followRedirects=false", "-c", "core.hooksPath=.git/no-hooks",
               "-c", "core.protectNTFS=true", "-c", "core.protectHFS=true",
               "-C", str(repo), *args]
    result = subprocess.run(command, env=env, input=stdin, capture_output=True, timeout=180)
    require(result.returncode == 0, reason)
    return result.stdout


def revision(repo, ref, reason):
    commit = git(repo, "rev-parse", "--verify", f"{ref}^{{commit}}", reason=reason)
    commit = commit.decode("ascii").strip()
    require(matches(SHA, commit), reason)
    return commit


def blob(repo, commit, path, reason):
    entry = git(repo, "ls-tree", "-z", commit, "--", path, reason=reason)
    match = re.fullmatch(rb"100644 blob ([0-9a-f]{40})\t" + re.escape(path.encode()) + rb"\x00",
                         entry)
    require(match, reason)
    return git(repo, "cat-file", "blob", match[1].decode("ascii"), reason=reason)


def unique_index(entries, fields_expected, reason):
    require(isinstance(entries, list), reason)
    result = {}
    for row in entries:
        require(fields(row, *fields_expected) and matches(STABLE_ID, row["id"])
                and row["id"] not in result, reason)
        result[row["id"]] = row
    return result


def nonblank(value):
    return isinstance(value, str) and bool(value.strip())


def stable_ids(values):
    return (isinstance(values, list) and all(matches(STABLE_ID, value) for value in values)
            and len(set(values)) == len(values))


def validate_compatibility(compatibility, reason):
    require(fields(compatibility, "platforms", "shells", "requiredCapabilities", "anyOfCapabilities"),
            reason)
    platforms, shells = compatibility["platforms"], compatibility["shells"]
    require(isinstance(platforms, list) and platforms
            and all(value in ("any", "linux", "macos", "windows") for value in platforms)
            and len(set(platforms)) == len(platforms)
            and isinstance(shells, list) and all(nonblank(value) for value in shells)
            and len({value.lower() for value in shells}) == len(shells), reason)
    required = compatibility["requiredCapabilities"]
    alternatives = compatibility["anyOfCapabilities"]
    require(isinstance(required, list) and isinstance(alternatives, list)
            and all(isinstance(group, list) and group for group in alternatives), reason)
    for group in (required, *alternatives):
        for capability in group:
            require(fields(capability, "kind", "id", "state")
                    and capability["kind"] in ("command", "connector", "environment")
                    and matches(STABLE_ID, capability["id"])
                    and capability["state"] in ("available", "authenticated", "configured"), reason)


def validate_dependencies(skill, skills, reason):
    dependencies = skill["dependencies"]
    require(isinstance(dependencies, list), reason)
    compatibility = skill["compatibility"]
    alternatives = [[item["id"] for item in group] for group in compatibility["anyOfCapabilities"]]
    capabilities = [item["id"] for item in compatibility["requiredCapabilities"]]
    capabilities.extend(item for group in alternatives for item in group)
    for dependency in dependencies:
        require(isinstance(dependency, dict)
                and matches(STABLE_ID, dependency.get("skillId"))
                and dependency["skillId"] in skills and dependency["skillId"] != skill["id"], reason)
        kind = dependency.get("type")
        if kind == "conditional":
            require(fields(dependency, "skillId", "type", "condition", "fallback"), reason)
            condition, fallback = dependency["condition"], dependency["fallback"]
            require(fields(condition, "capability", "operator")
                    and condition["operator"] in ("available", "missing", "missing-or-invalid", "unavailable")
                    and fields(fallback, "capability", "description")
                    and nonblank(fallback["description"]), reason)
            first, second = condition["capability"], fallback["capability"]
            require(matches(STABLE_ID, first) and matches(STABLE_ID, second) and first != second
                    and capabilities.count(first) == capabilities.count(second) == 1
                    and sum(first in group and second in group for group in alternatives) == 1, reason)
        else:
            require(fields(dependency, "skillId", "type") and kind in ("hard", "recommended"), reason)


def validate_lifecycles(skills, reason):
    for skill in skills.values():
        life = skill["lifecycle"]
        require((fields(life, "status", "aliases") or fields(life, "status", "aliases", "replacementId"))
                and life["status"] in ("active", "deprecated", "removed")
                and stable_ids(life["aliases"]), reason)
    used_aliases = set()
    for key, skill in skills.items():
        life = skill["lifecycle"]
        if "replacementId" in life:
            replacement = life["replacementId"]
            require(life["status"] != "active" and matches(STABLE_ID, replacement)
                    and replacement in skills, reason)
            target = skills[replacement]["lifecycle"]
            require(target["status"] != "removed" and key in target["aliases"], reason)
        for alias in life["aliases"]:
            require(alias in skills and alias not in used_aliases, reason)
            used_aliases.add(alias)
            tombstone = skills[alias]["lifecycle"]
            require(tombstone["status"] == "removed" and tombstone.get("replacementId") == key, reason)


def github_repository_url(value):
    match = REPO_URL.fullmatch(value) if isinstance(value, str) else None
    # System.Uri resolves dot segments; the central validator then strips a trailing .git.
    return match is not None and match[1].lower() not in (".", "..", ".git")


def validate_catalog(doc, catalog):
    reason = "invalid-catalog-binding"
    require(fields(catalog, "schemaVersion", "catalogId", "sources", "profiles", "skills", "projections")
            and type(catalog["schemaVersion"]) is int and catalog["schemaVersion"] == 3
            and matches(STABLE_ID, doc["catalogId"]) and catalog["catalogId"] == doc["catalogId"],
            reason)
    profiles = unique_index(catalog["profiles"], ("id", "description", "default", "includes", "excludes"), reason)
    require(profiles, reason)
    sources = unique_index(catalog["sources"], ("id", "repository"), reason)
    source_fields = ("id", "repository", "requestedRef", "requestedRefType", "resolvedCommit",
                     "resolvedVersion", "archiveSha256")
    lock_sources = unique_index(doc["sources"], source_fields, reason)
    require(sources and lock_sources.keys() == sources.keys(), reason)
    for key, row in lock_sources.items():
        require(row["repository"] == sources[key]["repository"]
                and github_repository_url(row["repository"])
                and row["requestedRefType"] in ("branch", "tag", "commit")
                and all(nonblank(row[field]) for field in ("requestedRef", "resolvedVersion"))
                and matches(SHA, row["resolvedCommit"]) and matches(DIGEST, row["archiveSha256"]), reason)
    skill_fields = ("id", "group", "source", "profiles", "compatibility", "dependencies", "lifecycle")
    skills = unique_index(catalog["skills"], skill_fields, reason)
    lock_skills = unique_index(doc["skills"], ("id", "sourceId", "sourcePath", "contentSha256"), reason)
    require(skills, reason)
    validate_lifecycles(skills, reason)
    memberships = {key: set() for key in skills}
    for profile_id, row in profiles.items():
        require(nonblank(row["description"]) and type(row["default"]) is bool
                and stable_ids(row["includes"]) and stable_ids(row["excludes"]), reason)
        require(not set(row["includes"]).intersection(row["excludes"])
                and all(key in skills for key in row["includes"] + row["excludes"]), reason)
        for key in row["includes"]:
            require(skills[key]["lifecycle"]["status"] != "removed", reason)
            memberships[key].add(profile_id)

    active = set()
    for key, skill in skills.items():
        require(matches(STABLE_ID, skill["group"]) and stable_ids(skill["profiles"])
                and set(skill["profiles"]) == memberships[key], reason)
        validate_compatibility(skill["compatibility"], reason)
        validate_dependencies(skill, skills, reason)
        source = skill["source"]
        require(fields(source, "sourceId", "sourcePath")
                and matches(STABLE_ID, source["sourceId"]) and source["sourceId"] in sources
                and source["sourcePath"] == f"skills/{key}", reason)
        if skill["lifecycle"]["status"] == "removed":
            continue
        active.add(key)
        row = lock_skills.get(key)
        require(row is not None and row["sourcePath"] == source["sourcePath"]
                and row["sourceId"] == source["sourceId"]
                and matches(DIGEST, row["contentSha256"]), reason)
    require(lock_skills.keys() == active, reason)

    projections = unique_index(catalog["projections"], ("id", "scope", "root"), reason)
    canonical = []
    for key in sorted(projections):
        row = projections[key]
        require(key in PROJECTIONS and PROJECTIONS[key] == (row["scope"], row["root"]), reason)
        canonical.append(f"{key}\t{row['scope']}\t{row['root']}\n")
    encoded = "".join(canonical).encode("utf-8")
    require("user-agents" in projections and digest(encoded) == doc["projectionContractSha256"], reason)


def read_bridge(lock_bytes, catalog_bytes):
    doc = parse(lock_bytes, "invalid-lock")
    require(fields(doc, "schemaVersion", "catalogSchemaVersion", "catalogId", "catalogSha256",
                   "projectionContractSha256", "sources", "skills", "consumerCi")
            and type(doc["schemaVersion"]) is int and doc["schemaVersion"] == 4
            and type(doc["catalogSchemaVersion"]) is int and doc["catalogSchemaVersion"] == 3
            and matches(DIGEST, doc["catalogSha256"])
            and matches(DIGEST, doc["projectionContractSha256"]), "invalid-lock")
    ci = doc["consumerCi"]
    require(fields(ci, "activationEpoch", "repositories")
            and (ci["activationEpoch"] is None or matches(REPO_ID, ci["activationEpoch"]))
            and isinstance(ci["repositories"], dict), "invalid-lock")
    for key, row in ci["repositories"].items():
        require(matches(REPO_ID, key) and fields(row, "centralCommit", "status")
                and matches(SHA, row["centralCommit"])
                and row["status"] in ("eligible", "quarantined"), "invalid-lock")
    require(digest(catalog_bytes) == doc["catalogSha256"], "invalid-catalog")
    validate_catalog(doc, parse(catalog_bytes, "invalid-catalog"))
    return doc


def resolve_lock(repo, source, consumer_id):
    raw = blob(repo, source, LOCK, "lock-unavailable")
    catalog = blob(repo, source, CATALOG, "invalid-catalog")
    ci = read_bridge(raw, catalog)["consumerCi"]
    selected = ci["repositories"].get(str(consumer_id))
    require(selected is not None, "missing-row")
    require(selected["status"] == "eligible", "quarantined")
    return raw, selected["centralCommit"], ci["activationEpoch"]


def pack_authority(repo, commit, tree):
    # Preserve the selected commit and its tree/index while transferring only approved blobs.
    objects = {commit.encode("ascii"), tree.encode("ascii")}
    for entry in git(repo, "ls-tree", "-rtz", commit).split(b"\0")[:-1]:
        mode, _, oid = entry.split(b"\t", 1)[0].split()
        if mode == b"040000":
            objects.add(oid)
    for entry in git(repo, "ls-tree", "-rz", commit, "--", *TOOL_PATHS).split(b"\0")[:-1]:
        mode, _, oid = entry.split(b"\t", 1)[0].split()
        require(mode in (b"100644", b"100755"), "invalid-authority-path")
        objects.add(oid)
    return git(repo, "pack-objects", "--stdout", "--no-reuse-object", "--window=0", "--threads=1",
               stdin=b"\n".join(sorted(objects)) + b"\n", reason="tool-archive-unavailable")


def prepare(central, output, binding, *, auth=None, expected_source=None, expected_receipt=None,
            probe=False):
    output.mkdir(parents=True, exist_ok=False)
    try:
        with tempfile.TemporaryDirectory(prefix="central-lock-", dir=output.resolve()) as temp:
            repo = Path(temp)
            git(repo, "init", "--quiet", "--template=")
            git(repo, "fetch", "--quiet", "--no-tags", "--no-recurse-submodules",
                str(central), f"{MAIN}:refs/central/main", reason="central-fetch-failed",
                local=auth is None, auth=auth)
            source = revision(repo, "refs/central/main", "main-unavailable")
            binding = {**binding, "lockSourceCommit": source}
            require(expected_source is None or source == expected_source, "main-changed")
            raw, selected, epoch = resolve_lock(repo, source, binding["consumerRepositoryId"])
            binding.update(lockRevision=digest(raw), lockSchemaVersion=4, activationEpoch=epoch,
                           selectedCentralCommit=selected)
            require(revision(repo, selected, "tool-commit-unavailable") == selected,
                    "tool-commit-unavailable")
            git(repo, "merge-base", "--is-ancestor", selected, source, reason="tool-not-ancestor")
            tree = git(repo, "rev-parse", f"{selected}^{{tree}}").decode().strip()
            require(matches(SHA, tree), "invalid-tool-tree")
            tool = blob(repo, selected, TOOL, "tool-entrypoint-unavailable")
            blob(repo, selected, DRIVER, "tool-driver-unavailable")
            archive = pack_authority(repo, selected, tree)
            admission = blob(repo, source, ADMISSION, "admission-entrypoint-unavailable")
            library = blob(repo, source, READER, "admission-reader-unavailable")
            receipt = {**binding, "toolTree": tree, "toolInterface": TOOL_INTERFACE, "toolPaths": list(TOOL_PATHS),
                       "toolSha256": digest(tool), "toolArchiveSha256": digest(archive),
                       "admissionSha256": digest(admission), "admissionReaderSha256": digest(library),
                       "centralCommit": None}
            receipt["controls"] = authorize(admission, library, receipt, repo, output.resolve())
            require(expected_receipt is None or receipt == expected_receipt, "admission-evidence-changed")
        if not probe and expected_receipt is None:
            (output / "check.py").write_bytes(tool)
            (output / "authority.pack").write_bytes(archive)
            (output / "lock.json").write_bytes(raw)
        write_json(output / "prepare.json", receipt)
        return digest((output / "prepare.json").read_bytes())
    except Rejected as error:
        write_json(output / "failure.json", {**binding, "centralCommit": None, "reason": str(error)})
        raise


def verify_bundle(bundle, expected_digest, binding):
    receipt_bytes = (bundle / "prepare.json").read_bytes()
    require(digest(receipt_bytes) == expected_digest, "prepare-digest-mismatch")
    receipt = parse(receipt_bytes, "invalid-receipt")
    require(isinstance(receipt, dict) and all(key in receipt and type(receipt[key]) is type(value) and receipt[key] == value
                                             for key, value in binding.items()),
            "attempt-mismatch")
    require(digest((bundle / "lock.json").read_bytes()) == receipt["lockRevision"],
            "lock-digest-mismatch")
    return receipt


def run_entrypoint(script, receipt, directory, args, *, reason, timeout, library=None, use_runner_cache=False):
    # Keep credentials, workflow output paths, Git overrides and candidate configuration out.
    env = {key: value for key, value in os.environ.items() if key.upper() in
           ("PATH", "SYSTEMROOT", "WINDIR", "COMSPEC", "PATHEXT", "LANG", "LC_ALL",
            "PROGRAMFILES", "PROGRAMFILES(X86)", "PROGRAMDATA", "SYSTEMDRIVE")}
    if use_runner_cache and os.environ.get("RUNNER_TEMP"):
        env["RUNNER_TEMP"] = os.environ["RUNNER_TEMP"]
    with tempfile.TemporaryDirectory(prefix="entrypoint-", dir=directory) as temp:
        root = Path(temp)
        env.update(HOME=temp, USERPROFILE=temp, TMPDIR=temp, TMP=temp, TEMP=temp,
                   GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                   GIT_TERMINAL_PROMPT="0", GIT_NO_REPLACE_OBJECTS="1")
        if library is not None:
            (root / "central_lock.py").write_bytes(library)
        (root / "entry.py").write_bytes(script)
        write_json(root / "input.json", receipt)
        result = subprocess.run([sys.executable, "-I", str(root / "entry.py"),
                                 str(root / "input.json"), *map(str, args)],
                                cwd=root, env=env, capture_output=True, timeout=timeout)
    require(result.returncode == 0 and len(result.stdout) <= 16384, reason)
    return parse(result.stdout, reason)


def authorize(script, library, receipt, central_git, directory):
    refs = run_entrypoint(script, receipt, directory, (central_git,), library=library,
                          reason="admission-denied", timeout=60)
    require(fields(refs, "activationEpoch", *CONTROL_REFS)
            and refs["activationEpoch"] == receipt["activationEpoch"]
            and all(matches(DIGEST, refs[name]) for name in CONTROL_REFS), "invalid-control-evidence")
    return refs


def verify_candidate(receipt, base, candidate):
    require(base.resolve() != candidate.resolve(), "candidate-tuple-mismatch")
    require(revision(base, "HEAD", "consumer-checkout-invalid") == receipt["baseCommit"]
            and revision(candidate, "HEAD", "candidate-checkout-invalid") == receipt["candidateCommit"],
            "candidate-tuple-mismatch")
    for repo in (base, candidate):
        require(not git(repo, "status", "--porcelain=v1", "--untracked-files=all", "--ignored"),
                "dirty-consumer-checkout")
    if receipt["event"] == "pull_request_target":
        parents = git(candidate, "show", "-s", "--format=%P", "HEAD").decode("ascii").split()
        require(parents == [receipt["baseCommit"], receipt["headCommit"]], "candidate-tuple-mismatch")


def execute(bundle, expected_digest, binding, output, runner, base, candidate):
    receipt = verify_bundle(bundle, expected_digest, binding)
    tool = (bundle / "check.py").read_bytes()
    require(digest(tool) == receipt["toolSha256"], "tool-digest-mismatch")
    require(receipt["toolInterface"] == TOOL_INTERFACE, "incompatible-tool-interface")
    require(PLATFORMS.get(platform.system()) == runner, "unexpected-platform")
    verify_candidate(receipt, base, candidate)
    require(not output.exists(), "leg-receipt-already-exists")
    archive = bundle / "authority.pack"
    require(digest(archive.read_bytes()) == receipt["toolArchiveSha256"], "tool-archive-digest-mismatch")
    output.parent.mkdir(parents=True, exist_ok=True)
    require(not any(output.resolve().is_relative_to(path.resolve()) for path in (base, candidate)),
            "unsafe-receipt-location")
    leg = {**receipt, "centralCommit": receipt["selectedCentralCommit"],
           "prepareSha256": expected_digest, "platform": runner}
    result = run_entrypoint(tool, leg, output.parent.resolve(),
                            (base.resolve(), candidate.resolve(), archive.resolve(), output.parent.resolve()),
                            reason="tool-check-failed", timeout=8100, use_runner_cache=True)
    require(fields(result, "interface", "centralCommit", "checks")
            and result["interface"] == receipt["toolInterface"]
            and result["centralCommit"] == leg["centralCommit"]
            and result["checks"] == dict.fromkeys(CONTEXTS, "success"), "invalid-tool-output")
    leg["checks"] = result["checks"]
    write_json(output, leg)
    return leg


def aggregate(bundle, expected_digest, binding, legs, output):
    receipt = verify_bundle(bundle, expected_digest, binding)
    for runner in PLATFORMS.values():
        name = f"receipt-{runner}-attempt-{binding['attempt']}"
        leg = parse((legs / name / "receipt.json").read_bytes(), "invalid-leg")
        expected = {**receipt, "centralCommit": receipt["selectedCentralCommit"],
                    "prepareSha256": expected_digest, "platform": runner,
                    "checks": dict.fromkeys(CONTEXTS, "success")}
        require(fields(leg, *expected)
                and all(type(leg[key]) is type(value) and leg[key] == value
                        for key, value in expected.items()), "invalid-leg")
    summary = {**receipt, "centralCommit": receipt["selectedCentralCommit"],
               "prepareSha256": expected_digest, "platforms": list(PLATFORMS.values()),
               "conclusion": "success"}
    write_json(output, summary)
    return summary


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, msg, headers, newurl):
        return None


def github(path, token):
    request = Request(f"https://api.github.com/{path}",
                      headers={"Authorization": f"Bearer {token}",
                               "Accept": "application/vnd.github+json",
                               "User-Agent": "central-lock-reader"})
    try:
        with build_opener(NoRedirect()).open(request, timeout=30) as response:
            return parse(response.read(), "github-response-invalid")
    except (URLError, TimeoutError):
        raise Rejected("github-read-failed") from None


def attempt_binding():
    return {"consumerCommit": os.environ["GITHUB_SHA"], "event": os.environ["GITHUB_EVENT_NAME"],
            "workflowCommit": os.environ["GITHUB_WORKFLOW_SHA"],
            "runId": os.environ["GITHUB_RUN_ID"], "attempt": os.environ["GITHUB_RUN_ATTEMPT"]}


def read_binding(path):
    config = parse(path.read_bytes(), "invalid-binding")
    require(fields(config, "centralRepository", "centralRepositoryId", "consumerRepositoryId")
            and matches(SLUG, config["centralRepository"])
            and all(type(config[key]) is int and config[key] > 0
                    for key in ("centralRepositoryId", "consumerRepositoryId")), "invalid-binding")
    return config


def head_repository_id(pr):
    head = pr.get("head") if isinstance(pr, dict) else None
    head_repo = head.get("repo") if isinstance(head, dict) else None
    return head_repo.get("id") if isinstance(head_repo, dict) else None


def pull_tuple(pr, consumer_id, *, allow_pending_merge=False):
    base, head = pr["base"], pr["head"]
    merge = pr["merge_commit_sha"]
    head_id = head_repository_id(pr)
    require(pr["state"] == "open" and base["ref"] == "main"
            and type(base["repo"]["id"]) is int
            and base["repo"]["id"] == consumer_id
            and type(head_id) is int and head_id > 0
            and matches(SHA, base["sha"]) and matches(SHA, head["sha"])
            and (matches(SHA, merge) or (allow_pending_merge and merge is None)),
            "invalid-pull-request")
    require(head_id == consumer_id, "stale-pull-request")
    return {"baseCommit": base["sha"], "headCommit": head["sha"], "headRepositoryId": head_id,
            "candidateCommit": merge}


def read_pull_tuple(consumer, token, consumer_id, payload, base_commit, retry_delays):
    number = payload["number"]
    require(type(number) is int and number > 0, "invalid-pull-request")
    event_pr = payload["pull_request"]
    head_id = head_repository_id(event_pr)
    require(event_pr["base"]["ref"] == "main" and type(event_pr["base"]["repo"]["id"]) is int
            and event_pr["base"]["repo"]["id"] == consumer_id
            and event_pr["base"]["sha"] == base_commit
            and type(head_id) is int and head_id > 0 and head_id == consumer_id
            and matches(SHA, event_pr["head"]["sha"]), "stale-pull-request")
    path = f"repos/{consumer}/pulls/{number}"
    require(len(retry_delays) <= 2, "invalid-retry-count")
    for delay in (*retry_delays, None):
        pr = github(path, token)
        current = pull_tuple(pr, consumer_id, allow_pending_merge=delay is not None)
        require(type(pr["number"]) is int and pr["number"] == number and current["baseCommit"] == base_commit
                and current["headCommit"] == event_pr["head"]["sha"]
                and current["headRepositoryId"] == head_id, "stale-pull-request")
        if current["candidateCommit"] is not None:
            return {"pullRequest": number, **current}
        time.sleep(delay)


def prepare_github(output, expected_receipt=None):
    binding = attempt_binding()
    event = binding["event"]
    require(os.environ["GITHUB_REF"] == MAIN and event in ("workflow_dispatch", "push", "pull_request_target")
            and os.environ["GITHUB_WORKFLOW_REF"]
                == f"{os.environ['GITHUB_REPOSITORY']}/.github/workflows/central-lock.yml@{MAIN}"
            and binding["workflowCommit"] == binding["consumerCommit"]
            and revision(CHECKOUT, "HEAD", "consumer-checkout-invalid") == binding["consumerCommit"],
            "untrusted-workflow-context")
    config = read_binding(CHECKOUT / "config/central-lock-binding.json")
    app = os.environ["CENTRAL_LOCK_PUBLISHER_APP_ID"]
    require(matches(REPO_ID, app), "invalid-publisher-binding")
    consumer = os.environ["GITHUB_REPOSITORY"]
    require(matches(SLUG, consumer), "consumer-identity-mismatch")
    consumer_id = config["consumerRepositoryId"]
    if event == "pull_request_target":
        payload = parse(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes(), "invalid-event")
        pr = payload["pull_request"]
        head_id = head_repository_id(pr)
        base_id = pr["base"]["repo"]["id"]
        require(type(head_id) is int and head_id == consumer_id
                and type(base_id) is int and base_id == consumer_id, "fork-pull-request")
        require(os.environ.get("CENTRAL_LOCK_EVENT_REPOSITORY_ID") == str(consumer_id),
                "consumer-identity-mismatch")
    consumer_token = os.environ["CENTRAL_LOCK_CONSUMER_TOKEN"]
    consumer_meta = github(f"repos/{consumer}", consumer_token)
    require(type(consumer_meta["id"]) is int and consumer_meta["id"] == consumer_id
            and os.environ["CENTRAL_LOCK_EVENT_REPOSITORY_ID"] == str(consumer_id)
            and consumer_meta["default_branch"] == "main", "consumer-identity-mismatch")
    consumer_branch = github(f"repos/{consumer}/branches/main", consumer_token)
    require(consumer_branch["protected"] is True
            and consumer_branch["commit"]["sha"] == binding["consumerCommit"], "consumer-main-mismatch")
    if event == "pull_request_target":
        delays = PR_MERGE_RETRY_DELAYS if expected_receipt is None else ()
        binding.update(read_pull_tuple(consumer, consumer_token, consumer_id, payload,
                                       binding["consumerCommit"], delays),
                       canonicalEvent="pull_request")
    else:
        base = binding["consumerCommit"]
        if event == "push":
            payload = parse(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes(), "invalid-event")
            require(matches(SHA, payload["before"]) and payload["before"] != "0" * 40
                    and payload["after"] == binding["consumerCommit"], "invalid-push")
            base = payload["before"]
        binding.update(baseCommit=base, headCommit=binding["consumerCommit"],
                       candidateCommit=binding["consumerCommit"], canonicalEvent=event)
    binding.update(consumerRepository=consumer, consumerRepositoryId=consumer_id, publisherAppId=int(app))
    return prepare_protected_central(config["centralRepository"], config["centralRepositoryId"],
                                     output, binding, expected_receipt=expected_receipt)


def prepare_protected_central(central, central_id, output, binding, *, expected_receipt=None,
                              expected_source=None, probe=False):
    token = os.environ["CENTRAL_LOCK_READ_TOKEN"]
    central_meta = github(f"repos/{central}", token)
    require(type(central_meta["id"]) is int and central_meta["id"] == central_id
            and central_meta["default_branch"] == "main", "central-identity-mismatch")
    branch = github(f"repos/{central}/branches/main", token)
    source = branch["commit"]["sha"]
    require(branch["protected"] is True and matches(SHA, source), "central-main-unprotected")
    require(expected_source is None or expected_source == source, "central-main-changed")
    if expected_receipt is not None:
        # Until cross-revision equivalence is qualified, require the same protected snapshot.
        require(source == expected_receipt["lockSourceCommit"], "admission-source-changed")
    url = f"https://github.com/{central}.git"
    binding = {**binding, "centralRepositoryId": central_id, "centralOrigin": url}
    return prepare(url, output, binding, auth=(url, token), expected_source=source,
                   expected_receipt=expected_receipt, probe=probe)


def probe_github(config_path, consumer, source, publisher, output):
    config = read_binding(config_path)
    require(matches(SLUG, consumer) and matches(SHA, source) and matches(REPO_ID, publisher),
            "invalid-probe-arguments")
    token = os.environ["CENTRAL_LOCK_CONSUMER_TOKEN"]
    meta = github(f"repos/{consumer}", token)
    branch = github(f"repos/{consumer}/branches/main", token)
    require(type(meta["id"]) is int and meta["id"] == config["consumerRepositoryId"]
            and meta["default_branch"] == "main" and branch["protected"] is True
            and matches(SHA, branch["commit"]["sha"]), "consumer-identity-mismatch")
    binding = {"consumerRepository": consumer, "consumerRepositoryId": meta["id"],
               "baseCommit": branch["commit"]["sha"], "publisherAppId": int(publisher),
               "canonicalEvent": "probe"}
    return prepare_protected_central(config["centralRepository"], config["centralRepositoryId"],
                                     output, binding, expected_source=source, probe=True)


def write_outputs(**values):
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        for name, value in values.items():
            file.write(f"{name}={value}\n")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    prep = commands.add_parser("prepare")
    prep.add_argument("output", type=Path)
    probe = commands.add_parser("probe")
    probe.add_argument("output", type=Path)
    probe.add_argument("--binding", type=Path, required=True)
    probe.add_argument("--consumer", required=True)
    probe.add_argument("--central-revision", required=True)
    probe.add_argument("--publisher-app-id", required=True)
    for name in ("execute", "aggregate", "reauthorize"):
        command = commands.add_parser(name)
        command.add_argument("bundle", type=Path)
        command.add_argument("output", type=Path)
        command.add_argument("--digest", required=True)
        if name == "execute":
            command.add_argument("--platform", choices=tuple(PLATFORMS.values()), required=True)
            command.add_argument("--base", type=Path, required=True)
            command.add_argument("--candidate", type=Path, required=True)
        elif name == "aggregate":
            command.add_argument("--legs", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "probe":
            sha = probe_github(args.binding, args.consumer, args.central_revision,
                               args.publisher_app_id, args.output)
            print(f"admissionSha256={sha}")
            return
        if args.command == "prepare":
            sha = prepare_github(args.output)
            receipt = parse((args.output / "prepare.json").read_bytes(), "invalid-receipt")
            write_outputs(receipt_sha256=sha, base_sha=receipt["baseCommit"],
                          candidate_sha=receipt["candidateCommit"])
            print(f"prepareSha256={sha}")
            return
        binding = attempt_binding()
        if args.command == "execute":
            receipt = execute(args.bundle, args.digest, binding, args.output, args.platform,
                              args.base, args.candidate)
        elif args.command == "aggregate":
            receipt = aggregate(args.bundle, args.digest, binding, args.legs, args.output)
        else:
            receipt = verify_bundle(args.bundle, args.digest, binding)
            prepare_github(args.output, expected_receipt=receipt)
            write_outputs(base_sha=receipt["baseCommit"], head_sha=receipt["headCommit"],
                          merge_sha=receipt["candidateCommit"], lock_source=receipt["lockSourceCommit"],
                          lock_revision=receipt["lockRevision"], central_commit=receipt["selectedCentralCommit"],
                          epoch=receipt["activationEpoch"] or "null", receipt_sha256=args.digest)
        print(f"lockSourceCommit={receipt['lockSourceCommit']} lockRevision={receipt['lockRevision']}")
    except (Rejected, KeyError, OSError, TypeError, ValueError, subprocess.TimeoutExpired) as error:
        reason = str(error) if isinstance(error, Rejected) else "missing-or-unavailable-evidence"
        if args.command == "prepare" and not (args.output / "failure.json").exists():
            args.output.mkdir(parents=True, exist_ok=True)
            write_json(args.output / "failure.json", {"centralCommit": None, "reason": reason})
        print(f"REJECT {reason}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
