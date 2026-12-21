# shellcheck shell=bash
# Go Lambdas built the kit's way (dk_config lambdas <api dir>), the same in
# every app. The app's API directory holds:
#
#   functions/<fn>/      one Go main package per function
#   scripts/build.sh     every function into $DIST_DIR/<fn>/bootstrap (and
#                        any file the function reads beside it), printing
#                        "built: <fn>" or "FAILED: <fn>" for each
#   scripts/package.sh   each into $DIST_DIR/<fn>/<fn>.zip, printing
#                        "Packaged: <fn>" or "FAILED: <fn>"
#
# Deploys build into <api dir>/dist-deploy, the only folder Terraform reads
# (<fn>/<fn>.zip, source_code_hash its SHA-256), so a check or a dev build
# can't wipe the zips mid-apply. The checks build into dist and a dev server
# into dist-local. Terraform redeploys a function exactly when its zip's
# hash changes, so the build must give the same bytes for the same code
# anywhere, and for code a comment edit leaves alone: deploykit
# lambda-check (bin/lambda-check.sh) proves both.

# dk_lambdas_dir: the API's directory, absolute; empty without dk_config
# lambdas.
dk_lambdas_dir() {
  local dir
  dir="$(dk_c lambdas)"
  [[ -n "$dir" ]] && echo "$ROOT/$dir"
  return 0
}

# dk_lambda_build: build and package every function into dist-deploy,
# counting them for the tracker.
dk_lambda_build() {
  local api
  api="$(dk_lambdas_dir)"
  local -a functions=("$api"/functions/*/)
  progress_total "${#functions[@]}" "functions built"
  (cd "$api" && DIST_DIR=dist-deploy bash scripts/build.sh) 2>&1 | count_lines '(built|FAILED): '
  progress_total "${#functions[@]}" "functions packaged"
  (cd "$api" && DIST_DIR=dist-deploy bash scripts/package.sh) 2>&1 | count_lines '(Packaged|FAILED): '
}

# infra_build_run: the API stage's build: the app's infra_build_hook, else
# the Lambdas (dk_config lambdas). Only when dk_infra_builds.
infra_build_run() {
  if dk_has_hook infra_build_hook; then
    infra_build_hook
  else
    dk_lambda_build
  fi
}

# dk_infra_builds: true when the API stage has something to build.
dk_infra_builds() { dk_has_hook infra_build_hook || [[ -n "$(dk_c lambdas)" ]]; }
