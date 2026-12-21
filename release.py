#!/usr/bin/env python3
"""Prepare a signed macOS update. Only --publish can modify Git or GitHub."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET


APP = "ClipboardZen"
REPO = "thezensuite/clipboard-zen"
UNIVERSAL = True
ROOT = Path(__file__).resolve().parent
BASE = f"https://github.com/{REPO}"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
VERSION = "CFBundleShortVersionString"
BUILD = "CFBundleVersion"
METADATA = ("Info.plist", "README.md")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(*args, cwd=None, capture=False):
    result = subprocess.run(args, cwd=cwd or ROOT, check=True, text=True,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def git(*args):
    return run("git", *args, capture=True)


def api(path):
    return json.loads(run("gh", "api", f"repos/{REPO}/{path}", capture=True))


def gh(*args):
    run("gh", "release", *args, "--repo", REPO)


def next_version(old, requested):
    def numbers(s):
        require(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", s),
                f"Expected a stable X.Y.Z version, got {s!r}")
        return tuple(map(int, s.split(".")))

    major, minor, patch = numbers(old)
    version = {"patch": f"{major}.{minor}.{patch + 1}",
               "minor": f"{major}.{minor + 1}.0",
               "major": f"{major + 1}.0.0"}.get(requested, requested)
    require(numbers(version) > numbers(old), f"Version must increase from {old}")
    return version


def files(version):
    dmg = f"{APP}-{version}{'' if UNIVERSAL else '-arm64'}.dmg"
    return dmg, dmg + ".sha256", "appcast.xml"


def info(folder):
    p = plistlib.loads((folder / "Info.plist").read_bytes())
    require(p["CFBundleName"] == p["CFBundleDisplayName"] == p["CFBundleExecutable"] == APP, "Wrong app")
    require(p["SUFeedURL"] == BASE + "/releases/latest/download/appcast.xml", "Wrong update URL")
    require(p["SUPublicEDKey"] and all(p[k] for k in (
        "SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"
    )), "Invalid Sparkle settings")
    return p


def bump(folder, version):
    p = info(folder)
    old = p[VERSION]
    next_version(old, version)
    plist = folder / "Info.plist"
    xml = plist.read_text()
    for field, value in [(VERSION, version), (BUILD, str(int(p[BUILD]) + 1))]:
        pattern = rf"(<key>{field}</key>\s*<string>){re.escape(p[field])}(</string>)"
        xml, n = re.subn(pattern, lambda m: m[1] + value + m[2], xml)
        require(n == 1, f"Cannot update {field}")
        p[field] = value
    require(plistlib.loads(xml.encode()) == p, "Unexpected plist changes")

    readme = folder / "README.md"
    doc = readme.read_text()
    start, end = "<!-- current-downloads -->", "<!-- /current-downloads -->"
    require(doc.count(start) == doc.count(end) == 1 and doc.index(start) < doc.index(end),
            "Missing current download section")
    dmg, checksum, _ = files(version)
    url = f"{BASE}/releases/download/v{version}"
    links = f"[Download {APP} {version}]({url}/{dmg}) · [SHA-256]({url}/{checksum})"
    doc = doc.split(start)[0] + start + "\n" + links + "\n" + end + doc.split(end)[1]
    plist.write_text(xml)
    readme.write_text(doc)
    return p


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify(folder, p):
    version = p[VERSION]
    dmg, checksum, feed = files(version)
    expected = f"{digest(folder / dmg)}  {dmg}"
    require((folder / checksum).read_text().strip() == expected, "Checksum mismatch")
    channel = ET.parse(folder / feed).find("channel")
    require(channel is not None and len(channel.findall("item")) == 1, "Invalid update feed")
    require(channel.findtext(SPARKLE + "bundleIdentifier") == p["CFBundleIdentifier"],
            "Feed bundle identifier mismatch")
    item = channel.find("item")
    for field, expected in [
        ("version", p[BUILD]), ("shortVersionString", version),
        ("minimumSystemVersion", p["LSMinimumSystemVersion"]),
        ("hardwareRequirements", None if UNIVERSAL else "arm64"),
    ]:
        require(item.findtext(SPARKLE + field) == expected, f"Feed mismatch for {field}")
    enclosure = item.find("enclosure")
    require(enclosure is not None and enclosure.get(SPARKLE + "edSignature")
            and enclosure.get("length") == str((folder / dmg).stat().st_size)
            and enclosure.get("url") == f"{BASE}/releases/download/v{version}/{dmg}",
            "Wrong download URL, size or missing signature")


def verify_licenses(src, resources):
    for original, bundled in [
        (src / "LICENSE", "LICENSE.txt"),
        (src / "NOTICE", "NOTICE.txt"),
        (src / ".build/checkouts/zen-kit/LICENSE", "ZenKit-LICENSE.txt"),
    ]:
        data = original.read_bytes()
        require(data and (resources / bundled).read_bytes() == data, f"Wrong {bundled} inside DMG")
    require((resources / "Sparkle-LICENSE.txt").stat().st_size > 0, "Empty Sparkle license")


def verify_payload(dmg, p, *, notarized, src=None):
    run("hdiutil", "verify", "-quiet", dmg)
    if notarized:
        run("./notarize.sh", "verify-image", dmg)
    with tempfile.TemporaryDirectory() as tmp:
        mount = Path(tmp) / "mount"
        mount.mkdir()
        run("hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
        try:
            app = mount / f"{APP}.app"
            if notarized:
                run("./notarize.sh", "verify-app", app)
            else:
                run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)
            require(info(app / "Contents") == p, "Wrong app metadata inside DMG")
            if src:
                verify_licenses(src, app / "Contents/Resources")
            archs = run("lipo", "-archs", app / "Contents/MacOS" / APP, capture=True).split()
            require(set(archs) == ({"arm64", "x86_64"} if UNIVERSAL else {"arm64"}),
                    f"Wrong architectures {archs}")
        finally:
            run("hdiutil", "detach", "-quiet", mount)


def package(src, p, *, notarized):
    mode = "release" if notarized else "dev"
    run("./build.sh", mode, cwd=src)
    dist = src / ("dist/release" if notarized else "dist")
    # Sparkle and SHA-256 must cover the final bytes, including the stapled ticket.
    run("./sign-release.sh", mode, cwd=src)
    verify(dist, p)
    verify_payload(dist / files(p[VERSION])[0], p, notarized=notarized, src=src)
    return dist


def build(version, *, notarized):
    # Copy only tracked files. Rehearsals never change source files or existing DMGs.
    with tempfile.TemporaryDirectory(prefix=f"{APP}-release-") as tmp:
        src = Path(tmp)
        git("checkout-index", "--all", f"--prefix={src}/")
        p = bump(src, version)
        for cfg in ("debug", "release"):
            run("swift", "test", "-c", cfg, "-j", "2", cwd=src)
        dist = package(src, p, notarized=notarized)
        dest = ROOT / "dist/releases"
        dest.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(dir=dest, prefix=f"v{version}-"))
        for name in files(version):
            shutil.copyfile(dist / name, out / name)
        return out


def clean_head():
    require(not git("status", "--porcelain", "--untracked-files=all"), "Use a clean checkout")
    return git("rev-parse", "HEAD")


def check_remote():
    branch = git("branch", "--show-current")
    require(branch and branch not in ("main", "develop", "master"),
            "Publish from a feature branch containing the latest main")
    for flags in [(), ("--push",)]:
        url = git("remote", "get-url", "--all", *flags, "origin")
        require(url in (BASE, BASE + ".git", f"git@github.com:{REPO}.git"), "Wrong origin")
    git("fetch", "--quiet", "origin", "main")
    git("merge-base", "--is-ancestor", "origin/main", "HEAD")
    return branch


def wait_for_build(commit, branch):
    deadline = time.monotonic() + 45 * 60
    while time.monotonic() < deadline:
        runs = api(f"actions/workflows/build.yml/runs?event=push&head_sha={commit}")
        match = next((r for r in runs["workflow_runs"]
                      if r["head_sha"] == commit and r["head_branch"] == branch), None)
        if match and match["status"] == "completed":
            require(match["conclusion"] == "success", f"Build failed. See {match['html_url']}")
            return
        time.sleep(15)
    raise TimeoutError("Build is still pending. Resume after CI finishes.")


def check_assets(out, version, public):
    tag = f"v{version}"
    with tempfile.TemporaryDirectory() as tmp:
        for name in files(version):
            target = Path(tmp) / name
            if public:
                route = "latest/download" if name == "appcast.xml" else f"download/{tag}"
                run("curl", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                    "--retry", "3", "--max-time", "90", "-o", target, f"{BASE}/releases/{route}/{name}")
            else:
                gh("download", tag, "--pattern", name, "--dir", tmp)
            require(digest(target) == digest(out / name), f"Downloaded {name} differs")


def release_for(tag):
    return next((r for r in api("releases?per_page=100") if r["tag_name"] == tag), None)


def delays():
    yield
    for seconds in (1, 2, 4, 8, 15, 30):
        time.sleep(seconds)
        yield


def wait_for_latest(previous, tag, commit):
    for _ in delays():
        latest = api("releases/latest")
        if latest["tag_name"] == previous:
            continue
        require(latest["tag_name"] == tag and latest["target_commitish"] == commit
                and not latest["draft"] and not latest["prerelease"], "Wrong latest release")
        return
    raise TimeoutError(f"GitHub still lists {previous} as latest. Recheck with --resume.")


def wait_for_draft(tag, commit, expected_id=None, assets=()):
    # GitHub's list endpoint can lag behind a successful create or upload.
    # Retry reads only. Never repeat the write or relax the identity checks.
    for _ in delays():
        draft = release_for(tag)
        if draft is None:
            continue
        require(draft["draft"] and not draft["prerelease"]
                and draft["target_commitish"] == commit
                and (expected_id is None or draft["id"] == expected_id),
                "Unexpected draft identity")
        if not assets:
            return draft
        names = {a["name"] for a in draft["assets"]}
        require(names <= set(assets), "Unexpected draft assets")
        if names == set(assets) and all(a["state"] == "uploaded" for a in draft["assets"]):
            return draft
    raise TimeoutError(f"GitHub has not confirmed {tag} yet. Retry with --resume.")


def check_previous_identity(tag, current):
    # A signed, bundle-bound feed must still work for the installed release.
    require(re.fullmatch(r"v[0-9]+[.][0-9]+[.][0-9]+", tag), "Invalid previous release tag")
    previous = plistlib.loads(git("show", f"refs/tags/{tag}:Info.plist").encode())
    require(previous["CFBundleIdentifier"] == current["CFBundleIdentifier"],
            "Bundle ID changed. Preserve the previous signed feed before publishing.")


def publish(out, state):
    commit, version, branch = state["commit"], state["version"], state["branch"]
    tag = "v" + version
    require(clean_head() == commit and check_remote() == branch, "Checkout changed")
    p = info(ROOT)
    require(p[VERSION] == version and state["repository"] == REPO, "Wrong release state")
    verify(out, p)
    for filename in (*files(version), "notes.md"):
        require(digest(out / filename) == state["hashes"][filename], f"Changed {filename}")

    # Recheck the actual payload on --resume, including candidates from older scripts.
    verify_payload(out / files(version)[0], p, notarized=True)
    created = out / "draft-created"
    release = release_for(tag)
    if not release and created.exists():
        release = wait_for_draft(tag, commit)
    if release:
        require(release["target_commitish"] == commit and not release["prerelease"],
                "Release already exists for another target")
    if not release or release["draft"]:
        check_previous_identity(state["previous"], p)
        require(not git("ls-remote", "origin", f"refs/tags/{tag}"), f"Existing tag {tag}")
        require(api("releases/latest")["tag_name"] == state["previous"], "Latest release changed")
        run("git", "push", "origin", f"{commit}:refs/heads/{branch}")
        print("Waiting for the feature branch build...", flush=True)
        wait_for_build(commit, branch)
        if not release:
            gh("create", tag, "--draft", "--target", commit, "--title", f"{APP} {version}",
               "--notes-file", out / "notes.md")
            created.touch()
            release = wait_for_draft(tag, commit)
        existing = {asset["name"] for asset in release["assets"]}
        require(existing <= set(files(version)), "Unexpected draft assets")
        missing = [out / name for name in files(version) if name not in existing]
        if missing:
            gh("upload", tag, *missing)
        checked = wait_for_draft(tag, commit, release["id"], files(version))
        require(checked["body"].strip() == (out / "notes.md").read_text().strip(),
                "Draft release notes changed")
        check_assets(out, version, public=False)
        require(clean_head() == commit and check_remote() == branch, "Checkout changed during build")
        require(api("releases/latest")["tag_name"] == state["previous"], "Latest release changed")
        run("git", "push", "origin", f"{commit}:refs/heads/main")
        require(git("ls-remote", "origin", "refs/heads/main").split()[0] == commit,
                "Unexpected main commit")
        gh("edit", tag, "--draft=false", "--latest")

    wait_for_latest(state["previous"], tag, commit)
    require(git("ls-remote", "origin", f"refs/tags/{tag}").split()[0] == commit,
            "Tag does not match release commit")
    check_assets(out, version, public=True)
    print(f"Verified {BASE}/releases/tag/{tag}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", nargs="?", help="patch, minor, major or a higher X.Y.Z")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--notarize", action="store_true", help="Submit to Apple without publishing")
    mode.add_argument("--publish", action="store_true", help="Notarize, push, fast-forward main and publish")
    parser.add_argument("--notes", type=Path, help="English Markdown release notes")
    parser.add_argument("--resume", type=Path, help="Retry an interrupted publication from its output folder")
    args = parser.parse_args()
    if args.resume:
        require(args.publish and not args.version and not args.notes, "Use --publish --resume DIR")
        out = args.resume.resolve()
        require(out.parent == (ROOT / "dist/releases").resolve(), "Wrong release directory")
        publish(out, json.loads((out / "release.json").read_text()))
        return

    require(args.version and args.publish == bool(args.notes),
            "Supply a version. Publishing requires both --publish and --notes FILE.")
    notarized = args.publish or args.notarize
    if notarized:
        run("./notarize.sh", "check")
    before = clean_head()
    original = info(ROOT)
    version = next_version(original[VERSION], args.version)
    previous = "v" + original[VERSION]
    if args.publish:
        require(args.notes.resolve().suffix.lower() == ".md", "Pass a Markdown file for release notes")
        notes = args.notes.read_text().strip()
        require(notes and not re.search(r"[\u1100-\u11ff\u3130-\u318f\uac00-\ud7af]", notes),
                "Provide nonempty English release notes")
        branch = check_remote()
        check_previous_identity(previous, original)
        require(api("releases/latest")["tag_name"] == previous, "Checkout and latest release disagree")
        require(not release_for("v" + version) and
                not git("ls-remote", "origin", f"refs/tags/v{version}"), "Release or tag already exists")
    print(f"Building {APP} {version} from {before}", flush=True)
    run(sys.executable, "-B", "Tests/test_release.py")
    out = build(version, notarized=notarized)
    require(clean_head() == before, "Checkout changed during build")
    kind = "notarized release" if notarized else "development rehearsal (not for distribution)"
    print(f"Verified {kind} in {out}", flush=True)
    if not args.publish:
        return

    require(check_remote() == branch, "Branch changed during build")
    bump(ROOT, version)
    run("git", "diff", "--check")
    run("git", "commit", "--only", "-m", f"Release {APP} {version}", "--", *METADATA)
    commit = clean_head()
    (out / "notes.md").write_text(notes + "\n")
    state = dict(repository=REPO, version=version, previous=previous, branch=branch, commit=commit,
                 hashes={name: digest(out / name) for name in (*files(version), "notes.md")})
    (out / "release.json").write_text(json.dumps(state, indent=2) + "\n")
    print(f"To retry this publication, run ./release.py --publish --resume '{out}'", flush=True)
    publish(out, state)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, ET.ParseError) as error:
        sys.exit(f"Release stopped. {error}")
