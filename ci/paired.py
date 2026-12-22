"""Shared with utility ci/paired.py. Keep build, signing and publication in separate jobs."""
import hashlib
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import zipfile

SDK = "7f43f0fdcef4ae35e2d2ed9555e67551c7a2d798"


def build():
    """Use only the reviewed SDK and a clean copy of the same utility Git index."""
    work = Path(os.environ["RUNNER_TEMP"])
    sdk = work / "sdk"
    source = work / "utility"
    if sp.check_output(["git", "rev-parse", "HEAD"], text=True).strip() != os.environ["GITHUB_SHA"]:
        raise ValueError("Wrong utility checkout")
    sp.run(["git", "checkout-index", "--all", f"--prefix={source}/"], check=True)
    sdk.mkdir()

    def run(*args):
        sp.run(args, check=True, cwd=sdk)

    run("git", "init", "-q")
    run("git", "fetch", "--depth=1", "https://github.com/thezensuite/zen-suite.git", SDK)
    run("git", "checkout", "--detach", SDK)
    os.environ["ZEN_PLUGIN_SOURCE"] = str(source)
    # Two concurrent cold downloads can race on the same Sparkle archive.
    # Populate this SDK checkout first so its build reuses the local artifact.
    run("swift", "package", "--cache-path", work / "swiftpm-cache", "resolve")
    run("git", "diff", "--exit-code", "--", "Package.resolved")
    run("./build.sh")
    run("git", "diff", "--exit-code", "--", "Package.resolved")
    run("./Tools/check-package.sh")
    run("python3", "-B", "ci/check_download.py")
    run("python3", "-B", "ci/plugin.py", "stage")


def prepare(tmp, product, version, standalone):
    # Never rerun an optional Apple submission on a retry of an app job.
    if os.environ.get("GITHUB_RUN_ATTEMPT") != "1":
        return standalone()
    with tempfile.TemporaryDirectory(dir=tmp) as work:
        env = {k: os.environ[k] for k in ("HOME", "PATH", "TMPDIR", "DEVELOPER_DIR", "GITHUB_SHA",
                                         "GITHUB_REPOSITORY") if k in os.environ}
        env.update(RUNNER_TEMP=work, ZEN_PRODUCT=product, ZEN_VERSION=version, LC_ALL="C",
                   GIT_TERMINAL_PROMPT="0")
        try:
            worker = sp.Popen([sys.executable, "-B", __file__], env=env, start_new_session=True)
        except OSError:
            print("::warning::Plugin worker unavailable. Continuing with the app.")
            return standalone()
        try:
            standalone()
            try:
                if worker.wait(timeout=900):
                    raise ValueError("Plugin worker failed")
                candidate = tmp / "unsigned/candidate.zip"
                combined = tmp / "unsigned/combined.zip"
                shutil.copyfile(candidate, combined)
                with zipfile.ZipFile(combined, "a") as archive:
                    archive.write(Path(work) / "candidate.dylib", f"plugin-{version}.dylib")
                combined.replace(candidate)
            except (OSError, ValueError, zipfile.BadZipFile, sp.TimeoutExpired) as error:
                print(f"::warning::Plugin build unavailable ({error}). Continuing with the app.")
        finally:
            if worker.poll() is None:
                try:
                    os.killpg(worker.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                worker.wait()


def isolate(tmp, product, version):
    """Before loading credentials, remove the optional dylib from the DMG input."""
    image = tmp / "image"
    plugin = image / f"plugin-{version}.dylib"
    extras = set(image.iterdir()) - {image / (product + ".app")}
    if not extras:
        return
    if extras != {plugin} or plugin.is_symlink() or not plugin.is_file() or plugin.stat().st_nlink != 1:
        raise ValueError("Unexpected disk image content")
    plugin = plugin.rename(tmp / "unsigned-plugin.dylib")
    try:
        sp.run(["lipo", plugin, "-verify_arch", "arm64", "x86_64"], check=True)
        sp.run(["codesign", "--verify", "--strict", "--all-architectures", plugin], check=True)
        plugin.rename(tmp / "ready-plugin.dylib")
    except (OSError, sp.CalledProcessError):
        print("::warning::Skipping invalid plugin candidate.")


def before_sign(tmp, api):
    """A partial restart can still download the first attempt's candidate."""
    plugin = tmp / "ready-plugin.dylib"
    if not plugin.exists():
        return
    try:
        env = os.environ
        sha = env["GITHUB_SHA"]
        workflow = env["GITHUB_WORKFLOW_REF"].split("@")[0].split("/")[-1]
        page = api(f"actions/workflows/{workflow}/runs?event=workflow_dispatch&head_sha={sha}&per_page=100")
        runs = page["workflow_runs"]
        if (env["GITHUB_RUN_ATTEMPT"] == "1" and len(runs) == page["total_count"]
                and not any(str(run["id"]) != env["GITHUB_RUN_ID"] and run["head_branch"] == "main"
                            and run["display_title"] == "rehearse · " + sha
                            and run["head_repository"]["full_name"] == env["GITHUB_REPOSITORY"]
                            for run in runs)):
            return
    except (KeyError, TypeError, ValueError, OSError, sp.CalledProcessError):
        pass
    plugin.unlink()
    print("::warning::Could not confirm a first rehearsal. Inspect previous submissions before backfill.")


def include(tmp, product, version, files):
    """Bind the notarized module to the verified manifest after Sparkle has finished."""
    source = tmp / "accepted-plugin.dylib"
    if source.exists():
        if source.is_symlink() or not source.is_file():
            raise ValueError("Invalid plugin file")
        target = tmp / "final" / f"{product}-{version}-plugin-v1-arm64.dylib"
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        source.rename(target)
        files = {**files, target.name: "sha256:" + digest}
    return files


def separate(folder, product, version):
    """Remove only the expected module before validating the strict public file set."""
    plugin = folder / f"{product}-{version}-plugin-v1-arm64.dylib"
    if plugin.is_symlink():
        raise ValueError("Invalid plugin file")
    if not plugin.exists():
        return {}
    digest = hashlib.sha256(plugin.read_bytes()).hexdigest()
    plugin.unlink()
    return {plugin.name: "sha256:" + digest}


if __name__ == "__main__":
    build()
