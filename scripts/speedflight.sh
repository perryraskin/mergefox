#!/bin/bash
# Publish a signed Mergefox build to its private Speedflight page.
set -euo pipefail
cd "$(dirname "$0")/.."
title=${1:?Usage: scripts/speedflight.sh "Build title" "Release notes"}
notes=${2:?Provide release notes}

# Use the same upload key across linked worktrees on this Mac.
primary=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
source "$primary/.env.speedflight"
: "${SPEEDFLIGHT_SECRET:?Missing Speedflight upload key}"
export SPEEDFLIGHT_SECRET
test -s Config/OAuth.local.xcconfig || { echo 'Missing local OAuth configuration.' >&2; exit 1; }
xcodegen generate
out=$(mktemp -d "${TMPDIR:-/tmp}/mergefox-speedflight.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
coot build -output "$out"
python3 - "$out/Mergefox.ipa" "$title" "$notes" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ipa, title, notes = sys.argv[1:]
origin = "https://speedflight.dev"
bundle = "com.perryraskin.mergepocket"
base = f"{origin}/api/apps/{os.environ['SPEEDFLIGHT_SECRET']}/{bundle}"

def upload(method, path, data, mime):
    req = Request(base + path, data=data, method=method, headers={"Content-Type": mime})
    try:
        with urlopen(req, timeout=180) as response:
            return json.load(response)
    except HTTPError as exc:
        sys.exit(f"Speedflight returned HTTP {exc.code} for {method} {path}")

def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()

metadata = dict(title=title, notes=notes, deepLink="mergefox://", branch=git("branch", "--show-current"),
                commit=git("rev-parse", "HEAD"), author="perryraskin")
created = upload("POST", "/builds", json.dumps(metadata).encode(), "application/json")
build = created["buildId"]
receipt = upload("PUT", f"/builds/{build}/app.ipa", Path(ipa).read_bytes(), "application/octet-stream")
if not receipt.get("ok"):
    sys.exit("Speedflight did not confirm the IPA upload")
print(f"Uploaded {receipt.get('appName')} {receipt.get('shortVersion')} ({receipt.get('buildVersion')})")
print("Build page:", created["pageUrl"])
PY
