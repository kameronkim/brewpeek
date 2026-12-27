#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
swift build --configuration release
bin_path="$(swift build --configuration release --show-bin-path)"
resources="BrewPeek/Resources"
minimum_os="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$resources/Info.plist")"
staging="$(mktemp -d .build/app-bundle.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
app="$staging/BrewPeek.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"

ditto "$bin_path/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$bin_path/BrewPeek" "$bin_path/BrewPeekAskpass" "$app/Contents/MacOS/"
cp "$resources/Info.plist" "$app/Contents/Info.plist"
# Isolated update tests can substitute their own public key.
if [[ -n "${BREWPEEK_UPDATE_PUBLIC_KEY:-}" ]]; then
  if ! [[ "$BREWPEEK_UPDATE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    echo "Expected a base64-encoded 32-byte Sparkle public key." >&2
    exit 1
  fi
  plutil -replace SUPublicEDKey -string "$BREWPEEK_UPDATE_PUBLIC_KEY" "$app/Contents/Info.plist"
fi
xcrun actool "$resources/Assets.xcassets" \
  --compile "$app/Contents/Resources" --platform macosx \
  --minimum-deployment-target "$minimum_os" --app-icon AppIcon \
  --output-partial-info-plist "$staging/icon-info.plist"
/usr/libexec/PlistBuddy -c "Merge $staging/icon-info.plist" "$app/Contents/Info.plist"
rsync -r --exclude='.*' BrewPeek/Web/ "$app/Contents/Resources/Web/"
cp -R "$resources"/*.lproj "$app/Contents/Resources/"
xcrun strip -x "$app/Contents/MacOS/BrewPeek"
xcrun strip -x "$app/Contents/MacOS/BrewPeekAskpass"
helper="$app/Contents/Library/LoginItems/BrewPeekHelper.app"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
cp "$bin_path/BrewPeekHelper" "$helper/Contents/MacOS/"
xcrun strip -x "$helper/Contents/MacOS/BrewPeekHelper"
cp -R "$resources"/*.lproj "$helper/Contents/Resources/"
/usr/bin/python3 - "$app/Contents/Info.plist" "$helper/Contents/Info.plist" <<'PY'
import plistlib, sys
from pathlib import Path
app = plistlib.loads(Path(sys.argv[1]).read_bytes())
helper = {key: app[key] for key in (
    "CFBundleDevelopmentRegion", "CFBundleLocalizations", "CFBundlePackageType",
    "CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion")}
helper.update(CFBundleIdentifier=app["CFBundleIdentifier"] + ".helper",
              CFBundleName="BrewPeekHelper", CFBundleDisplayName="BrewPeek",
              CFBundleExecutable="BrewPeekHelper", LSUIElement=True, LSMultipleInstancesProhibited=True)
Path(sys.argv[2]).write_bytes(plistlib.dumps(helper))
PY
codesign --force --sign - "$helper"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

mkdir -p dist
# Replace the previous generated bundle only after the new bundle passes verification.
rm -rf dist/BrewPeek.app
mv "$app" dist/BrewPeek.app
printf 'Built dist/BrewPeek.app\n'
