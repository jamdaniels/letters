#!/usr/bin/env bash
# Builds "Letters.app" (SwiftPM release, stripped) with its Quick Look extension and runs the tests. It is signed ad hoc,
# or with the certificate named in CODESIGN_IDENTITY; release.sh uses that.
# Usage: ./build.sh [build|test|run|quicklook|install|all]
#   run        builds and opens "Letters Dev", a separate app for testing that shares nothing with the installed Letters
#   quicklook  the same, but Letters Dev also shows the previews in Finder, until the next run or install
#   install    builds Letters and puts it in /Applications, in place of the one there
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

MIN_MACOS="26.0"
# Raise it for every release. Sparkle compares it with the version in the update feed.
VERSION="0.1.0"
BUNDLE_ID="com.jamdaniels.letters"
APP_NAME="Letters"
CONFIG="release"
HAS_EXTENSION=1
# The file types Letters declares. The same in Letters Dev, or files would get a type that Letters' previews don't know.
TYPE_ID="$BUNDLE_ID"
HANDLER_RANK="Alternate"
UPDATE_FEED="https://github.com/jamdaniels/letters/releases/latest/download/appcast.xml"
# The public half of the key that signs updates.
UPDATE_KEY="9nDsbIGi/lgxjBO8SQOVNJPSVnQYPgjeTeJzyyVrDUI="
# Only release.sh sets it. In other builds, the updater would replace what was built with the published Letters.
ENABLE_UPDATER="${ENABLE_UPDATER:-}"

MODE="${1:-all}"
if [[ "$MODE" == run || "$MODE" == quicklook ]]; then
  # Debug builds are a separate app. Keep in step with AppIdentity.swift.
  BUNDLE_ID="$BUNDLE_ID.dev"
  APP_NAME="Letters Dev"
  CONFIG="debug"
  ENABLE_UPDATER=""
  # Never the app for a file, only when it is chosen.
  HANDLER_RANK="None"
  # With two extensions for a file type, Finder picks one of them, not always the installed one.
  if [[ "$MODE" == run ]]; then HAS_EXTENSION=""; fi
fi

BUILD_DIR="$SCRIPT_DIR/.build/app"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
EXTENSION="Contents/PlugIns/LettersPreview.appex"
EXTENSION_DIR="$APP_DIR/$EXTENSION"
SERVICE_DIR="$EXTENSION_DIR/Contents/XPCServices/LettersDiagrams.xpc"
FRAMEWORKS_DIR="$APP_DIR/Contents/Frameworks"
# Where Letters.dmg puts it too, so there is only ever one.
INSTALL_DIR="/Applications"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

IDENTITY="${CODESIGN_IDENTITY:--}"
SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
if [[ "$IDENTITY" == "-" ]]; then
  # With an ad-hoc signature, the hardened runtime would refuse to load Sparkle.
  APP_SIGN_FLAGS=(--force --sign -)
else
  SIGN_FLAGS+=(--timestamp)
  APP_SIGN_FLAGS=("${SIGN_FLAGS[@]}")
fi
# The packages are public. Without --disable-keychain, SwiftPM may ask for the GitHub login in the keychain.
SWIFT_FLAGS=(--disable-keychain -Xswiftc -warnings-as-errors -Xswiftc -Osize)

# Markdown and code that macOS doesn't know. An app that declares a type for one of these files takes precedence.
MARKDOWN_EXTENSIONS=(mdown mkd mdx)
CODE_EXTENSIONS=(
  asm bat cfg cjs clj cmake conf cs csproj cts dart elm env erl ex exs fish go gradle graphql groovy hcl hs ini jl json5 jsonc jsonl jsx
  kt kts less lisp lock lua ml nim nix properties proto ps1 rs sass scala scss sql svelte tex tf toml tsx vb vim vue zig
)
# Subtitles that macOS doesn't know.
SUBTITLE_EXTENSIONS=(srt)
# What Quick Look asks Letters for.
PREVIEW_TYPES=(
  net.daringfireball.markdown "$TYPE_ID.markdown" "$TYPE_ID.source-code"
  public.swift-source public.c-source public.c-header public.c-plus-plus-source public.c-plus-plus-header
  public.objective-c-source public.objective-c-plus-plus-source com.sun.java-source com.netscape.javascript-source
  public.python-script public.ruby-script public.php-script public.perl-script public.shell-script public.bash-script public.zsh-script
  public.make-source public.assembly-source public.css public.json public.yaml public.xml public.patch-file
  com.microsoft.typescript com.microsoft.ini public.toml public.protobuf-source org.iso.sql
  com.apple.log org.w3.webvtt "$TYPE_ID.subtitles"
)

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
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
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
      <key>LSHandlerRank</key><string>${HANDLER_RANK}</string>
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
      <key>LSHandlerRank</key><string>${HANDLER_RANK}</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.image</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>${HANDLER_RANK}</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.folder</string>
      </array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>${TYPE_ID}.markdown</string>
      <key>UTTypeDescription</key><string>Markdown Document</string>
      <key>UTTypeConformsTo</key><array><string>net.daringfireball.markdown</string></array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array>
