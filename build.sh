#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CONFIG="${1:-Release}"
OUTPUT_DIR="$ROOT/build"
PLIST="$ROOT/ShuttleTerm/ShuttleTerm-Info.plist"

bump_bundle_version() {
    local current next major minor patch
    current="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
    IFS='.' read -r major minor patch _ <<< "${current}."
    major="${major:-1}"
    minor="${minor:-0}"
    patch="${patch:-0}"
    case "$patch" in
        ''|*[!0-9]*) patch=0 ;;
    esac
    patch=$((patch + 1))
    next="${major}.${minor}.${patch}"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $next" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $next" "$PLIST"
    echo "Version $next"
}

stamp_app() {
    local app="$1"
    # Finder Get Info uses the bundle directory mtime. Incremental xcodebuild
    # and `cp -R` into an existing .app often leave that date stale.
    touch "$app" \
        "$app/Contents" \
        "$app/Contents/Info.plist" \
        "$app/Contents/MacOS" \
        "$app/Contents/MacOS/ShuttleTerm"
}

if [[ "${SKIP_VERSION_BUMP:-}" != "1" ]]; then
    echo "Bumping version..."
    bump_bundle_version
fi

echo "Building ShuttleTerm ($CONFIG)..."
xcodebuild \
    -project "$ROOT/ShuttleTerm.xcodeproj" \
    -scheme ShuttleTerm \
    -configuration "$CONFIG" \
    -derivedDataPath "$ROOT/.derivedData" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    build

APP_PATH="$ROOT/.derivedData/Build/Products/$CONFIG/ShuttleTerm.app"
rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"
cp -R "$APP_PATH" "$OUTPUT_DIR/"
stamp_app "$OUTPUT_DIR/ShuttleTerm.app"

echo ""
echo "Build complete: $OUTPUT_DIR/ShuttleTerm.app"
echo "Version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OUTPUT_DIR/ShuttleTerm.app/Contents/Info.plist")"
file "$OUTPUT_DIR/ShuttleTerm.app/Contents/MacOS/ShuttleTerm"
lipo -info "$OUTPUT_DIR/ShuttleTerm.app/Contents/MacOS/ShuttleTerm"