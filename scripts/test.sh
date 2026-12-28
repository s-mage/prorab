#!/usr/bin/env bash
set -euo pipefail

# Runs Swift Testing tests (skipping the empty XCTest suite) with compact dot progress.
# Usage:
#   ./scripts/test.sh [extra swift build/test flags, e.g. --filter Foo]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

BUILD_ARGS=()
TEST_ARGS=(--disable-xctest --skip-build)

while [[ $# -gt 0 ]]; do
    case "$1" in
        --filter)
            if [[ $# -lt 2 ]]; then
                echo "Error: --filter requires a pattern." >&2
                exit 2
            fi
            TEST_ARGS+=(--filter "$2")
            shift 2
            ;;
        --filter=*)
            TEST_ARGS+=("$1")
            shift
            ;;
        *)
            BUILD_ARGS+=("$1")
            TEST_ARGS+=("$1")
            shift
            ;;
    esac
done

swift build --build-tests ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}

python3 -u - "${TEST_ARGS[@]}" <<'PY'
import re
import subprocess
import sys
import time

ansi_re = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
passed_re = re.compile(r"Test .+ passed after ")
failed_re = re.compile(r"Test .+ failed after ")
issue_re = re.compile(r"Test .+ recorded an issue ")
summary_re = re.compile(r"Test run with (\d+) tests? in \d+ suites? (?:passed|failed) after ([0-9.]+) seconds")

cmd = ["swift", "test"] + sys.argv[1:]
start = time.monotonic()
proc = subprocess.Popen(
    cmd,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
    encoding="utf-8",
    errors="replace",
    bufsize=1,
)

passed = 0
failed = 0
reported_total = None
reported_duration = None
raw_lines = []
failure_lines = []
capturing_issue = False
printed_dots = False

assert proc.stdout is not None
for raw in proc.stdout:
    raw_lines.append(raw)
    clean = ansi_re.sub("", raw).rstrip("\r\n")

    m = summary_re.search(clean)
    if m:
        reported_total = int(m.group(1))
        reported_duration = float(m.group(2))
        capturing_issue = False
        continue

    if passed_re.search(clean):
        passed += 1
        sys.stdout.write(".")
        sys.stdout.flush()
        printed_dots = True
        capturing_issue = False
        continue

    if failed_re.search(clean):
        failed += 1
        sys.stdout.write("F")
        sys.stdout.flush()
        printed_dots = True
        failure_lines.append(clean)
        capturing_issue = False
        continue

    if issue_re.search(clean):
        failure_lines.append(clean)
        capturing_issue = True
        continue

    if capturing_issue:
        if "Suite " in clean or "Test " in clean and (" started." in clean or " passed after " in clean):
            capturing_issue = False
        else:
            failure_lines.append(clean)

rc = proc.wait()
elapsed = reported_duration if reported_duration is not None else (time.monotonic() - start)
total = reported_total if reported_total is not None else (passed + failed)

if printed_dots:
    sys.stdout.write("\n")

if total > 0:
    noun = "failure" if failed == 1 else "failures"
    print(f"{total} tests, {failed} {noun} ({elapsed:.1f}s)")

if rc != 0:
    if failure_lines:
        print()
        for line in failure_lines:
            print(line, file=sys.stderr)
    else:
        for line in raw_lines:
            sys.stderr.write(line)

sys.exit(rc)
PY
