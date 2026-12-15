#!/usr/bin/env bash
# Builds "Letters MyGo.app" for the current macOS arm64 host using `mygo build`
# (pure Go, no webview, ad-hoc signed, Icon Composer AppIcon.icon) and installs
# it into ~/Applications.
# Usage: ./build.sh [build|install|run]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
export PATH="$(go env GOPATH)/bin:$PATH"

APP_NAME="Letters MyGo"
BUNDLE_ID="app.letters.mygo"
APP_DIR="$SCRIPT_DIR/dist/darwin-arm64/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"

build_app() {
  echo "==> Building $APP_NAME.app (darwin/arm64, mygo_nowebview)..."
  GOFLAGS="-tags=mygo_nowebview" mygo build -platform darwin/arm64 -skip-dmg
  codesign --verify --strict "$APP_DIR"
  ls -lh "$APP_DIR/Contents/MacOS/"
  du -sh "$APP_DIR"
}

is_running() {
  [[ "$(osascript -e "application id \"$BUNDLE_ID\" is running" 2>/dev/null || true)" == "true" ]]
}

install_app() {
  local target="$INSTALL_DIR/$APP_NAME.app"
  if is_running; then
    echo "==> Quitting the running $APP_NAME..."
    osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null
    for _ in {1..50}; do
      is_running || break
      sleep 0.1
    done
    if is_running; then
      echo "$APP_NAME is still running; quit it and try again." >&2
      exit 1
    fi
  fi
  echo "==> Installing to $target..."
  mkdir -p "$INSTALL_DIR"
  rm -rf "$target"
  ditto "$APP_DIR" "$target"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$target"
}

case "${1:-install}" in
  build) build_app ;;
  install) build_app; install_app ;;
  run) build_app; install_app; open "$INSTALL_DIR/$APP_NAME.app" ;;
  *) echo "Usage: $0 [build|install|run]" >&2; exit 2 ;;
esac
