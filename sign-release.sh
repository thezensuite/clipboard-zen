#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export LC_ALL=C
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
product=$(plutil -extract product raw ZenApp.json)
asset="$product-$version.dmg"
test "$(uname -m)" = arm64
case "${1:-release}" in
    release)
        name="release/$asset"
        ./notarize.sh verify-image "dist/$name"
        ;;
    dev)
        name="$asset"
        ;;
    *) echo "Usage: ./sign-release.sh [dev|release]" >&2; exit 2 ;;
esac
out="dist/$(dirname "$name")"
(cd "$out" && shasum -a 256 -c "$asset.sha256")
tools=$(dirname "$(find .build/artifacts -name generate_appcast -type f -print -quit)")
bundle=$(plutil -extract CFBundleIdentifier raw Info.plist)
# Keep the existing signing key. Only the generated feed follows the new bundle ID.
account=$(plutil -extract sparkleSigningAccount raw ZenApp.json)
expected=$(plutil -extract SUPublicEDKey raw Info.plist)
test "$("$tools/generate_keys" --account "$account" -p)" = "$expected"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp "dist/$name" "$stage/"
base="https://github.com/thezensuite/clipboard-zen/releases/download/v$version"
"$tools/generate_appcast" --account "$account" --download-url-prefix "$base/" "$stage"
grep -Fq "$base/$asset" "$stage/appcast.xml"
grep -Fq "<sparkle:bundleIdentifier>$bundle</sparkle:bundleIdentifier>" "$stage/appcast.xml"
grep -q 'sparkle:edSignature=' "$stage/appcast.xml"
signature=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$stage/appcast.xml")
"$tools/sign_update" --account "$account" --verify "$stage/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$stage/$asset" "$signature"
mv "$stage/appcast.xml" "$out/appcast.xml"
