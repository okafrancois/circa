#!/usr/bin/env python3
"""Run the CEF-free Quit Apple Event regression (`OrbitApplicationQuitTests`).

Builds the CMake target in an already configured product build directory, then runs every
synthetic scenario declared in `native/OrbitChromium/Tests/ApplicationQuitTests.mm`, each in its
own hidden, activation-prohibited process with a fresh private synthetic root. No CEF, windows,
network, signing or Keychain implementation is involved, and no personal session root is read.
"""
import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "native/OrbitChromium/Tests/ApplicationQuitTests.mm"
TARGET = "OrbitApplicationQuitTests"


def scenarios(source=SOURCE):
    """The scenario allowlist exactly as the test executable checks it."""
    text = source.read_text()
    match = re.search(r"Check\(\[@\[(.*?)\]\s*containsObject:scenario\]", text, re.S)
    if not match:
        raise SystemExit(f"scenario allowlist not found in {source}")
    names = re.findall(r'@"([a-z-]+)"', match.group(1))
    if not names or len(names) != len(set(names)):
        raise SystemExit(f"invalid scenario allowlist in {source}")
    return names


def default_build_directory():
    flavor = json.loads((ROOT / "release/config.json").read_text())["cef_flavor"]
    return ROOT / "native/OrbitChromium/build" / f"app-{flavor}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, default=None,
                        help="configured product build directory (default: build/app-<release cef_flavor>)")
    parser.add_argument("--no-build", action="store_true", help="run an executable that is already built")
    parser.add_argument("--timeout", type=float, default=20, help="seconds allowed per scenario")
    parser.add_argument("-v", "--verbose", action="store_true", help="print each scenario's output")
    args = parser.parse_args()
    build = (args.build or default_build_directory()).resolve()
    if not (build / "CMakeCache.txt").is_file():
        raise SystemExit(f"{build} is not a configured build; run scripts/orbit-chromium-app.py build first")
    if not args.no_build:
        subprocess.run(["cmake", "--build", str(build), "--target", TARGET], check=True)
    executable = build / "Tests" / TARGET
    if not executable.is_file():
        raise SystemExit(f"missing {executable}")

    failures = []
    names = scenarios()
    for name in names:
        # mkdtemp creates the directory 0700 and owned by this user, as the executable requires.
        with tempfile.TemporaryDirectory(prefix="circa-quit-root.") as root:
            try:
                result = subprocess.run([str(executable), name, "--use-mock-keychain", root],
                                        capture_output=True, text=True, timeout=args.timeout)
                output, code = (result.stdout + result.stderr).strip(), result.returncode
            except subprocess.TimeoutExpired:
                output, code = f"timed out after {args.timeout:g} s", None
        passed = code == 0 and f"PASS {name} " in output
        if not passed:
            failures.append(name)
        if args.verbose or not passed:
            print(f"{'PASS' if passed else 'FAIL'} {name} (rc={code})")
            for line in output.splitlines():
                print("    " + line)
    print(f"{len(names) - len(failures)}/{len(names)} quit scenarios passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
