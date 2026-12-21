"""Exercise the release path without using a real key, display or GitHub account."""

import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import release as r


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        silence = patch("builtins.print")
        silence.start()
        self.addCleanup(silence.stop)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for name in r.METADATA:
            (self.root / name).write_bytes((r.ROOT / name).read_bytes())
        self.original = r.info(self.root)
        self.version = r.next_version(self.original[r.VERSION], "patch")
        self.tag = "v" + self.version
        self.out = self.root / "dist/releases/candidate"
        self.out.mkdir(parents=True)

    def test_update_identity(self):
        spec = json.loads((r.ROOT / "ZenApp.json").read_text())
        self.assertEqual(r.REPO, "thezensuite/clipboard-zen")
        self.assertEqual(spec["repository"], r.REPO)
        self.assertEqual(spec["product"], "ClipboardZen")
        self.assertEqual(spec["product"], r.APP)
        for field in ("CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"):
            self.assertEqual(self.original[field], r.APP)
        self.assertEqual(spec["sparkleSigningAccount"], "dev.chanjeon.ClipboardZen")
        self.assertEqual(r.files("1.2.3")[0], "ClipboardZen-1.2.3.dmg")
        self.assertEqual(spec["bundleID"], self.original["CFBundleIdentifier"])
        self.assertEqual(self.original["SUFeedURL"], r.BASE + "/releases/latest/download/appcast.xml")
        self.assertIn(r.BASE + "/releases/download/v$version", (r.ROOT / "sign-release.sh").read_text())
        self.assertEqual(self.original["CFBundleIdentifier"], "com.thezensuite.ClipboardZen")
        self.assertEqual(self.original["SUPublicEDKey"], "89NcZn3DP8VsS7xpusNxZi8Kjx6nlfKrELkvd22MbrI=")
        migration = (r.ROOT / "Sources/App/BundleMigration.swift").read_text()
        self.assertIn(f'static let previous = "{spec["sparkleSigningAccount"]}"', migration)
        self.assertIn(f'static let current = "{spec["bundleID"]}"', migration)
        script = (r.ROOT / "sign-release.sh").read_text()
        self.assertIn("plutil -extract sparkleSigningAccount raw ZenApp.json", script)
        self.assertIn("<sparkle:bundleIdentifier>$bundle</sparkle:bundleIdentifier>", script)

    def test_publication_checks_previous_bundle(self):
        with patch.object(r, "git", return_value=plistlib.dumps(self.original).decode()):
            r.check_previous_identity("v0.1.0", self.original)
            with self.assertRaisesRegex(ValueError, "Bundle ID changed"):
                r.check_previous_identity("v0.1.0", dict(self.original, CFBundleIdentifier="other.id"))

    def test_stable_versions_only(self):
        for request, expected in [("patch", "1.9.10"), ("minor", "1.10.0"),
                                  ("major", "2.0.0"), ("3.4.5", "3.4.5")]:
            self.assertEqual(r.next_version("1.9.9", request), expected)
        for invalid in ("", "v1.2.3", "1.9.9", "1.9.8", "2.0.0-rc", "2.01.0", "2.0.0/"):
            with self.subTest(request=invalid), self.assertRaises(ValueError):
                r.next_version("1.9.9", invalid)

    def test_metadata_and_links(self):
        original = self.original.copy()
        updated = r.bump(self.root, self.version)
        self.assertEqual(int(updated[r.BUILD]), int(original[r.BUILD]) + 1)
        self.assertEqual(updated[r.VERSION], self.version)
        self.assertEqual({k for k in updated if original[k] != updated[k]}, {r.BUILD, r.VERSION})
        self.assertEqual(plistlib.loads((self.root / "Info.plist").read_bytes()), updated)
        readme = (self.root / "README.md").read_text()
        for f in r.files(self.version)[:2]:
            self.assertIn(f"{r.BASE}/releases/download/{self.tag}/{f})", readme)
        self.assertIn("Download ClipboardZen " + self.version, readme)
        before = (r.ROOT / "README.md").read_text().split("<!-- /current-downloads -->")[1]
        self.assertEqual(readme.split("<!-- /current-downloads -->")[1], before)

    def test_broken_download_link_leaves_both_files_unchanged(self):
        doc = self.root / "README.md"
        doc.write_text("Missing downloads")
        with self.assertRaises(ValueError):
            r.bump(self.root, self.version)
        self.assertEqual(r.info(self.root), self.original)
        self.assertEqual(doc.read_text(), "Missing downloads")

    def test_licenses_in_release_bundle(self):
        self.assertEqual(r.digest(r.ROOT / "LICENSE"),
                         "3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986")
        notice = (r.ROOT / "NOTICE").read_text()
        self.assertIn("SPDX-License-Identifier: GPL-3.0-only", notice)
        self.assertIn("MIT License", notice)
        self.assertIn(r.BASE + "/releases", notice)
        self.assertIn("GPL-3.0-only", self.original["NSHumanReadableCopyright"])

        kit = self.root / ".build/checkouts/zen-kit"
        kit.mkdir(parents=True)
        (kit / "LICENSE").write_text("ZenKit notice")
        resources = self.root / "Resources"
        resources.mkdir()
        for name in ("LICENSE", "NOTICE"):
            data = (r.ROOT / name).read_bytes()
            (self.root / name).write_bytes(data)
            (resources / f"{name}.txt").write_bytes(data)
        (resources / "ZenKit-LICENSE.txt").write_text("ZenKit notice")
        (resources / "Sparkle-LICENSE.txt").write_text("Sparkle notice")
        r.verify_licenses(self.root, resources)
        for file in resources.iterdir():
            with self.subTest(file=file.name):
                original = file.read_bytes()
                file.write_bytes(b"")
                with self.assertRaises(ValueError):
                    r.verify_licenses(self.root, resources)
                file.write_bytes(original)

    def test_rehearsal_never_publishes(self):
        with patch.object(r, "clean_head", return_value="abc"), patch.object(r, "run"), \
                patch.object(r, "build", return_value=self.out) as build, patch.object(r, "publish") as publish, \
                patch.object(r, "bump") as bump, patch.object(r, "api") as api, \
                patch.object(sys, "argv", ["release.py", "patch"]):
            r.main()
            build.assert_called_once_with(self.version, notarized=False)
            publish.assert_not_called()
            bump.assert_not_called()
            api.assert_not_called()

    def test_notarized_rehearsal_does_not_publish(self):
        with patch.object(r, "clean_head", return_value="abc"), patch.object(r, "run") as run, \
                patch.object(r, "build", return_value=self.out) as build, patch.object(r, "publish") as publish, \
                patch.object(r, "api") as api, patch.object(sys, "argv", ["release.py", "patch", "--notarize"]):
            r.main()
            run.assert_any_call("./notarize.sh", "check")
            build.assert_called_once_with(self.version, notarized=True)
            publish.assert_not_called()
            api.assert_not_called()

    def test_publication_requires_notarized_build_before_version_commit(self):
        notes = self.root / "notes.md"
        notes.write_text("Test release")

        def previous_tag(command, *args):
            if command == "show":
                return plistlib.dumps(self.original).decode()
            self.assertEqual(command, "ls-remote")
            return ""

        with patch.object(sys, "argv", ["release.py", "patch", "--publish", "--notes", str(notes)]), \
                patch.object(r, "run"), patch.object(r, "clean_head", return_value="abc"), \
                patch.object(r, "check_remote", return_value="feature"), patch.object(r, "git", side_effect=previous_tag), \
                patch.object(r, "api", return_value={"tag_name": "v" + self.original[r.VERSION]}), \
                patch.object(r, "release_for", return_value=None), patch.object(r, "bump") as bump, \
                patch.object(r, "build", side_effect=ValueError("Rejected")) as build, \
                patch.object(r, "publish") as publish:
            with self.assertRaisesRegex(ValueError, "Rejected"):
                r.main()
            build.assert_called_once_with(self.version, notarized=True)
            bump.assert_not_called()
            publish.assert_not_called()

    def test_package_keeps_development_images_out_of_release(self):
        for notarized, mode, folder in [(True, "release", "dist/release"), (False, "dev", "dist")]:
            with self.subTest(mode=mode), patch.object(r, "run") as run, patch.object(r, "verify"), \
                    patch.object(r, "verify_payload") as verify:
                dist = r.package(self.root, self.original, notarized=notarized)
                self.assertEqual(dist, self.root / folder)
                self.assertEqual([c.args for c in run.call_args_list],
                                 [("./build.sh", mode), ("./sign-release.sh", mode)])
                verify.assert_called_once_with(dist / r.files(self.original[r.VERSION])[0],
                                               self.original, notarized=notarized, src=self.root)

    def test_resume_rechecks_apple_signature_before_any_github_write(self):
        state = self.candidate()
        with patch.object(r, "ROOT", self.root), patch.object(r, "clean_head", return_value="abc"), \
                patch.object(r, "check_remote", return_value="feature"), patch.object(r, "gh") as gh, \
                patch.object(r, "run", side_effect=[None, ValueError("Missing ticket")]) as run:
            with self.assertRaisesRegex(ValueError, "Missing ticket"):
                r.publish(self.out, state)
            self.assertEqual(run.call_args.args, ("./notarize.sh", "verify-image", self.out / r.files(self.version)[0]))
            gh.assert_not_called()

    def test_reject_mounted_app_and_always_detach(self):
        with patch.object(r, "run", side_effect=[None, None, None, ValueError("Invalid app"), None]) as run:
            with self.assertRaisesRegex(ValueError, "Invalid app"):
                r.verify_payload(self.out / "test.dmg", self.original, notarized=True)
            self.assertEqual(run.call_args_list[3].args[:2], ("./notarize.sh", "verify-app"))
            self.assertEqual(run.call_args.args[:2], ("hdiutil", "detach"))

    def test_reject_unsafe_publication(self):
        with patch.object(r, "git", return_value="main"), self.assertRaises(ValueError):
            r.check_remote()
        with patch.object(r, "git", side_effect=["feature", "https://github.com/example/fork"]), \
                self.assertRaises(ValueError):
            r.check_remote()
        with patch.object(r, "git", return_value=" M README.md"), self.assertRaises(ValueError):
            r.clean_head()
        with patch.object(sys, "argv", ["release.py", "patch", "--publish"]), self.assertRaises(ValueError):
            r.main()

    def candidate(self):
        p = r.bump(self.root, self.version)
        dmg, checksum, xml = r.files(self.version)
        (self.out / dmg).write_bytes(b"test")
        (self.out / checksum).write_text(f"{hashlib.sha256(b'test').hexdigest()}  {dmg}\n")
        rss = ET.Element("rss")
        channel = ET.SubElement(rss, "channel")
        ET.SubElement(channel, r.SPARKLE + "bundleIdentifier").text = p["CFBundleIdentifier"]
        item = ET.SubElement(channel, "item")
        for field, key in [("version", r.BUILD), ("shortVersionString", r.VERSION),
                           ("minimumSystemVersion", "LSMinimumSystemVersion")]:
            ET.SubElement(item, r.SPARKLE + field).text = p[key]
        if not r.UNIVERSAL:
            ET.SubElement(item, r.SPARKLE + "hardwareRequirements").text = "arm64"
        ET.SubElement(item, "enclosure", {
            "url": f"{r.BASE}/releases/download/{self.tag}/{dmg}",
            "length": "4", r.SPARKLE + "edSignature": "fixture",
        })
        ET.ElementTree(rss).write(self.out / xml)
        (self.out / "notes.md").write_text("Test release\n")
        return dict(repository=r.REPO, version=self.version, branch="feature",
                    previous="v" + self.original[r.VERSION], commit="abc",
                    hashes={file.name: r.digest(file) for file in self.out.iterdir()})

    def test_reject_changed_dmg_and_wrong_feed(self):
        self.candidate()
        p = r.info(self.root)
        r.verify(self.out, p)
        dmg, _, feed = r.files(self.version)
        xml = (self.out / feed).read_text()
        for bad in (xml.replace(r.BASE, "https://example.org"), xml.replace('length="4"', 'length="8"'),
                    xml.replace("edSignature", "wrong"), xml.replace("shortVersionString", "invalid")):
            (self.out / feed).write_text(bad)
            with self.assertRaises(ValueError):
                r.verify(self.out, p)
        (self.out / feed).write_text(xml)
        (self.out / dmg).write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "Checksum"):
            r.verify(self.out, p)

    @patch.object(r, "verify_payload", lambda *args, **kwargs: None)
    def test_retry_partial_draft_and_publish_only_after_verification(self):
        state = self.candidate()
        names = r.files(self.version)
        draft = dict(id=1, target_commitish="abc", draft=True, prerelease=False,
                     tag_name=self.tag, assets=[{"name": names[0], "state": "uploaded"}], body="Test release")
        previous = dict(tag_name=state["previous"])
        history = []

        def fake_api(path):
            if path == "releases/latest":
                return previous if draft["draft"] else draft
            self.assertTrue(path.startswith("releases?"))
            return [draft]

        def fake_gh(action, tag, *args):
            self.assertEqual(tag, self.tag)
            history.append(action)
            if action == "upload":
                self.assertEqual([f.name for f in args], list(names[1:]))
                draft["assets"].extend(dict(name=f.name, state="uploaded") for f in args)
            elif action == "edit":
                draft["draft"] = False
            else:
                self.fail(f"Unexpected gh command {action}")

        def fake_git(*args):
            if args[0] == "show":
                return plistlib.dumps(self.original).decode()
            return "" if args[-1].startswith("refs/tags/") and draft["draft"] else "abc"

        def fake_run(*args):
            history.append(args[-1].split("/")[-1])

        with patch.object(r, "ROOT", self.root), patch.object(r, "clean_head", return_value="abc"), \
                patch.object(r, "check_remote", return_value="feature"), patch.object(r, "git", fake_git), \
                patch.object(r, "run", fake_run), patch.object(r, "api", fake_api), \
                patch.object(r, "gh", fake_gh), patch.object(r, "wait_for_build"), \
                patch.object(r, "check_assets") as check:
            check.side_effect = ValueError("Incomplete download")
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                r.publish(self.out, state)
            self.assertEqual(history, ["feature", "upload"])
            check.side_effect = lambda *args, public: history.append("public" if public else "draft")
            r.publish(self.out, state)
            self.assertEqual(history[-5:], ["feature", "draft", "main", "edit", "public"])
            history.clear()
            r.publish(self.out, state)
            self.assertEqual(history, ["public"])

    @patch.object(r, "verify_payload", lambda *args, **kwargs: None)
    def test_wrong_release_target_and_modified_candidate_cannot_publish(self):
        state = self.candidate()
        with patch.object(r, "ROOT", self.root), patch.object(r, "clean_head", return_value="abc"), \
                patch.object(r, "check_remote", return_value="feature"), patch.object(r, "gh") as gh, \
                patch.object(r, "release_for", return_value=dict(target_commitish="other")):
            with self.assertRaisesRegex(ValueError, "another target"):
                r.publish(self.out, state)
            (self.out / "notes.md").write_text("Altered release notes")
            with self.assertRaisesRegex(ValueError, "Changed notes"):
                r.publish(self.out, state)
            gh.assert_not_called()

    def test_delayed_draft_and_asset_visibility(self):
        draft = dict(id=11, target_commitish="abc", draft=True, prerelease=False, assets=[])
        ready = dict(draft, assets=[dict(name="appcast.xml", state="uploaded")])
        with patch.object(r, "release_for", side_effect=[None, None, draft, draft, ready]), \
                patch.object(r.time, "sleep") as sleep, patch.object(r, "gh") as gh:
            self.assertEqual(r.wait_for_draft(self.tag, "abc"), draft)
            self.assertEqual(r.wait_for_draft(self.tag, "abc", 11, ["appcast.xml"]), ready)
            self.assertEqual(sleep.call_count, 3)
            gh.assert_not_called()

    def test_missing_draft_times_out_and_wrong_draft_fails_immediately(self):
        with patch.object(r, "release_for", return_value=None) as fetch, \
                patch.object(r.time, "sleep"), patch.object(r, "gh") as gh:
            with self.assertRaises(TimeoutError):
                r.wait_for_draft(self.tag, "abc")
            fetch.reset_mock()
            fetch.return_value = dict(id=2, draft=True, prerelease=False, target_commitish="abc")
            with self.assertRaisesRegex(ValueError, "identity"):
                r.wait_for_draft(self.tag, "abc", 1)
            fetch.assert_called_once()
            gh.assert_not_called()

    def test_publishing_waits_only_for_the_previous_release(self):
        old = dict(tag_name="v0.0.1")
        new = dict(tag_name=self.tag, target_commitish="abc", draft=False, prerelease=False)
        other = dict(new, tag_name="v9.9.9")
        with patch.object(r, "api", side_effect=[old, new, other]), \
                patch.object(r.time, "sleep") as sleep:
            r.wait_for_latest(old["tag_name"], self.tag, "abc")
            with self.assertRaisesRegex(ValueError, "Wrong latest"):
                r.wait_for_latest(old["tag_name"], self.tag, "abc")
            sleep.assert_called_once()

    @patch.object(r, "verify_payload", lambda *args, **kwargs: None)
    def test_fresh_draft_is_created_once_despite_a_stale_list(self):
        state = self.candidate()
        draft = dict(id=8, draft=True, prerelease=False, target_commitish="abc",
                     tag_name=self.tag, body="Test release", assets=[])
        ready = dict(draft, assets=[dict(name=f, state="uploaded") for f in r.files(self.version)])
        current = dict(ready, draft=False)
        previous = dict(tag_name=state["previous"])
        with patch.object(r, "ROOT", self.root), patch.object(r, "clean_head", return_value="abc"), \
                patch.object(r, "check_remote", return_value="feature"), patch.object(r, "run"), \
                patch.object(r, "git", side_effect=[plistlib.dumps(self.original).decode(), "", "abc", "abc"]), patch.object(r.time, "sleep"), \
                patch.object(r, "release_for", side_effect=[None, None, draft, draft, ready]), \
                patch.object(r, "api", side_effect=[previous, previous, previous, current]), \
                patch.object(r, "gh") as gh, patch.object(r, "wait_for_build"), \
                patch.object(r, "check_assets") as assets:
            r.publish(self.out, state)
            self.assertEqual([call.args[0] for call in gh.call_args_list], ["create", "upload", "edit"])
            self.assertEqual([call.kwargs["public"] for call in assets.call_args_list], [False, True])
            self.assertTrue((self.out / "draft-created").is_file())

    def test_failed_ci_stops_release(self):
        run = dict(head_sha="abc", head_branch="feature", status="completed",
                   conclusion="failure", html_url="test")
        with patch.object(r, "api", return_value=dict(workflow_runs=[run])), \
                self.assertRaisesRegex(ValueError, "Build failed"):
            r.wait_for_build("abc", "feature")


