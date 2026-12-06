#!/usr/bin/env python3
"""Build the 슬라임 APK and write the update manifest the app checks.

    python3 scripts/release_voice_app.py --base-url https://updates.example.com/slime \\
        --notes "업데이트 기능을 넣었어요" --min-code 2

Steps: read the version from apps/voice_app/pubspec.yaml (bump it first), build the APK with
--dart-define=UPDATE_MANIFEST_URL=<base-url>/update.json, copy it to dist/voice-app/ as
slime-<version>-<code>.apk, compute its SHA-256 and size, write dist/voice-app/update.json,
and print what to upload where. Nothing is uploaded and nothing is installed.

The base URL is the folder that will hold both files. It is baked into the APK, so every later
release must use the same URL. Pass it on the command line (or VOICE_UPDATE_BASE_URL); do not
commit it. VOICE_DEFAULT_SERVER is passed through to the build (see docs/voice-app.md).

--mode debug (default) signs with this machine's debug key. An update installs over the phone's
app only when both are signed with the same key, so always release from the same machine (or the
same keystore). --mode release needs a signing config that this repository does not contain.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "apps" / "voice_app"


def read_version(pubspec: Path) -> tuple[str, int]:
    match = re.search(r"^version:\s*([0-9][0-9.]*)\+(\d+)\s*$", pubspec.read_text(encoding="utf-8"), re.M)
    if not match:
        raise SystemExit(f"{pubspec}: expected 'version: <name>+<code>'")
    return match.group(1), int(match.group(2))


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def build_manifest(
    *, version_name: str, version_code: int, min_code: int, apk_name: str, sha256: str, size: int,
    notes: str, page_url: str | None, published: dt.datetime,
) -> dict:
    if not 1 <= min_code <= version_code:
        raise SystemExit(f"--min-code must be between 1 and {version_code}")
    manifest = {
        "versionName": version_name,
        "versionCode": version_code,
        "minSupportedVersionCode": min_code,
        "apkUrl": apk_name,
        "sha256": sha256,
        "size": size,
        "releaseNotes": notes,
        "publishedAt": published.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    if page_url:
        manifest["pageUrl"] = page_url
    return manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base-url", default=os.environ.get("VOICE_UPDATE_BASE_URL", ""),
                        help="folder URL that will serve update.json and the APK")
    parser.add_argument("--notes", default="", help="release notes shown in the update dialog")
    parser.add_argument("--notes-file", type=Path, help="read the release notes from a file")
    parser.add_argument("--min-code", type=int, default=1,
                        help="minimum supported versionCode; older apps must update (default 1)")
    parser.add_argument("--page-url", help="optional store or distribution page")
    parser.add_argument("--mode", choices=("debug", "release"), default="debug")
    parser.add_argument("--out", type=Path, default=ROOT / "dist" / "voice-app")
    parser.add_argument("--skip-build", action="store_true", help="use the APK already built")
    args = parser.parse_args(argv)

    base = args.base_url.rstrip("/")
    parsed = urlparse(base)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        parser.error("--base-url must be an http(s) URL (or set VOICE_UPDATE_BASE_URL)")
    if parsed.scheme == "http" and args.mode == "release":
        parser.error("release builds only allow https; plain http works in debug builds only")
    notes = args.notes_file.read_text(encoding="utf-8").strip() if args.notes_file else args.notes.strip()

    version_name, version_code = read_version(APP / "pubspec.yaml")
    manifest_url = f"{base}/update.json"
    built = APP / "build" / "app" / "outputs" / "flutter-apk" / f"app-{args.mode}.apk"
    if not args.skip_build:
        subprocess.run(
            ["flutter", "build", "apk", f"--{args.mode}", f"--dart-define=UPDATE_MANIFEST_URL={manifest_url}"],
            cwd=APP, check=True,
        )
    if not built.is_file():
        raise SystemExit(f"{built} not found")

    args.out.mkdir(parents=True, exist_ok=True)
    apk_name = f"slime-{version_name}-{version_code}.apk"  # no "+": some object stores read it as a space
    apk = args.out / apk_name
    shutil.copyfile(built, apk)
    manifest = build_manifest(
        version_name=version_name, version_code=version_code, min_code=args.min_code, apk_name=apk_name,
        sha256=sha256_of(apk), size=apk.stat().st_size, notes=notes, page_url=args.page_url,
        published=dt.datetime.now(dt.timezone.utc),
    )
    manifest_path = args.out / "update.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    print(f"""
Built {version_name} ({version_code}), {args.mode}.
  {apk}
  {manifest_path}
  sha256 {manifest['sha256']}

Upload both files to {base}/ — the APK first, update.json last, so no phone sees a manifest
whose APK is not there yet:
  {base}/{apk_name}
  {manifest_url}
Phones running a build made with this base URL offer the update at the next start or from
설정 → 업데이트 확인. The first install of an update-capable build is done by hand (adb install -r).""")
    return 0


if __name__ == "__main__":
    sys.exit(main())
