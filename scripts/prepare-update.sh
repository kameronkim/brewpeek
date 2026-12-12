#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
scripts/build-app.sh
app="dist/BrewPeek.app"
plist="$app/Contents/Info.plist"
tools=".build/artifacts/sparkle/Sparkle/bin"
account=BrewPeek
key="$("$tools/generate_keys" --account "$account" -p)"
if [[ "$(plutil -extract SUPublicEDKey raw "$plist")" != "$key" ]]; then
  echo "The build's update key does not match the BrewPeek signing key." >&2
  exit 1
fi

version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
xcrun lipo "$app/Contents/MacOS/BrewPeek" -verify_arch arm64
archive="BrewPeek-v${version}-macOS-arm64.zip"
release="https://github.com/kameronkim/brewpeek/releases"
destination="dist/update-v$version"
if [[ -e "$destination" ]]; then
  echo "An update is already prepared at $destination." >&2
  exit 1
fi

staging="$(mktemp -d dist/.update.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$staging/$archive"
"$tools/generate_appcast" --account "$account" \
  --download-url-prefix "$release/download/v$version/" --link "$release/tag/v$version" "$staging"
feed="$staging/appcast.xml"
signature="$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")"
"$tools/sign_update" --account "$account" --verify "$feed"
"$tools/sign_update" --account "$account" --verify "$staging/$archive" "$signature"
# Reserve the versioned output directory only after both files have passed verification.
mkdir "$destination"
mv "$staging/$archive" "$feed" "$destination/"
printf 'Prepared %s\n' "$destination"