$(printf '          <string>%s</string>\n' "${MARKDOWN_EXTENSIONS[@]}")
        </array>
      </dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>${TYPE_ID}.source-code</string>
      <key>UTTypeDescription</key><string>Source Code</string>
      <key>UTTypeConformsTo</key><array><string>public.source-code</string></array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array>
$(printf '          <string>%s</string>\n' "${CODE_EXTENSIONS[@]}")
        </array>
      </dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>${TYPE_ID}.subtitles</string>
      <key>UTTypeDescription</key><string>Subtitles</string>
      <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array>
$(printf '          <string>%s</string>\n' "${SUBTITLE_EXTENSIONS[@]}")
        </array>
      </dict>
    </dict>
  </array>
</dict>
</plist>
PLIST
  if [[ "$ENABLE_UPDATER" == 1 ]]; then
    plutil -insert SUFeedURL -string "$UPDATE_FEED" "$APP_DIR/Contents/Info.plist"
    plutil -insert SUPublicEDKey -string "$UPDATE_KEY" "$APP_DIR/Contents/Info.plist"
  fi
}

# $1: folder of the built programs. Only sandboxed apps need Sparkle's XPC services.
add_sparkle() {
  local sparkle="$FRAMEWORKS_DIR/Sparkle.framework" item
  mkdir -p "$FRAMEWORKS_DIR"
  ditto "$1/Sparkle.framework" "$sparkle"
  rm -rf "$sparkle/XPCServices" "$sparkle/Versions/B/XPCServices"
  # From the inside out, as Sparkle documents, instead of with --deep.
  for item in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle"; do
    codesign "${APP_SIGN_FLAGS[@]}" "$item"
  done
}

# The Quick Look extension runs Letters' own executable in a sandbox. The service in it draws diagrams, also for the app,
# and opens links. Quick Look only asks for exactly the types that are listed. For HTML, SVG, images, plain text and
# property lists, the previews of macOS stay.
write_extension_info_plists() {
  cat > "$EXTENSION_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME} Preview</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleExecutable</key><string>LettersPreview</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}.preview</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.quicklook.preview</string>
    <key>NSExtensionPrincipalClass</key><string>PreviewController</string>
    <key>NSExtensionAttributes</key>
    <dict>
      <key>QLSupportsSearchableItems</key><false/>
      <key>QLSupportedContentTypes</key>
      <array>
$(printf '        <string>%s</string>\n' "${PREVIEW_TYPES[@]}")
      </array>
    </dict>
  </dict>
</dict>
</plist>
PLIST
  cat > "$SERVICE_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME} Diagrams</string>
  <key>CFBundleExecutable</key><string>LettersDiagrams</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}.preview.service</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>XPCService</key>
  <dict>
    <key>ServiceType</key><string>Application</string>
  </dict>
</dict>
</plist>
PLIST
}

# $1: folder of the built programs.
build_extension() {
  mkdir -p "$EXTENSION_DIR/Contents/MacOS" "$EXTENSION_DIR/Contents/Resources" "$SERVICE_DIR/Contents/MacOS"
  cp "$APP_DIR/Contents/MacOS/$APP_NAME" "$EXTENSION_DIR/Contents/MacOS/LettersPreview"
  cp "$1/LettersDiagrams" "$SERVICE_DIR/Contents/MacOS/LettersDiagrams"
  strip -u -r "$SERVICE_DIR/Contents/MacOS/LettersDiagrams"
  cp -R "$APP_DIR/Contents/Resources/SwaTex_SwaTexRender.bundle" "$EXTENSION_DIR/Contents/Resources/"
  write_extension_info_plists
  plutil -lint -s "$EXTENSION_DIR/Contents/Info.plist" "$SERVICE_DIR/Contents/Info.plist"
  codesign "${SIGN_FLAGS[@]}" "$SERVICE_DIR"
  codesign "${APP_SIGN_FLAGS[@]}" --entitlements "$SCRIPT_DIR/Resources/Preview.entitlements" "$EXTENSION_DIR"
}

