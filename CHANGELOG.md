# Changelog

Semver. A change to anything in CONTRACT.md is a major (API) change: `DK_API` goes up and the release says how to move.

**From v0.0.12, each release's notes are on its GitHub release** (github.com/SeligLabs/deploykit/releases), which CI writes when it tags: every push to main that passes the checks is the next patch, and a minor or major is `gh workflow run CI -f bump=minor` (README.md). This file keeps the releases before that.

**1.0.0 is the first stable release:** the contract of 0.0.14 unchanged, `DK_API` still 1, so an app moves by its pin alone. From here semver holds as written: a change to CONTRACT.md is the next major.

## 0.0.12

- **Released by CI, like the other kits:** every push to main that passes is tagged with the next patch and gets a GitHub release; `scripts/release.sh` is gone. The version is the tag alone (package.json's stays 0.0.0): `deploykit version` and the API-mismatch message show the tag the app pins, or `git describe` for a working copy (`DEPLOYKIT_DEV`). No change for an app.

- **A login that can't outlast the sign-in session starts a new one:** a token with under 30 minutes left counts as expired, but a login inside a live IAM Identity Center session gets a token that ends with that session. The browser, still signed in, approves at once, so every deploy asked to log in, finished straight away, and asked again. When a login still leaves under the margin, `bin/aws-session.sh` now signs out (`aws sso logout`, which ends the portal session too) and logs in once more. You sign in fully in the browser, and the new session runs its full length. No change for an app.

## 0.0.11 (2026-11-30)

- **Network hiccups are tried again:** a dropped connection or a DNS lookup failing for a moment ("dial tcp: lookup logs.us-east-1.amazonaws.com: no such host") used to fail the whole deploy at the Terraform plan. Now `terraform init`, the plan, the outputs read and the site uploads (S3 syncs, the CloudFront invalidation) run again when their output shows a network error: three tries in all, 15 s then 30 s apart (`DK_NET_TRIES`, `DK_NET_PAUSE`). Any other failure fails at once, as before. The apply isn't repeated blindly (a saved plan can't be applied twice): cut off by the network part-way, it plans again from the state it left and applies the rest, but only while that new plan changes nothing the approved one didn't (an address it changes, an action it takes); otherwise it stops and says to run the deploy again to review. Apps may call the same helper, `dk_net_retry`. Additive: no change for an app.

## 0.0.10 (2026-11-30)

- **Preflight repairs Xcode's Node:** React Native's Xcode build scripts run Node from `NODE_BINARY` in the app's git-ignored `ios/.xcode.env.local`, pinned to one Node because Xcode doesn't see the shell's PATH. When that Node is gone (nvm moved to a new version), the archive used to fail minutes in, inside "Replace Hermes" ("node: No such file or directory"). Preflight now points it at the shell's `node` and says so; a value built at run time (`$(command -v node)`) is left alone.

## 0.0.9 (2026-11-30)

