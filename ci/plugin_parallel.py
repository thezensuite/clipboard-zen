"""Generated from Zen Suite Tools/Plugins/parallel.py. Run only in the read-only planner."""
import hashlib
import json
import os
from pathlib import Path
import re
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path.cwd() / "sdk/ci"))
from plugin import PRODUCT, REPO, api, candidate, output, rehearsal, require

LAYOUT = PRODUCT == "LayoutZen"
APP = ".github/workflows/" + ("release.yml" if LAYOUT else "build.yml")
PLUGIN = ".github/workflows/plugin.yml"
VERSION = r"(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){2}"
VERIFIED = {"plan", "verify (macos-15)", "verify (macos-15-intel)"}


def listing(path, key):
    page = api(path + ("&" if "?" in path else "?") + "per_page=100")
    require(len(page[key]) == page["total_count"], "Incomplete evidence. Inspect Actions manually.")
    return page[key]


def passed(run):
    route = f"actions/runs/{int(run['id'])}/attempts/{int(run['run_attempt'])}/jobs"
    return {j["name"] for j in listing(route, "jobs") if j["conclusion"] == "success"}


def artifacts(run):
    return listing(f"actions/runs/{int(run['id'])}/artifacts", "artifacts")


def trusted(run, path, sha):
    return (run["path"] == path and run["head_repository"]["full_name"] == REPO
            and run["head_branch"] == "main" and run["head_sha"] == sha)


def proposed(run, sha):
    """Only a successful protected signing job can supply the paired manifest."""
    require(trusted(run, APP, sha) and run["event"] == "workflow_dispatch"
            and run["display_title"] == "rehearse · " + sha and run["run_attempt"] == 1
            and run["conclusion"] == "success", "Unexpected standalone rehearsal")
    prefix = "" if LAYOUT else "deliver / "
    jobs = passed(run)
    require(prefix + "sign" in jobs and prefix + "publish" not in jobs, "Missing standalone signature")
    signed = [a for a in artifacts(run) if a["name"].startswith("verified-1-")]
    require(len(signed) == 1 and not signed[0]["expired"], "Ambiguous or expired rehearsal")
    match = re.fullmatch(r"verified-1-([a-f0-9]{64})", signed[0]["name"])
    require(match, "Invalid signed manifest")
    return dict(bundle=str(int(signed[0]["id"])), manifest=match[1])


def unpack(folder, manifest, sha):
    """Check every file against the signer manifest. Never execute downloaded code."""
    files = {}
    for path in folder.iterdir():
        require(path.is_file() and not path.is_symlink(), "Invalid rehearsal file")
        files[path.name] = "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()
    actual = hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()
    require(actual == manifest, "Rehearsal contents changed")
    modules = [name for name in files if name.endswith(".dylib")]
    if not modules:
        print("::warning::No paired module. Inspect the standalone job before manual backfill.")
        return None
    require(len(modules) == 1, "Unexpected module count")
    asset, = modules
    match = re.fullmatch(rf"{PRODUCT}-({VERSION})-plugin-v1-arm64\.dylib", asset)
    require(match and match[1] != "0.0.0", "Wrong plugin identity")
    item = dict(sha=sha, product=PRODUCT, version=match[1], asset=asset)
    require(api("commits/main")["sha"] == sha, "Main moved")
    if api("releases/latest")["target_commitish"] == sha:
        live, assets = candidate()
        require(live["sha"] == sha and live["asset"] == asset, "Wrong live release")
        if any(a["name"] == asset for a in assets):
            return None
    if reusable(item, True):
        return None
    return dict(item, digest=files[asset].split(":")[1])


def reusable(item, automatic):
    """Only consume exact, fully verified artifacts. Never execute producer code."""
    sha, version = item["sha"], item["version"]
    runs = listing("actions/workflows/plugin.yml/runs?head_sha=" + sha, "workflow_runs")
    prefix = f"plugin-v1-{sha}-{version}-"
    matches, attempted = [], False
    for run in runs:
        if (str(run["id"]) == os.environ["GITHUB_RUN_ID"] or
                not trusted(run, PLUGIN, sha) or run["event"] not in ("workflow_run", "workflow_dispatch")):
            continue
        for a in artifacts(run):
            if not a["name"].startswith(prefix):
                continue
            attempted = True
            match = re.fullmatch(re.escape(prefix) + r"1-([a-f0-9]{64})", a["name"])
            required = VERIFIED if run["event"] == "workflow_run" else VERIFIED | {"build", "sign"}
            if (match and not a["expired"] and run["run_attempt"] == 1 and run["status"] == "completed"
                    and required <= passed(run)):
                matches.append(dict(source=str(int(run["id"])), artifact=str(int(a["id"])),
                                    digest=match[1]))
    require(len(matches) <= 1, "Ambiguous verified plugin. Inspect producer runs.")
    if matches:
        return matches[0]
    if attempted and automatic:
        raise ValueError("Previous attempt needs manual recovery. Refusing automatic re-signing.")
    return None


def publication_complete(sha):
    # A public tag may be visible while the app still compares its exact asset set.
    workflow = APP.split("/")[-1]
    path = f"actions/workflows/{workflow}/runs?event=workflow_dispatch&head_sha={sha}"
    return any(trusted(run, APP, sha) and run["display_title"] == "publish · " + sha
               and run["conclusion"] == "success"
               and ("publish" if LAYOUT else "deliver / publish") in passed(run)
               for run in listing(path, "workflow_runs"))


def decide(event, operation, sha):
    require(os.environ["GITHUB_REF"] == "refs/heads/main" and os.environ["GITHUB_REF_PROTECTED"] == "true"
            and re.fullmatch("[0-9a-f]{40}", sha) and api("commits/main")["sha"] == sha,
            "Expected the current protected main commit")
    automatic = os.environ["GITHUB_EVENT_NAME"] == "workflow_run"
    if not automatic:
        require(os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch" and operation in ("attach", "rehearse"),
                "Invalid manual operation")
        if operation == "rehearse":
            return rehearsal(os.environ["ZEN_STANDALONE_RUN"])
    else:
        run = event["workflow_run"]
        require(run["head_repository"]["full_name"] == REPO, "Foreign workflow")
        require(event["action"] == "completed" and run["conclusion"] == "success", "Unexpected completion")
        if run["display_title"] == "rehearse · " + sha:
            return proposed(run, sha)
        if LAYOUT and run["event"] == "release":
            require(run["path"] == ".github/workflows/published.yml", "Wrong listener")
        else:
            require(trusted(run, APP, sha) and run["event"] == "workflow_dispatch"
                    and run["display_title"] == "publish · " + sha
                    and ("publish" if LAYOUT else "deliver / publish") in passed(run), "Missing publication")
    item, assets = candidate()
    if automatic and run["head_sha"] != item["sha"]:
        return None
    if any(a["name"] == item["asset"] for a in assets):
        return None
    prior = reusable(item, automatic)
    if prior:
        return {**item, **prior}
    if automatic:
        print("No verified plugin yet. Check the producer or dispatch attach manually.")
        return None
    return item


if __name__ == "__main__":
    require(os.environ["GITHUB_RUN_ATTEMPT"] == "1", "Inspect existing artifacts before a fresh dispatch")
    if sys.argv[1:] == ["unpack"]:
        result = unpack(Path(os.environ["RUNNER_TEMP"]) / "bundle", os.environ["MANIFEST"], os.environ["GITHUB_SHA"])
    else:
        result = decide(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()),
                        os.environ.get("ZEN_PLUGIN_OPERATION"), os.environ["GITHUB_SHA"])
    if result:
        output(result)
