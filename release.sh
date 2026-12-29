#!/usr/bin/env bash
# Builds, signs, notarizes and packages Letters.dmg, and writes the update feed for it, appcast.xml. Publishes nothing.
# Usage: ./release.sh [release-notes.md]
#
# Needs a Developer ID Application certificate, and notarization credentials in the keychain. They belong to the Apple
# account, not to one app, so Bean's are used unless NOTARY_PROFILE names others. To store them:
#   xcrun notarytool store-credentials bean-notary --apple-id <apple-id> --team-id <team-id>
# Updates are signed with the key in the keychain account below, whose public half is UPDATE_KEY in build.sh.
# Keep a backup of the key.
set -euo pipefail
NOTES="${1:+$(realpath "$1")}"
cd "$(dirname "${BASH_SOURCE[0]}")"

KEY_ACCOUNT="letters"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' build.sh)"
UPDATE_KEY="$(sed -n 's/^UPDATE_KEY="\(.*\)"$/\1/p' build.sh)"
TAG="v$VERSION"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"
# The tag names a commit, so the app must be built from exactly that.
if [[ -n "$(git status --porcelain)" ]]; then
  echo "There are uncommitted changes. Commit or remove them first." >&2
  exit 1
fi
REMOTE_TAGS="$(git ls-remote --tags origin "$TAG")"
if [[ -n "$REMOTE_TAGS" ]]; then
  echo "$TAG is already published. Raise VERSION in build.sh." >&2
  exit 1
fi
if [[ -z "$UPDATE_KEY" ]]; then
  echo "UPDATE_KEY in build.sh is empty, so the app could never update itself." >&2
  exit 1
fi
swift package --disable-keychain resolve
if [[ "$UPDATE_KEY" != "$("$SPARKLE_BIN/generate_keys" --account "$KEY_ACCOUNT" -p)" ]]; then
  echo "UPDATE_KEY in build.sh doesn't match the update key in the keychain." >&2
  exit 1
fi

PROFILE="${NOTARY_PROFILE:-bean-notary}"
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning \
  | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)}"
if [[ -z "$IDENTITY" ]]; then
  echo "No Developer ID Application certificate found in the keychain." >&2
  exit 1
fi

ENABLE_UPDATER=1 CODESIGN_IDENTITY="$IDENTITY" ./build.sh all

OUT=".build/release-files"
DMG="$OUT/Letters.dmg"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
rm -rf "$OUT"
mkdir -p "$OUT" "$WORK/dmg" "$WORK/feed"
# Move instead of copy, so launchers and Quick Look only find the installed app.
mv .build/app/Letters.app "$WORK/dmg/Letters.app"
ln -s /Applications "$WORK/dmg/Applications"
# The window's size and icon positions, as Finder saves them. To change them, lay out the window of a writable image,
# eject it, and copy its .DS_Store.
cp Resources/dmg-window.DS_Store "$WORK/dmg/.DS_Store"
# Not diskutil, which leaves out .DS_Store.
hdiutil create -volname Letters -srcfolder "$WORK/dmg" -fs APFS -format UDZO "$DMG" >/dev/null
codesign --sign "$IDENTITY" --timestamp "$DMG"

xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"

# Every release carries its own feed. Installed copies read the latest one.
cp "$DMG" "$WORK/feed/"
if [[ -n "$NOTES" ]]; then cp "$NOTES" "$WORK/feed/Letters.md"; fi
"$SPARKLE_BIN/generate_appcast" --account "$KEY_ACCOUNT" --embed-release-notes \
  --download-url-prefix "https://github.com/jamdaniels/letters/releases/download/$TAG/" \
  --link "https://github.com/jamdaniels/letters" "$WORK/feed"
mv "$WORK/feed/appcast.xml" "$OUT/appcast.xml"

RELEASE=(gh release create "$TAG" "$DMG" "$OUT/appcast.xml" --target "$(git rev-parse HEAD)" --title "Letters $VERSION")
if [[ -n "$NOTES" ]]; then RELEASE+=(--notes-file "$NOTES"); else RELEASE+=(--generate-notes); fi
echo "Ready: $DMG and $OUT/appcast.xml. Push the commit, then publish both files together:"
printf '%q ' "${RELEASE[@]}"
echo
