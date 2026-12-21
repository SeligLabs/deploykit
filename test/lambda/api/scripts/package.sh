#!/usr/bin/env bash
# The fixture's packaging, to deploykit's layout (lib/lambda.sh): each
# $DIST_DIR/<fn>/bootstrap into $DIST_DIR/<fn>/<fn>.zip, the mtime pinned.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export TZ=UTC
dist="${DIST_DIR:-dist}"
for dir in functions/*/; do
  name="$(basename "$dir")"
  chmod 0755 "$dist/$name/bootstrap"
  touch -t 198001010000.00 "$dist/$name/bootstrap"
  rm -f "$dist/$name/$name.zip"
  (cd "$dist/$name" && zip -q -X "$name.zip" bootstrap)
  echo "Packaged: $name"
done
