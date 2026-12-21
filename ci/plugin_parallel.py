"""Generated from Zen Suite Tools/Plugins/parallel.py. Run only in the read-only planner."""
import json
import os
from pathlib import Path
import re
import sys
import time

if __name__ == "__main__":
    sys.path.insert(0, str(Path.cwd() / "sdk/ci"))
from plugin import PRODUCT, REPO, api, candidate, output, rehearsal, require

LAYOUT = PRODUCT == "LayoutZen"
APP = ".github/workflows/" + ("release.yml" if LAYOUT else "build.yml")
PLUGIN = ".github/workflows/plugin.yml"
VERSION = r"(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){2}"
VERIFIED = {"plan", "build", "sign", "verify (macos-15)", "verify (macos-15-intel)"}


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
    # Read metadata only. The app uses its real release planner for patch, minor and major.
    require(trusted(run, APP, sha) and run["event"] == "workflow_dispatch"
            and run["display_title"] == "rehearse · " + sha and run["run_attempt"] == 1,
            "Unexpected source for plugin preparation")
    for _ in range(40):
        current = api(f"actions/runs/{int(run['id'])}")
        require(trusted(current, APP, sha) and current["run_attempt"] == 1 and
                current["conclusion"] in (None, "success"), "Rehearsal changed or failed")
        markers = [a for a in artifacts(current) if a["name"].startswith("plugin-plan-")]
        if markers:
            require(len(markers) == 1 and not markers[0]["expired"], "Ambiguous or expired plan")
            match = re.fullmatch(f"plugin-plan-1-{sha}-v({VERSION})-v({VERSION})", markers[0]["name"])
            require(match, "Invalid plan")
            previous, version = match.groups()
            require(tuple(map(int, version.split("."))) > tuple(map(int, previous.split("."))),
                    "Version must advance")
            latest = api("releases/latest")
            if latest["tag_name"] == "v" + version and latest["target_commitish"] == sha:
                return version
            require(latest["tag_name"] == "v" + previous and not latest["draft"] and not latest["prerelease"]
                    and latest["target_commitish"] != sha, "Stale plan")
            return version
        time.sleep(15)
    raise ValueError("No trusted app plan. Inspect the standalone run before manual recovery.")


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
            if (match and not a["expired"] and run["run_attempt"] == 1 and run["status"] == "completed"
                    and VERIFIED <= passed(run)):
                matches.append(dict(source=str(int(run["id"])), artifact=str(int(a["id"])),
                                    digest=match[1]))
    require(len(matches) <= 1, "Ambiguous verified plugin. Inspect producer runs.")
    if matches:
        return matches[0]
    if attempted and automatic:
        raise ValueError("Previous attempt needs manual recovery. Refusing automatic re-signing.")
    return None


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
        if event["action"] == "requested":
            version = proposed(run, sha)
            require(api("commits/main")["sha"] == sha, "Main moved during planning")
            item = dict(sha=sha, product=PRODUCT, version=version, asset=f"{PRODUCT}-{version}-plugin-v1-arm64.dylib")
            if api("releases/latest")["target_commitish"] == sha:
                live, assets = candidate()
                require(live["sha"] == sha and live["version"] == version, "Wrong public release")
                if any(a["name"] == item["asset"] for a in assets):
                    return None
            if reusable(item, True):
                return None
            return item
        require(event["action"] == "completed" and run["conclusion"] == "success", "Unexpected completion")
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
    result = decide(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()),
                    os.environ.get("ZEN_PLUGIN_OPERATION"), os.environ["GITHUB_SHA"])
    if result:
        output(result)
