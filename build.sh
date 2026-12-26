#!/usr/bin/env bash
# Builds "Letters.app" (SwiftPM release, stripped, ad-hoc signed) and runs the tests.
# Usage: ./build.sh [build|test|run|install|all]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

MIN_MACOS="26.0"
VERSION="0.1.0"
BUNDLE_ID="com.jamdaniels.letters"
APP_NAME="Letters"
BUILD_DIR="$SCRIPT_DIR/.build/app"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"
# The packages are public. Without --disable-keychain, SwiftPM may ask for the GitHub login in the keychain.
SWIFT_FLAGS=(--disable-keychain -Xswiftc -warnings-as-errors -Xswiftc -Osize)

# Compiles the Icon Composer icon (Resources/AppIcon.icon) into Assets.car + AppIcon.icns.
compile_icon() {
  xcrun actool "$SCRIPT_DIR/Resources/AppIcon.icon" \
    --compile "$APP_DIR/Contents/Resources" \
    --app-icon AppIcon \
    --platform macosx \
    --minimum-deployment-target "$MIN_MACOS" \
    --output-partial-info-plist "$BUILD_DIR/icon-partial.plist" >/dev/null
}

# public.text and public.image stand for HTML, CSS, SVG, PNG and so on. Naming those types themselves can make Letters
# their default app; apps that name them go before one that only names the general type.
write_info_plist() {
  cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleExecutable</key><string>Letters</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Text</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.plain-text</string>
        <string>net.daringfireball.markdown</string>
        <string>public.text</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.image</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.folder</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST
}

build_app() {
  echo "==> Building $APP_NAME.app (SwiftPM release, warnings-as-errors)..."
  local start bin_dir exe
  start=$(date +%s)

  swift build -c release --product letters "${SWIFT_FLAGS[@]}"
  bin_dir="$(swift build --disable-keychain -c release --show-bin-path)"

  rm -rf "$APP_DIR"
  mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
  exe="$APP_DIR/Contents/MacOS/Letters"
  cp "$bin_dir/letters" "$exe"
  strip -u -r "$exe"
  # The math fonts; SwaTex looks for them there.
  cp -R "$bin_dir/SwaTex_SwaTexRender.bundle" "$APP_DIR/Contents/Resources/"
  cp THIRD_PARTY_NOTICES.md "$APP_DIR/Contents/Resources/"
  compile_icon
  write_info_plist
  plutil -lint -s "$APP_DIR/Contents/Info.plist"
  codesign --force --options runtime --sign - "$APP_DIR"
  codesign --verify --strict "$APP_DIR"

  echo "==> Built in $(($(date +%s) - start)) s:"
  ls -lh "$exe"
  du -sh "$APP_DIR"
}

is_running() {
  [[ "$(osascript -e "application id \"$BUNDLE_ID\" is running")" == "true" ]]
}

# Copies the bundle to ~/Applications, asking a running copy to quit first.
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

run_tests() {
  echo "==> Running tests..."
  swift test "${SWIFT_FLAGS[@]}"
}

case "${1:-all}" in
  build|release) build_app ;;
  test) run_tests ;;
  run) build_app; open "$APP_DIR" ;;
  install) build_app; install_app ;;
  all) build_app; run_tests ;;
  *) echo "Usage: $0 [build|test|run|install|all]" >&2; exit 2 ;;
esac
