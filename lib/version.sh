# shellcheck shell=bash
# The kit's version is its git tag: CI tags every release (.github/workflows/
# ci.yml) on a release commit of its own, the main commit that passed with its
# version written into package.json. main keeps package.json at 0.0.0.
#
# dk_kit_version <kit dir> <app root>: the installed release, from the version
# in its package.json (apps pin the major, "...deploykit#v1", which doesn't say
# which release that is), else the tag or commit the app pins, or, for a
# working copy of the kit (DEPLOYKIT_DEV), "v0.0.12-3-gabc1234 (working copy)"
# from dk_kit_describe. "unknown" when neither says.
dk_kit_version() {
  local kit="$1" app="$2" top pin
  top="$(git -C "$kit" rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$top" && "$(cd "$top" && pwd -P)" == "$(cd "$kit" && pwd -P)" ]]; then
    echo "$(dk_kit_describe "$kit") (working copy)"
    return
  fi
  pin="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/v\1/p' "$kit/package.json" 2>/dev/null | head -n 1)"
  if [[ -n "$pin" && "$pin" != v0.0.0 ]]; then
    echo "$pin"
    return
  fi
  pin="$(sed -n 's/^[[:space:]]*"@seliglabs\/deploykit":[[:space:]]*"[^"]*#\([^"]*\)".*/\1/p' "$app/package.json" 2>/dev/null | head -n 1)"
  echo "${pin:-unknown}"
}

# dk_kit_describe <kit dir>: git describe's "vX.Y.Z-N-gabc1234[-dirty]" for a
# working copy. A release's tag isn't on main, only its parent is, so git
# describe alone would name an older release: this takes the newest tag whose
# commit, or whose release commit's parent, HEAD contains, and counts from
# there ("vX.Y.Z" alone when HEAD is that commit).
dk_kit_describe() {
  local kit="$1" t base n head dirty=""
  head="$(git -C "$kit" rev-parse --short HEAD 2>/dev/null)" || { echo unknown; return; }
  git -C "$kit" diff --quiet HEAD -- 2>/dev/null || dirty="-dirty"
  while IFS= read -r t; do
    if git -C "$kit" merge-base --is-ancestor "$t" HEAD 2>/dev/null; then
      base="$t"
    elif git -C "$kit" merge-base --is-ancestor "$t~1" HEAD 2>/dev/null; then
      base="$t~1"
    else
      continue
    fi
    n="$(git -C "$kit" rev-list --count "$base..HEAD")"
    if [[ "$n" == 0 ]]; then
      echo "$t$dirty"
    else
      echo "$t-$n-g$head$dirty"
    fi
    return
  done < <(git -C "$kit" tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname)
  echo "$head$dirty"
}
