#!/bin/bash
# Runs only on the fresh signing runner, after checking the unsigned artifact.
set -euo pipefail
umask 077
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
[[ "${GITHUB_REF:-}" == refs/heads/main && "${GITHUB_REPOSITORY:-}" == "$(plutil -extract repository raw ZenApp.json)" ]]
export LC_ALL=C
: "${APPLE_P12_BASE64:?}" "${APPLE_P12_PASSWORD:?}" "${APPLE_TEAM_ID:?}"
: "${ASC_KEY_BASE64:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${RUNNER_TEMP:?}"
[[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]
private=$(mktemp -d "$RUNNER_TEMP/sign.XXXXXXXX")
chain="$private/signing.keychain-db"
password=$(openssl rand -hex 32)
plugin_pid=""
cleanup() {
    if [[ -n "$plugin_pid" ]]; then wait "$plugin_pid" || true; fi
    security delete-keychain "$chain" >/dev/null 2>&1 || true
    rm -f "$private/signing.p12" "$private/key.p8"
}
trap cleanup EXIT
printf '%s' "$APPLE_P12_BASE64" | base64 -D > "$private/signing.p12"
printf '%s' "$ASC_KEY_BASE64" | base64 -D > "$private/key.p8"
unset APPLE_P12_BASE64 ASC_KEY_BASE64
security create-keychain -p "$password" "$chain"
security set-keychain-settings -lut 21600 "$chain"
security unlock-keychain -p "$password" "$chain"
# Populate the temporary keychain before the leaf, without changing trust settings.
security import "$RUNNER_TEMP/DeveloperIDG2CA.cer" -k "$chain" >/dev/null
security import "$private/signing.p12" -k "$chain" -P "$APPLE_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
unset APPLE_P12_PASSWORD
rm -f "$private/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
security list-keychains -d user -s "$chain"
identity=$(security find-identity -v -p codesigning "$chain" | awk -F'"' '$2 ~ /^Developer ID Application:/ {print $2}')
[[ "$identity" != *$'\n'* && "$identity" == *" ($APPLE_TEAM_ID)" ]] || {
    echo "Expected one valid Developer ID Application identity for the configured team" >&2
    exit 1
}
export SIGN_IDENTITY="$identity" ASC_KEY_FILE="$private/key.p8"
ci/notarize.sh check
name=$(plutil -extract product raw ZenApp.json)
app="$RUNNER_TEMP/image/$name.app"
dmg=$(python3 -B ci/delivery.py filename)
if [[ -f "$RUNNER_TEMP/ready-plugin.dylib" ]]; then
    version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
    bash ci/sign-plugin.sh "$name" "$version" &
    plugin_pid=$!
fi
ci/notarize.sh sign-app "$app"
ln -s /Applications "$RUNNER_TEMP/image/Applications"
mkdir "$RUNNER_TEMP/final"
hdiutil create -quiet -format UDZO -fs HFS+ -volname "$name" -srcfolder "$RUNNER_TEMP/image" "$RUNNER_TEMP/final/$dmg"
ci/notarize.sh submit "$RUNNER_TEMP/final/$dmg"
python3 -B ci/delivery.py validate
if [[ -n "$plugin_pid" ]]; then
    if ! wait "$plugin_pid"; then
        echo "::warning::Plugin signing or notarization failed. Inspect Apple submissions before backfill."
    fi
    plugin_pid=""
fi
