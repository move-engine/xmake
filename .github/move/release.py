"""Stage both tested executables, or promote their draft on an owner tag push."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

repo = os.environ["GITHUB_REPOSITORY"]
sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
tag = os.environ["TAG"]
platforms = {"linux.x86_64": "xmake", "win64.exe": "xmake.exe"}
repo_api = f"repos/{repo}"


def gh(*args):
    return subprocess.check_output(["gh", *args])


def api(endpoint, *args):
    return json.loads(gh("api", f"{repo_api}/{endpoint}", *args))


def measurements(data):
    return {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def asset_name(platform):
    return f"xmake-bundle-{tag}.{platform}"


def qualification(directory):
    records = {}
    for platform, filename in platforms.items():
        folder = directory / f"qualified-{platform}"
        record = json.loads((folder / "qualification.json").read_text())
        actual = measurements((folder / filename).read_bytes())
        if record != dict(actual, source=sha, parser=2, native=7, fallback=5):
            raise ValueError(f"Qualification record mismatch for {platform}")
        records[asset_name(platform)] = actual
    return records


def verify(release, records):
    if not release["draft"] or release["target_commitish"] != sha or release["tag_name"] != tag:
        raise ValueError("Draft identity mismatch")
    if {asset["name"] for asset in release["assets"]} != records.keys() or len(release["assets"]) != 2:
        raise ValueError("Expected exactly the two qualified assets")
    for asset in release["assets"]:
        data = gh("api", "-H", "Accept: application/octet-stream",
                  f"{repo_api}/releases/assets/{asset['id']}")
        if measurements(data) != records[asset["name"]]:
            raise ValueError(f"Draft download mismatch for {asset['name']}")


def notes(run_id, records):
    lines = [f"Qualified source `{sha}`.",
             f"[Qualification run {run_id}](https://github.com/{repo}/actions/runs/{run_id})",
             "Each platform passed two parser tests. Both GCC scanners passed tests for header changes, retries, "
             "inherited modules, provider changes and installation. The native GCC scanner also passed the module "
             "ownership and `std.compat` tests. MSVC passed the inherited module tests on Windows.",
             "", "| Asset | Bytes | SHA-256 |", "| --- | ---: | --- |"]
    for name, record in records.items():
        lines.append(f"| {name} | {record['size']} | `{record['sha256']}` |")
    return "\n".join(lines)


def find_release():
    pages = json.loads(gh("api", "--paginate", "--slurp", f"{repo_api}/releases?per_page=100"))
    matches = [release for page in pages for release in page if release["tag_name"] == tag]
    if len(matches) > 1:
        raise ValueError("Ambiguous release tag")
    return matches[0] if matches else None


def stage(temp):
    records = qualification(Path("artifacts"))
    run_id = os.environ["GITHUB_RUN_ID"]
    body = notes(run_id, records)
    refs = api(f"git/matching-refs/tags/{tag}")
    if any(ref["ref"] == f"refs/tags/{tag}" for ref in refs):
        raise ValueError("Staging requires an unused tag")
    release = find_release()
    if release is None:
        release = api("releases", "-X", "POST", "-f", f"tag_name={tag}", "-f", f"name={tag}",
                      "-f", f"target_commitish={sha}", "-f", f"body={body}", "-F", "draft=true")
    if (not release["draft"] or release["target_commitish"] != sha or
            release["body"] != body):
        raise ValueError("The existing release belongs to a different qualification")
    existing = {asset["name"] for asset in release["assets"]}
    if existing - records.keys():
        raise ValueError("Unexpected assets in draft")
    for platform, filename in platforms.items():
        name = asset_name(platform)
        if name not in existing:
            file = temp / name
            shutil.copyfile(Path("artifacts") / f"qualified-{platform}" / filename, file)
            gh("release", "upload", tag, str(file), "--repo", repo)
    verify(api(f"releases/{release['id']}"), records)
    print(f"Verified draft {release['id']}\n{body}")


def verify_qualification(temp):
    release = find_release()
    if not release or not release["draft"] or release["target_commitish"] != sha:
        raise ValueError("Missing matching draft")
    match = re.search(r"^\[Qualification run ([0-9]+)\]", release["body"], re.M)
    if not match:
        raise ValueError("Missing qualification run")
    run_id = match[1]
    run = api(f"actions/runs/{run_id}")
    if (run["path"] != ".github/workflows/move-release.yml" or run["head_branch"] != "move" or
            run["head_sha"] != sha or run["event"] != "workflow_dispatch" or run["conclusion"] != "success"):
        raise ValueError("Expected a successful release qualification on move at the tagged commit")
    gh("run", "download", run_id, "--repo", repo, "--pattern", "qualified-*", "--dir", str(temp))
    records = qualification(temp)
    if release["body"] != notes(run_id, records):
        raise ValueError("Draft notes differ from the successful qualification")
    verify(release, records)
    print(f"Verified draft {release['id']} against qualification {run_id}")
    return release["id"]


def publish(temp):
    release_id = verify_qualification(temp)
    if api(f"commits/refs/tags/{tag}")["sha"] != sha:
        raise ValueError("Tag moved after qualification")
    api(f"releases/{release_id}", "-X", "PATCH", "-F", "draft=false")


if __name__ == "__main__":
    version = re.search(r'^set_version\("([\d.]+)"', Path("core/xmake.lua").read_text(), re.M)[1]
    if not re.fullmatch(rf"v{re.escape(version)}-move\.[1-9][0-9]*", tag):
        raise ValueError("Tag must match the source version and a positive Move revision")
    with tempfile.TemporaryDirectory() as directory:
        {"stage": stage, "verify": verify_qualification, "publish": publish}[sys.argv[1]](Path(directory))