build_app() {
  echo "==> Building $APP_NAME.app (SwiftPM $CONFIG, warnings-as-errors)..."
  local start bin_dir exe
  start=$(date +%s)

  swift build -c "$CONFIG" --product letters "${SWIFT_FLAGS[@]}"
  swift build -c "$CONFIG" --product LettersDiagrams "${SWIFT_FLAGS[@]}"
  bin_dir="$(swift build --disable-keychain -c "$CONFIG" --show-bin-path)"

  rm -rf "$APP_DIR"
  mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
  exe="$APP_DIR/Contents/MacOS/$APP_NAME"
  cp "$bin_dir/letters" "$exe"
  strip -u -r "$exe"
  # The math fonts; SwaTex looks for them there.
  cp -R "$bin_dir/SwaTex_SwaTexRender.bundle" "$APP_DIR/Contents/Resources/"
  cp THIRD_PARTY_NOTICES.md "$APP_DIR/Contents/Resources/"
  compile_icon
  write_info_plist
  plutil -lint -s "$APP_DIR/Contents/Info.plist"
  add_sparkle "$bin_dir"
  if [[ -n "$HAS_EXTENSION" ]]; then
    build_extension "$bin_dir"
  else
    # Usually in the extension. The app also looks for it here.
    cp "$bin_dir/LettersDiagrams" "$APP_DIR/Contents/MacOS/"
    codesign "${SIGN_FLAGS[@]}" "$APP_DIR/Contents/MacOS/LettersDiagrams"
  fi
  codesign "${APP_SIGN_FLAGS[@]}" "$APP_DIR"
  codesign --verify --deep --strict "$APP_DIR"

  echo "==> Built in $(($(date +%s) - start)) s:"
  ls -lh "$exe"
  du -sh "$APP_DIR"
}

is_running() {
  [[ "$(osascript -e "application id \"$BUNDLE_ID\" is running" 2>/dev/null)" == "true" ]]
}

# Asks a running copy to quit, so that it saves its session.
quit_app() {
  is_running || return 0
  echo "==> Quitting the running $APP_NAME..."
  osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null
  for _ in {1..50}; do
    is_running || return 0
    sleep 0.1
  done
  echo "$APP_NAME is still running; quit it and try again." >&2
  exit 1
}

# $1: an app. Makes Finder use the Quick Look extension in it right away, not only once the app was opened.
register_app() {
  "$LSREGISTER" -f "$1"
  if [[ -n "$HAS_EXTENSION" ]]; then pluginkit -a "$1/$EXTENSION"; fi
}

# $1: an app. Removes it with its Quick Look extension, which keeps running for a while.
remove_app() {
  [[ -d "$1" ]] || return 0
  pluginkit -r "$1/$EXTENSION" 2>/dev/null || true
  pkill -f "^$1/Contents/PlugIns/" || true
  "$LSREGISTER" -u "$1" 2>/dev/null || true
  rm -rf "$1"
}

run_dev() {
  local installed="$INSTALL_DIR/Letters.app/$EXTENSION"
  quit_app
  remove_app "$APP_DIR"
  build_app
  register_app "$APP_DIR"
  if [[ -n "$HAS_EXTENSION" ]]; then
    # macOS adds it again by itself when the installed Letters is opened.
    pluginkit -r "$installed" 2>/dev/null || true
    echo "==> Finder now shows the previews of $APP_NAME. To go back to the installed Letters: ./build.sh run"
  elif [[ -d "$installed" ]]; then
    pluginkit -a "$installed"
  fi
  open "$APP_DIR"
}

# Moves the bundle to the Applications folder, so that launchers and Quick Look only find the installed app.
install_app() {
  local target="$INSTALL_DIR/$APP_NAME.app" old="$HOME/Applications/$APP_NAME.app"
  quit_app
  echo "==> Installing to $target..."
  # From ./build.sh quicklook.
  pluginkit -r "$BUILD_DIR/Letters Dev.app/$EXTENSION" 2>/dev/null || true
  remove_app "$target"
  mv "$APP_DIR" "$target"
  # Where this script installed Letters before.
  if [[ -d "$old" ]]; then
    echo "==> Removing the older copy, $old..."
    remove_app "$old"
  fi
  register_app "$target"
}

run_tests() {
  echo "==> Running tests..."
  swift test "${SWIFT_FLAGS[@]}"
}

case "$MODE" in
  build|release) build_app ;;
  test) run_tests ;;
  run|quicklook) run_dev ;;
  install) build_app; install_app ;;
  all) build_app; run_tests ;;
  *) echo "Usage: $0 [build|test|run|quicklook|install|all]" >&2; exit 2 ;;
esac
