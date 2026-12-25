#!/usr/bin/env bash
# deploykit's scenarios: the fixture app (test/fixture: Web, Mobile, TV and
# Desktop targets) deployed with stub tools (test/stubs: aws, terraform,
# bundle/fastlane, yarn, keytool, gh) on PATH, in a fresh copy per scenario
# with a local git origin, the cache in scratch, the plain output (no UI).
#
#   bash test/run.sh [<scenario> ...]     all of them by default
#
# Runs on macOS's bash 3.2 and on Linux.
set -uo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/deploykit-test.XXXXXX")"
trap '[[ -n "${KEEP:-}" ]] || rm -rf "$SCRATCH"' EXIT
PASSED=0
FAILED=()
# A run that hangs fails after 4 minutes where timeout exists (coreutils; a
# Mac without it runs unbounded).
TIMEOUT=""
if command -v timeout >/dev/null 2>&1; then TIMEOUT="timeout 240"; elif command -v gtimeout >/dev/null 2>&1; then TIMEOUT="gtimeout 240"; fi
# An identity for every commit the scenarios make (the fixture's, the
# deploy's bump), so a CI runner with none can run them.
export GIT_AUTHOR_NAME=deploykit-test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=deploykit-test GIT_COMMITTER_EMAIL=test@example.invalid

# fresh: a new copy of the fixture as a git repo with an origin; sets APP.
fresh() {
  APP="$SCRATCH/app-$1"
  rm -rf "$APP" "$SCRATCH/origin-$1.git"
  cp -R "$KIT/test/fixture" "$APP"
  git init -q --bare -b main "$SCRATCH/origin-$1.git"
  (
    cd "$APP" &&
      git init -q -b main &&
      printf 'apps/*/build/\napps/*/android/\napps/*/out/\n' >.gitignore &&
      git add -A && git -c user.email=t@t -c user.name=t commit -qm fixture &&
      git remote add origin "$SCRATCH/origin-$1.git" && git push -q origin main
  )
  printf '%s\n' "mobile ios apps/mobile/build/deploy/fixture.ipa" "mobile android apps/mobile/android/app-release.aab" \
    "tv tvos apps/tv/build/deploy/fixture-tv.ipa" "tv android apps/tv/android/app-release.aab" >"$SCRATCH/artifacts"
  : >"$SCRATCH/stub.log"
  # The stub Terraform's state: no outputs until an apply.
  rm -f "$SCRATCH/tf-applied" "$SCRATCH"/tf-net-* "$SCRATCH/aws-net"
}

# deploy <input> <command...>: the app's deploy, its output in OUT, status RC.
deploy() {
  local input=$1
  shift
  printf '%b' "$input" >"$SCRATCH/input"
  (cd "$APP" && env -u AWS_PROFILE -u DEPLOY_UI -u DEPLOY_WORK -u DEPLOY_ENV_LOADED \
    PATH="$KIT/test/stubs:$PATH" DEPLOYKIT_DEV="$KIT" STUB_LOG="$SCRATCH/stub.log" STUB_ARTIFACTS="$SCRATCH/artifacts" \
    XDG_CACHE_HOME="$SCRATCH/cache" TMPDIR="$SCRATCH" DEPLOY_TUI=0 $TIMEOUT bash scripts/deploy/deploy.sh "$@") \
    <"$SCRATCH/input" >"$SCRATCH/out.raw" 2>&1
  RC=$?
  OUT="$(sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' "$SCRATCH/out.raw")"
}

fail() {
  echo "    ✗ $*"
  CASE_OK=0
}
expect_rc() { [[ "$RC" == "$1" ]] || fail "exit $RC, want $1"; }
expect_out() { grep -qF -- "$1" <<<"$OUT" || fail "output lacks: $1"; }
expect_no_out() { ! grep -qF -- "$1" <<<"$OUT" || fail "output has: $1"; }
expect_log() { grep -qE -- "$1" "$SCRATCH/stub.log" || fail "stub log lacks: $1"; }
expect_no_log() { ! grep -qE -- "$1" "$SCRATCH/stub.log" || fail "stub log has: $1"; }
uploads() { grep -c '^UPLOAD' "$SCRATCH/stub.log" | tr -d ' '; }
build_now() { node -p "require('$APP/package.json').build"; }
no_leftovers() {
  sleep 1
  if pgrep -f "$APP/" >/dev/null 2>&1; then fail "processes left running: $(pgrep -fl "$APP/" | head -3)"; fi
  [[ ! -d "$SCRATCH/fixture-deploy.lock" ]] || fail "the deploy lock is still held"
}
# line_of <regex> <file>: the first matching line's number (0: none).
line_of() { grep -nE -- "$1" "$2" | head -n 1 | cut -d: -f1 | grep . || echo 0; }

# The checklist's rows: 1 API + Infra, 2 Web, 3 app, 4 www, 5 Mobile, 6 iOS,
# 7 Android, 8 TV, 9 tvOS, 10 AndroidTV, 11 Desktop, 12 macOS, 13 Release.
# The version list: 1 Current, 2 Build, ... Then breaking (n), then Start
# (1 Start, 2 Edit the note first, 3 Cancel).
ALL="\n2\nn\n1\n"

