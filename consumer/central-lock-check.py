# SPDX-License-Identifier: Apache-2.0
"""Execute the selected authority's repository, validator and tools checks."""

import hashlib
import json
from pathlib import Path, PurePosixPath, PureWindowsPath
import platform
import re
import stat
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile


INTERFACE = "consumer-central-lock-v1"
CHECKS = ("repository-contract", "skill-validator", "skill-tools")
PLATFORMS = {"Windows": "windows", "Linux": "ubuntu", "Darwin": "macos"}
WINDOWS_DEVICE = re.compile(r"(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9¹²³])", re.I)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def extract_authority(archive, receipt, root):
    if sha256(archive) != receipt["toolArchiveSha256"]:
        raise ValueError("selected archive digest changed")
    with ZipFile(archive) as package:
        if package.comment != receipt["centralCommit"].encode("ascii"):
            raise ValueError("selected archive commit changed")
        if package.read("consumer/central-lock-check.py") != Path(__file__).read_bytes():
            raise ValueError("selected entrypoint bytes changed")
        seen = set()
        for item in package.infolist():
            path = PurePosixPath(item.filename)
            windows = PureWindowsPath(item.filename)
            key = path.as_posix().casefold()
            if (path.is_absolute() or windows.drive or "\\" in item.filename
                    or any(part in (".", "..") for part in path.parts)
                    or any(part.rstrip(". ") != part or ":" in part or WINDOWS_DEVICE.fullmatch(part.split(".", 1)[0])
                           for part in path.parts)
                    or key in seen or stat.S_ISLNK(item.external_attr >> 16)):
                raise ValueError("invalid selected archive path")
            seen.add(key)
        package.extractall(root)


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
        extract_authority(archive, receipt, authority)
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
    except (BadZipFile, KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Selected authority rejected the attempt: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
