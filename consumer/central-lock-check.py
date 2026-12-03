# SPDX-License-Identifier: Apache-2.0
"""Execute the selected authority's repository, validator and tools checks."""

import hashlib
import json
import os
from pathlib import Path, PurePosixPath, PureWindowsPath
import platform
import re
import subprocess
import sys
import tempfile


INTERFACE = "consumer-central-lock-v1"
CHECKS = ("repository-contract", "skill-validator", "skill-tools")
PLATFORMS = {"Windows": "windows", "Linux": "ubuntu", "Darwin": "macos"}
WINDOWS_DEVICE = re.compile(r"(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9¹²³])", re.I)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def local_git(root, *args, stdin=None):
    env = {key: value for key, value in os.environ.items() if not key.upper().startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_NO_REPLACE_OBJECTS="1")
    return subprocess.run(
        ["git", "-C", str(root), "-c", "protocol.allow=never", "-c", "core.hooksPath=.git/no-hooks",
         "-c", "core.protectNTFS=true", "-c", "core.protectHFS=true", *args],
        env=env, input=stdin, capture_output=True, check=True, timeout=180,
    ).stdout


def validate_paths(entries):
    seen = {}
    for entry in entries:
        meta, name = entry.split(b"\t", 1)
        mode = meta.split(b" ", 1)[0]
        filename = name.decode("utf-8")
        path = PurePosixPath(filename)
        windows = PureWindowsPath(filename)
        if (mode not in (b"100644", b"100755") or path.is_absolute() or windows.drive or "\\" in filename
                or any(part in (".", "..") for part in filename.split("/"))
                or any(part.rstrip(". ") != part or ":" in part or WINDOWS_DEVICE.fullmatch(part.split(".", 1)[0])
                       for part in path.parts)):
            raise ValueError("invalid selected worktree path")
        for part in (path, *path.parents):
            spelling = part.as_posix()
            if seen.setdefault(spelling.casefold(), spelling) != spelling:
                raise ValueError("case-fold collision in selected worktree paths")
        yield name


def materialize_authority(archive, receipt, root):
    packed = archive.read_bytes()
    if hashlib.sha256(packed).hexdigest() != receipt["toolArchiveSha256"]:
        raise ValueError("selected archive digest changed")
    selected = receipt["centralCommit"]
    origin = receipt["centralOrigin"]
    if not re.fullmatch(r"https://github\.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\.git", origin):
        raise ValueError("invalid central origin")

    root.mkdir()
    local_git(root, "init", "--quiet", "--template=", "--object-format=sha1")
    local_git(root, "config", "--local", "core.autocrlf", "false")
    local_git(root, "config", "--local", "remote.origin.url", origin)
    local_git(root, "index-pack", "--stdin", stdin=packed)
    # The transfer contains one commit, so deliberately stop traversal at its parents.
    (root / ".git/shallow").write_bytes(selected.encode("ascii") + b"\n")
    local_git(root, "update-ref", "--no-deref", "HEAD", selected)
    head = local_git(root, "rev-parse", "--verify", "HEAD^{commit}").decode("ascii").strip()
    tree = local_git(root, "rev-parse", "--verify", "HEAD^{tree}").decode("ascii").strip()
    if head != selected or tree != receipt["toolTree"]:
        raise ValueError("selected commit or tree changed")

    # Keep the full index for Git identity checks and populate only the approved paths.
    approved = local_git(root, "ls-tree", "-rz", selected, "--", *receipt["toolPaths"])
    included = set(validate_paths(approved.split(b"\0")[:-1]))
    local_git(root, "read-tree", selected)
    all_paths = set(local_git(root, "ls-files", "-z").split(b"\0")[:-1])
    excluded = all_paths - included
    if excluded:
        local_git(root, "update-index", "--skip-worktree", "-z", "--stdin",
                  stdin=b"\0".join(sorted(excluded)) + b"\0")
    local_git(root, "checkout-index", "-z", "--stdin", stdin=b"\0".join(sorted(included)) + b"\0")
    if local_git(root, "status", "--porcelain=v1", "--untracked-files=all"):
        raise ValueError("selected worktree differs from its commit")
    if (root / "consumer/central-lock-check.py").read_bytes() != Path(__file__).read_bytes():
        raise ValueError("selected entrypoint bytes changed")


def execute(receipt_path, base, candidate, archive, work_parent):
    receipt = json.loads(receipt_path.read_bytes())
    selected = receipt["centralCommit"]
    runner = PLATFORMS.get(platform.system())
    if (receipt["toolInterface"] != INTERFACE or receipt["selectedCentralCommit"] != selected
            or not isinstance(selected, str) or not re.fullmatch(r"[a-f0-9]{40}", selected)
            or runner is None or receipt["platform"] != runner):
        raise ValueError("invalid frozen attempt")
    if sha256(Path(__file__)) != receipt["toolSha256"]:
        raise ValueError("selected tool digest changed")
    if base == candidate or any(work_parent.is_relative_to(path) for path in (base, candidate)):
        raise ValueError("validation requires separate base, candidate and work roots")

    with tempfile.TemporaryDirectory(prefix="selected-", dir=work_parent) as temporary:
        root = Path(temporary)
        authority = root / "authority"
        materialize_authority(archive, receipt, authority)
        command = [
            "pwsh", "-NoProfile", "-NonInteractive", "-File",
            str(authority / "scripts/consumer/Invoke-CentralLockCheck.ps1"),
            "-AttemptPath", str(receipt_path), "-BaseRoot", str(base), "-CandidateRoot", str(candidate),
            "-WorkRoot", str(root / "gate"),
        ]
        subprocess.run(command, cwd=root, stdout=sys.stderr, timeout=7920, check=True)
    return {"interface": INTERFACE, "centralCommit": selected, "checks": dict.fromkeys(CHECKS, "success")}


def main():
    if len(sys.argv) != 6:
        return 2
    try:
        print(json.dumps(execute(*(Path(arg).resolve() for arg in sys.argv[1:]))))
        return 0
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Selected authority rejected the attempt: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