case_full() {
  fresh full
  deploy "$ALL"
  expect_rc 0
  expect_out "Deployed 1.0.0 (11)."
  expect_out "iOS: TestFlight 1.0.0 (11)."
  expect_out "AndroidTV: the Play internal track 1.0.0 (1000011)."
  expect_out "app: published to https://app.example.com."
  expect_out "macOS: DMG 1.0.0 (11)."
  expect_out "Fire TV: upload the APK by hand."
  # Terraform's outputs, read live after the apply (a map output, one
  # variable per key).
  expect_out "(tables users-t tags-t)"
  expect_log "terraform output -json"
  [[ "$(uploads)" == 4 ]] || fail "$(uploads) store uploads, want 4"
  expect_log "s3 sync .*s3://www-fixture --delete .*--exclude \.well-known/\*"
  expect_log "s3 sync .*_next/static s3://web-fixture/_next/static"
  expect_log "cloudfront create-invalidation --distribution-id E123"
  # A first deploy: the lanes that need outputs start after the apply, and
  # nothing is uploaded before it.
  (($(line_of 'terraform apply' "$SCRATCH/stub.log") < $(line_of '^UPLOAD' "$SCRATCH/stub.log"))) || fail "an upload came before the apply"
  expect_log "terraform plan .*\(TF_VAR_push_key=secret-value\)"
  # --watch and --tests: each scheme on its own simulator, before the archive.
  expect_log "xcodebuild test .*-scheme FixtureWatch -destination id=WATCH-UDID"
  expect_log "xcodebuild test .*-scheme FixtureWidgets -destination id=IPHONE-UDID"
  (($(line_of 'scheme FixtureWatch' "$SCRATCH/stub.log") < $(line_of 'fastlane ios build' "$SCRATCH/stub.log"))) || fail "the watch tests came after the archive"
  git -C "$SCRATCH/origin-full.git" rev-parse -q --verify refs/tags/v1.0.0+11 >/dev/null || fail "no tag v1.0.0+11 on origin"
  # lint_lock: the Mac app's export (holding the web lock) and Lint's checks
  # never overlap.
  local taken released lint_start lint_end
  taken=$(line_of 'LOCK web taken' "$SCRATCH/stub.log") released=$(line_of 'LOCK web released' "$SCRATCH/stub.log")
  lint_start=$(line_of 'LINT start' "$SCRATCH/stub.log") lint_end=$(line_of 'LINT end' "$SCRATCH/stub.log")
  ((taken > 0 && lint_start > 0)) || fail "no export or no Lint in the stub log"
  ((released < lint_start || lint_end < taken)) || fail "the export ran while Lint held the web lock"
  # The kit's bump: package.json and each native file, in the bump commit
  # (a pbxproj's other version left alone).
  git -C "$APP" show --stat HEAD~0 >/dev/null
  grep -q '<string>1.0.0</string>' "$APP/native/Info.plist" && grep -q '<string>11</string>' "$APP/native/Info.plist" || fail "Info.plist wasn't bumped to 11"
  grep -q 'CURRENT_PROJECT_VERSION = 11;' "$APP/native/project.pbxproj" && grep -q 'MARKETING_VERSION = 9.9.9;' "$APP/native/project.pbxproj" || fail "project.pbxproj wasn't bumped (or its other version was)"
  grep -q 'versionCode 11' "$APP/native/build.gradle" || fail "build.gradle wasn't bumped"
  git -C "$APP" log -1 --name-only --format= origin/main | grep -q 'native/build.gradle' || fail "the bump commit lacks the native files"
  # No log holds the environment (a bare export in Prepare printed it all).
  ! grep -rlq 'declare -x' "$APP/apps" "$SCRATCH/cache" 2>/dev/null || fail "a log holds the environment: $(grep -rl 'declare -x' "$APP/apps" "$SCRATCH/cache" | head -n 1)"
  no_leftovers
}

case_outputs_ready() {
  fresh ready
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
  deploy "$ALL"
  expect_rc 0
  # Outputs known: the lanes start in Preflight, before Lint.
  (($(grep -n 'iOS in the background' <<<"$OUT" | head -1 | cut -d: -f1) < $(grep -n '━━ Lint' <<<"$OUT" | head -1 | cut -d: -f1))) ||
    fail "the iOS lane didn't start before Lint"
  expect_out "Deployed 1.0.0 (11)."
}

case_failed_lint() {
  fresh lint
  local head
  head="$(git -C "$APP" rev-parse HEAD)"
  STUB_LINT_FAIL=js-test deploy "$ALL"
  expect_rc 1
  expect_out "Lint failed. Nothing was deployed."
  expect_out "Took back the bump"
  [[ "$(git -C "$APP" rev-parse HEAD)" == "$head" ]] || fail "the bump wasn't taken back"
  [[ "$(uploads)" == 0 ]] || fail "uploads after a failed Lint"
  expect_no_log "terraform apply"
  no_leftovers
}

# Lint runs beside the Terraform plan, after the API build, and is gated on
# before the apply. Its checks' pages are where the UI looks for them.
case_lint_beside_plan() {
  fresh beside
  STUB_PLAN_SECONDS=6 deploy "$ALL"
  expect_rc 0
  local log="$SCRATCH/stub.log"
  (($(line_of '@fixture/api build' "$log") > 0 && $(line_of '@fixture/api build' "$log") < $(line_of 'LINT start' "$log"))) || fail "Lint didn't start after the API build"
  (($(line_of 'LINT end' "$log") < $(line_of 'PLAN end' "$log"))) || fail "Lint waited for the plan"
  expect_out "Lint       all 3 CI checks (passed so far)"
  expect_out "All 3 checks passed."
  no_leftovers
}

# A Lint that fails while the plan runs stops the run before the question.
case_lint_fails_early() {
  fresh early
  local head
  head="$(git -C "$APP" rev-parse HEAD)"
  STUB_PLAN_SECONDS=6 STUB_LINT_FAIL=js-test deploy "$ALL"
  expect_rc 1
  expect_out "Lint failed. Nothing was deployed."
  expect_out "Failed: js-test"
  expect_no_out "Nothing is asked after this."
  [[ "$(git -C "$APP" rev-parse HEAD)" == "$head" ]] || fail "the bump wasn't taken back"
  expect_no_log "terraform apply"
  no_leftovers
}

# Cancel while Lint is still running: its checks stop too.
case_lint_cancel() {
  fresh lintcancel
  sed -i.bak 's/sleep 1; echo "LINT end"/sleep 30; echo "LINT end"/' "$APP/scripts/checks.list" && rm "$APP/scripts/checks.list.bak"
  git -C "$APP" commit -qam slow && git -C "$APP" push -q origin main
  deploy "\n2\nn\n3\n"
  expect_rc 1
  expect_out "Cancelled. Nothing was changed."
  expect_out "(running so far)"
  expect_no_log "LINT end"
  no_leftovers
}

