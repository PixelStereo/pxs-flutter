#!/usr/bin/env python3
"""The Swift packages (iOS, macOS) list pxs-core's sources by hand: builds each list as one library, so that a source that pxs-core
added, renamed or removed is seen here and not in the application. Usage: check_package.py [compiler]"""
import concurrent.futures
import os
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORE = ROOT / "third_party" / "pxs-core"
CXX = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("CXX", "c++")


def sources(package):
    text = (ROOT / package / "pxs_flutter" / "Package.swift").read_text()
    listed = re.search(r"let core = \[(.*?)\]", text, re.S)
    if not listed:
        sys.exit(f"{package}: no `let core = [...]` in Package.swift")
    return re.findall(r'"([^"]+\.cpp)"', listed.group(1))


def main():
    ios, macos = sources("ios"), sources("macos")
    if ios != macos:
        sys.exit("ios and macos do not list the same sources: " + ", ".join(sorted(set(ios) ^ set(macos))))
    missing = [s for s in ios if not (CORE / "src" / s).is_file()]
    if missing:
        sys.exit("listed in Package.swift, not in pxs-core: " + ", ".join(missing))
    with tempfile.TemporaryDirectory() as out:
        def build(source):
            made = os.path.join(out, source.replace("/", "_") + ".o")
            return subprocess.run([CXX, "-std=c++20", "-fPIC", "-c", str(CORE / "src" / source), "-o", made,
                                   "-I", str(CORE / "include"), "-I", str(CORE / "src"), "-I", str(CORE / "third_party"),
                                   "-I", str(ROOT / "ios" / "pxs_flutter" / "Sources" / "PxsCoreNative" / "generated")]).returncode, made
        with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
            built = list(pool.map(build, ios))
        if any(code for code, _ in built):
            sys.exit(1)
        undefined = [] if sys.platform == "darwin" else ["-Wl,--no-undefined"]
        linked = subprocess.run([CXX, "-shared", *undefined, *(made for _, made in built), "-o", os.path.join(out, "check")]).returncode
    if linked:
        sys.exit("the listed sources do not link: one that they need is not in Package.swift")
    print(f"{len(ios)} sources, one library")


main()
