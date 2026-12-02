# shellcheck shell=bash
# The kit's version is its git tag: CI tags every release (.github/workflows/
# ci.yml) and nothing in the kit records it.
#
# dk_kit_version <kit dir> <app root>: the tag the app pins
# ("@seliglabs/deploykit": "github:SeligLabs/deploykit#v0.0.12"), or, for a
# working copy of the kit (DEPLOYKIT_DEV), git describe's "v0.0.12-3-gabc1234
# (working copy)". "unknown" when neither says.
dk_kit_version() {
  local kit="$1" app="$2" top pin
  top="$(git -C "$kit" rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$top" && "$(cd "$top" && pwd -P)" == "$(cd "$kit" && pwd -P)" ]]; then
    echo "$(git -C "$kit" describe --tags --always --dirty 2>/dev/null || echo unknown) (working copy)"
    return
  fi
  pin="$(sed -n 's/^[[:space:]]*"@seliglabs\/deploykit":[[:space:]]*"[^"]*#\([^"]*\)".*/\1/p' "$app/package.json" 2>/dev/null | head -n 1)"
  echo "${pin:-unknown}"
}
