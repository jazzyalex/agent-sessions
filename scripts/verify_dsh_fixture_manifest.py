#!/usr/bin/env python3
"""Verify the committed DSH compatibility corpus without reading user history."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]
FIXTURES = REPO / "AgentSessionsTests/Resources/Fixtures/stage0/agents/deepseek-harness"
PINNED_SOURCE_COMMIT = "ddefc45fbc7f8e46dd73185e68295696d1297887"
PINNED_V4_SOURCE_COMMIT = "639ed015397290b3745d163aafe02ffee4aa3f84"
PINNED_V4_SOURCE_TAG = "dsh-v0.2.0-rc.2"
PINNED_V4_PACKAGE_VERSION = "0.2.0-rc.2"
# Every DSH release that authored a committed v4 fixture: version -> (commit, tag).
PINNED_V4_REVISIONS = {
    PINNED_V4_PACKAGE_VERSION: (PINNED_V4_SOURCE_COMMIT, PINNED_V4_SOURCE_TAG),
    "0.2.1-rc.2": ("687f282e8625c6b8d11ff58211a90524be2e4317", "dsh-v0.2.1-rc.2"),
    "0.3.0-rc.2": ("3c8592f5417a5cb74e52832ac656260f3a3b58ee", "dsh-v0.3.0-rc.2"),
    "0.4.0-rc.1": ("a27af8b2726eccfcbdbffc1c79b5100248bb81bc", "dsh-v0.4.0-rc.1"),
}


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify() -> int:
    manifest = json.loads((FIXTURES / "manifest.json").read_text(encoding="utf-8"))
    if manifest.get("sourceCommit") != PINNED_SOURCE_COMMIT:
        raise SystemExit("DSH fixture manifest source commit does not match the pinned checkout")
    if manifest.get("latestSourceCommit") != PINNED_V4_SOURCE_COMMIT:
        raise SystemExit("DSH v4 fixture source commit does not match the pinned release")
    if manifest.get("latestSourceTag") != PINNED_V4_SOURCE_TAG:
        raise SystemExit("DSH v4 fixture source tag does not match the pinned release")
    if manifest.get("latestSourceVersion") != PINNED_V4_PACKAGE_VERSION:
        raise SystemExit("DSH v4 fixture package version does not match the pinned release")

    entries = manifest.get("fixtures")
    if not isinstance(entries, list) or not entries:
        raise SystemExit("DSH fixture manifest has no fixture inventory")

    listed = {entry.get("file") for entry in entries if isinstance(entry, dict)}
    if None in listed or len(listed) != len(entries):
        raise SystemExit("DSH fixture manifest contains a missing or duplicate file entry")
    actual = {
        path.name
        for path in FIXTURES.iterdir()
        if path.name.endswith((".jsonl", ".jsonl.zstd"))
    }
    if listed != actual:
        raise SystemExit(f"DSH fixture inventory mismatch: listed={sorted(listed)} actual={sorted(actual)}")

    for entry in entries:
        path = FIXTURES / entry["file"]
        expected = str(entry.get("sha256", "")).lower()
        if sha256(path) != expected:
            raise SystemExit(f"DSH fixture hash mismatch: {entry['file']}")
        if entry.get("physicalFormatVersion") == 4:
            revision = PINNED_V4_REVISIONS.get(entry.get("sourcePackageVersion"))
            if revision is None:
                raise SystemExit(f"DSH v4 fixture package version mismatch: {entry['file']}")
            if entry.get("sourceCommit") != revision[0]:
                raise SystemExit(f"DSH v4 fixture source commit mismatch: {entry['file']}")
            if entry.get("sourceTag") != revision[1]:
                raise SystemExit(f"DSH v4 fixture source tag mismatch: {entry['file']}")

    expected = manifest.get("expectedNormalizedV3")
    if not isinstance(expected, dict) or not isinstance(expected.get("file"), str):
        raise SystemExit("DSH normalized-v3 fixture metadata is missing")
    expected_path = FIXTURES / expected["file"]
    if sha256(expected_path) != str(expected.get("sha256", "")).lower():
        raise SystemExit(f"DSH normalized-v3 hash mismatch: {expected_path.name}")

    print(
        "verified DSH fixture manifest: "
        f"{len(entries)} artifacts at {PINNED_SOURCE_COMMIT} and "
        + ", ".join(commit for commit, _ in PINNED_V4_REVISIONS.values())
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(verify())
