"""Rebuild the offline POPS settings from a pinned pop-fe source archive."""

import ast
import hashlib
from pathlib import Path
import plistlib
import re
import sys
import tarfile

REVISION = "3b84838a753282b495def6e4ba8f6d73e2aa06c9"
SHA256 = "8ac7d9534b92707e0afbd40da838493150cd4d76a4a2a7d015b251c151278df8"
SOURCE = f"https://codeload.github.com/sahlberg/pop-fe/tar.gz/{REVISION}"
OUTPUT = Path(__file__).resolve().parents[1] / "Shared/Sources/EBOOTCore/Resources/POPSProfiles.bin"


def build(archive):
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SHA256:
        raise SystemExit(f"Expected the pinned archive at {SOURCE}")

    # Read exact, case-sensitive paths without executing or extracting the source.
    with tarfile.open(archive, "r:gz") as tar:
        prefix = f"pop-fe-{REVISION}/"
        source = tar.extractfile(prefix + "gamedb.py").read()
        games = next(node.value for node in ast.parse(source).body
                     if isinstance(node, ast.Assign) and isinstance(node.value, ast.Dict)
                     and isinstance(node.targets[0], ast.Name) and node.targets[0].id == "games")
        mappings = {}
        for key, value in zip(games.keys, games.values):
            serial = ast.literal_eval(key)
            entry = ast.literal_eval(value)
            path = entry.get("pspconfig") if entry.get("id") == serial else None
            mappings.setdefault(serial, set()).add(path)

        profiles = {}
        for serial, choices in mappings.items():
            if len(choices) != 1 or not re.fullmatch("[A-Z]{4}[0-9]{5}", serial):
                continue
            path = next(iter(choices))
            if not path or not path.startswith("pspconfigs/") or not path.lower().endswith(".bin"):
                continue
            try:
                payload = tar.extractfile(prefix + path).read()
            except KeyError:
                continue
            if (len(payload), payload[:8].hex()) not in {
                (140, "6000070600000606"), (272, "7000070600000606")
            }:
                raise SystemExit("Unexpected profile format")
            digest = hashlib.sha256(serial.encode("ascii")).hexdigest()
            profiles[digest] = payload

    if not profiles:
        raise SystemExit("No usable profiles")
    OUTPUT.write_bytes(plistlib.dumps(profiles, fmt=plistlib.FMT_BINARY, sort_keys=True))
    print(f"Indexed {len(profiles)} disc IDs and {len(set(profiles.values()))} distinct profiles.")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(f"Pass a local copy of {SOURCE}")
    build(Path(sys.argv[1]))
