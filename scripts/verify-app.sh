#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
app=dist/BrewPeek.app/Contents
resources="$app/Resources"
plist="$app/Info.plist"
helper="$app/Library/LoginItems/BrewPeekHelper.app"
helper_binary="$helper/Contents/MacOS/BrewPeekHelper"

for binary in "$app/MacOS/BrewPeek" "$app/MacOS/BrewPeekAskpass" "$helper_binary" "$app/Frameworks/Sparkle.framework/Sparkle"; do
  [[ -x "$binary" ]] || { echo "Missing executable: $binary" >&2; exit 1; }
  xcrun lipo "$binary" -verify_arch arm64
done
codesign --verify --strict "$helper"
if xcrun otool -L "$helper_binary" | grep -Eq '(WebKit|Sparkle)\.framework'; then
  echo "Unexpected UI or updater dependency in the menu bar helper" >&2
  exit 1
fi
diff -rq -x '.*' BrewPeek/Web "$resources/Web"
for locale in en ko; do
  cmp "BrewPeek/Resources/$locale.lproj/Localizable.strings" "$resources/$locale.lproj/Localizable.strings"
  cmp "$resources/$locale.lproj/Localizable.strings" "$helper/Contents/Resources/$locale.lproj/Localizable.strings"
done
[[ -s "$resources/Assets.car" ]] || { echo "Missing compiled assets" >&2; exit 1; }

/usr/bin/python3 - "$plist" "$helper/Contents/Info.plist" <<'PY'
import base64, plistlib, re, sys
from pathlib import Path

info = plistlib.loads(Path(sys.argv[1]).read_bytes())
helper = plistlib.loads(Path(sys.argv[2]).read_bytes())
if (helper.get("CFBundleIdentifier") != info["CFBundleIdentifier"] + ".helper"
    or helper.get("CFBundleExecutable") != "BrewPeekHelper" or helper.get("LSUIElement") is not True
    or any(helper.get(key) != info[key] for key in ("CFBundleVersion", "CFBundleShortVersionString", "LSMinimumSystemVersion"))):
    sys.exit("Unexpected menu bar helper configuration")
version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not re.fullmatch(r"[1-9][0-9]*", build):
    sys.exit("Invalid app version or build number")
if info["CFBundleIdentifier"] != "com.kameronkim.brewpeek":
    sys.exit("Unexpected bundle identifier")
if info["SUFeedURL"] != "https://raw.githubusercontent.com/kameronkim/brewpeek/main/appcast.xml":
    sys.exit("Unexpected Sparkle feed")
if info["SURequireSignedFeed"] is not True or info["SUVerifyUpdateBeforeExtraction"] is not True:
    sys.exit("Sparkle signature verification must be enabled")
if len(base64.b64decode(info["SUPublicEDKey"], validate=True)) != 32:
    sys.exit("Invalid Sparkle public key")
print(f"BrewPeek {version} (build {build}) · arm64")
PY
