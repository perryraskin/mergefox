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

ipa, title, notes = sys.argv[1:]
origin = "https://speedflight.dev"
bundle = "com.perryraskin.mergepocket"
base = f"{origin}/api/apps/{os.environ['SPEEDFLIGHT_SECRET']}/{bundle}"

def upload(method, path, data, mime):
    for server in (base, base.replace(origin, "https://speedflight.jake-7c3.workers.dev", 1)):
        result = subprocess.run(["curl", "--silent", "--show-error", "--max-time", "180",
                                 "--http1.1", "--request", method, "--header", "Content-Type: " + mime,
                                 "--write-out", "\n%{http_code}", "--data-binary", "@-", server + path],
                                input=data, stdout=subprocess.PIPE)
        if result.returncode:
            sys.exit(f"Speedflight connection failed (curl {result.returncode})")
        body, status = result.stdout.rsplit(b"\n", 1)
        if status.startswith(b"2"):
            return json.loads(body)
        if status != b"403":
            break
    sys.exit(f"Speedflight returned HTTP {status.decode()} for {method} {path}")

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
