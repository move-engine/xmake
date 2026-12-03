"""Build an embedded executable, exercise it on the host, and measure the tested file."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def download(url, destination, digest):
    run("curl.exe" if windows else "curl", "-fsSL", "--retry", "3", "-o", destination, url)
    with destination.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise ValueError(f"Download digest mismatch for {destination.name}")


def test(executable, suite, markers):
    result = subprocess.run([executable, "l", "-v", "tests/run.lua", suite],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    log = result.stdout.decode("utf-8", errors="replace")
    print(log, flush=True)
    result.check_returncode()
    for marker in ["1 test(s) succeed", *markers]:
        if log.count(marker) != 1:
            raise ValueError(f"{suite} did not report exactly one {marker!r}")
    if re.search(r"skipping tests|>>\s+skipped ", log, re.I):
        raise ValueError(f"{suite} skipped tests")


windows = os.name == "nt"
platform = "win64.exe" if windows else "linux.x86_64"
exe_name = "xmake.exe" if windows else "xmake"
root = Path.cwd()
with tempfile.TemporaryDirectory() as temp:
    tools = Path(temp)
    bootstrap = tools / exe_name
    download(f"https://github.com/xmake-io/xmake/releases/download/v3.1.2/xmake-bundle-v3.1.2.{platform}",
             bootstrap, "4c4da899972a431e9d340d3d2fe70bf760a5459bc1f859f5e7ef0f01700b84c9" if windows else
             "ac216aa71f4954cc1129aabf1099571d618211c1ef8db8fba871377ec5fb47cd")
    bootstrap.chmod(0o755)
    flags = ["-a", "x64"]
    if not windows:
        zig = tools / "zig.tar.xz"
        download("https://ziglang.org/download/0.14.0/zig-linux-x86_64-0.14.0.tar.xz", zig,
                 "473ec26806133cf4d1918caf1a410f8403a13d979726a9045b421b685031a982")
        run("tar", "-xf", zig, "-C", tools)
        os.environ["PATH"] = str(tools / "zig-linux-x86_64-0.14.0") + os.pathsep + os.environ["PATH"]
        flags = ["--toolchain=zig", "--cross=x86_64-linux-musl"]
    run(bootstrap, "f", "-y", "-m", "release", "--embed=y", "-c", *flags, cwd="core")
    run(bootstrap, "-y", cwd="core")

    gcc_package = "windows-x86_64-ucrt64.zip" if windows else "linux-x86_64-glibc2.35.tar.gz"
    archive = tools / gcc_package
    download("https://github.com/move-engine/move-toolchains/releases/download/toolchains-2026.08.11/"
             + "gcc-16.2.0-move.2-" + gcc_package, archive,
             "9410970c23fc6b4e6f67b49a410bf34f129463bab40e791ed41c9cbe7fce92a5" if windows else
             "84b11f035577ed7621d91bb0a389ac09f6742e920bcc3d749b4605a7d9ce4265")
    gcc_root = tools / "gcc-package"
    gcc_root.mkdir()
    run("tar", "-xf", archive, "-C", gcc_root)
    gcc, = (path for path in gcc_root.rglob("gcc.exe" if windows else "gcc") if path.is_file())
    executable = root / "core" / "build" / exe_name
    os.environ["PATH"] = os.pathsep.join([str(executable.parent), str(gcc.parent), os.environ["PATH"]])
    if not Path(shutil.which(exe_name)).samefile(executable):
        raise ValueError("Child builds would run a different executable")
    if not windows:
        os.environ["LD_LIBRARY_PATH"] = str(gcc.parent.parent / "lib64")
    if subprocess.check_output(["gcc", "-dumpfullversion"], text=True).strip() != "16.2.0":
        raise ValueError("Expected GCC 16.2.0")
    for variable in ["XMAKE_PROGRAM_FILE", "XMAKE_PROGRAM_DIR"]:
        os.environ.pop(variable, None)
    test(executable, "modules/parse_deps", ["running test_dollar_in_path", "running test_phony_rules",
                                          "finished 2 test method(s)"])
    test(executable, "gcc_header_dependencies", ["fallback scanner: false", "fallback scanner: true",
                                                "finished 1 test method(s)"])
    output = root / "qualified" / platform
    output.mkdir(parents=True)
    asset = output / exe_name
    shutil.copyfile(executable, asset)
    record = dict(source=os.environ["GITHUB_SHA"], size=asset.stat().st_size,
                  sha256=hashlib.sha256(asset.read_bytes()).hexdigest(), parser=2, native=1, fallback=1)
    (output / "qualification.json").write_text(json.dumps(record, sort_keys=True))
    print(record)