# A check that exits 77 is skipped, not failed, and named at the end.
case_skipped_check() {
  fresh skipped
  STUB_LINT_SKIP=go-types deploy "$ALL"
  expect_rc 0
  expect_out "skipped: go-types. Logs:"
  expect_out "Deployed 1.0.0 (11). Lint skipped: go-types."
  no_leftovers
}

# Nothing skipped: the closing line says nothing about it.
case_no_skips() {
  fresh noskips
  deploy "$ALL"
  expect_rc 0
  expect_out "All 3 checks passed."
  expect_no_out "Lint skipped"
}

# bin/engine.sh: starts the engine the active Docker context names, and
# nothing else. Stub docker and orb on a PATH of this case's own; the engine
# is "up" while $state/up exists.
case_engine() {
  # No deploy here, so nothing for a failure to print.
  OUT=""
  local bin="$SCRATCH/engine-bin" state="$SCRATCH/engine-state" base="/usr/bin:/bin"
  rm -rf "$bin" "$state"
  mkdir -p "$bin" "$state"
  cat >"$bin/docker" <<'STUB'
#!/bin/bash
case "$1 ${2:-}" in
  "info "*) [[ -f "$ENGINE_STATE/up" ]] ;;
  "context show") echo "${STUB_CONTEXT:-orbstack}" ;;
  "desktop version") [[ -n "${STUB_DESKTOP:-}" ]] ;;
  "desktop start")
    echo "desktop start $3" >>"$ENGINE_STATE/log"
    [[ -n "${STUB_NEVER_UP:-}" ]] || touch "$ENGINE_STATE/up"
    ;;
  *) exit 1 ;;
esac
STUB
  cat >"$bin/orb" <<'STUB'
#!/bin/bash
echo "orb $*" >>"$ENGINE_STATE/log"
[[ "$1" != start || -n "${STUB_NEVER_UP:-}" ]] || touch "$ENGINE_STATE/up"
STUB
  chmod +x "$bin/docker" "$bin/orb"
  # engine <want rc> <label> [VAR=value ...]: one run, from a stopped engine
  # unless UP=1, with a fresh log.
  engine() {
    local want=$1 label=$2 rc
    shift 2
    rm -f "$state/up" "$state/log"
    [[ "${UP:-}" == 1 ]] && touch "$state/up"
    env -i HOME="$HOME" PATH="$bin:${BASE:-$base}" ENGINE_STATE="$state" ENGINE_PROBE_SECONDS=2 ENGINE_START_SECONDS=3 "$@" \
      "$BASH" "$KIT/bin/engine.sh" ensure >/dev/null 2>&1
    rc=$?
    [[ "$rc" == "$want" ]] || fail "$label: exit $rc, want $want"
  }
  started() { [[ -f "$state/log" ]] && grep -q -- "$1" "$state/log"; }

  UP=1 engine 0 "already up"
  started . && fail "already up: started something"
  engine 0 "orbstack, stopped"
  started "orb start" || fail "orbstack: orb start wasn't run"
  engine 0 "desktop-linux, stopped" STUB_CONTEXT=desktop-linux STUB_DESKTOP=1
  started "desktop start --detach" || fail "desktop-linux: docker desktop start wasn't run"
  started "orb" && fail "desktop-linux: started OrbStack too"
  engine 1 "desktop-linux without Docker Desktop" STUB_CONTEXT=desktop-linux
  started . && fail "desktop-linux without Docker Desktop: started something"
  engine 1 "another context" STUB_CONTEXT=colima
  started . && fail "another context: started something"
  engine 1 "DOCKER_HOST set" DOCKER_HOST=unix:///tmp/x.sock
  started . && fail "DOCKER_HOST set: started something"
  engine 1 "GitHub Actions" GITHUB_ACTIONS=true
  started . && fail "GitHub Actions: started something"
  engine 1 "ENGINE_START=0" ENGINE_START=0
  started . && fail "ENGINE_START=0: started something"
  engine 1 "never answers" STUB_NEVER_UP=1
  # The stubs alone: a CI runner has its own docker in /usr/bin.
  rm "$bin/docker"
  BASE=/nonexistent engine 2 "no docker command"
}

case_cancel() {
  fresh cancel
  local head
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
  head="$(git -C "$APP" rev-parse HEAD)"
  STUB_BUILD_SECONDS=20 deploy "\n2\nn\n3\n"
  expect_rc 1
  expect_out "Cancelled. Nothing was changed."
  [[ "$(git -C "$APP" rev-parse HEAD)" == "$head" ]] || fail "the bump wasn't taken back"
  [[ "$(uploads)" == 0 ]] || fail "uploads after Cancel"
  no_leftovers
}

case_target_fails() {
  fresh fails
  STUB_FAIL=android-mobile deploy "$ALL"
  expect_rc 1
  expect_out "Failed: Android. The other targets carried on; Release didn't run."
  expect_log "^UPLOAD ios mobile"
  expect_log "^UPLOAD tvos tv"
  expect_log "^UPLOAD android tv"
  git -C "$SCRATCH/origin-fails.git" rev-parse -q --verify refs/tags/v1.0.0+11 >/dev/null && fail "tagged though a target failed"
  no_leftovers
}

case_unticked_group() {
  fresh group-off
  deploy "5\n2\nn\n1\n"
  expect_rc 0
  expect_out "iOS: not selected."
  expect_out "Android: not selected."
  expect_no_log "^UPLOAD (ios|android) mobile"
  expect_log "^UPLOAD tvos tv"
}

# Only sites ticked: nothing ships a version, so none is asked (the input
# goes straight from the checklist to Start).
case_sites_only() {
  fresh sites-only
  deploy "5 8 11 13\n1\n"
  expect_rc 0
  expect_no_out "Version for this deploy"
  expect_out "app: published to https://app.example.com."
  [[ "$(uploads)" == 0 ]] || fail "$(uploads) uploads, want none"
  [[ "$(build_now)" == 10 ]] || fail "the build moved to $(build_now)"
}