class AppleSigningTests(unittest.TestCase):
    """Exercise the shell workflow with isolated tools and no Apple account."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.log = self.root / "commands"
        self.log.touch()
        tool = self.root / "tool"
        tool.write_text("""#!/bin/bash
set -eu
cmd="$(basename "$0") $*"
echo "$cmd" >> "$LOG"
if [[ -n "$FAIL" && "$cmd" == *"$FAIL"* ]]; then exit 1; fi
case "$cmd" in
    security*) echo '1) hash "Developer ID Application: Example (ABCDE12345)"' ;;
    'codesign --display'*) printf 'Timestamp=now\\nflags=0x10000(runtime)\\n' ;;
    'codesign -dr'*) echo 'designated => anchor apple generic' ;;
    'xcrun notarytool submit'*) echo "<plist version='1.0'><dict><key>status</key><string>$STATUS</string></dict></plist>" ;;
esac
""")
        tool.chmod(0o755)
        for name in ["security", "xcrun", "hdiutil", "codesign", "spctl"]:
            (self.root / name).symlink_to(tool)
        self.env = dict(PATH=f"{self.root}:/usr/bin:/bin", LOG=str(self.log), FAIL="", STATUS="Accepted",
                        SIGN_IDENTITY="Developer ID Application: Example (ABCDE12345)", NOTARY_PROFILE="test")

    def invoke(self, *args, ok=True, **changes):
        self.log.write_text("")
        result = subprocess.run([r.ROOT / "notarize.sh", *args], cwd=self.root,
                                env={**self.env, **changes}, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        return self.log.read_text()

    def test_identity_and_profile_required(self):
        self.invoke("check")
        for changes in [dict(SIGN_IDENTITY=""), dict(SIGN_IDENTITY="-"), dict(NOTARY_PROFILE=""),
                        dict(SIGN_IDENTITY="Apple Development: Example (ABCDE12345)"), dict(FAIL="security")]:
            self.invoke("check", ok=False, **changes)

    def test_sign_sparkle_inside_out_before_app(self):
        log = self.invoke("sign-app", "Test.app")
        signs = [line for line in log.splitlines() if line.startswith("codesign --force")]
        self.assertEqual([Path(line.split()[-1]).name for line in signs],
                         ["Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app",
                          "Sparkle.framework", "Test.app"])
        self.assertIn("--preserve-metadata=entitlements", signs[1])
        for line in signs:
            self.assertIn("--options runtime --timestamp", line)
            self.assertNotIn("--deep", line)
        self.assertIn('certificate leaf[subject.OU] = "ABCDE12345"', log)
        self.assertNotIn("Updater.app", self.invoke("sign-app", "Test.app", FAIL="Installer.xpc", ok=False))

    def test_ticket_and_gatekeeper_are_mandatory(self):
        log = self.invoke("submit", "Test.dmg")
        steps = ["codesign --timestamp", "notarytool submit Test.dmg --keychain-profile test --wait",
                 "stapler staple", "stapler validate", "spctl --assess"]
        self.assertEqual([log.index(s) for s in steps], sorted(log.index(s) for s in steps))
        for status in ["Invalid", "In Progress", ""]:
            self.assertNotIn("stapler", self.invoke("submit", "Test.dmg", STATUS=status, ok=False))
        for step in steps:
            with self.subTest(step=step):
                log = self.invoke("submit", "Test.dmg", FAIL=step, ok=False)
                self.assertIn(step, log.splitlines()[-1])


if __name__ == "__main__":
    unittest.main()
