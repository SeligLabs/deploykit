# shellcheck shell=bash
# The site driver: a static export, synced to an S3 bucket behind CloudFront.
#
#   dk_target web www --driver site --label "www.example.com  the marketing site" \
#     --build "yarn turbo run build --filter=@repo/www" --out apps/www/out \
#     --bucket WWW_BUCKET --distribution WWW_DISTRIBUTION_ID --url WWW_URL \
#     --keep ".well-known/*"
#
# --bucket, --distribution and --url name environment variables (an env sync
# after the apply fills them in), read at publish time, after the gate.
# --build runs after the gate too, from the app's root: the export embeds the
# deployed outputs, and building beside Lint would race Lint's own build in
# the same directory (turbo restores Lint's build when nothing changed).
# --early builds beside Lint instead, for a build that reads no outputs.
#
# Content-hashed assets (--immutable, default _next/static) are cached for a
# year; everything else must revalidate, so a deploy shows at once. --delete
# removes what the export no longer has, except --keep's patterns (files
# Terraform owns in the bucket, say). Then the whole distribution is cleared.
#
# --mapkit-token "NAME=/parameter@https://origin": the build gets a MapKit JS
# token as NAME, signed for this deploy (bin/mapkit-token.mjs, a year) with
# the Apple key Parameter Store holds as JSON {keyId, key} (read like
# dk_config parameters: parameters_profile, parameters_region) for
# APPLE_TEAM_ID and the origin. It wins over any NAME the env files hold, so
# a rotated key reaches the site at its next deploy and nobody signs a token
# by hand. Preflight signs it, so a missing key stops the run before Start.

# dk_site_mapkit_parse <id>: DK_MK_NAME, DK_MK_PARAMETER and DK_MK_ORIGIN
# from --mapkit-token, or stop.
dk_site_mapkit_parse() {
  local spec rest
  spec="$(dk_t "$1" mapkit_token)"
  DK_MK_NAME=${spec%%=*}
  rest=${spec#*=}
  DK_MK_PARAMETER=${rest%%@*}
  DK_MK_ORIGIN=${rest#*@}
  [[ "$spec" == *=*@* && "$DK_MK_NAME" =~ ^[A-Z_][A-Z0-9_]*$ && "$DK_MK_PARAMETER" == /* && "$DK_MK_ORIGIN" == https://* ]] ||
    die "Target $1: --mapkit-token '$spec' isn't NAME=/parameter@https://origin."
}

# dk_site_mapkit_sign <id>: the token into $WORK/mapkit-<id>, once a run.
# The key is fetched owner-only into the run's work directory and erased at
# once.
dk_site_mapkit_sign() {
  local id=$1 raw out="$WORK/mapkit-$1" team rc=0
  dk_site_mapkit_parse "$id"
  [[ -s "$out" ]] && return 0
  dk_setting_require APPLE_TEAM_ID
  team="$(dk_setting APPLE_TEAM_ID)"
  (umask 077 && mkdir -p "$WORK/parameters") || die "Couldn't make $WORK/parameters."
  raw="$WORK/parameters/mapkit-$id.$$"
  if ! dk_parameter_fetch "$DK_MK_PARAMETER" "$raw"; then
    dk_erase "$raw"
    die "Target $id: couldn't read $DK_MK_PARAMETER (profile $(dk_c parameters_profile seliglabs), $(dk_c parameters_region us-east-1)) for its MapKit token: aws sso login --profile $(dk_c parameters_profile seliglabs)."
  fi
  node "$DK_ROOT/bin/mapkit-token.mjs" "$raw" "$team" "$DK_MK_ORIGIN" >"$out.$$" || rc=$?
  dk_erase "$raw"
  if ((rc != 0)) || [[ ! -s "$out.$$" ]]; then
    rm -f "$out.$$"
    die "Target $id: couldn't sign its MapKit token from $DK_MK_PARAMETER (above)."
  fi
  mv "$out.$$" "$out"
}

dk_site_settings() {
  [[ -z "$(dk_t "$1" mapkit_token)" ]] ||
    dk_setting_declare APPLE_TEAM_ID "The Apple Developer team the MapKit token is issued for (developer.apple.com → Membership)."
}

dk_site_preflight() {
  [[ -z "$(dk_t "$1" mapkit_token)" ]] || dk_site_mapkit_sign "$1"
}

dk_site_steps() {
  if [[ "$(dk_t "$1" early)" == 1 ]]; then echo "Build Gate Upload Invalidate"; else echo "Gate Build Upload Invalidate"; fi
}
dk_site_tools() { echo aws; }
# A site has no version of its own: ticked alone, it asks none.
dk_site_versioned() { echo no; }
dk_site_needs_aws() { echo yes; }
dk_site_summary() {
  local url
  url="$(dk_t "$1" url)"
  echo "build and publish${url:+ ${!url:-}}${url:+,} after Infra"
}

dk_site_build() { [[ "$(dk_t "$1" early)" != 1 ]] || dk_site_make "$1"; }

# dk_site_make <id>: Build, into --out.
dk_site_make() {
  local id=$1 build out
  local -a envs=()
  build="$(dk_t "$id" build)"
  out="$ROOT/$(dk_t "$id" out)"
  step Build "Build $(dk_t "$id" name)"
  spinner_label "building"
  if [[ -n "$(dk_t "$id" mapkit_token)" ]]; then
    dk_site_mapkit_sign "$id"
    envs+=("$DK_MK_NAME=$(cat "$WORK/mapkit-$id")")
  fi
  if [[ -n "$build" && -n "$(dk_t "$id" lock)" ]]; then
    # --lock <name>: the build takes turns with whatever else holds it (Lint's
    # lint_lock, another target's export into the same directory).
    spinner_label "waiting for the $(dk_t "$id" lock) lock"
    with_lock "$(dk_t "$id" lock)" env ${envs[@]+"${envs[@]}"} bash -c "cd '$ROOT' && $build" || die "The build failed ($build)."
  elif [[ -n "$build" ]]; then
    (cd "$ROOT" && env ${envs[@]+"${envs[@]}"} bash -c "$build") || die "The build failed ($build)."
  fi
  [[ -d "$out" ]] || die "The build wrote no $out."
}

dk_site_publish() {
  local id=$1 bucket distribution url
  local -a keep=()
  [[ "$(dk_t "$id" early)" == 1 ]] || dk_site_make "$id"
  bucket="$(dk_t "$id" bucket)"
  distribution="$(dk_t "$id" distribution)"
  url="$(dk_t "$id" url)"
  [[ -n "$bucket" && -n "${!bucket:-}" ]] ||
    die "${bucket:---bucket} is empty: deploy the infrastructure first (its outputs name the bucket)."
  [[ -z "$distribution" || -n "${!distribution:-}" ]] || echo "No ${distribution}: nothing to clear."
  # --keep's patterns are split, never globbed against the working directory.
  read -ra keep <<<"$(dk_t "$id" keep)"
  dk_site_sync "$ROOT/$(dk_t "$id" out)" "${!bucket}" "${distribution:+${!distribution:-}}" \
    "$(dk_t "$id" immutable _next/static)" ${keep[@]+"${keep[@]}"}
  if [[ -n "$url" && -n "${!url:-}" ]]; then
    dk_result "$id" "published to ${!url}"
  else
    dk_result "$id" "published to s3://${!bucket}"
  fi
}
