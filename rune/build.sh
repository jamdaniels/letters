#!/usr/bin/env bash
# Builds "Letters Rune.app" with `rune bundle` (config in Cargo.toml [package.metadata.rune.bundle])
# and installs it into ~/Applications with Rune's scripts/mac-app (atomic swap, relaunch, ready check).
# Needs the Rune CLI: cargo install --git https://github.com/anomalyco/rune --branch dev rune-cli
# Usage: ./build.sh [extra mac-app flags, e.g. --only-relaunch to install without launching]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"

rune bundle --format app

# The Rune checkout Cargo uses for this build (it ships scripts/mac-app).
RUNE_DIR="$(cargo metadata --format-version 1 | python3 -c '
import json, os, sys
meta = json.load(sys.stdin)
rune = next(p for p in meta["packages"] if p["name"] == "rune")
print(os.path.dirname(os.path.dirname(os.path.dirname(rune["manifest_path"]))))
')"

"$RUNE_DIR/scripts/mac-app" \
  --name "Letters Rune" --id app.letters.rune --exe letters \
  --bundle "target/bundle/Letters Rune.app" \
  "$@"
