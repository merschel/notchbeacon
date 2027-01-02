#!/usr/bin/env python3
"""Measures how much of the code the self-test runs through.

  scripts/coverage.py                  builds with counters, runs the self-test, prints every file, least covered first
  scripts/coverage.py --report         prints the last measurement again, without building or testing
  scripts/coverage.py --report Usage   which functions of Usage.swift are not reached, and the lines
  scripts/coverage.py --min 60         exit code 1 if the total is below 60 %

Builds into .build/coverage, so the normal build stays as it is. Nothing gets installed or started.
"Covered" means the line ran during the self-test. Whether anything checked the result is a different question.
"""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / ".build" / "coverage"
APP = OUT / "release" / "Notchrora"
RAW, DATA = OUT / "selftest.profraw", OUT / "selftest.profdata"
# Tools for us, not part of what people use: checks, films, measurements, the test driver.
TOOLS = {"LayoutCheck", "DockCheck", "TestDefaults", "SourceCheck", "Film", "RingFilm", "RingLoad", "LipRun", "Drive", "Stage"}


def run(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], cwd=ROOT, check=True, **kw)


def measure():
    print("Building with counters …", flush=True)
    build = subprocess.run(["swift", "build", "-c", "release", "--scratch-path", str(OUT),
                            "-Xswiftc", "-profile-generate", "-Xswiftc", "-profile-coverage-mapping"],
                           cwd=ROOT, capture_output=True, text=True)
    if build.returncode:
        sys.exit(build.stdout[-4000:] + build.stderr[-4000:])
    print("Running the self-test …", flush=True)
    RAW.unlink(missing_ok=True)
    DATA.unlink(missing_ok=True)
    # A failed self-test makes the numbers worthless: parts of it may not have run.
    test = subprocess.run([str(APP), "--selftest"], cwd=ROOT, env={**os.environ, "LLVM_PROFILE_FILE": str(RAW)})
    if test.returncode:
        sys.exit("The self-test failed, nothing measured.")
    run("xcrun", "llvm-profdata", "merge", "-sparse", RAW, "-o", DATA)


def export(*extra):
    if not DATA.exists():
        sys.exit("Nothing measured yet. Run scripts/coverage.py without --report first.")
    text = run("xcrun", "llvm-cov", "export", APP, "-instr-profile", DATA, *extra, capture_output=True, text=True).stdout
    return json.loads(text)["data"][0]


def table():
    files = [(Path(f["filename"]).stem, f["summary"]["lines"]) for f in export("-summary-only")["files"]]
    app = [(n, s) for n, s in files if n not in TOOLS]
    for name, s in sorted(app, key=lambda x: x[1]["covered"] - x[1]["count"]):
        print(f"{name + '.swift':24}{s['percent']:6.1f} %   {s['count'] - s['covered']:5} of {s['count']:5} lines not reached")
    count, covered = sum(s["count"] for _, s in app), sum(s["covered"] for _, s in app)
    total = 100 * covered / count
    print(f"\nTotal: {total:.1f} % ({covered} of {count} lines), without our own tools ({', '.join(sorted(TOOLS))})")
    return total


def demangle(names):
    return run("xcrun", "swift-demangle", "--simplified", "--compact", input="\n".join(names), capture_output=True, text=True).stdout.splitlines()


def gaps(name):
    """Functions of one file that never ran, with their lines. Closures inside them are left out."""
    hit, missed = set(), {}
    for f in export()["functions"]:
        if Path(f["filenames"][0]).stem.lower() != name.lower().removesuffix(".swift"):
            continue
        first, last = f["regions"][0][0], f["regions"][0][2]
        if f["count"]:
            hit.add((first, last))
        else:
            missed[(first, last)] = f["name"].split(":")[-1]
    left = {k: v for k, v in missed.items() if k not in hit and not any(o != k and o[0] <= k[0] and k[1] <= o[1] for o in missed)}
    if not hit and not missed:
        sys.exit(f"No code in {name}.swift, or no such file.")
    for (first, last), text in sorted(zip(left, demangle(left.values()))):
        print(f"{first:5}–{last:<5} {text}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--report", nargs="?", const="", metavar="FILE")
    p.add_argument("--min", type=float, default=0, metavar="PERCENT")
    a = p.parse_args()
    if a.report:
        return gaps(a.report)
    if a.report is None:
        measure()
    total = table()
    if total < a.min:
        sys.exit(f"Below the {a.min:g} % asked for.")


main()
