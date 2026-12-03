# SPDX-License-Identifier: Apache-2.0
"""Verify admission records from the same protected Git tree as the Lock."""

import json
from pathlib import Path
import sys

# In the reader sandbox this sibling is copied from the protected central tree.
root = Path(__file__).resolve().parent
sys.path.insert(0, str(root if __name__ == "__main__" and (root / "central_lock.py").is_file()
                       else root / "bootstrap"))
from central_lock import (DIGEST, PLATFORMS, REPO_ID, SHA, SLUG, Rejected, blob,
                          digest, fields, matches, parse, require, resolve_lock)


CONTROL = "consumer/central-lock-admission.json"


def positive(value):
    return type(value) is int and value > 0


def qualified(record, tree):
    return (fields(record, "tree", "interface", "platformReceipts")
            and record["tree"] == tree and record["interface"] == "consumer-central-lock-v1"
            and fields(record["platformReceipts"], *PLATFORMS.values())
            and all(matches(DIGEST, proof) for proof in record["platformReceipts"].values()))


def approved(record):
    return (fields(record, "authorId", "approverId", "authorityPromotion", "enforcementBinding")
            and positive(record["authorId"]) and positive(record["approverId"])
            and record["authorId"] != record["approverId"]
            and all(matches(DIGEST, record[key]) for key in ("authorityPromotion", "enforcementBinding")))


def admission(repo, attempt):
    source = attempt["lockSourceCommit"]
    consumer = attempt["consumerRepositoryId"]
    selected = attempt["selectedCentralCommit"]
    central = attempt["centralRepositoryId"]
    require(matches(SHA, source) and matches(SHA, selected)
            and positive(central) and positive(consumer), "invalid-admission-input")
    lock_bytes, commit, epoch = resolve_lock(repo, source, consumer)
    lock = parse(lock_bytes, "invalid-lock")
    require(commit == selected and digest(lock_bytes) == attempt["lockRevision"]
            and epoch == attempt["activationEpoch"], "admission-lock-mismatch")
    state = parse(blob(repo, source, CONTROL, "admission-state-missing"), "invalid-admission-state")
    require(fields(state, "schemaVersion", "centralRepositoryId", "activation", "policy",
                   "security", "pause", "qualification")
            and type(state["schemaVersion"]) is int and state["schemaVersion"] == 1
            and positive(state["centralRepositoryId"]) and state["centralRepositoryId"] == central,
            "invalid-admission-state")
    activation = state["activation"]
    require(fields(activation, "state", "epoch", "lockRevision", "mandatoryRepositories")
            and activation["epoch"] == epoch, "activation-epoch-mismatch")
    mandatory = activation["mandatoryRepositories"]
    require(isinstance(mandatory, list) and all(matches(REPO_ID, key) for key in mandatory)
            and len(mandatory) == len(set(mandatory)), "invalid-activation-members")
    if epoch is None:
        require(activation["state"] == "never-activated" and activation["lockRevision"] is None
                and not mandatory, "activation-proof-mismatch")
    else:
        rows = lock["consumerCi"]["repositories"]
        require(activation["state"] == "active" and activation["lockRevision"] == attempt["lockRevision"]
                and str(consumer) in mandatory
                and all(key in rows and rows[key]["status"] == "eligible" for key in mandatory),
                "activation-proof-mismatch")

    policy, security, pause, qualification = (state[key] for key in
                                               ("policy", "security", "pause", "qualification"))
    require(fields(policy, "c04", "repositories") and approved(policy["c04"])
            and isinstance(policy["repositories"], dict), "c04-admission-missing")
    entry = policy["repositories"].get(str(consumer))
    require(fields(entry, "repository", "events", "publisherAppId") and matches(SLUG, entry["repository"])
            and entry["repository"].lower() == attempt["consumerRepository"].lower()
            and positive(entry["publisherAppId"]) and attempt["publisherAppId"] == entry["publisherAppId"]
            and isinstance(entry["events"], list) and bool(entry["events"])
            and all(event in ("pull_request", "push", "workflow_dispatch") for event in entry["events"])
            and len(set(entry["events"])) == len(entry["events"])
            and (attempt["canonicalEvent"] == "probe" or attempt["canonicalEvent"] in entry["events"]),
            "consumer-policy-denied")
    require(fields(security, "revokedCommits") and isinstance(security["revokedCommits"], list)
            and all(matches(SHA, revoked) for revoked in security["revokedCommits"])
            and selected not in security["revokedCommits"], "security-denied")
    require(fields(pause, "global", "repositories", "skills") and pause["global"] is False
            and isinstance(pause["repositories"], list)
            and all(matches(REPO_ID, key) for key in pause["repositories"])
            and str(consumer) not in pause["repositories"]
            # Skill grants are evaluated outside the CI bridge. Any such pause blocks admission.
            and pause["skills"] == [], "pause-denied")
    require(isinstance(qualification, dict) and qualified(qualification.get(selected), attempt["toolTree"]),
            "tool-qualification-missing")
    refs = {key: digest(json.dumps(state[key], sort_keys=True, separators=(",", ":")).encode("utf-8"))
            for key in ("policy", "security", "pause", "qualification", "activation")}
    return {"activationEpoch": epoch, **refs}


def main():
    if len(sys.argv) != 3:
        return 2
    try:
        attempt = parse(Path(sys.argv[1]).read_bytes(), "invalid-admission-input")
        print(json.dumps(admission(Path(sys.argv[2]), attempt), sort_keys=True))
        return 0
    except (Rejected, KeyError, OSError, TypeError, ValueError) as error:
        print(str(error) if isinstance(error, Rejected) else "invalid-admission-input", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
