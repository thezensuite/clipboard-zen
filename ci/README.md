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

1. Require a PR, resolved conversations and the five GitHub Actions matrix checks on main, including for administrators. Disable force pushes, deletion and direct pushes. For a solo maintainer zero external approvals allows merging your own PR. Require independent review if other people gain write access.
2. Use an environment named `release` with only the branch `main` permitted. Do not add a tag pattern. Keep default workflow permissions read-only. Leave the repository variable `ZEN_AUTO_RELEASE` unset during setup.
3. Review the pinned release workflow and Apple signing action. Grant this repository access to the selected-repository organization secret `ZEN_APPLE_ENVELOPE_V1`. Enroll the existing Apple identity on the trusted signing Mac. Keep `ZEN_APPLE_RELEASE_KEY_V1` and this product's original `SPARKLE_PRIVATE_KEY` in the main-only `release` environment. Never put private values in Git, logs, a chat or a shell argument.

The standalone workflow explicitly forwards all three secret names to the reusable workflow. Its signing job resolves both private keys from the protected environment in separate steps. Manual plugin backfill uses the same Apple action from the pinned SDK directory. Only the standalone update step receives Sparkle credentials.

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

- For a runner shortage, check the exact attempt and job annotations. An unassigned
  signer has no runner ID or executed steps. A candidate archive alone proves only
  preparation. Never promote it. If signing started, inspect the Apple submission
  history and existing artifacts before any recovery.
- A partial retry can reuse the app candidate but deliberately suppresses plugin
  signing. For a full paired rehearsal, use a fresh reviewed main revision or
  recover the plugin separately after a stable release. Keep the existing
  duplicate-submission guard in place.
- Publish only a successful rehearsal of the same SHA. The artifact expires after seven days. If absent, rehearse again. If a draft or tag exists, inspect it before recovery. Never force a tag or overwrite a published asset.
- For a regression, merge a fix or revert and ship a higher version. Do not downgrade the feed.
- Run the two local suites with `python3 -B Tests/test_delivery.py` and `python3 -B Tests/test_release.py`. Keep the app check and release workflow pinned to the same reviewed zen-workflows commit.

## Four-Mac utility delivery

The normal path reuses all five PR checks only for a matching Git tree on
protected main. Missing or stale evidence triggers the full test matrix.
These checks are separate from the four delivery jobs.

1. One Mac builds the app and API 1 plugin concurrently in separate directories
   from the same commit and planned version. It fetches the pinned public SDK
   without credentials. One candidate archive carries both files.
2. A fresh Mac verifies the archive, removes the module from the disk image
   input and opens the release keychain once. Apple submissions can overlap.
   Only the standalone update step receives Sparkle credentials. The verified
   manifest covers the app files and any accepted module. App promotion checks
   the entire manifest but uploads only the original standalone files.
3. After rehearsal, a read-only Linux job checks the manifest and stages the
   signed module by artifact ID. Two independent Macs load those exact bytes
   with a clean host, one on Apple silicon and one on Intel. Neither receives
   release credentials. The app can be promoted while these checks run.

Plugin build or notarization failure leaves an app-only candidate. An invalid
archive or changed manifest stops promotion. The shared jobs wait for both
tasks, so a slow submission can delay a rehearsal. A runner failure affects
both tasks on that runner. Repeated rehearsals of the same SHA skip automatic
plugin submission. Inspect the original run before recovery.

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
excluded from publication.

Keep `ci/paired.py`, `ci/sign-plugin.sh` and `ci/plugin_parallel.py` identical
to `paired.py`, `sign-plugin.sh` and `parallel.py` in Zen Suite's
`Tools/Plugins/`. Update the SDK revision in both workflows and in
`ci/paired.py` together.
