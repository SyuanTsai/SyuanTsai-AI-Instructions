# SPDX-License-Identifier: Apache-2.0
"""Verify admission records from the same protected Git tree as the Lock."""

from io import BytesIO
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


def approved(record, designated):
    return (fields(record, "authorId", "approverId", "authorityPromotion", "enforcementBinding")
            and positive(record["authorId"]) and positive(record["approverId"])
            and positive(designated) and record["approverId"] == designated
            and all(matches(DIGEST, record[key]) for key in ("authorityPromotion", "enforcementBinding")))


def read_state(raw, central):
    state = parse(raw, "invalid-admission-state")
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


def historical_snapshots(repo, source):
    # Reconstruct the three tree entries from their first-parent changes. Raw
    # diffs include the file mode, which cat-file alone cannot check.
    reason = "activation-history-unavailable"
    history = git(repo, "log", "--first-parent", "--full-history", "--reverse",
                  "--diff-merges=first-parent", "--root", "--raw", "-z",
                  "--no-abbrev", "--no-renames", "--format=%x00%H",
                  source, "--", CONTROL, LOCK, CATALOG, reason=reason)
    control, lock, catalog = (path.encode("ascii") for path in (CONTROL, LOCK, CATALOG))
    entries = dict.fromkeys((control, lock, catalog), (b"000000", b""))
    for record in history.removeprefix(b"\0").removesuffix(b"\0").split(b"\0\0"):
        if not record:
            continue
        commit, *changes = record.split(b"\0")
        require(matches(SHA, commit.decode("ascii")) and len(changes) % 2 == 0, reason)
        for header, path in zip(changes[::2], changes[1::2]):
            _, mode, _, object_id, _ = header.split()
            require(path in entries, reason)
            entries[path] = mode, object_id
        # Any of the three files can complete a previously unmatched snapshot.
        if changes and commit != source.encode("ascii") and entries[control][0] == b"100644":
            yield entries[control][1], entries[lock], entries[catalog]


def read_history_blobs(repo, object_ids):
    if not object_ids:
        return {}
    reason = "activation-history-unavailable"
    for object_id in object_ids:
        require(matches(SHA, object_id.decode("ascii")), reason)
    data = BytesIO(git(repo, "cat-file", "--batch", "--buffer", reason=reason,
                       stdin=b"".join(object_id + b"\n" for object_id in object_ids)))
    blobs = {}
    for object_id in object_ids:
        returned, kind, size = data.readline().split()
        require(returned == object_id and kind == b"blob" and size.isdigit(), reason)
        content = data.read(int(size))
        require(data.read(1) == b"\n", reason)
        blobs[object_id] = content
    require(not data.read(1), reason)
    return blobs


def verify_epoch_history(repo, source, central, epoch, lock_revision):
    # Only matching historical snapshots can establish an effective epoch.
    history = list(historical_snapshots(repo, source))
    controls = read_history_blobs(repo, dict.fromkeys(proof for proof, _, _ in history))
    proofs = {}
    for proof_id, raw in controls.items():
        try:
            proof = read_state(raw, central)["activation"]
            if activation_epoch(proof) is not None:
                proofs[proof_id] = proof
        except Rejected:
            continue

    active = dict.fromkeys(
        (proof_id, lock_id, catalog_id)
        for proof_id, (lock_mode, lock_id), (catalog_mode, catalog_id) in history
        if proof_id in proofs and lock_mode == catalog_mode == b"100644"
    )
    blobs = read_history_blobs(repo, dict.fromkeys(oid for _, lock, catalog in active
                                                  for oid in (lock, catalog)))
    # History is oldest first. Later snapshots cannot replace the first effective binding.
    revisions = {}
    for proof_id, lock_id, catalog_id in active:
        proof = proofs[proof_id]
        base_epoch = proof["epoch"]
        if base_epoch in revisions:
            continue
        raw = blobs[lock_id]
        revision = digest(raw)
        if revision != proof["lockRevision"]:
            continue
        try:
            verify_active_lock(proof, read_bridge(raw, blobs[catalog_id])["consumerCi"], revision)
        except Rejected:
            continue
        revisions[base_epoch] = revision

    # Canonical decimal strings compare numerically by length and then by digit.
    highest = max(revisions, key=lambda value: (len(value), value), default="")
    candidate = epoch or ""
    require((len(candidate), candidate) >= (len(highest), highest), "activation-epoch-rollback")
    require(epoch not in revisions or revisions[epoch] == lock_revision, "activation-lock-rewrite")


def admission(repo, attempt):
    source = attempt["lockSourceCommit"]
    consumer = attempt["consumerRepositoryId"]
    selected = attempt["selectedCentralCommit"]
    central = attempt["centralRepositoryId"]
    require(matches(SHA, source) and matches(SHA, selected)
            and positive(central) and positive(consumer), "invalid-admission-input")
    lock_bytes, commit, epoch = resolve_lock(repo, source, consumer)
    lock = parse(lock_bytes, "invalid-lock")
    lock_revision = digest(lock_bytes)
    require(commit == selected and lock_revision == attempt["lockRevision"]
            and epoch == attempt["activationEpoch"], "admission-lock-mismatch")
    state = read_state(blob(repo, source, CONTROL, "admission-state-missing"), central)
    activation = state["activation"]
    require(activation_epoch(activation) == epoch, "activation-epoch-mismatch")
    if epoch is not None:
        verify_active_lock(activation, lock["consumerCi"], lock_revision)
        require(str(consumer) in activation["mandatoryRepositories"], "activation-proof-mismatch")
    verify_epoch_history(repo, source, central, epoch, lock_revision)

    policy, security, pause, qualification = (state[key] for key in
                                               ("policy", "security", "pause", "qualification"))
    require(fields(policy, "c04", "designatedApproverId", "repositories")
            and approved(policy["c04"], policy["designatedApproverId"])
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