case_group_command() {
  fresh mobile
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
  deploy "1\n" mobile
  expect_rc 0
  expect_out "iOS: TestFlight 1.0.0 (10)."
  expect_out "Android: the Play internal track 1.0.0 (10)."
  [[ "$(uploads)" == 2 ]] || fail "$(uploads) uploads, want 2"
  [[ "$(build_now)" == 10 ]] || fail "a group command changed the version"
  expect_no_log "terraform (plan|apply)"
  : >"$SCRATCH/stub.log"
  deploy "1\n" tv:tvos
  expect_rc 0
  expect_out "tvOS: TestFlight 1.0.0 (10)."
  [[ "$(uploads)" == 1 ]] || fail "$(uploads) uploads, want 1"
}

case_first_deploy_target_command() {
  fresh needs-outputs
  deploy "1\n" mobile:ios
  expect_rc 1
  expect_out "iOS needs Infra's outputs"
}

case_infra() {
  fresh infra
  deploy "y\n" infra
  expect_rc 0
  expect_out "Applied: 0 to create, 1 to update"
  expect_out "synced"
  expect_log "terraform apply"
  expect_log "yarn workspace @fixture/api build"
  # dk_config tf_init_args and tf_plan_args, with the stage expanded.
  expect_log "terraform init -input=false -reconfigure -backend-config=key=prod.tfstate"
  # Modules pinned to a major are fetched again before it.
  expect_log "terraform get -update"
  (($(line_of 'terraform get -update' "$SCRATCH/stub.log") < $(line_of 'terraform init -input=false' "$SCRATCH/stub.log"))) || fail "init came before the modules were fetched"
  expect_log "terraform plan .*-var=stage=prod"
}

# A network error: the plan and init are tried again; an apply cut off
# part-way plans again and applies the rest, within the approved plan only.
case_net_plan() {
  fresh net-plan
  DK_NET_PAUSE=0 STUB_TF_NET="init plan output" deploy "y\n" infra
  expect_rc 0
  [[ "$(grep -c '^terraform output' "$SCRATCH/stub.log")" -ge 2 ]] || fail "the outputs weren't read again"
  expect_out "A network error"
  expect_out "Applied: 0 to create, 1 to update"
  [[ "$(grep -c '^terraform plan' "$SCRATCH/stub.log")" == 2 ]] || fail "the plan ran $(grep -c '^terraform plan' "$SCRATCH/stub.log") times, want 2"
}

case_net_apply() {
  fresh net-apply
  DK_NET_PAUSE=0 STUB_TF_NET=apply deploy "y\n" infra
  expect_rc 0
  expect_out "Planning again, to apply what the dropped connection left"
  expect_out "Applying the rest of the approved plan (1 resources)"
  expect_log "terraform apply .*tfplan-resume"
}

case_net_apply_other() {
  fresh net-apply-other
  DK_NET_PAUSE=0 STUB_TF_NET=apply STUB_RESUME_OTHER=1 deploy "y\n" infra
  expect_rc 1
  expect_out "changes more than the one approved at Start"
  expect_no_log "terraform apply .*tfplan-resume"
}

case_net_apply_errored() {
  fresh net-apply-errored
  DK_NET_PAUSE=0 STUB_TF_NET=apply STUB_TF_ERRORED=1 deploy "y\n" infra
  expect_rc 1
  expect_out "terraform state push errored.tfstate"
  expect_no_log "terraform plan .*tfplan-resume"
}

case_net_other_failure() {
  fresh net-other
  DK_NET_PAUSE=0 STUB_PLAN_STATUS=1 deploy "y\n" infra
  expect_rc 1
  expect_no_out "A network error"
  [[ "$(grep -c '^terraform plan' "$SCRATCH/stub.log")" == 1 ]] || fail "a non-network failure was planned again"
}

case_reuse() {
  fresh reuse
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
  deploy "1\n" mobile:ios
  expect_rc 0
  : >"$SCRATCH/stub.log"
  deploy "1\n" mobile:ios
  expect_rc 0
  grep -qF "Reusing the build of 1.0.0 (10)" "$APP/apps/mobile/build/deploy-ios.log" || fail "the lane didn't reuse the archive"
  expect_no_log "fastlane ios build"
  expect_log "^UPLOAD ios mobile"
}

case_already_uploaded() {
  fresh uploaded
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
  STUB_CHECK_STATE=uploaded deploy "1\n" mobile
  expect_rc 0
  expect_out "iOS: 1.0.0 (10) was already on TestFlight."
  [[ "$(uploads)" == 0 ]] || fail "uploaded a build the store had"
}

case_settings() {
  fresh settings
  APPLE_TEAM_ID=FROMENV deploy "" settings
  expect_rc 0
  expect_out "APPLE_TEAM_ID"
  grep -E 'APPLE_TEAM_ID +FROMENV +env' <<<"$OUT" >/dev/null || fail "APPLE_TEAM_ID isn't from env"
  grep -E 'ANDROID_UPLOAD_KEYSTORE_PASSWORD +•' <<<"$OUT" >/dev/null || fail "a password isn't masked"
  grep -E 'ANDROID_UPLOAD_KEY_ALIAS +upload +default' <<<"$OUT" >/dev/null || fail "the alias default"
  sed -i.bak '/^PLAY_JSON_KEY_PATH=/d' "$APP/env/local.env"
  deploy "" settings
  expect_rc 1
  expect_out "1 missing."
  PLAY_SERVICE_ACCOUNT_JSON=env/play.json DK_TEST_ALIAS=1 deploy "" settings
  expect_rc 0
  expect_out "alias PLAY_SERVICE_ACCOUNT_JSON"
  # A file with both: the new name wins over the old one, and the warning
  # about an old name comes once a run.
  mv "$APP/env/local.env.bak" "$APP/env/local.env"
  echo "PLAY_SERVICE_ACCOUNT_JSON=env/old.json" >>"$APP/env/local.env"
  deploy "" settings
  expect_rc 0
  grep -E 'PLAY_JSON_KEY_PATH +env/play.json +env/local.env' <<<"$OUT" >/dev/null || fail "the old name beat the new one in the file"
  sed -i.bak '/^PLAY_JSON_KEY_PATH=/d' "$APP/env/local.env"
  deploy "" settings
  [[ "$(grep -c 'is the old name of PLAY_JSON_KEY_PATH' <<<"$OUT")" == 1 ]] || fail "the old-name warning came $(grep -c 'is the old name' <<<"$OUT") times"
}

