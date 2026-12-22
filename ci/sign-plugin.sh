#!/bin/bash
# Called only from ci/sign.sh with its temporary keychain already unlocked.
set -euo pipefail
umask 077
product=$1
version=$2
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
work=$(mktemp -d "$RUNNER_TEMP/module.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
binary="$work/$product-$version-plugin-v1-arm64.dylib"
mv "$RUNNER_TEMP/ready-plugin.dylib" "$binary"
identifier="com.thezensuite.ZenSuite.plugin.$product.api1.v$version"
codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --identifier "$identifier" "$binary"
lipo "$binary" -verify_arch arm64 x86_64
codesign --verify --all-architectures --strict "$binary"
ditto -c -k --keepParent "$binary" "$work/plugin.zip"
xcrun notarytool submit "$work/plugin.zip" --key "$ASC_KEY_FILE" --key-id "$ASC_KEY_ID" \
    --issuer "$ASC_ISSUER_ID" --wait --timeout 30m --output-format plist > "$work/receipt.plist"
plutil -p "$work/receipt.plist"
test "$(plutil -extract status raw -o - "$work/receipt.plist")" = Accepted
mv "$binary" "$RUNNER_TEMP/accepted-plugin.dylib"
