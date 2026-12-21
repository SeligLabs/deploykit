#!/usr/bin/env bash
# The fixture's Lambda build, to deploykit's layout (lib/lambda.sh): every
# function into $DIST_DIR/<fn>/bootstrap. For the scenarios that break the
# build on purpose: FIXTURE_LDFLAGS replaces the flags, and FIXTURE_LEAK_PATH
# bakes the checkout path into user-read.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
dist="${DIST_DIR:-dist}"
ldflags="${FIXTURE_LDFLAGS:--s -w -buildid=}"
[[ -z "${FIXTURE_LEAK_PATH:-}" ]] || ldflags+=" -X main.dir=$PWD"
rm -rf "$dist"
for dir in functions/*/; do
  name="$(basename "$dir")"
  if GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -buildvcs=false -tags lambda.norpc \
    -ldflags "$ldflags" -o "$dist/$name/bootstrap" "./$dir"; then
    echo "  built: $name"
  else
    echo "  FAILED: $name"
    exit 1
  fi
done
