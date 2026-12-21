# Releasing from protected main

Product changes on protected main request a patch rehearsal automatically.
The dispatcher cannot publish. Inspect the separate signing run and record
its ID. Documentation, test and workflow changes alone do not trigger signing.
For manual recovery, check existing runs and Apple submissions first. Use
the explicit **publish** operation only after approving the verified bytes
for the current main commit. Never rerun signing to repair a website delay.

## Product identity

Build and verify `ClipboardZen.app/Contents/MacOS/ClipboardZen` from `thezensuite/clipboard-zen`. The DMG, checksum and API 1 plugin use the ClipboardZen product name. Match the bundle ID in ZenApp.json when updating the external release controller and plugin catalog. The signed production feed is `appcast-v2.xml`, mirrored to `appcast.xml`.

## One-time setup

1. Require a PR, resolved conversations and the three existing GitHub Actions matrix checks on main, including for administrators. Disable force pushes, deletion and direct pushes. For a solo maintainer zero external approvals allows merging your own PR. Require independent review if other people gain write access.
2. Use an environment named `release` with only the branch `main` permitted. Do not add a tag pattern. Keep default workflow permissions read-only. Leave the repository variable `ZEN_AUTO_RELEASE` unset during setup.
3. Review the pinned release workflow and Apple signing action. Grant this repository access to the selected-repository organization secret `ZEN_APPLE_ENVELOPE_V1`. Enroll the existing Apple identity on the trusted signing Mac. Keep `ZEN_APPLE_RELEASE_KEY_V1` and this product's original `SPARKLE_PRIVATE_KEY` in the main-only `release` environment. Never put private values in Git, logs, a chat or a shell argument.

The standalone workflow explicitly forwards all three secret names to the reusable workflow. Its signing job resolves both private keys from the protected environment in separate steps. The plugin job uses the same Apple action from the pinned SDK directory. Only the standalone update step receives Sparkle credentials.

Keep the existing Apple fields until a nonpublishing rehearsal of the migrated main commit passes signing, notarization, stapling, Gatekeeper and update verification. Both signers require the shared identity and cannot fall back to the individual Apple fields.

The hosted workflow uses the existing release secret. A change to `sparkleSigningAccount` in ZenApp.json does not move local Keychain entries. Before signing locally, verify the configured account has the matching public key. Never generate a replacement. The following optional Bash example uses the pinned Sparkle tool from a trusted, resolved checkout. It exports this app's key only for the duration of the upload. Run it yourself once per product, only after verifying the target.

~~~bash
(
    set -euo pipefail
    umask 077
    repo=$(plutil -extract repository raw ZenApp.json)
    test "$(gh repo view --json nameWithOwner --jq .nameWithOwner)" = "$repo"
    account=$(plutil -extract sparkleSigningAccount raw ZenApp.json)
    tool=.build/artifacts/zen-kit/Sparkle/bin/generate_keys
    test "$("$tool" --account "$account" -p)" = "$(plutil -extract SUPublicEDKey raw Info.plist)"
    tmp=$(mktemp -d)
    trap 'rm -f "$tmp/update-key"; rmdir "$tmp"' EXIT
    "$tool" --account "$account" -x "$tmp/update-key"
    gh secret set SPARKLE_PRIVATE_KEY --repo "$repo" --env release < "$tmp/update-key"
)
~~~

## Manual release

A merge never publishes an app. Pull requests exercise all supported CI platforms. A release reuses the successful checks only when the Git tree of each tested checkout matches the current protected main. Otherwise it runs the full matrix. No PR archive is used to build the app.

1. Open Actions and run the build workflow on main. Select **rehearse**, the desired patch, minor or major increment, and the latest stable tag including its v prefix. For unattended use supply the expected main SHA. The default **test** operation has no release authority.
2. Confirm the signing job passed. Rehearsal builds a fresh archive, verifies the digest on an isolated signing Mac, notarizes the disk image, checks Gatekeeper and signs the feed and update. It does not publish. Record the run ID from the Actions URL.
3. Run **publish** with that ID, the same main commit, previous tag and bump. A Linux job checks the successful signing run and manifest, verifies the four draft assets and promotes the rehearsed files. It refuses stale commits, changed tags, existing drafts or releases, mismatched versions and expired artifacts.
4. Confirm the public tag, checksum, stapled ticket, Gatekeeper assessment, Sparkle signatures and website links. A new release requires a new commit.

Both XML files must contain the same signed feed for the current bundle ID. Marketing versions increase independently per app. Sparkle builds preserve the previous patch sequence, reserving 1,000 patch slots per minor and 1,000 minors per major. No version commit is needed.

## Recovery

- Re-run failed jobs for runner shortages. Signing reuses the exact uploaded candidate ID and digest. Inspect Apple submission history before repeating a timed-out submission.
- Publish only a successful rehearsal of the same SHA. The artifact expires after seven days. If absent, rehearse again. If a draft or tag exists, inspect it before recovery. Never force a tag or overwrite a published asset.
- For a regression, merge a fix or revert and ship a higher version. Do not downgrade the feed.
- Run the two local suites with `python3 -B Tests/test_delivery.py` and `python3 -B Tests/test_release.py`. Keep the app check and release workflow pinned to the same reviewed zen-workflows commit.

## Parallel Zen Suite plugin

On the first standalone rehearsal attempt, the optional `plugin-plan` job
exports the protected commit, previous tag and exact version from the app
planner. A separate **Zen Suite plugin** run reads only the marker name.
It builds, signs and notarizes the module independently. Two clean Macs
load the signed file on Intel and Apple silicon. No app job waits for it.

Plugin runs queue in one group. If the plugin finishes first, the
publication event selects its artifact by commit, version, producer run,
attempt, artifact ID and SHA-256. If publication finishes first, the
producer checks the live tag again after both load checks. In either order
the pinned SDK rechecks the stable release and bytes before upload. The
registry receives a notification only after a successful attachment.

If either workflow fails, inspect the app, plugin jobs, Apple submissions
and release assets before recovery. Never rerun signing to retry an upload.
On protected main, dispatch `plugin.yml` with `operation=attach` to reuse
verified bytes or explicitly backfill the latest stable release when no
usable artifact remains. Check for a pending producer first. An existing
asset is never replaced. Candidates expire after seven days.

For a separate nonpublishing test, use `operation=rehearse` and a successful
`standalone_run` on this protected commit. The reserved version `0.0.0` is
excluded from publication. Keep `ci/plugin_parallel.py` identical to the
reviewed Zen Suite `Tools/Plugins/parallel.py` when updating the SDK.
