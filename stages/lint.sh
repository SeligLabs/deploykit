# shellcheck shell=bash disable=SC2034 # LINT_FAILED is read by deploy.sh
# Lint: every CI check, run locally by bin/checks.sh over the app's list, the list the CI
# verify matrix is built from. Each check logs to its own file in $WORK/lint;
# checks.sh runs them in parallel, the ones that write shared files alone,
# and prints the end of each failed log. Each check is a thread too
# (lib/tracker.sh), from checks.sh's event lines, so the deploy UI gives
# every check a page of its own.
#
# It runs in a background lane (lint_start), from Preflight on: beside the
# Terraform plan and the question, so what is left of it after Start is less.
# Nothing waits for its answer before the apply, which lint_stage gates.

# Read by cleanup, which takes back this run's version bump.
LINT_FAILED=0

# lint_checks <checks.sh arguments>: the runner over the app's list.
lint_checks() { DK_APP_ROOT="$ROOT" DK_CHECKS="$(dk_c checks scripts/checks.list)" bash "$DK_ROOT/bin/checks.sh" "$@"; }

lint_steps() { lint_checks list | tr '\n' ' '; }

# lint_skipped: " Lint skipped: a, b." when this run's Lint skipped checks,
# else nothing. The deploy's closing line carries it, so a check that ran
# nowhere doesn't pass unseen.
lint_skipped() {
  local names
  [[ -s "$WORK/lint-skipped" ]] || return 0
  names="$(paste -sd, - <"$WORK/lint-skipped" | sed 's/,/, /g')"
  printf ' Lint skipped: %s.' "$names"
}

# lint_timing <name> <event line>: a finished check's time, for the record.
lint_timing() {
  local t="${2##* }"
  timing Lint "$1" $((10#${t%:*} * 60 + 10#${t#*:}))
}

# lint_enabled: this app has a Lint stage (dk_config lint).
lint_enabled() { [[ "$(dk_c lint yes)" != no ]]; }

# lint_start: Lint's lane, once. plan_step calls it after the API build, not
# beside it: a check may build the same Go code (deploykit lambda-check).
lint_start() {
  lint_enabled || return 0
  bg_started Lint && return 0
  bg_start Lint "$WORK/threads/lint.log" lint_run
}

# lint_state: running, passed or failed.
lint_state() {
  if [[ -f "$S/bg/Lint/ok" ]]; then echo passed
  elif [[ -n "$(bg_pids Lint)" ]]; then echo running
  else echo failed
  fi
}

# lint_check_early: a Lint that has already failed stops the run before the
# question, not after it.
lint_check_early() {
  lint_enabled && [[ "$(lint_state)" == failed ]] || return 0
  lint_stage
}

# lint_stage: wait for the lane, showing its checks as this stage's own, and
# stop the run if any failed.
lint_stage() {
  local key value rc=0 log="$WORK/threads/lint.log"
  stage Lint
  while [[ "$(lint_state)" == running ]]; do
    for key in step_states n total label; do
      getd "$S/bg/Lint" "$key" value
      put "$key" "$value"
    done
    draw
    sleep 1
  done
  # Its own output first: every check, and the end of each failed log.
  cat "$log"
  bg_wait Lint quiet || rc=$?
  if ((rc != 0)); then
    LINT_FAILED=1
    die "Lint failed. Nothing was deployed."
  fi
}

# lint_run: the checks, inside the lane.
lint_run() {
  local names count status finished=0 line name lock
  names=" $(lint_steps) "
  count="$(wc -w <<<"$names" | tr -d ' ')"
  progress_total "$count" "checks"
  # The skipped checks' names, one a line, for the closing line
  # (lint_skipped). A file: the loop below runs in a subshell.
  : >"$WORK/lint-skipped"
  # dk_config lint_lock <name>: the checks build in a directory a lane builds
  # in too (a web export a target's --lock shares), so Lint holds that lock
  # for its whole run.
  lock="$(dk_c lint_lock)"
  if [[ -n "$lock" ]]; then
    spinner_label "waiting for the $lock lock (a lane is building)"
    until mkdir "$WORK/$lock.lock" 2>/dev/null; do sleep 2; done
  fi

  set +e
  CI_CHECKS_LOG_DIR="$WORK/lint" lint_checks run-all 2>&1 </dev/null |
    while IFS= read -r line; do
      name="${line#* }"
      name="${name%% *}"
      # Only checks.sh's own event lines; a failed log's tail is printed.
      [[ "$names" == *" $name "* ]] || line="  $line"
      case "$line" in
        "▶ "*)
          step_mark "$name" r
          thread_begin "lint-$name" "$name" "$WORK/lint/$name.log"
          ;;
        "✓ "*)
          step_mark "$name" d
          thread_end "lint-$name" d
          lint_timing "$name" "$line"
          finished=$((finished + 1))
          progress_set "$finished"
          printf '  \e[32m✓\e[0m %s\n' "${line#✓ }"
          ;;
        "– "*)
          step_mark "$name" s
          echo "$name" >>"$WORK/lint-skipped"
          thread_end "lint-$name" s
          finished=$((finished + 1))
          progress_set "$finished"
          printf '  \e[2m–\e[0m %s\n' "${line#– }"
          ;;
        "✗ "*)
          step_mark "$name" f
          thread_end "lint-$name" f
          lint_timing "$name" "$line"
          finished=$((finished + 1))
          progress_set "$finished"
          printf '  \e[31m✗\e[0m %s\n' "${line#✗ }"
          ;;
        *) printf '%s\n' "$line" ;;
      esac
    done
  status=${PIPESTATUS[0]}
  set -e
  [[ -z "$lock" ]] || rmdir "$WORK/$lock.lock"
  return "$status"
}
