#!/usr/bin/env bash
# Starts the container engine for local development when it isn't running:
# SAM's local API runs each function in a container, and an app's DynamoDB
# Local tests run in one. Without this, a stopped engine fails the local API
# and turns those tests into a skip that nobody sees.
#
#   engine.sh ensure   If the engine doesn't answer, start the one the
#                      active Docker context names, and wait until it
#                      answers. Exits 0 once it answers, 1 when it doesn't
#                      (stopped, unknown, or slow to start), 2 with no
#                      docker command.
#
# The engine is the active Docker context's (docker context show; OrbStack
# and Docker Desktop each select their own when they start), never the other
# installed one: each engine keeps its own images and volumes, so falling
# back would quietly swap one set of data for another. Known contexts:
#   orbstack        orb start
#   desktop-linux   docker desktop start (Docker Desktop's CLI plugin)
# Any other context, and DOCKER_HOST set (docker then reads no context), is
# only checked. Nothing is started under GitHub Actions, or with
# ENGINE_START=0.
#
# The caller still decides what a stopped engine means (a local API stops, a
# test skips) and still points SAM at the engine's socket: SAM never reads a
# Docker context, and this script can't export into its caller.
#
# Runs on macOS's bash 3.2; prompts for nothing (Lint runs it with no stdin).

set -uo pipefail

PROBE_SECONDS="${ENGINE_PROBE_SECONDS:-15}"
START_SECONDS="${ENGINE_START_SECONDS:-120}"

# answers <seconds>: docker info succeeds within that time. docker info can
# hang while an engine is half-started, so it gets a limit.
answers() {
  local ticks=$(($1 * 5)) pid waited=0
  docker info >/dev/null 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if ((waited >= ticks)); then
      kill "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 1
    fi
    sleep 0.2
    waited=$((waited + 1))
  done
  wait "$pid"
}

# start_engine <context>: start the engine a known context names; false for
# any other, or when its command isn't here.
start_engine() {
  case "$1" in
    orbstack)
      command -v orb >/dev/null 2>&1 || return 1
      echo "[engine] Starting OrbStack (the active Docker context)." >&2
      orb start >/dev/null 2>&1 &
      ;;
    desktop-linux)
      docker desktop version >/dev/null 2>&1 || return 1
      echo "[engine] Starting Docker Desktop (the active Docker context)." >&2
      docker desktop start --detach >/dev/null 2>&1 &
      ;;
    *) return 1 ;;
  esac
}

# wait_up: poll until the engine answers, START_SECONDS at most.
wait_up() {
  local t0
  t0=$(date +%s)
  while (($(date +%s) - t0 < START_SECONDS)); do
    answers 5 && return 0
    sleep 1
  done
  echo "[engine] The engine didn't answer within ${START_SECONDS} s." >&2
  return 1
}

ensure() {
  local context
  command -v docker >/dev/null 2>&1 || return 2
  answers "$PROBE_SECONDS" && return 0
  [[ "${ENGINE_START:-1}" != 0 && -z "${GITHUB_ACTIONS:-}" && -z "${DOCKER_HOST:-}" ]] || return 1
  context="$(docker context show 2>/dev/null)" || return 1
  start_engine "$context" || return 1
  wait_up
}

case "${1:-}" in
  ensure) ensure ;;
  *)
    echo "usage: engine.sh ensure" >&2
    exit 2
    ;;
esac