case_parameters() {
  fresh parameters
  local store="$SCRATCH/parameters"
  mkdir -p "$store"
  printf '%s' '{"keyId":"PARAMKEY","issuerId":"PARAMISSUER","key":"-----BEGIN PRIVATE KEY-----\nfrom-parameter\n-----END PRIVATE KEY-----\n"}' >"$store/_apple_asc"
  printf '%s' '{"type":"service_account","from":"parameter"}' >"$store/_google_play"
  # The store keys come from Parameter Store, not the settings file.
  sed -i.bak '/^dk_config lint_lock/a\
dk_config parameters "APP_STORE_CONNECT_API_KEY_ID=/apple/asc#keyId APP_STORE_CONNECT_API_KEY_ISSUER_ID=/apple/asc#issuerId APP_STORE_CONNECT_API_KEY_PATH=/apple/asc#key PLAY_JSON_KEY_PATH=/google/play"
' "$APP/scripts/deploy/deploy.sh"
  sed -i.bak -e '/^APP_STORE_CONNECT_API_KEY_/d' -e '/^PLAY_JSON_KEY_PATH=/d' "$APP/env/local.env"
  rm -f "$APP/scripts/deploy/deploy.sh.bak" "$APP/env/local.env.bak"
  git -C "$APP" commit -qam parameters && git -C "$APP" push -q origin main
  AWS_REGION=us-east-2 STUB_PARAMETERS="$store" deploy "" settings
  expect_rc 0
  expect_log "ssm get-parameter --profile seliglabs --region us-east-1 "
  grep -E 'APP_STORE_CONNECT_API_KEY_ID +PARAMKEY +parameter /apple/asc#keyId' <<<"$OUT" >/dev/null || fail "the key ID isn't from its parameter"
  grep -E 'PLAY_JSON_KEY_PATH +\(a file at deploy time\) +parameter /google/play' <<<"$OUT" >/dev/null || fail "the Play key isn't from its parameter"
  # A parameter Terraform made but nobody filled counts as missing.
  printf 'PLACEHOLDER' >"$store/_google_play"
  STUB_PARAMETERS="$store" deploy "" settings
  expect_rc 1
  expect_out "1 missing."
  printf '%s' '{"type":"service_account","from":"parameter"}' >"$store/_google_play"
  # A deploy writes the .p8 for the lane, then erases it.
  touch "$SCRATCH/tf-applied"
  STUB_PARAMETERS="$store" deploy "1\n" mobile:ios
  expect_rc 0
  expect_log "^ASC_KEY PARAMKEY from-parameter$"
  [[ -z "$(find "$SCRATCH" -name APP_STORE_CONNECT_API_KEY_PATH -o -name _apple_asc -path '*/parameters/*' 2>/dev/null | grep -v "^$store/")" ]] ||
    fail "a parameter file outlived the run"
}

case_mapkit_token() {
  fresh mapkit
  local store="$SCRATCH/parameters-mapkit"
  mkdir -p "$store"
  openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null | openssl pkcs8 -topk8 -nocrypt -out "$SCRATCH/mapkit.p8"
  jq -n --rawfile key "$SCRATCH/mapkit.p8" '{keyId: "MAPKEY1234", key: $key}' >"$store/_apple_team"
  # The www build writes the token it was given; the team ID is a real one's shape.
  # shellcheck disable=SC2016 # the fixture's build expands it
  sed -i.bak -e 's#--build "mkdir -p apps/www/out \&\& echo www > apps/www/out/index.html"#--build "mkdir -p apps/www/out \&\& echo www > apps/www/out/index.html \&\& printf %s \\"\\$MAPKIT_JS_TOKEN\\" > apps/www/out/token" --mapkit-token "MAPKIT_JS_TOKEN=/apple/team@https://www.example.com"#' \
    "$APP/scripts/deploy/deploy.sh"
  grep -q -- '--mapkit-token' "$APP/scripts/deploy/deploy.sh" || fail "the fixture's www target didn't take --mapkit-token"
  sed -i.bak 's/^APPLE_TEAM_ID=.*/APPLE_TEAM_ID=ABCDE12345/' "$APP/env/local.env"
  rm -f "$APP/scripts/deploy/deploy.sh.bak" "$APP/env/local.env.bak"
  git -C "$APP" commit -qam mapkit && git -C "$APP" push -q origin main
  # A token an env file left behind loses to the one signed for the build.
  MAPKIT_JS_TOKEN=stale STUB_PARAMETERS="$store" deploy "1\n" web:www
  expect_rc 0
  expect_log "ssm get-parameter --profile seliglabs --region us-east-1 --name /apple/team "
  [[ -s "$APP/apps/www/out/token" ]] || fail "the build got no token"
  node -e '
    const { createPublicKey, verify } = require("node:crypto");
    const fs = require("node:fs");
    const [h, p, s] = fs.readFileSync(process.argv[1], "utf8").split(".");
    const head = JSON.parse(Buffer.from(h, "base64url")), claims = JSON.parse(Buffer.from(p, "base64url"));
    const ok = verify("sha256", Buffer.from(h + "." + p), { key: createPublicKey(fs.readFileSync(process.argv[2])), dsaEncoding: "ieee-p1363" }, Buffer.from(s, "base64url"));
    const year = claims.exp - claims.iat === 365 * 86400;
    if (!ok || head.alg !== "ES256" || head.kid !== "MAPKEY1234" || claims.iss !== "ABCDE12345" || claims.origin !== "https://www.example.com" || !year) process.exit(1);
  ' "$APP/apps/www/out/token" "$SCRATCH/mapkit.p8" || fail "the token isn't signed by the stored key for the team and origin: $(cat "$APP/apps/www/out/token")"
  [[ -z "$(find "$SCRATCH" -path '*/parameters/*' -name 'mapkit-*' 2>/dev/null)" ]] || fail "the key outlived the run"
  # No key in Parameter Store: Preflight stops, nothing published.
  rm "$store/_apple_team"
  : >"$SCRATCH/stub.log"
  STUB_PARAMETERS="$store" deploy "1\n" web:www
  expect_rc 1
  expect_out "couldn't read /apple/team"
  expect_no_log "s3 sync"
}

