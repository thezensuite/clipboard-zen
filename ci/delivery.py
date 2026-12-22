"""Stage and verify a draft from the tested commit before publishing."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import release as r
import paired

FEED = "appcast-v2.xml"
MIRROR = "appcast.xml"
SPEC = json.loads((ROOT / "ZenApp.json").read_text())
check = r.require


def baseline():
    # Last public release before the bundle ID change.
    return "0.3.4", 10


def candidate(previous):
    base, build = baseline()
    check(previous.startswith("v"), "Expected a release tag")
    bump = os.environ.get("ZEN_BUMP", "patch")
    check(bump in {"patch", "minor", "major"}, "Invalid release increment")
    version = r.next_version(previous[1:], bump)

    def rank(value):
        major, minor, patch = map(int, value.split("."))
        check(major < 1000 and minor < 1000 and patch < 1000, "Version out of range")
        return major * 1_000_000 + minor * 1_000 + patch

    delta = rank(version) - rank(base)
    check(rank(previous[1:]) >= rank(base) and delta > 0, "Refuse a version rollback")
    p = r.info(ROOT)
    check(p["CFBundleIdentifier"] == SPEC["bundleID"] and SPEC["repository"] == r.REPO
          and SPEC["product"] == r.APP,
          "Unexpected application identity")
    p[r.VERSION] = version
    p[r.BUILD] = str(build + delta)
    p["SUFeedURL"] = f"{r.BASE}/releases/latest/download/{FEED}"
    return p


def assert_origin(repo, ref, event, publish=False):
    check(repo == r.REPO and ref == "refs/heads/main", "Release restricted to upstream main")
    check(event == "workflow_dispatch", "Manual dispatch required")
    if publish:
        check(os.environ.get("ZEN_OPERATION") == "publish", "Publication disabled")


def guard(publish=False):
    e = os.environ
    assert_origin(e["GITHUB_REPOSITORY"], e["GITHUB_REF"], e["GITHUB_EVENT_NAME"], publish)
    sha = e["GITHUB_SHA"]
    check(re.fullmatch("[a-f0-9]{40}", sha) and r.git("rev-parse", "HEAD") == sha, "Wrong checkout")
    check(e.get("ZEN_EXPECTED_SHA", sha) == sha, "Unexpected target commit")
    branch = r.api("branches/main")
    check(branch["protected"], "Restore protection on main before a release")
    check(branch["commit"]["sha"] == sha, "A newer main commit superseded this run")
    return sha


def current_release():
    sha = guard()
    previous = r.api("releases/latest")["tag_name"]
    check(os.environ["ZEN_PREVIOUS"] == previous, "Release changed since dispatch")
    check(r.api("commits/" + previous)["sha"] != sha, "Commit already published")
    return sha, previous


def plan():
    sha, previous = current_release()
    p = candidate(previous)
    print(f"Preparing {r.APP} {p[r.VERSION]} ({p[r.BUILD]}) from {sha}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print(f"previous={previous}", file=out)


def prepare(previous, output):
    p = candidate(previous)
    # Change only the disposable checkout. No version commits or pushes to main.
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp)
        r.git("checkout-index", "--all", f"--prefix={src}/")
        (src / "Info.plist").write_bytes(plistlib.dumps(p, sort_keys=False))
        r.run("./build.sh", "dev", cwd=src)
        check((src / "Package.resolved").read_bytes() == (ROOT / "Package.resolved").read_bytes(),
              "Dependencies changed during build")
        app = src / "dist" / (r.APP + ".app")
        validate_app(app, p)
        r.verify_licenses(src, app / "Contents/Resources")
        output.mkdir(exist_ok=False)
        r.run("ditto", "-c", "-k", "--keepParent", app, output / "candidate.zip")


def validate_app(app, p):
    check(plistlib.loads((app / "Contents/Info.plist").read_bytes()) == p, "Wrong app metadata")
    archs = r.run("lipo", "-archs", app / "Contents/MacOS" / r.APP, capture=True).split()
    check(set(archs) == ({"arm64", "x86_64"} if r.UNIVERSAL else {"arm64"}), "Wrong slices")
    r.run("codesign", "--verify", "--strict", "--deep", "--all-architectures", app)


def validate_dmg(dmg, p):
    r.run("hdiutil", "verify", "-quiet", dmg)
    r.run("ci/notarize.sh", "verify-image", dmg)
    with tempfile.TemporaryDirectory() as folder:
        app = Path(folder) / (r.APP + ".app")
        r.run("hdiutil", "attach", "-readonly", "-nobrowse", "-quiet", "-mountpoint", folder, dmg)
        try:
            validate_app(app, p)
            r.run("ci/notarize.sh", "verify-app", app)
        finally:
            r.run("hdiutil", "detach", "-quiet", folder)


def verify_set(folder, p):
    name, checksum, _ = r.files(p[r.VERSION])
    names = {name, checksum, MIRROR, FEED}
    check({x.name for x in folder.iterdir()} == names, "Incomplete or unexpected assets")
    check(all((folder / x).is_file() and not (folder / x).is_symlink() for x in names), "Invalid asset")
    check(r.digest(folder / MIRROR) == r.digest(folder / FEED), "Signed update feeds differ")
    r.verify(folder, p)
    return {item: "sha256:" + r.digest(folder / item) for item in names}


def manifest_digest(digests):
    return hashlib.sha256(json.dumps(digests, sort_keys=True).encode()).hexdigest()


def draft_ok(draft, tag, sha, expected):
    check(draft["draft"] and not draft["prerelease"] and draft["tag_name"] == tag
          and draft["target_commitish"] == sha, "Wrong draft or target")
    check(len(draft["assets"]) == len(expected) and
          {a["name"]: a["digest"] for a in draft["assets"] if a["state"] == "uploaded"} == expected,
          "GitHub draft asset verification failed")


def signed_artifact(sha, run_id):
    check(re.fullmatch(r"[1-9][0-9]*", run_id), "Invalid rehearsal ID")
    path = "actions/runs/" + run_id
    run = r.api(path)
    check(run["event"] == "workflow_dispatch" and run["head_sha"] == sha
          and run["head_branch"] == "main" and run["head_repository"]["full_name"] == r.REPO
          and run["path"] == ".github/workflows/build.yml" and run["conclusion"] == "success",
          "Expected a successful manual run of this commit on main")
    check(run["display_title"] == "rehearse · " + sha, "Expected the rehearsal for this commit")
    attempt = int(run["run_attempt"])
    jobs = r.api(f"{path}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    check(any(j["name"] == "deliver / sign" and j["conclusion"] == "success" for j in jobs),
          "No successful signing job")
    artifacts = r.api(path + "/artifacts?per_page=100")["artifacts"]
    prefix = f"verified-{attempt}-"
    matches = [a for a in artifacts if a["name"].startswith(prefix) and not a["expired"]]
    check(len(matches) == 1, "Expected one current, unexpired signed artifact")
    item = matches[0]
    digest = item["name"][len(prefix):]
    check(re.fullmatch("[a-f0-9]{64}", digest), "Invalid manifest digest")
    return int(item["id"]), digest


def promotion():
    sha = guard(publish=True)
    current_release()
    artifact, digest = signed_artifact(sha, os.environ["ZEN_REHEARSAL"])
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print(f"artifact={artifact}", file=out)
        print(f"digest={digest}", file=out)


def publish(previous, folder):
    sha = guard(publish=True)
    p = candidate(previous)
    tag = "v" + p[r.VERSION]
    plugin = paired.separate(folder, r.APP, p[r.VERSION])
    digests = verify_set(folder, p)
    check(manifest_digest({**digests, **plugin}) == os.environ["SIGNED_DIGEST"], "Signed artifact changed")
    check(r.api("releases/latest")["tag_name"] == previous, "New release already available")
    check(not r.release_for(tag), "Existing release or draft requires inspection")
    check(not r.api("git/matching-refs/tags/" + tag), "Tag already exists")
    r.gh("create", tag, "--draft", "--target", sha, "--title", f"{r.APP} {p[r.VERSION]}",
         "--generate-notes", "--notes", "Developer ID signed and notarized. Users on v0.3.4 or earlier "
         "must quit the previous app and install manually. Settings and history do not transfer. "
         "Review exclusions before enabling recording.",
         *(folder / name for name in sorted(digests)))
    draft = r.wait_for_draft(tag, sha, assets=digests)
    draft_ok(draft, tag, sha, digests)
    guard(publish=True)
    check(r.api("releases/latest")["tag_name"] == previous, "Release changed during upload")
    check(not r.api("git/matching-refs/tags/" + tag), "Conflicting tag appeared")
    r.run("gh", "api", "--method", "PATCH", f"repos/{r.REPO}/releases/{draft['id']}",
          "-F", "draft=false", "-f", "make_latest=true", "--silent")
    r.wait_for_latest(previous, tag, sha)
    check(r.api("commits/" + tag)["sha"] == sha, "Published tag mismatch")
    check(r.api("releases/latest")["id"] == draft["id"], "Check the latest release")


if __name__ == "__main__":
    action = sys.argv[1]
    previous = os.environ.get("PREVIOUS", "")
    tmp = Path(os.environ["RUNNER_TEMP"])
    if action == "plan":
        plan()
    elif action == "before-sign":
        check(current_release()[1] == previous, "Release changed since packaging")
        paired.before_sign(tmp, r.api)
    elif action == "prepare":
        paired.prepare(tmp, r.APP, candidate(previous)[r.VERSION], lambda: prepare(previous, tmp / "unsigned"))
    elif action == "filename":
        print(r.files(candidate(previous)[r.VERSION])[0])
    elif action == "inspect":
        p = candidate(previous)
        validate_app(tmp / "image" / (r.APP + ".app"), p)
        paired.isolate(tmp, r.APP, p[r.VERSION])
    elif action == "validate":
        p = candidate(previous)
        validate_dmg(tmp / "final" / r.files(p[r.VERSION])[0], p)
    elif action == "digest":
        p = candidate(previous)
        digest = manifest_digest(paired.include(tmp, r.APP, p[r.VERSION], verify_set(tmp / "final", p)))
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"digest={digest}", file=out)
    elif action == "verify":
        verify_set(tmp / "final", candidate(previous))
    elif action == "promotion":
        promotion()
    elif action == "publish":
        publish(previous, tmp / "final")
    else:
        raise SystemExit("Unsupported release operation")