- **Parameters are read in their own region:** `dk_config parameters_region` (default `us-east-1`). 0.0.8 read them in the AWS CLI's region, which an app's own `AWS_REGION` sets (freebox's is `us-east-2`), so every parameter counted as missing there.

## 0.0.8 (2026-11-30)

- **Settings from AWS Parameter Store:** `dk_config parameters "NAME=/parameter[#field] ..."` (and `parameters_profile`, default `seliglabs`) reads a setting from a SecureString parameter, ahead of `settings_source_hook` and the settings files. A `_PATH` setting gets a file written owner-only into the run's work directory and erased at the end of the run (`rm -P`); `#field` picks a key out of a JSON value, so one parameter can hold the App Store Connect key's ID, issuer and `.p8`. A parameter still holding `PLACEHOLDER` counts as missing. `yarn deploy settings` shows the source (`parameter /apple/...#keyId`). Additive: an app without `parameters` is unchanged.

## 0.0.7 (2026-11-27)

- **Dependencies:** the deploy UI builds on Bubble Tea 2.2.0, bubbles 2.2.2 and `charmbracelet/x/ansi` 0.12.0, with current `ultraviolet` and `uniseg`. From their notes: an escape sequence with more than 32 parameters no longer panics the renderer (`ansi`'s `DecodeSequence`, fixed in 0.11.10; any output the UI shows could carry one), an idle UI stops redrawing, and the terminal is restored after more kinds of failure (Bubble Tea 2.1.2 and 2.1.3). Bubble Tea 2.2.0's one addition, `View.ProgramResume`, isn't used. No change to the contract.
- **`tui/deploytui` is out of the repository:** a build of the deploy UI (macOS arm64, made with Go 1.27.3) had been committed with the first kit. Nothing read it: the engine builds the UI with `tui/build.sh` into `~/.cache/<slug>/deploy-tui/`, and an installed kit never carried it (package.json's `files`). A bare `go build` in `tui/` writes that name again, so it's git-ignored.
- **README:** the example pin is `#v0.0.6` (was `#v0.0.1`), and the CI snippet's `webfactory/ssh-agent` is v0.10.0, which runs on Node 24 (v0.9.1 runs on Node 20, past its end of life). An app's CI with the old line can take the new one.

## 0.0.6 (2026-11-15)

- **Dependencies:** the deploy UI builds with Go 1.27.4 (`tui/go.mod`; an older Go fetches that toolchain by itself) on lipgloss 2.1.1 and current `golang.org/x/sys` and `x/sync`. CI runs on Node 26 and the current `actions/checkout`, `setup-go` and `setup-node`. No change to the contract.

## 0.0.5 (2026-11-07)

- **The Gradle daemon stop spares a busy daemon:** Preflight's once-per-run stop before the lanes build (`dk_gradle_stop_daemons`) ran `gradle --stop`, which stops every daemon on the machine, so a second app's deploy starting while another's Android lane was building killed that build ("Gradle build daemon has been stopped: stop command received"; freebox under iris, 2026-11-07). Now it reads `gradle --status` and, with any daemon busy, stops only the idle ones by pid; with none busy, `--stop` as before.

## 0.0.4 (2026-11-03)

The deploy reads Terraform's outputs live, and the scripts every app kept a copy of are the kit's.

- **Live outputs:** `dk_config outputs "API_URL=api_url ... NAME_*=map"`, read from the state in Preflight and after the apply (a data directory of its own, so no race with the plan or Lint), exported over the env files. `--waits-for outputs` waits on them by default, reading the state, not the shell; `NAME?=output` marks one optional (never waited on). An app's `outputs_ready`, `reload_env_hook` and env-sync-after-apply can go.
- **`yarn deploy env-sync`:** the same outputs into the env files for local dev (`outputs_files`), in place; replaces each app's `scripts/env-sync.mjs`.
- **`yarn deploy bump`** and the kit's version bump (`bin/version.mjs`), writing package.json and a committed native project's plist, pbxproj and build.gradle (`version_files`); `version_cmd` is now optional. Byte for byte what iris's `version.js` wrote.
- **`yarn deploy secrets`** and `dk_config tf_secrets`: Terraform's keychain secrets, loaded by the kit inside the plan's thread; replaces each app's `infrastructure/scripts/tf-secrets.sh`.
- **`deploykit publish-site`:** the site driver's S3 + CloudFront sync for an app's CI (one implementation, `lib/site.sh`); replaces each app's `apps/web/scripts/deploy.sh`.
- **`deploykit android-keystore`:** the one-time upload key, printing the `ANDROID_UPLOAD_*` lines for the app's base env file.
- **Settings live in the base env file:** `settings_files` defaults to `env/.env` (was `env/release.env`); the release settings sit with the rest of the machine's settings. An app reading `env/release.env` lists it in `settings_files`.
- **The deploy's own settings in deploy.sh:** `dk_config tui`, `notify`, `keep_logs` (the env still overrides for one run); `env_files` loads env files without a loader script.
- **`--tv`:** an Android TV bundle must declare leanback.

## 0.0.3 (2026-11-03)

New options; apps keep working:

- **The watch, as part of the iOS target:** `--watch <scheme>` runs the watch app's XCTests on a watchOS simulator before the archive and checks the watch app and its extensions in the archive (bundle ID, version and build). `--tests "<scheme ...>"` runs more XCTest schemes (widgets, say) on the platform's simulator, and `--extensions "<Name.appex ...>"` checks the app's own extensions. A `Tests` step comes before `Build` when either is set. An app's hand-written watch tests and archive checks can go.
- **Per-stage Terraform:** `dk_config tf_init_args` and `tf_plan_args`, expanded in the plan's thread (`-backend-config=key=$STAGE.tfstate`, `-var-file=environments/$STAGE.tfvars`). An app that redefined `infra_init` or `infra_plan_lane`, or set `TF_CLI_ARGS_*`, for this can declare it instead.
- **No version question for sites alone:** with only site targets ticked and Release unticked, `yarn deploy` keeps the version and asks nothing about it, as the apps' deploys did before the kit.
- **Locks:** `dk_config lint_lock <name>` holds a lock for Lint's whole run, and a site target's `--lock <name>` builds under it, for checks and builds that share a directory (iris's `apps/web/.next`).
- **`dk_config aws_region`:** the stack's region when the env files don't set it.
- **The SSO token outlives the deploy:** `bin/aws-session.sh` logs in again when the token has under `AWS_SESSION_MIN_SECONDS` (1800) left; the CLI's cached role credentials used to pass the check while Terraform's token lapsed mid-run.
- **Fix:** an old setting name in one settings file beat the new name in another; the new name in any file now comes first. The old-name warning came once per lookup; now once per run.
- **Fix:** `yarn deploy demo` wrote its pretend output over the app's real lane logs (`<dir>/build/deploy-<id>.log`); they now go to the demo's scratch cache.
- **Fix:** a missing `Payload/*.app` stopped Verify without a message (an empty glob under pipefail); it now says what's missing.

## 0.0.2 (2026-11-03)

- **Fix:** a fastlane target with no `--env` printed the whole environment (secrets included) into its lane log at Prepare. Every app on 0.0.1 should move to this release before its next store deploy; delete `apps/*/build/deploy-*.log` and `~/.cache/<slug>/deploy-logs/` from runs made on 0.0.1.

## 0.0.1 (2026-11-03)

The first kit, from freebox's deploy of 2026-11-03 (itself merged with iris's of the same day):

- **The engine:**
  - groups and targets (`dk_group`, `dk_target`) with one lifecycle (build, gate, publish), each target its own lane
  - the commands `yarn deploy [<group>[:<target>] | infra | settings | demo]`
  - one sitting at the start, ending in Start with the plan and the store note
  - the bump taken back on a Cancel or a failed Lint
  - one deploy at a time per machine
- **The grouped checklist**, in the plain prompts and the deploy UI.
- **Drivers:** `site` (S3 + CloudFront), `fastlane` (TestFlight, Play, App Store Connect), `fn` (the app's own).
- **Stages:** Preflight, Version, Notes, Lint (over the app's check list), Infra (Terraform with hooks; secrets only in the plan's thread), Release.
- **Settings:** normalized names; sources are the environment, aliases, a hook, files, and defaults.
- **The deploy UI** (Go, Bubble Tea): stages, steps, lanes, time left, the output paged by thread, a finished panel, notifications.
- **`deploykit`:** `checks`, `aws-session`, `tui-build`, `version`.
