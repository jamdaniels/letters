#!/usr/bin/env bash
# Builds Letters (release) and installs "Letters Rune.app" into ~/Applications with Rune's own
# bundler, scripts/mac-app (ad-hoc signed, waits for the app's Rune ready receipt).
# Usage: ./build.sh [extra mac-app flags, e.g. --only-relaunch to install without launching]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

cargo build --release

# The Rune checkout Cargo uses for this build (it ships scripts/mac-app).
RUNE_DIR="$(cargo metadata --format-version 1 | python3 -c '
import json, os, sys
meta = json.load(sys.stdin)
rune = next(p for p in meta["packages"] if p["name"] == "rune")
print(os.path.dirname(os.path.dirname(os.path.dirname(rune["manifest_path"]))))
')"

"$RUNE_DIR/scripts/mac-app" \
  --name "Letters Rune" --id app.letters.rune --exe letters \
  --bin target/release/letters \
  --icon resources/AppIcon.icns \
  --import-type public.plain-text:Editor \
  --import-type net.daringfireball.markdown:Editor \
  "$@"
