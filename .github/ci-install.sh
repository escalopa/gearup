#!/usr/bin/env bash
# .github/ci-install.sh <first|second> — run ./install.sh in CI and judge it.
#
# install.sh skips tools that can't be installed and exits 1 when any did.
# Some tools simply aren't packaged on every distro CI covers, so a failed
# *tool* is surfaced as a warning annotation rather than failing the job.
# What does fail the job:
#   - a failed *step* (a script crashed — a real bug), or any other exit code
#   - (second run) anything installed/linked/written: the run must be a no-op
set -uo pipefail
mode=${1:?usage: ci-install.sh first|second}

log=$(mktemp)
NO_COLOR=1 ./install.sh 2>&1 | tee "$log"
rc=${PIPESTATUS[0]}
fail=0

if grep -q 'failed steps:' "$log"; then
  echo "::error::install step(s) crashed: $(grep -o 'failed steps:.*' "$log" | tail -1)"
  fail=1
elif [[ $rc -ne 0 && $rc -ne 1 ]]; then
  echo "::error::install.sh exited $rc"
  fail=1
fi

if tools=$(grep -o 'failed: .*' "$log" | tail -1) && [[ -n "$tools" ]]; then
  echo "::warning::tools not installable on this platform — $tools"
fi

# The idempotency contract: the 2nd run installs, links or writes nothing.
# ("ok" lines go to stdout; tools that are still unavailable only warn.)
if [[ "$mode" == "second" ]] && grep -E '^\s+ok\s' "$log"; then
  echo "::error::second run was not a no-op"
  fail=1
fi

exit "$fail"
