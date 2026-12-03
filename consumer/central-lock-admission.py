# SPDX-License-Identifier: Apache-2.0
"""Verify admission records from the same protected Git tree as the Lock."""

import json
from pathlib import Path
import sys

# In the reader sandbox this sibling is copied from the protected central tree.
root = Path(__file__).resolve().parent
sys.path.insert(0, str(root if __name__ == "__main__" and (root / "central_lock.py").is_file()
                       else root / "bootstrap"))
from central_lock import (CATALOG, DIGEST, LOCK, PLATFORMS, REPO_ID, SHA, SLUG,
                          Rejected, blob, digest, fields, git, matches, parse,
                          read_bridge, require, resolve_lock)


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


def read_state(repo, source, central):
    state = parse(blob(repo, source, CONTROL, "admission-state-missing"), "invalid-admission-state")
    require(fields(state, "schemaVersion", "centralRepositoryId", "activation", "policy",
                   "security", "pause", "qualification")
            and type(state["schemaVersion"]) is int and state["schemaVersion"] == 1
            and positive(state["centralRepositoryId"]) and state["centralRepositoryId"] == central,
            "invalid-admission-state")
    return state


def activation_epoch(activation):
    require(fields(activation, "state", "epoch", "lockRevision", "mandatoryRepositories"),
            "invalid-activation-proof")
    epoch = activation["epoch"]
    mandatory = activation["mandatoryRepositories"]
    require(isinstance(mandatory, list) and all(matches(REPO_ID, key) for key in mandatory)
            and len(mandatory) == len(set(mandatory)), "invalid-activation-members")
    if epoch is None:
        require(activation["state"] == "never-activated" and activation["lockRevision"] is None
                and not mandatory, "activation-proof-mismatch")
    else:
        require(activation["state"] == "active" and matches(REPO_ID, epoch)
                and matches(DIGEST, activation["lockRevision"]) and bool(mandatory),
                "activation-proof-mismatch")
    return epoch


def verify_active_lock(activation, ci, lock_revision):
    rows = ci["repositories"]
    require(activation["epoch"] == ci["activationEpoch"]
            and activation["lockRevision"] == lock_revision
            and all(key in rows and rows[key]["status"] == "eligible"
                    for key in activation["mandatoryRepositories"]), "activation-proof-mismatch")


def verify_epoch_history(repo, source, central, epoch):
    # Only first parents were protected main snapshots. Check prior proof revisions
    # so an unrelated commit cannot make an already-reverted snapshot admissible.
    history = git(repo, "log", "--first-parent", "--full-history", "--diff-merges=first-parent",
                  "--diff-filter=AMT", "--no-patch", "--format=%H", source, "--", CONTROL,
                  reason="activation-history-unavailable").decode("ascii").splitlines()
    for base in history:
        if base == source:
            continue
        require(matches(SHA, base), "activation-history-unavailable")
        proof = read_state(repo, base, central)["activation"]
        base_epoch = activation_epoch(proof)
        if base_epoch is None:
            continue
        raw = blob(repo, base, LOCK, "lock-unavailable")
        catalog = blob(repo, base, CATALOG, "invalid-catalog")
        verify_active_lock(proof, read_bridge(raw, catalog)["consumerCi"], digest(raw))
        # Canonical decimal strings compare numerically by length and then by digit.
        require(epoch is not None and (len(epoch), epoch) >= (len(base_epoch), base_epoch),
                "activation-epoch-rollback")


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
    state = read_state(repo, source, central)
    activation = state["activation"]
    require(activation_epoch(activation) == epoch, "activation-epoch-mismatch")
    if epoch is not None:
        verify_active_lock(activation, lock["consumerCi"], attempt["lockRevision"])
        require(str(consumer) in activation["mandatoryRepositories"], "activation-proof-mismatch")
    verify_epoch_history(repo, source, central, epoch)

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