case_xcode_node() {
  ios_ready xcode-node
  # The app's git-ignored Xcode env file pins a Node that's gone.
  printf 'apps/*/ios/.xcode.env.local\n' >>"$APP/.gitignore"
  git -C "$APP" commit -qam ignore && git -C "$APP" push -q origin main
  mkdir -p "$APP/apps/mobile/ios"
  printf 'export NODE_BINARY=/nonexistent/node/v1/bin/node\n' >"$APP/apps/mobile/ios/.xcode.env.local"
  deploy "1\n" mobile:ios
  expect_rc 0
  expect_out "Xcode's Node: apps/mobile/ios/.xcode.env.local pointed at /nonexistent/node/v1/bin/node, which is gone"
  grep -qx "export NODE_BINARY=$(command -v node)" "$APP/apps/mobile/ios/.xcode.env.local" || fail "NODE_BINARY wasn't repointed"
}

case_demo() {
  fresh demo
  local head
  head="$(git -C "$APP" rev-parse HEAD)"
  DEMO_SPEED=20 deploy "\n1\n" demo
  expect_rc 0
  expect_out "(a demo: nothing was published)"
  expect_out "AndroidTV: 1.0.0 (11) (a demo"
  [[ "$(git -C "$APP" rev-parse HEAD)" == "$head" ]] || fail "the demo committed"
  expect_no_log "terraform|^UPLOAD|fastlane|s3 sync"
  # The app's lane logs (its last real build's) are left alone.
  [[ -z "$(find "$APP/apps" -name 'deploy-*.log' 2>/dev/null)" ]] || fail "the demo wrote $(find "$APP/apps" -name 'deploy-*.log' | head -n 1)"
  no_leftovers
}

# ios_lane_log: the iOS lane's log, where its failures are.
ios_lane_log() { cat "$APP/apps/mobile/build/deploy-ios.log" 2>/dev/null; }
expect_ios_log() { grep -qF -- "$1" <<<"$(ios_lane_log)" || fail "the iOS lane's log lacks: $1"; }

# A target command with the outputs in place: just the iOS lane.
ios_ready() {
  fresh "$1"
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
}

case_watch_missing() {
  ios_ready watch-missing
  STUB_NO_WATCH=1 deploy "1\n" mobile:ios
  expect_rc 1
  expect_ios_log "The archive has no watch app"
  [[ "$(uploads)" == 0 ]] || fail "uploaded an archive without its watch app"
}

case_watch_version() {
  ios_ready watch-version
  STUB_WATCH_BUILD=1 deploy "1\n" mobile:ios
  expect_rc 1
  expect_ios_log "The watch app's W.appex is 1.0.0 (1), not 1.0.0 (10)."
  [[ "$(uploads)" == 0 ]] || fail "uploaded a mismatched watch extension"
}

case_xctest_fails() {
  ios_ready xctest-fails
  STUB_XCTEST_FAIL=FixtureWatch deploy "1\n" mobile:ios
  expect_rc 1
  expect_ios_log "The FixtureWatch tests failed. Nothing was archived."
  expect_no_log "fastlane ios build"
}

case_no_simulators() {
  ios_ready no-sims
  STUB_NO_SIMS=1 deploy "1\n" mobile:ios
  expect_rc 0
  expect_ios_log "FixtureWatch tests skipped: no watchOS simulator"
  expect_ios_log "FixtureWidgets tests skipped: no iOS simulator"
  expect_log "^UPLOAD ios mobile"
}

# The SSO token must outlive the deploy: under AWS_SESSION_MIN_SECONDS left
# counts as expired (without a terminal, ensure then says to log in).
case_sso_margin() {
  local home="$SCRATCH/sso-home" cache
  mkdir -p "$home/.aws/sso/cache"
  cache="$home/.aws/sso/cache/$(printf '%s' deploy-sso | shasum | cut -c1-40).json"
  sso_ensure() {
    OUT="$(env HOME="$home" PATH="$KIT/test/stubs:$PATH" STUB_LOG="$SCRATCH/stub.log" STUB_SSO_SESSION=deploy-sso \
      AWS_PROFILE=stub bash "$KIT/bin/aws-session.sh" ensure 2>&1 </dev/null)"
    RC=$?
  }
  printf '{"expiresAt":"%s"}' "$(date -u -r $(($(date +%s) + 630)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d @$(($(date +%s) + 630)) +%Y-%m-%dT%H:%M:%SZ)" >"$cache"
  sso_ensure
  [[ "$RC" != 0 ]] || fail "a token with 10 minutes left passed"
  expect_out "expires in 10 min (under 30)"
  printf '{"expiresAt":"%s"}' "$(date -u -r $(($(date +%s) + 7200)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d @$(($(date +%s) + 7200)) +%Y-%m-%dT%H:%M:%SZ)" >"$cache"
  sso_ensure
  expect_rc 0

  # Under the deploy UI it logs in. A login inside a session that ends in 17
  # minutes gets a token ending then too: it signs out, logs in once more and
  # gets a new session, instead of asking again on every deploy.
  printf '{"expiresAt":"%s"}' "$(date -u -r $(($(date +%s) + 1020)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d @$(($(date +%s) + 1020)) +%Y-%m-%dT%H:%M:%SZ)" >"$cache"
  : >"$SCRATCH/stub.log"
  rm -f "$SCRATCH/sso-logged-out"
  OUT="$(env HOME="$home" PATH="$KIT/test/stubs:$PATH" STUB_LOG="$SCRATCH/stub.log" STUB_SSO_SESSION=deploy-sso \
    STUB_SSO_CACHE="$cache" STUB_SSO_SESSION_LEFT=1020 DEPLOY_UI=tui \
    AWS_PROFILE=stub bash "$KIT/bin/aws-session.sh" ensure 2>&1 </dev/null)"
  RC=$?
  expect_rc 0
  expect_out "a login inside it can't outlast it"
  [[ "$(grep -c '^aws sso login' "$SCRATCH/stub.log")" == 2 ]] || fail "expected two logins around the sign-out"
  grep -q '^aws sso logout' "$SCRATCH/stub.log" || fail "no sign-out before the second login"

  # A login that starts a new session isn't followed by a sign-out.
  printf '{"expiresAt":"%s"}' "$(date -u -r $(($(date +%s) + 600)) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d @$(($(date +%s) + 600)) +%Y-%m-%dT%H:%M:%SZ)" >"$cache"
  : >"$SCRATCH/stub.log"
  rm -f "$SCRATCH/sso-logged-out"
  OUT="$(env HOME="$home" PATH="$KIT/test/stubs:$PATH" STUB_LOG="$SCRATCH/stub.log" STUB_SSO_SESSION=deploy-sso \
    STUB_SSO_CACHE="$cache" DEPLOY_UI=tui \
    AWS_PROFILE=stub bash "$KIT/bin/aws-session.sh" ensure 2>&1 </dev/null)"
  RC=$?
  expect_rc 0
  ! grep -q '^aws sso logout' "$SCRATCH/stub.log" || fail "signed out after a login that was long enough"
}

