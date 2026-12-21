#!/usr/bin/env bash
# deploykit lambda-check [<api dir>]: every Go Lambda builds, and a
# function's zip changes only when its code does (the API's layout:
# lib/lambda.sh; <api dir> defaults to api). Terraform redeploys a function
# exactly when its zip's SHA-256 changes, so:
#
#   - the same code must give the same bytes anywhere (CI's runner and a
#     laptop's deploy, any checkout path), or switching between them
#     redeploys everything;
#   - a comment edit must change no zip. Go's build ID, a hash of every
#     source file a binary is built from, did that until the builds dropped
#     it (-ldflags "-s -w -buildid="): a comment edit in a package every
#     function imports redeployed every function (iris, v0.20.1+180: 86).
#
# Builds and packages into <api dir>/dist (never dist-deploy, the folder a
# deploy's Terraform reads, so it can run beside one). Fails when a binary
# still holds a build ID. Then copies the repository's files (tracked and
# untracked, not ignored) to another path, appends a comment to every Go
# source file there, builds and packages again, and requires the same
# SHA-256 for every <fn>/bootstrap and <fn>/<fn>.zip.
#
# What it doesn't promise: a new type in a shared package can still move the
# linker's layout in functions that never use it (Go 1.27), and code that
# moves lines changes the line tables. Those redeploy.
#
# Runs on macOS's bash 3.2.
set -euo pipefail

ROOT="${DK_APP_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
API="${1:-api}"
API="${API%/}"
fail() { printf '%s\n' "$*" >&2; exit 1; }

[[ -f "$ROOT/$API/scripts/build.sh" && -f "$ROOT/$API/scripts/package.sh" ]] ||
  fail "lambda-check: $API/scripts/build.sh and $API/scripts/package.sh build the Lambdas (deploykit's lib/lambda.sh); $ROOT has no such pair."
command -v go >/dev/null || fail "lambda-check: Go isn't installed."

tmp="$(mktemp -d "${TMPDIR:-/tmp}/lambda-check.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# build <root>: build and package into <root>/<api>/dist; the output only
# when it fails.
build() {
  if ! (cd "$1/$API" && DIST_DIR=dist bash scripts/build.sh && DIST_DIR=dist bash scripts/package.sh) >"$tmp/build.log" 2>&1; then
    cat "$tmp/build.log" >&2
    fail "The Lambda build failed (in $1/$API)."
  fi
}

# hashes <root>: the SHA-256 of each function's bootstrap and zip.
hashes() {
  local dir name
  for dir in "$1/$API"/functions/*/; do
    name="$(basename "$dir")"
    for f in "$name/bootstrap" "$name/$name.zip"; do
      [[ -f "$1/$API/dist/$f" ]] || fail "The build made no $API/dist/$f."
      printf '%s  %s\n' "$(shasum -a 256 "$1/$API/dist/$f" | cut -d' ' -f1)" "$f"
    done
  done
}

build "$ROOT"
first="$(hashes "$ROOT")"

ided=""
for bin in "$ROOT/$API"/dist/*/bootstrap; do
  [[ -z "$(go tool buildid "$bin" 2>/dev/null)" ]] || ided+=" $(basename "$(dirname "$bin")")"
done
[[ -z "$ided" ]] ||
  fail "These binaries hold Go's build ID, so any edit to a package they import, comments included, redeploys them: build with -ldflags \"-s -w -buildid=\" ($API/scripts/build.sh).
 ${ided# }"

# The repository at another path, with a comment at the end of every Go
# source file (lines stay put).
copy="$tmp/elsewhere"
mkdir -p "$copy"
(cd "$ROOT" && git ls-files -co --exclude-standard -z |
  while IFS= read -r -d '' f; do [[ -f "$f" ]] && printf '%s\0' "$f"; done |
  tar --null -T - -cf -) | (cd "$copy" && tar -xf -)
rm -rf "$copy/$API/dist"
find "$copy/$API" -name '*.go' ! -name '*_test.go' ! -path '*/testdata/*' -print0 |
  while IFS= read -r -d '' f; do printf '\n// deploykit lambda-check: a comment changes no zip.\n' >>"$f"; done

build "$copy"
second="$(hashes "$copy")"

count="$(printf '%s\n' "$first" | wc -l | tr -d ' ')"
if [[ "$first" != "$second" ]]; then
  echo "These files changed with only a comment edit and another checkout path, so a deploy would ship them with no code change:" >&2
  diff <(printf '%s\n' "$first") <(printf '%s\n' "$second") | sed -n 's/^> [0-9a-f]*  /  /p' >&2
  exit 1
fi
echo "Stable: $count files (a bootstrap and a zip per function) identical at another path with a comment in every Go file"
