"""Verify release gates without network, real credentials, or a write token."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ci"))
import delivery as d
import reuse

r = d.r


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        base, self.build = d.baseline()
        self.previous = "v" + base
        self.p = d.candidate(self.previous)
        self.tag = "v" + self.p[r.VERSION]
        self.sha = "1" * 40
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name)

    def test_versions_and_channels(self):
        self.assertEqual(self.p[r.VERSION], r.next_version(self.previous[1:], "patch"))
        self.assertEqual(self.p[r.BUILD], str(self.build + 1))
        self.assertEqual(d.candidate(self.tag)[r.BUILD], str(self.build + 2))
        self.assertTrue(self.p["SUFeedURL"].endswith("/latest/download/appcast-v2.xml"))
        self.assertNotEqual(d.SPEC["sparkleSigningAccount"], self.p["CFBundleIdentifier"])
        self.assertEqual(self.p["SUPublicEDKey"], r.info(r.ROOT)["SUPublicEDKey"])
        for invalid in ["v0.0.0", "v1000.0.0", "latest", "v1.2.3\n", "v1.2.3-beta"]:
            with self.assertRaises(ValueError):
                d.candidate(invalid)

    def test_repository_and_clipboardzen_release_assets(self):
        self.assertEqual(r.REPO, "thezensuite/clipboard-zen")
        self.assertEqual(self.p["CFBundleDisplayName"], "ClipboardZen")
        self.assertEqual(self.p["SUFeedURL"], f"https://github.com/{r.REPO}/releases/latest/download/appcast-v2.xml")
        self.assertEqual(r.files(self.p[r.VERSION])[0], f"ClipboardZen-{self.p[r.VERSION]}.dmg")
        workflows = r.ROOT / ".github/workflows"
        for name in ("build", "plugin", "registry"):
            caller = (workflows / f"{name}.yml").read_text()
            self.assertIn(f"github.repository == '{r.REPO}'", caller)
        plugin = (workflows / "plugin.yml").read_text()
        self.assertIn(f'test "$PRODUCT" = {r.APP}', plugin)
        self.assertIn(f'"{r.APP}-$VERSION-plugin-v1-arm64.dylib"', plugin)
        registry = (workflows / "registry.yml").read_text()
        self.assertIn(f'repo = "{r.REPO}"', registry)
        self.assertIn('[endpoint, "universal", "clipboard-zen",', registry)
        self.assertIn(f'asset = "{r.APP}-"', registry)
        with self.assertRaises(ValueError):
            d.assert_origin("thezensuite/another-app", "refs/heads/main", "workflow_dispatch")

    def test_only_explicit_dispatch_can_publish(self):
        for repo, ref, event in [
            ("fork/app", "refs/heads/main", "push"),
            (r.REPO, "refs/tags/main", "push"),
            (r.REPO, "refs/heads/main", "pull_request_target"),
            (r.REPO, "refs/heads/main", "workflow_dispatch"),
            (r.REPO, "refs/heads/main", "pull_request"),
        ]:
            with self.assertRaises(ValueError):
                d.assert_origin(repo, ref, event, publish=True)
        d.assert_origin(r.REPO, "refs/heads/main", "workflow_dispatch")
        with self.assertRaises(ValueError):
            d.assert_origin(r.REPO, "refs/heads/main", "push", publish=True)
        with patch.dict(os.environ, ZEN_OPERATION="publish"):
            d.assert_origin(r.REPO, "refs/heads/main", "workflow_dispatch", publish=True)

    def test_main_must_be_protected_and_current(self):
        with patch.dict(os.environ, GITHUB_REF="refs/heads/main", GITHUB_REPOSITORY=r.REPO,
                        GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_SHA=self.sha), \
                patch.object(r, "git", return_value=self.sha), patch.object(r, "api") as api:
            for protected, sha in [(False, self.sha), (True, "2" * 40)]:
                api.return_value = {"protected": protected, "commit": {"sha": sha}}
                with self.assertRaises(ValueError):
                    d.guard()

    def test_retry_must_still_target_an_unpublished_commit(self):
        with patch.dict(os.environ, ZEN_PREVIOUS=self.previous), patch.object(d, "guard", return_value=self.sha), patch.object(r, "api") as api:
            api.side_effect = [{"tag_name": self.previous}, {"sha": "0" * 40},
                               {"tag_name": self.previous}, {"sha": self.sha}]
            self.assertEqual(d.current_release(), (self.sha, self.previous))
            with self.assertRaisesRegex(ValueError, "already published"):
                d.current_release()

    def fixture(self):
        name, checksum, _ = r.files(self.p[r.VERSION])
        (self.out / name).write_bytes(b"test")
        (self.out / checksum).write_text(f"{r.digest(self.out / name)}  {name}\n")
        channel = ET.Element("channel")
        ET.SubElement(channel, r.SPARKLE + "bundleIdentifier").text = self.p["CFBundleIdentifier"]
        item = ET.SubElement(channel, "item")
        for key, field in [("version", r.BUILD), ("shortVersionString", r.VERSION),
                           ("minimumSystemVersion", "LSMinimumSystemVersion")]:
            ET.SubElement(item, r.SPARKLE + key).text = self.p[field]
        if not r.UNIVERSAL:
            ET.SubElement(item, r.SPARKLE + "hardwareRequirements").text = "arm64"
        ET.SubElement(item, "enclosure", {r.SPARKLE + "edSignature": "fixture", "length": "4",
                                          "url": f"{r.BASE}/releases/download/{self.tag}/{name}"})
        rss = ET.Element("rss")
        rss.append(channel)
        ET.ElementTree(rss).write(self.out / d.FEED)
        (self.out / d.MIRROR).write_bytes((self.out / d.FEED).read_bytes())
        return d.verify_set(self.out, self.p)

    def test_feeds_must_match_even_when_both_parse(self):
        self.fixture()
        feed = self.out / d.MIRROR
        feed.write_bytes(feed.read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "feeds differ"):
            d.verify_set(self.out, self.p)

    def test_no_extra_files_or_tampering(self):
        digests = self.fixture()
        self.assertEqual(len(digests), 4)
        for name in digests:
            path = self.out / name
            original = path.read_bytes()
            path.write_bytes(b"")
            with self.assertRaises((ValueError, ET.ParseError)):
                d.verify_set(self.out, self.p)
            path.write_bytes(original)
        (self.out / "extra.txt").write_text("Must not ship")
        with self.assertRaises(ValueError):
            d.verify_set(self.out, self.p)

    def test_automatic_plugin_uses_only_two_clean_native_macs(self):
        workflow = (r.ROOT / ".github/workflows/plugin.yml").read_text()
        self.assertIn("types: [completed]", workflow)
        self.assertIn("ref: " + d.paired.SDK, workflow)
        for name in ("build", "sign"):
            job = workflow.split(f"\n  {name}:\n")[1].split("\n\n")[0]
            self.assertIn("if: github.event_name == 'workflow_dispatch'", job)
        verify = workflow.split("\n  verify:\n")[1].split("\n  resolve:\n")[0]
        self.assertIn("runner: [macos-15, macos-15-intel]", verify)
        self.assertIn("needs.plan.outputs.paired || needs.sign.outputs.artifact", verify)
        self.assertIn("python3 -B ci/plugin.py smoke", verify)
        self.assertNotIn("secrets.", verify)
        self.assertIn("needs.verify.result == 'success'", workflow)
        self.assertIn("needs.plan.outputs.artifact || needs.plan.outputs.paired || needs.sign.outputs.artifact", workflow)

    def test_paired_module_is_bound_but_excluded_from_the_app_draft(self):
        files = self.fixture()
        plugin = self.out / f"{r.APP}-{self.p[r.VERSION]}-plugin-v1-arm64.dylib"
        plugin.write_bytes(b"plugin")
        digest = d.manifest_digest({**files, plugin.name: "sha256:" + r.digest(plugin)})
        with patch.dict(os.environ, SIGNED_DIGEST=digest), patch.object(d, "guard", return_value=self.sha), \
                patch.object(r, "release_for", return_value=None), patch.object(r, "api") as api, \
                patch.object(r, "gh", side_effect=RuntimeError("stop at draft")) as create:
            api.side_effect = [{"tag_name": self.previous}, []]
            with self.assertRaisesRegex(RuntimeError, "stop at draft"):
                d.publish(self.previous, self.out)
            self.assertNotIn(plugin, create.call_args.args)
            plugin.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "Signed artifact changed"):
                d.publish(self.previous, self.out)
            create.assert_called_once()

    def test_draft_and_mismatch(self):
        digests = self.fixture()
        draft = dict(id=24, draft=True, prerelease=False, tag_name=self.tag, target_commitish=self.sha,
                     assets=[dict(name=n, digest=v, state="uploaded") for n, v in digests.items()])
        with patch.dict(os.environ, SIGNED_DIGEST=d.manifest_digest(digests)), \
                patch.object(d, "guard", return_value=self.sha), \
                patch.object(r, "release_for", return_value=None), \
                patch.object(r, "wait_for_draft", return_value=draft), \
                patch.object(r, "wait_for_latest"), patch.object(r, "gh") as gh, \
                patch.object(r, "run") as run, patch.object(r, "api") as api:
            api.side_effect = [{"tag_name": self.previous}, [], {"tag_name": self.previous}, [],
                               {"sha": self.sha}, {"id": 24}]
            d.publish(self.previous, self.out)
            self.assertIn("--draft", gh.call_args.args)
            self.assertIn("draft=false", run.call_args.args)
            run.reset_mock()
            draft["assets"][0]["digest"] = "changed"
            api.side_effect = [{"tag_name": self.previous}, []]
            with self.assertRaises(ValueError):
                d.publish(self.previous, self.out)
            run.assert_not_called()

    def test_pinned_actions_and_job_boundaries(self):
        wf = r.ROOT / ".github/workflows"
        caller = (wf / "build.yml").read_text()
        refs = re.findall(r"uses: thezensuite/zen-workflows/[^@]+@([0-9a-f]{40})", caller)
        self.assertEqual(len(refs), 2)
        self.assertEqual(refs[0], refs[1])
        self.assertNotIn("push:", caller)
        self.assertNotIn("pull_request_target", caller)
        self.assertNotIn("secrets: inherit", caller)
        unprivileged, delivery = caller.split("\n  deliver:\n")
        self.assertNotIn("secrets.", unprivileged)
        self.assertIn("github.event_name == 'workflow_dispatch'", delivery)
        self.assertIn("needs.validate.result == 'success'", delivery)
        self.assertIn(r.REPO, delivery)
        secrets = ["ZEN_APPLE_ENVELOPE_V1", "ZEN_APPLE_RELEASE_KEY_V1", "SPARKLE_PRIVATE_KEY"]
        self.assertEqual(re.findall(r"secrets\.(\w+)", delivery), secrets)
        for key in secrets:
            self.assertIn(key + ": ${{ secrets." + key + " }}", delivery)

        plugin = (wf / "plugin.yml").read_text()
        before, rest = plugin.split("\n  sign:\n")
        signing, after = rest.split("\n  verify:\n")
        self.assertNotIn("secrets.", before + after)
        self.assertNotIn("secrets: inherit", plugin)
        self.assertIn("environment: release", signing)
        self.assertNotIn("contents: write", signing)
        self.assertRegex(signing, r"uses: thezensuite/zen-workflows/apple@[0-9a-f]{40}\n")
        self.assertIn("directory: sdk", signing)
        self.assertEqual(re.findall(r"secrets\.(\w+)", signing),
                         ["ZEN_APPLE_ENVELOPE_V1", "ZEN_APPLE_RELEASE_KEY_V1"])
        self.assertLess(signing.index("shasum -a 256 candidate.dylib"), signing.index("zen-workflows/apple@"))

    def test_promote_only_the_current_signed_artifact(self):
        run = dict(event="workflow_dispatch", head_sha=self.sha, head_branch="main",
                   head_repository={"full_name": r.REPO}, path=".github/workflows/build.yml",
                   conclusion="success", display_title="rehearse · " + self.sha, run_attempt=2)
        signing = dict(name="deliver / sign", conclusion="success")
        item = dict(id=3, name="verified-2-" + "a" * 64, expired=False)

        def lookup():
            replies = [run, {"jobs": [signing]}, {"artifacts": [item]}]
            with patch.object(r, "api", side_effect=replies) as api:
                result = d.signed_artifact(self.sha, "42")
                api.assert_any_call("actions/runs/42/attempts/2/jobs?per_page=100")
                return result

        self.assertEqual(lookup(), (3, "a" * 64))
        for obj, change in [(run, dict(event="pull_request")), (run, dict(head_sha="0" * 40)),
                            (run, dict(display_title="publish · " + self.sha)),
                            (run, dict(conclusion="failure")), (signing, dict(conclusion="skipped")),
                            (signing, dict(conclusion="cancelled", runner_id=0, steps=[])),
                            (item, dict(name="candidate-1")),
                            (item, dict(expired=True)), (item, dict(name="verified-1-" + "b" * 64))]:
            with patch.dict(obj, change), self.assertRaises(ValueError):
                lookup()

    def test_semantic_build_order(self):
        numbers = []
        for bump in ["patch", "minor", "major"]:
            with patch.dict(os.environ, ZEN_BUMP=bump):
                numbers.append(int(d.candidate(self.previous)[r.BUILD]))
        self.assertTrue(self.build < numbers[0] < numbers[1] < numbers[2])


class ReuseTests(unittest.TestCase):
    def setUp(self):
        self.sha, self.tree = "1" * 40, "2" * 40
        self.pr = dict(number=42, merged_at="today", merge_commit_sha=self.sha, base={"ref": "main"},
                       head={"repo": {"full_name": r.REPO}, "sha": "3" * 40})
        self.run_info = dict(id=37, event="pull_request", head_sha=self.pr["head"]["sha"],
                             head_repository=self.pr["head"]["repo"].copy(),
                             status="completed", conclusion="success", head_commit={"tree_id": self.tree})
        self.artifacts = [dict(name=f"settings-{label}-pr42-{self.tree}-{i+1}", expired=False)
                          for i, label in enumerate(sorted(reuse.RUNNERS))]

    def result(self):
        replies = [[self.pr], {"workflow_runs": [self.run_info]}, {"artifacts": self.artifacts}]
        with patch.object(r, "api", side_effect=replies):
            return reuse.verified_run(self.sha, self.tree)

    def test_reuse_only_the_merged_pull_request(self):
        self.assertEqual(self.result(), 37)
        for key, value in (("merged_at", None), ("merge_commit_sha", "0" * 40),
                           ("base", {"ref": "feature"}), ("head", {"repo": {"full_name": "fork/app"}})):
            with self.subTest(key=key), patch.dict(self.pr, {key: value}):
                self.assertIsNone(self.result())
        for key, value in (("event", "push"), ("status", "in_progress"), ("conclusion", "failure"),
                           ("head_sha", "0" * 40), ("head_commit", {"tree_id": "0" * 40}),
                           ("head_repository", {"full_name": "fork/app"})):
            with self.subTest(key=key), patch.dict(self.run_info, {key: value}):
                self.assertIsNone(self.result())

    def test_complete_platform_coverage_for_the_tested_tree(self):
        for item in self.artifacts:
            for field in ({"expired": True}, {"name": item["name"].replace("pr42", "pr41")},
                          {"name": item["name"].replace(self.tree, "0" * 40)}):
                with patch.dict(item, field):
                    self.assertIsNone(self.result())
        self.artifacts.pop()
        self.assertIsNone(self.result())

    def test_unavailable_or_incomplete_evidence_runs_all_checks(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "output"
            output.touch()
            with patch.dict(os.environ, GITHUB_OUTPUT=str(output)), \
                    patch.object(d, "guard", return_value=self.sha), patch.object(r, "git", return_value=self.tree), \
                    patch.object(r, "api", side_effect=[[], [{}], subprocess.CalledProcessError(1, "gh")]):
                for _ in range(3):
                    reuse.main()
                self.assertEqual(output.read_text(), "")
                with patch.object(reuse, "verified_run", return_value=37):
                    reuse.main()
                self.assertEqual(output.read_text(), "verified=true\n")

    def test_required_matrix_and_partial_retries(self):
        workflows = r.ROOT / ".github/workflows"
        build = (workflows / "build.yml").read_text()
        self.assertEqual(set(re.findall(r"runner: ([\w-]+), major:", build)), reuse.RUNNERS)
        self.assertIn("  pull_request:", build)
        self.assertIn("github.event.pull_request.number || 0", build)
        self.assertIn("steps.source.outputs.tree", build)
        self.assertIn("needs.reuse.outputs.verified != 'true'", build)
        self.assertIn("needs.reuse.result == 'success' && needs.reuse.outputs.verified == 'true'", build)
        self.assertIn("inputs.operation == 'publish' && inputs.rehearsal != ''", build)
        self.assertIn("inputs.expected_sha || github.sha", build)


if __name__ == "__main__":
    unittest.main()