# --tv: an Android TV bundle without leanback stops before the upload.
case_tv_leanback() {
  fresh leanback
  # Infra is already out: the state has its outputs.
  touch "$SCRATCH/tf-applied"
  STUB_NO_LEANBACK=1 deploy "1\n" tv:androidtv
  expect_rc 1
  grep -qF "doesn't declare android.software.leanback" "$APP/apps/tv/build/deploy-androidtv.log" || fail "no leanback message in the lane's log"
  [[ "$(uploads)" == 0 ]] || fail "uploaded a TV bundle without leanback"
}

# yarn deploy bump: the version by hand, the native files too, no commit.
# Another deploy on this machine is building with Gradle: the preflight's
# daemon stop must not end its build (a --stop kills every daemon), so only
# the idle daemons go; with nobody busy, --stop as before.
case_gradle_busy() {
  fresh gradle_busy
  mkdir -p "$APP/apps/mobile/android"
  cp "$KIT/test/stubs/gradlew" "$APP/apps/mobile/android/gradlew"
  # The idle daemon: a process the stop can end (disowned, so the shell
  # doesn't report its end).
  sleep 300 &
  local idle=$!
  disown "$idle"
  STUB_GRADLE_BUSY=1 STUB_GRADLE_IDLE_PID=$idle deploy "$ALL"
  expect_rc 0
  expect_log "^gradlew --status"
  expect_no_log "^gradlew --stop"
  sleep 1
  if kill -0 "$idle" 2>/dev/null; then
    fail "the idle daemon wasn't stopped"
    kill "$idle" 2>/dev/null
  fi
  # Stopped once per run, before the lanes.
  [[ "$(grep -c '^gradlew --status' "$SCRATCH/stub.log")" == 1 ]] || fail "the daemons were looked at more than once"

  fresh gradle_idle
  mkdir -p "$APP/apps/mobile/android"
  cp "$KIT/test/stubs/gradlew" "$APP/apps/mobile/android/gradlew"
  sleep 300 &
  idle=$!
  disown "$idle"
  STUB_GRADLE_IDLE_PID=$idle deploy "$ALL"
  expect_rc 0
  expect_log "^gradlew --stop"
  kill -0 "$idle" 2>/dev/null || fail "--stop should have been Gradle's own, not a kill"
  kill "$idle" 2>/dev/null
}

case_bump() {
  fresh bump
  deploy "" bump set 2.0.0 20 --breaking
  expect_rc 0
  [[ "$(node -p "const p=require('$APP/package.json'); p.version+' '+p.build+' '+p.minBuild")" == "2.0.0 20 20" ]] || fail "package.json isn't 2.0.0 (20), minBuild 20"
  grep -q 'versionName "2.0.0"' "$APP/native/build.gradle" || fail "build.gradle isn't 2.0.0"
  grep -q 'MARKETING_VERSION = 2.0.0;' "$APP/native/project.pbxproj" || fail "project.pbxproj isn't 2.0.0"
  [[ "$(git -C "$APP" rev-list --count HEAD)" == 1 ]] || fail "bump committed"
  deploy "" bump set 3.0.0 5
  expect_rc 1
  expect_out "Build must be above 20"
}

