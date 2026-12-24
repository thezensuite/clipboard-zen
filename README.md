<p align="center"><img src="Resources/AppIcon.png" width="108" alt="ClipboardZen icon"></p>
<h1 align="center">ClipboardZen</h1>
<p align="center">Search, preview and reuse your clipboard history on macOS.</p>
<p align="center">macOS 14+ · Apple silicon · English · GPL-3.0-only</p>

![ClipboardZen showing sample clips and a link preview](docs/preview.png)

## Download

<!-- current-downloads -->
[Latest release and downloads](https://github.com/thezensuite/clipboard-zen/releases/latest)
<!-- /current-downloads -->

**Moving from v0.3.4 or earlier?** Quit the previous app, disable its login item and install ClipboardZen manually. This build uses a new bundle ID. Settings, exclusions and encrypted history stay with the previous installation. Review exclusions before turning recording back on. Check Accessibility and launch at login after installation.

## Get started

1. Open the DMG and drag ClipboardZen to Applications. Launch it from there.
2. Open Privacy and add apps you want to exclude before recording anything.
3. Turn on **Save clipboard history** in Clipboard. Only new copies are collected.
4. Copy a few items. Press Shift-Command-V or click the overlapping squares in the menu bar to open the picker. Right-click the menu bar icon for settings and Quit.
5. Check the footer before pressing Return. **Paste to** names the destination app. **Copy · Then ⌘V** puts the selection on the clipboard for manual paste.

Search also finds words inside copied images. For example, type a store name to find a screenshot of a receipt. Selecting the result still pastes the original image. No extra setup is needed.

Copy an image file in Finder and it appears once in **All**. Once processed, the same item appears in both **Files** and **Images**. Search by filename or words in the picture. Selecting it pastes the original file reference. An image-only selection stays together, and a mixed selection stays under **Files**.

Direct paste is optional. Check Accessibility in System Settings. On macOS 27.0–27.2 look for Device Control and Data Access. On systems with the [macOS 27.3 permission changes](https://developer.apple.com/news/?id=oqng0zjk), check the intended destination under System & App Protection Override. Limit access to the apps you need.

Direct paste checks that the original app and window are still focused when you release the shortcut. If the window changes or macOS cannot identify it, follow the brief message and use Command-V in the intended window. If the clipboard changes, select the clip again. Missing files leave the picker open and the clipboard untouched.

Change the shortcut if an app uses it for plain-text paste. Use the menu bar only option to release the shortcut entirely.

| Keys | Action |
| --- | --- |
| ↑ / ↓ | Select |
| Return or click | Paste or copy |
| Shift-Return | Use plain text for text and links |
| Command-1 through 9 | Use a numbered result |
| Space with empty search, Tab while searching | Toggle preview |
| Command-P | Pin or unpin |
| Command-Delete | Remove selected item |
| Command-comma | Settings |
| Escape | Close |

## Privacy and limits

History is off at first launch. Recording checks the pasteboard every 350 ms and once just before the picker opens. Very rapid copies can be missed. App attribution uses the frontmost app at observation time, so exclusions are best effort. Pause recording before handling sensitive data. Standard concealed, transient and auto-generated markers are skipped. Unmarked secrets can still be saved.

**Privacy → Ignore sensitive content** is on by default. It skips a new copy when local rules recognize a supported credential, a private key header or a payment card number. You can still paste directly with Command-V. Switching this off keeps app exclusions and protected clipboard markers in effect. Changing the setting never deletes existing history.

- The rules check common GitHub, OpenAI, Anthropic, AWS, Google and Stripe formats, PEM and OpenPGP private key headers, and common card prefixes and lengths with a Luhn checksum. They do not guess passwords or filter short verification codes.
- New images and large copies wait in memory while checked. The same rules cover text recognized by Apple Vision before it is shortened for search. A match skips the entire copy, including its preview and any other selected Finder images. Turning off recording or quitting discards pending checks.
- Detection is best effort. An unsupported format, an unreadable file or an OCR error can leave a sensitive item in history. Only eligible Finder image selections are opened for recognition. If you need to keep something out of history, pause recording before copying it.

While an image is being checked, you can still find later text copies as soon as their own checks finish. To leave the pending image out of history, choose **Skip Copy**. This skips the entire selection if you copied several files together. It leaves the current system clipboard and earlier clips unchanged.

If the standard image check fails, ClipboardZen tries Apple Vision’s fast mode once on your Mac. Fast mode can still find searchable words and flag sensitive text, but supports fewer languages. A warning in the picker and **Privacy** tells you when the check was incomplete. A triangle marks each affected copy, including any saved after a partial scan.

An image can remain in history even if search misses it. Choose **Pause** in the picker to stop recording, review the marked items, and remove any unwanted clip with Command-Delete. A successful standard check that finds no text shows no warning.

Right-click the menu bar icon and choose **Pause for 10 Minutes** or **Pause Until Resumed**. You can still search history. The pause survives relaunch. Resume from the menu, picker or settings. Only copies made after recording resumes are eligible.

The local archive uses AES-GCM with a key in the login Keychain. App preferences including excluded bundle IDs use UserDefaults. The app has no sync or analytics. Turning off recording keeps existing history.

While recording, Apple Vision reads text in new and previously saved images on this Mac, one image at a time. Results can take a moment and may miss small or unclear text. Up to 4,096 recognized characters per image stay with the clip in the encrypted archive. This search metadata does not count toward the clipboard content limit. Pausing or disabling recording stops recognition. Removing an image also removes its search text.

Under Privacy, **Clear Unpinned History** keeps pins. **Clear All History** includes them. Neither clears the system clipboard. Pins use space but do not expire by age or count. The app blocks a size limit smaller than your pins. If reducing a limit or unpinning would remove clips, review the count before confirming. Normal expiry and incoming copies still remove older unpinned items automatically.

File copies store references. Only newly copied Finder image files are read for search, and only when available locally (up to 10 MiB each). Network volumes, symbolic links and cloud placeholders are skipped. Older file references are never opened automatically for indexing. Copy a file again to refresh its search results. A small thumbnail and up to 4,096 recognized characters per selection stay in encrypted history until the clip is removed, even if the original file changes or disappears. Pasting still requires the original file.

Direct image copies use PNG or TIFF. Individual clipboard items above 10 MiB are skipped. Rich text preservation is limited to RTF.

## Updates

Under Settings → System, use Check Now or enable automatic updates. Sparkle checks GitHub Releases daily and can install downloaded updates when you quit. Both the feed and DMG carry EdDSA signatures. Clipboard data stays local.

## Testing

See the [end-to-end test guide](Tests/E2E.md) for Smoke, Full and individual cases. Use `./Tests/Live/editor.sh` for two disposable editor windows. Check the clipboard safeguards before copying anything.

Run `./Tests/Live/window-guard.sh` on an idle Mac from a terminal with Accessibility access. The test opens a temporary app with two windows and moves focus between them. It checks that the same window passes the direct paste check and a different window fails it. The test does not read or write the system clipboard or send a paste shortcut.

## Build

Run `swift test` with Xcode 15.3 or newer, then `./build.sh` to produce a native-architecture app and DMG in dist. The tests use separate named pasteboards. Run `dist/ClipboardZen.app/Contents/MacOS/ClipboardZen --demo` for a sample panel without clipboard capture. Demo mode skips update checks.

For your own distribution, configure your own Sparkle key, bundle ID, feed and release URLs before building. The release script expects a matching private key in the login Keychain under the configured signing account. Never commit a private key.

### Shared interface

Left-click opens clipboard history. Right-click or Control-click opens the menu. Press ⌘, from the panel or choose **Settings…**. Each settings session starts on **Clipboard** and ends with **System**. Press Escape to dismiss the panel without selecting anything.

The app pins [ZenKit](https://github.com/thezensuite/zen-kit) in Swift Package Manager. Follow the [design conventions](https://github.com/thezensuite/zen-kit/blob/4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14/DESIGN.md) for shared controls and icon exports. Product behavior stays in this repository. See [ZenApp.json](ZenApp.json) and [the light and dark settings snapshots](Tests/References).

Run `swift test` for the logic and offscreen UI tests. CI runs on macOS 15, 26 and 27. Each host renders synthetic views and compares its reviewed [reference set](https://github.com/thezensuite/zen-kit/blob/4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14/DESIGN.md#compatibility) when present. Run `python3 -B Tests/verify_app.py` after resolving dependencies to check metadata, the icon master and tracked text. [Device E2E](Tests/E2E.md) is separate.

### App identity

The standalone app uses `com.thezensuite.ClipboardZen` for preferences, encrypted history and the Keychain service. The embedded module has its own storage. Never reset a key to recover a locked archive.

### Release automation

Releases are explicit. Follow the [release workflow](ci/README.md) to rehearse a signed and notarized build, then publish the same verified files. Merging into `main` does not publish an update.

For a local rehearsal, run `./release.py patch` on a clean feature branch with the existing Sparkle key. To submit a local candidate to Apple without publishing, set `SIGN_IDENTITY` to the full Developer ID Application identity and `NOTARY_PROFILE` to the name of a local notarytool Keychain profile, then run `./release.py patch --notarize`. The script verifies the stapled DMG before generating the checksum and Sparkle signatures. Keep local artifacts in `dist/releases/`. The legacy local publication command requires direct branch updates and is incompatible with protected main.

## License

Starting with v0.3.1, ClipboardZen is licensed under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`). Earlier releases through v0.3.0 retain their MIT terms. The [notices](NOTICE) preserve the original copyright and permission notice.

For the corresponding source, open the [release for your version](https://github.com/thezensuite/clipboard-zen/releases) and download **Source code (zip)** or **Source code (tar.gz)**. The app includes the license and notices for ClipboardZen, ZenKit and Sparkle in `Contents/Resources`.

---

Part of [Zen Suite](https://github.com/thezensuite).

## Standalone app and library

The ClipboardZen executable and an embedding host use the same ClipboardModule library product.
Import ClipboardModule and ZenModule, then register ClipboardModule() with ZenModuleHost.
Registration is inert. Start shared services once in the host, enable the module explicitly,
and await disable or shutdown before discarding it. Embedded settings use an isolated domain.
The standalone launcher retains the existing app identity, updater and settings.
Use the full ZenKit revision in Package.swift across all feature dependencies until the module API is tagged.

## Mac architectures

New builds produce one universal DMG for Apple silicon and Intel Macs.
Earlier downloads with `-arm64.dmg` require Apple silicon. The minimum macOS
version and existing update feed are unchanged.

### Optional product events

This build does not enable product events. If explicitly configured, ClipboardZen reports a verified action directly through ZenKit with a standalone or plug-in label. Standalone launch is a separate event. The shared random ID comes from the signed host's local Keychain group. The legacy Suite notification path is mutually exclusive with direct delivery. See [ZenKit configuration](https://github.com/thezensuite/zen-kit/blob/4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14/PRODUCT_EVENTS.md).
