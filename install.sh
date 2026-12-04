#!/usr/bin/env bash
# gearup — gear up any Linux or macOS box in one command.
# Idempotent: safe to run on a fresh machine or one that's half configured.
#
# Usage:
#   ./install.sh                # install everything
#   ./install.sh --dry-run      # show what would happen, change nothing
#   ./install.sh packages go    # run only the named steps
#   ./install.sh --fail-fast    # stop at the first failure instead of skipping it
#
# By default a failed tool or step is reported and skipped so the rest still
# installs; the exit code is non-zero if anything failed.
set -euo pipefail

GEARUP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export GEARUP_ROOT

# shellcheck source=lib/utils.sh
source "$GEARUP_ROOT/lib/utils.sh"

DRY_RUN=0
FAIL_FAST=0
ONLY_STEPS=()
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --fail-fast) FAIL_FAST=1 ;;
    -h|--help)
      sed -n '2,13p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *) ONLY_STEPS+=("$arg") ;;
  esac
done
export DRY_RUN
GEARUP_FAIL_FAST=$FAIL_FAST
export GEARUP_FAIL_FAST

# Let steps tell "run everything" apart from "the user named specific steps".
GEARUP_EXPLICIT_STEPS=0
[[ ${#ONLY_STEPS[@]} -gt 0 ]] && GEARUP_EXPLICIT_STEPS=1
export GEARUP_EXPLICIT_STEPS

# Freshly-installed binaries must be visible to this run so the has_cmd checks
# that keep every step idempotent can see them on a re-run: user tools in
# ~/.local/bin, go-installed tools in ~/go/bin, and the Go toolchain itself in
# /usr/local/go/bin (the Linux tarball location — otherwise the 2nd run wouldn't
# find go and would reinstall it).
# ~/.cargo/bin is listed too because each step runs in its own subshell (below),
# so a PATH export made inside the rust step doesn't reach later steps.
export PATH="$HOME/.local/bin:$HOME/go/bin:/usr/local/go/bin:$HOME/.cargo/bin:$PATH"

# Realign a stale GOROOT up front so go installs work in ANY step (e.g. a TUI
# run of just `tools`), not only when the `go` step runs.
gearup_fix_goroot

detect_platform
log "platform: $GEARUP_OS ($GEARUP_PKG)  root: $GEARUP_ROOT"
[[ "$DRY_RUN" == "1" ]] && log "DRY RUN — nothing will be changed"

# Per-tool install results feed the end-of-run summary (and the TUI's results
# screen). If the caller (the TUI) provided a file we append to it and leave it
# for them to read; otherwise we own a temp file and clean it up.
_gearup_results_owned=0
if [[ -z "${GEARUP_RESULTS:-}" ]]; then
  GEARUP_RESULTS="$(mktemp)"; export GEARUP_RESULTS; _gearup_results_owned=1
fi

should_run() {
  [[ ${#ONLY_STEPS[@]} -eq 0 ]] && return 0
  local s
  for s in "${ONLY_STEPS[@]}"; do
    [[ "$s" == "$1" ]] && return 0
  done
  return 1
}

# Only failures recorded by THIS run count toward the exit code (the TUI may
# hand us a results file that an earlier job already wrote to).
_results_start=$(wc -l < "$GEARUP_RESULTS" 2>/dev/null || echo 0)

# Steps run in filename order; each is independently rerunnable. Each runs in
# its own subshell (still under set -e), so an unexpected error aborts only that
# step: it is reported, recorded as failed, and the next step carries on.
# --fail-fast restores stop-at-first-failure.
failed_steps=()
for script in "$GEARUP_ROOT"/scripts/*.sh; do
  name="$(basename "$script" .sh)"; name="${name#[0-9][0-9]-}"
  if should_run "$name"; then
    log "step: $name"
    # Not `( ... ) || rc=$?`: bash ignores set -e inside a subshell whose status
    # is being tested, so the step would plough on past its own errors.
    set +e
    # shellcheck source=/dev/null
    ( set -e; source "$script" )
    rc=$?
    set -e
    if [[ $rc -ne 0 ]]; then
      failed_steps+=("$name")
      if [[ "$FAIL_FAST" == "1" ]]; then
        warn "step '$name' failed (exit $rc)"
        GEARUP_FAIL_FAST=0 record_result failed "step:$name"
        gearup_summary
        die "stopping (--fail-fast)"
      fi
      warn "step '$name' failed (exit $rc) — continuing with the next step"
      record_result failed "step:$name"
    fi
    # The go step may have just installed Go; realign GOROOT for later steps.
    gearup_fix_goroot
  fi
done

# Remember whether any tool failed before the results file is cleaned up.
any_failed=0
awk -F'\t' -v s="$_results_start" 'NR > s && $1 == "failed" {f=1} END {exit !f}' \
  "$GEARUP_RESULTS" 2>/dev/null && any_failed=1
[[ ${#failed_steps[@]} -gt 0 ]] && any_failed=1

gearup_summary
[[ "$_gearup_results_owned" == "1" ]] && rm -f "$GEARUP_RESULTS"

log "done. Open a NEW shell (or 'source ~/.bashrc' / 'source ~/.zshrc'), then try:"
log "  gearup       → the TUI; 'gearup doctor' reports what's installed vs missing"
log "  tmux         → prefix is Ctrl-a; Ctrl-a g opens the workspace switcher"
log "  ws           → fuzzy-jump to any project as its own tmux session"
log "  nvim         → Space is the leader; Space-f-f finds files"
log "see TUTORIAL.md for a guided tour using the demo/ workspace"

# Non-zero so scripts/CI notice partial installs; everything else still ran.
if [[ "$any_failed" == "1" ]]; then
  [[ ${#failed_steps[@]} -gt 0 ]] && warn "failed steps: ${failed_steps[*]}"
  exit 1
fi