# deploykit publish-site (an app's CI): the site driver's sync, no deploy.
case_publish_site() {
  fresh publish
  : >"$SCRATCH/stub.log"
  OUT="$(cd "$APP" && PATH="$KIT/test/stubs:$PATH" STUB_LOG="$SCRATCH/stub.log" bash "$KIT/bin/deploykit" publish-site \
    --build "mkdir -p apps/www/out/_next/static && echo www >apps/www/out/index.html" --out apps/www/out \
    --bucket www-ci --distribution ECI --keep ".well-known/*" 2>&1)"
  RC=$?
  expect_rc 0
  expect_out "Published to s3://www-ci"
  expect_log "s3 sync .*_next/static s3://www-ci/_next/static --cache-control public,max-age=31536000,immutable"
  expect_log "s3 sync .*apps/www/out s3://www-ci --delete --exclude _next/static/\* --exclude \.well-known/\*"
  expect_log "cloudfront create-invalidation --distribution-id ECI"
  # A sync cut off by the network is run again.
  fresh publish-net
  : >"$SCRATCH/stub.log"
  OUT="$(cd "$APP" && PATH="$KIT/test/stubs:$PATH" STUB_LOG="$SCRATCH/stub.log" STUB_AWS_NET="s3 sync" DK_NET_PAUSE=0 \
    bash "$KIT/bin/deploykit" publish-site \
    --build "mkdir -p apps/www/out/_next/static && echo www >apps/www/out/index.html" --out apps/www/out \
    --bucket www-ci --distribution ECI 2>&1)"
  RC=$?
  expect_rc 0
  expect_out "A network error"
  [[ "$(grep -c 's3://www-ci/_next/static' "$SCRATCH/stub.log")" == 2 ]] || fail "the cut-off sync wasn't run again"
}

# A stale value in an env file loses to the state's: the build embeds the live one.
case_outputs_live() {
  fresh outputs-live
  echo "API_URL=https://stale.example.invalid" >>"$APP/env/.env"
  git -C "$APP" commit -qam stale && git -C "$APP" push -q origin main
  STUB_OUTPUTS=1 deploy "1\n" mobile:ios
  expect_rc 0
  unzip -p "$APP/apps/mobile/build/deploy/fixture.ipa" Payload/App.app/config | grep -qx 'https://api.example.invalid' ||
    fail "the build embeds $(unzip -p "$APP/apps/mobile/build/deploy/fixture.ipa" Payload/App.app/config), not the state's API_URL"
}

# No outputs in the state: an env file's copy doesn't count as Infra being out.
case_outputs_stale_only() {
  fresh stale-only
  echo "API_URL=https://stale.example.invalid" >>"$APP/env/.env"
  git -C "$APP" commit -qam stale && git -C "$APP" push -q origin main
  deploy "1\n" mobile:ios
  expect_rc 1
  expect_out "iOS needs Infra's outputs"
  [[ "$(uploads)" == 0 ]] || fail "uploaded a build made with the env file's stale value"
}

# A store target whose build uses no outputs needs no AWS session and no
# Terraform: the fixture's Android TV doesn't --waits-for outputs.
case_store_without_outputs() {
  fresh store-only
  deploy "1\n" tv:androidtv
  expect_rc 0
  expect_no_log "^terraform|^aws sts"
  [[ "$(uploads)" == 1 ]] || fail "$(uploads) uploads, want 1"
}

# yarn deploy env-sync: the live outputs into env/.env, in place.
case_env_sync() {
  fresh env-sync
  STUB_OUTPUTS=1 deploy "" env-sync
  expect_rc 0
  expect_out "✓ env/.env ← terraform outputs (3 values"
  grep -qx 'API_URL=https://api.example.invalid' "$APP/env/.env" || fail "env/.env has no API_URL"
  grep -qx 'ITEM_TAGS_TABLE=tags-t' "$APP/env/.env" || fail "env/.env has no ITEM_TAGS_TABLE"
  grep -qx 'WEB_BUCKET=web-fixture' "$APP/env/.env" || fail "env-sync lost a line it doesn't own"
  deploy "" env-sync
  expect_rc 1
  expect_out "Terraform has no outputs yet"
}

# deploykit lambda-check over test/lambda (a Go API to lib/lambda.sh's
# layout), as a check in a list: the kit's command is on the checks' PATH.
lambda_check() {
  local app="$SCRATCH/lambda-$1"
  shift
  rm -rf "$app"
  cp -R "$KIT/test/lambda" "$app"
  printf 'go-build|go|-|deploykit lambda-check\n' >"$app/checks.list"
  (cd "$app" && git init -q -b main && git add -A && git -c user.email=t@t -c user.name=t commit -qm fixture)
  (cd "$app" && env "$@" DK_APP_ROOT="$app" DK_CHECKS=checks.list TMPDIR="$SCRATCH" $TIMEOUT bash "$KIT/bin/checks.sh" run go-build) >"$SCRATCH/out.raw" 2>&1
  RC=$?
  OUT="$(cat "$SCRATCH/out.raw")"
}

case_lambda_check() {
  lambda_check ok
  expect_rc 0
  expect_out "Stable: 4 files"
}

# Go's build ID left in: named, with the flag that drops it.
case_lambda_check_buildid() {
  lambda_check buildid FIXTURE_LDFLAGS="-s -w"
  expect_rc 1
  expect_out "hold Go's build ID"
  expect_out "user-read user-update"
}

# A build that bakes in its checkout path: the copy's zip differs.
case_lambda_check_unstable() {
  lambda_check unstable FIXTURE_LEAK_PATH=1
  expect_rc 1
  expect_out "changed with only a comment edit"
  expect_out "user-read/user-read.zip"
  expect_no_out "user-update/user-update.zip"
}

# dk_config lambdas: the API stage builds and packages the Go Lambdas into
# dist-deploy itself, with no infra_build_hook.
case_infra_lambdas() {
  fresh infra-lambdas
  cp -R "$KIT/test/lambda/api" "$APP/api"
  cat "$KIT/test/lambda/.gitignore" >>"$APP/.gitignore"
  (cd "$APP" && git add -A && git -c user.email=t@t -c user.name=t commit -qm api && git push -q origin main)
  FIXTURE_LAMBDAS=1 deploy "y\n" infra
  expect_rc 0
  expect_out "built: user-read"
  expect_out "Packaged: user-update"
  [[ -f "$APP/api/dist-deploy/user-read/user-read.zip" ]] || fail "no api/dist-deploy/user-read/user-read.zip"
  expect_no_log "yarn workspace @fixture/api build"
}

case_usage() {
  fresh usage
  deploy "" nosuch
  expect_rc 2
  expect_out "mobile[:ios|android]"
}

SCENARIOS=(full outputs_ready failed_lint lint_beside_plan lint_fails_early lint_cancel skipped_check no_skips engine cancel target_fails unticked_group group_command gradle_busy
  sites_only first_deploy_target_command infra net_plan net_apply net_apply_other net_apply_errored net_other_failure reuse already_uploaded watch_missing watch_version xctest_fails
  no_simulators tv_leanback bump publish_site lambda_check lambda_check_buildid lambda_check_unstable infra_lambdas outputs_live outputs_stale_only store_without_outputs env_sync sso_margin settings parameters mapkit_token xcode_node demo usage)
[[ $# -gt 0 ]] && SCENARIOS=("$@")
for s in "${SCENARIOS[@]}"; do
  CASE_OK=1
  echo "▶ $s"
  "case_$s"
  if ((CASE_OK)); then
    PASSED=$((PASSED + 1))
  else
    FAILED+=("$s")
    printf '%s\n' "$OUT" | tail -n 40 | sed 's/^/    │ /'
  fi
done
echo
echo "$PASSED passed, ${#FAILED[@]} failed${FAILED[*]:+: ${FAILED[*]}}"
((${#FAILED[@]} == 0))
