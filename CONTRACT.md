# The deploykit contract (API 1)

Everything an app may declare, configure, hook into and rely on. Anything not here is the kit's to change. A change to anything here is a breaking release: `DK_API` goes up, and CHANGELOG.md carries the migration.

## An app's deploy

`scripts/deploy/deploy.sh` sources the kit, declares, and calls `dk_main`:

```bash
#!/usr/bin/env bash
DK="${DEPLOYKIT_DEV:-$(dirname "$0")/../../node_modules/@seliglabs/deploykit}"
source "$DK/deploykit.sh"

dk_config api 1 env_loader "bash scripts/with-env.sh" version_cmd "node scripts/version.mjs"

dk_group web "Web"
dk_target web app --driver site --label "app.example.com   the web app" \
  --build "yarn turbo run build --filter=@repo/web" --out apps/web/out \
  --bucket WEB_BUCKET --distribution WEB_DISTRIBUTION_ID --url WEB_URL

dk_group mobile "Mobile"
dk_target mobile ios --driver fastlane --platform ios --dir apps/mobile \
  --artifact "apps/mobile/build/deploy/{slug}.ipa" --lock xcode --reuse \
  --prepare "dk_expo_prebuild ios @repo/mobile" --waits-for outputs

outputs_ready() { [[ -n "${API_URL:-}" ]]; }

dk_main "$@"
```

`package.json` has one script, `"deploy": "bash scripts/deploy/deploy.sh"`. `DEPLOYKIT_DEV=../deploykit` points the app at a working copy of the kit.

## Commands

| Command | Runs |
| --- | --- |
| `yarn deploy` | the grouped checklist (API + Infra, every group and target, Release), the version (not when only sites are ticked and Release isn't: a site has no version), then Start with the plan and the store note; then everything ticked, nothing asked |
| `yarn deploy <group>` | that group's targets: Preflight, Start, build and publish. No version change, no Infra |
| `yarn deploy <group>:<target>` | one target, the same way |
| `yarn deploy infra [plan args]` | Preflight → API → Infra, with a `[y/n]` before the apply |
| `yarn deploy settings` | every setting the declared targets need, its value (masked) and source, or what's missing (exit 1) |
| `yarn deploy demo` | this app's targets through the engine and the UI, touching nothing |
| `yarn deploy bump <build\|patch\|minor\|major>` / `bump set <x.y.z> [build] [--force] [--breaking]` | the version by hand: package.json and `version_files`, no commit |
| `yarn deploy env-sync` | Terraform's outputs (`outputs`) into the env files (`outputs_files`), for local dev servers |
| `yarn deploy secrets status\|store <var> <file>\|run <cmd...>` | Terraform's secrets (`tf_secrets`) in the macOS keychain |
| `yarn deploy help` | the app's groups and targets |

In a terminal every run is under the deploy UI. Set `DEPLOY_TUI=0` for the plain output, and `DEPLOY_NOTIFY=0` to turn off the macOS notification at the end. `DEPLOY_SKIP_GIT_CHECK=1` skips the origin/main check, for testing on a branch only.

## Config: `dk_config <key> <value> ...`

| Key | Default | Meaning |
| --- | --- | --- |
| `api` | (required) | the API the app is written for; must equal the kit's |
| `env_files` | none | env files read into the deploy's shell (values already there win), for an app without a loader script: `env/prod.env`, never a local-dev file |
| `env_loader` | none | a command line the deploy re-runs itself under to load the app's env files, e.g. `env APP_ENV=prod bash scripts/with-env.sh` |
| `reload_env` | none | env files read again, over the shell, after the apply has synced outputs into them (or define `reload_env_hook`) |
| `slug`, `name`, `bundle_id` | package.json `app.slug`, `app.displayName`, `app.bundleId` | the app's names |
| `aws_profile` | none | AWS_PROFILE when the environment has none, outside CI (`CI` set: the environment's credentials) |
| `aws_region` | none | AWS_REGION (the stack's region) when the environment has none |
| `version_cmd` | the kit's (`bin/version.mjs`) | an app's own bump command instead, taking `<build\|patch\|minor\|major> [--breaking]` or `set <version> <build> [--breaking]` |
| `version_files` | `package.json` | what the bump writes and commits: besides package.json, a committed native project's `*.plist` (CFBundleShortVersionString, CFBundleVersion), `*.pbxproj` (MARKETING_VERSION, CURRENT_PROJECT_VERSION where they equal the current ones) and `build.gradle` (versionName, versionCode) |
| `min_build` | `no` | `yes`: a bump asks whether it breaks older builds (`--breaking`), when API + Infra is ticked |
| `checks` | `scripts/checks.list` | the check list (see Checks) |
| `lint` | `yes` | `no`: no Lint stage. Lint runs beside the Terraform plan and the question, and gates the apply and every publish. A failure already in when the question would be asked stops the run there |
| `release` | `yes` | `no`: no Release stage (push main, tag `v<version>+<build>`, GitHub release) |
| `release_default`, `infra_default` | `on` | `off`: start unticked in the checklist |
| `infra_dir` | none | Terraform's directory; without it there is no Infra |
| `lambdas` | none | the Go API's directory (`api`): the API stage builds and packages its Lambdas into `<dir>/dist-deploy` (see Lambdas), unless the app defines `infra_build_hook` |
| `infra_label` | `build the API, terraform plan + apply` | its checklist text |
| `state_bucket` | none | the S3 backend bucket (`{slug}` is replaced), for `release_own_lock` and `state_bucket_ensure` |
| `state_key` | `prod.tfstate` | the state object's key |
| `lint_lock` | none | a lock Lint holds for its whole run, for checks that build where a lane builds too (a target's `--lock`, a `with_lock` in a hook) |
| `tf_parallelism` | 30 | Terraform's `-parallelism` |
| `tf_init_args` | none | extra `terraform init` arguments, e.g. a partial S3 backend's `-reconfigure -backend-config=key=$STAGE.tfstate`; single-quoted, expanded in the plan's thread after `infra_secrets_hook` |
| `tf_plan_args` | none | extra `terraform plan` arguments, e.g. `-var-file=environments/$STAGE.tfvars -var=stage=$STAGE`, expanded the same way; the saved plan carries them to the apply |
| `settings_files` | `env/.env` | where settings are read from, by name (see Settings): the app's git-ignored base env file, which holds the release settings with the rest |
| `parameters`, `parameters_profile`, `parameters_region` | none, `seliglabs`, `us-east-1` | settings read from AWS Parameter Store (SecureString), as `NAME=/parameter[#field]` words; `#field` picks a key out of a JSON value; read with that AWS profile in that region, whatever the app's own `AWS_REGION` (see Settings) |
| `tui`, `notify`, `keep_logs` | `yes`, `yes`, `5` | the deploy UI, the notification at the end, how many runs' logs to keep; `DEPLOY_TUI=0`, `DEPLOY_NOTIFY=0` and `DEPLOY_KEEP_LOGS` in the shell override them for one run |
| `outputs` | none | Terraform outputs read live from the state, as `NAME=output` words (`NAME_*=map_output`: one variable per key; `NAME?=output`: optional, never waited on); exported in Preflight and after the apply, over the env files. With it, `--waits-for outputs` waits until every mapped output has a value (unless the app defines `outputs_ready`) |
| `outputs_files` | `env/${APP_ENV:-prod}.env` | where `yarn deploy env-sync` writes them: `file` (all), `file!A!B` (all but), `file:A,B` (only); an `env_sync_hook <json>` replaces it, and may call `dk_outputs_values <json>` (the mapped `NAME=value` lines) and pipe them to `node "$DK_ROOT/bin/env-write.mjs" <file> "<only>" "<except>"` |
| `tf_secrets`, `tf_secrets_service` | none, `<slug>-tf` | Terraform variables kept in the macOS keychain, exported as `TF_VAR_<name>` inside the plan's thread only (`yarn deploy secrets`) |

## Groups and targets

```bash
dk_group <group> <label>
dk_target <group> <id> --driver site|fastlane|fn [--<option> <value> | --<flag>] ...
```

Group ids and target ids are lowercase words, and a target's id is unique in the app. Ticking a group ticks its targets, and each target can still be unticked on its own. Every target follows one lifecycle in a background lane of its own, whatever its driver:

```text
build (check → prepare → build → verify)  ── gate ──  publish
```

- In `yarn deploy`, the gate opens once Infra is out (Lint has passed by then).
- In a group or single-target command, the gate is open from the start.
- A lane that finds nothing to publish (the store already has this build) hands its result back without waiting.

**Options every driver reads:**
- `--name <Name>`: the tracker's stage name. The defaults are iOS, Android, tvOS, AndroidTV, macOS and MSStore for those ids, else the id itself.
- `--label <text>`: the checklist's text.
- `--default off`: start unticked.
- `--waits-for outputs`: the lane starts only once `outputs_ready` says Infra's outputs exist. On a first deploy it starts after the apply, and a single-target command stops instead.
- `--steps "<A B ...>"`: replaces the driver's steps. Keep `Gate`; hooks may `step` the extra ones.
- `--log <path>`: the lane's log.
- `--tools "<cmd ...>"`: extra tools Preflight requires.

### Driver `site`: a static export to S3 behind CloudFront

- `--build "<command>"`: run from the app's root.
- `--out <dir>`: where the build writes.
- `--bucket`, `--distribution` and `--url`: the names of environment variables, read at publish time.
- `--keep "<pattern ...>"`: excluded from `--delete`.
- `--immutable <dir>`: default `_next/static`, cached for a year.
- `--early`: build beside Lint. By default the site builds after the gate.
- `--lock <name>`: the build takes turns with whatever holds that lock (`lint_lock`, another target's build into the same directory).
- `--mapkit-token "NAME=/parameter@https://origin"`: the build gets a MapKit JS token as `NAME`, over any value the env files hold. Each deploy signs it, good for a year, with the Apple key that Parameter Store holds as JSON `{keyId, key}` (read like `parameters`, with `parameters_profile` and `parameters_region`), for `APPLE_TEAM_ID` and that origin. Preflight signs it, so a missing key stops the run before Start. A rotated key reaches the site at its next deploy, and nobody signs a token by hand.

Steps: `Gate Build Upload Invalidate`.

### Driver `fastlane`: a store build through the app's Fastfile

- `--platform ios|tvos|android|mac`
- `--dir <fastlane's directory>`
- `--artifact <path>`: `{slug}` is replaced.
- `--prepare "<command>"`, for example `dk_expo_prebuild <platform> <workspace> [VAR=value ...]`, which takes turns on the prebuild lock.
- `--lock xcode|gradle`
- `--play`: Play's checks and uploads take turns.
- `--reuse`: keep the artifact with a `.meta.json` recording version, build, commit, env and embedded values, and reuse it on a later run.
- `--embeds "<VAR ...>"`: values the build must contain.
- `--env "<VAR=value ...>"`
- `--gemfile <path>`
- `--version-offset <n>`
- `--bundle-id <id>`
- `--upload-key settings|none`
- `--progress "<regex>"`
- `--tv` (android): a TV app; its manifest must declare `android.software.leanback`.
- `--watch <scheme>` (ios): the app carries an Apple Watch app. That scheme's XCTests run on the newest watchOS simulator before the archive, and the archive must hold the watch app (`Payload/*.app/Watch/*.app`, bundle ID `--watch-bundle-id`, default `<bundle id>.watchkitapp`) and every extension in it, at the app's version and build. The watch isn't a target of its own: it ships inside the iPhone app's archive and upload.
- `--tests "<scheme ...>"` (ios, tvos): more XCTest schemes before the archive, on the newest iPhone or Apple TV simulator.
- `--extensions "<Name.appex ...>"` (ios, tvos): extensions the archive must hold in the app's `PlugIns/`, at its version and build, with bundle IDs under the app's.
- `--xcode-project <path>`: the project the tests build; default the first `<dir>/ios/*.xcodeproj`.

The tests run ad-hoc signed inside the target's lock, each logging to `<dir>/build/xctest-<scheme>.log`. They skip with a warning when there's no Xcode or no simulator to run on; a failing test stops the build before anything ships.

Steps: `Check Prepare Build Verify Gate Upload`, with `Tests` before `Build` when `--watch` or `--tests` is set.

**The Fastfile contract.** In `--dir`, under `platform :<platform>`, the Fastfile has three lanes:
- `check_build [version:<v>] build:<b> out:<file>` writes `<state> <latest>` on the file's first line. The state is one of `new`, `uploaded`, `behind` or `rejected`, and a rejected build's reasons follow, one per line. Android lanes take no version.
- `build` makes `--artifact`.
- `upload ipa:|aab:|pkg:<artifact> changelog_file:<file>`.

Lanes read their settings from `ENV` (the kit exports them), get no stdin, and run with `FASTLANE_SKIP_UPDATE_CHECK=1` and `FASTLANE_XCODEBUILD_SETTINGS_TIMEOUT=30` (`_RETRIES=3`), so a busy machine has time for `xcodebuild -showBuildSettings`; either may be set to override.

**What the kit verifies:**
- **ios and tvos:** the platform (`iphoneos` or `appletvos`), the bundle id, the version and build, `--embeds`, the watch app (`--watch`) and `--extensions`.
- **android:** the upload key's signature (unless `--upload-key none`) and `--embeds`.
- **mac:** only the app's `<id>_verify`.

### Driver `fn`: the app's own functions

- `<id>_build`: in the lane, before the gate. Call `dk_result <id> "<text>"` when there is nothing to publish.
- `<id>_publish`: after the gate, ending with `dk_result`.
- Options: `--steps` (default `Build Gate Publish`), `--needs-aws yes`, `--note yes` (takes the store note), `--reuses yes`.

## Hooks: optional functions the app defines

The engine calls each hook only when the app has defined it.

| Hook | Runs | Use |
| --- | --- | --- |
| `outputs_ready` | Preflight, the lanes | true once Infra's outputs exist |
| `reload_env_hook` | after the apply, at the gate | re-read env files, re-export copies |
| `settings_source_hook <NAME>` | settings lookups | print a value (keychain, 1Password) |
| `infra_preflight_hook` | Preflight, before the plan | `state_bucket_ensure` |
| `infra_build_hook` | a thread, before the plan | build the API, instead of the kit's Lambda build (`lambdas`) |
| `infra_secrets_hook` | inside the plan thread only | export `TF_VAR_*` (never seen by Lint) |
| `infra_init_hook` | after `terraform init`, in `infra_dir` | `state_bucket_adopt` |
| `infra_check_hook` | after the plan, before Start | stop on a plan you refuse (`dk_plan_json`) |
| `after_apply_hook` | after the apply | sync outputs into env files |
| `summary_hook` | Start | extra lines |
| `<id>_preflight` | Preflight | the target's own setup checks |
| `<id>_check <version> <build>` | Preflight (a thread) | an extra store check |
| `<id>_after_prepare` | lane, after Prepare | check the generated project |
| `<id>_before_build` | lane, inside the build lock | tests before the build (`step` an extra step) |
| `<id>_after_build` | lane, after Build | copy a second artifact out |
| `<id>_verify <app dir or unzipped>` | lane, Verify | the app's own checks of the artifact |
| `<id>_before_publish` | lane, after the gate | anything before the upload |
| `<id>_after_publish` | foreground, after the lanes join | a note to the person deploying |
| `<id>_summary` | Start | the target's line |

Helpers an app may call: `step`, `step_mark`, `spinner_label`, `progress_total`, `progress_set`, `thread_run`, `with_lock`, `dk_result`, `dk_setting`, `dk_setting_path`, `dk_expo_prebuild`, `state_bucket_ensure`, `state_bucket_adopt`, `dk_plan_json`, `dk_plist`, `dk_outputs_values`, `dk_net_retry`, `die`, `warn`, `confirm`. Variables an app may read: `DK_ROOT` (the kit), `ROOT`, `WORK`, `VERSION`, `BUILD`, `TAG`, `NOTES_FILE`, `APP_SLUG`, `APP_NAME`, `APP_BUNDLE_ID`, `DO_INFRA`, `DO_RELEASE`. `bin/aws-session.sh` (Preflight's AWS check) logs in again when the SSO token has under `AWS_SESSION_MIN_SECONDS` (1800) left, so it outlives the deploy. `dk_net_retry <command> [<arg> ...]` runs a command that is safe to repeat and runs it again after a network error (a dropped connection, a failed DNS lookup: `DK_NET_TRIES`, default 3, pausing `DK_NET_PAUSE` seconds, default 15, then twice that); the kit's own Terraform init, plan, outputs read and site uploads do the same, and an apply cut off part-way plans again and applies the rest only while that plan stays within the one approved at Start. Any kit function can be redefined after `source` as a last resort, at the app's own risk across upgrades.

## Settings

`dk_setting <NAME>` returns the first value it finds, from:
1. the environment: the name, then an alias's old name (`dk_alias NAME OLD ...`)
2. `parameters`: its parameter in AWS Parameter Store. A name ending in `_PATH` gets a file holding the value, written owner-only in the run's work directory and erased when the run ends (`yarn deploy settings` checks the parameter and writes nothing); any other name gets the value. A parameter that can't be read, or still holds `PLACEHOLDER`, counts as missing here
3. `settings_source_hook NAME`
4. `settings_files`: the name in any of them, then an old name in any of them, so a setting renamed in one file beats its old name left in another
5. the declared default

An old name warns once per run.

Paths are taken relative to the app's root, and `~` is expanded. Drivers declare what they need, and Preflight requires it for ticked targets only.

| Name | For | freebox (old) | iris (old) | template-app (old) |
| --- | --- | --- | --- | --- |
| `APP_STORE_CONNECT_API_KEY_ID` | Apple targets | same | `APP_STORE_CONNECT_API_KEY_KEY_ID` | same |
| `APP_STORE_CONNECT_API_KEY_ISSUER_ID` | Apple targets | same | same | same |
| `APP_STORE_CONNECT_API_KEY_PATH` | Apple targets (default `~/.appstoreconnect/private_keys/AuthKey_<ID>.p8`) | `APP_STORE_CONNECT_API_KEY_KEY_PATH` | `APP_STORE_CONNECT_API_KEY_KEY_FILEPATH` | `APP_STORE_CONNECT_API_KEY_KEY_PATH` |
| `APPLE_TEAM_ID` | Apple targets, and a site with `--mapkit-token` | same | — | same |
| `PLAY_JSON_KEY_PATH` | Android targets | `GOOGLE_PLAY_JSON_KEY_PATH` | `PLAY_SERVICE_ACCOUNT_JSON` | — |
| `ANDROID_UPLOAD_KEYSTORE_PATH`, `_KEYSTORE_PASSWORD`, `_KEY_ALIAS` (default `upload`), `_KEY_PASSWORD` | Android targets with `--upload-key settings` | same | `IRIS_UPLOAD_*` in `~/.gradle/gradle.properties` (`--upload-key none`) | — |

## Checks

The check list (`dk_config checks`) has one check per line, `name|lang|lock|command`; `#` comments and blank lines are skipped.

| Field | Values |
| --- | --- |
| `lang` | `js`, `go` or `tf`, the toolchain a CI runner needs; `local` stays out of CI's matrix |
| `lock` | `*` runs alone; any other word makes checks sharing it take turns; `-` runs beside anything |
| `command` | run by `bash -c` from the app's root; exit 77 means skipped |

`deploykit checks list|matrix|run <name>|run-all` runs the list. The app's CI builds its verify matrix from `matrix` and runs `run <name>`; the deploy's Lint stage runs `run-all`. The deploy runs the checks beside the targets' builds and the Terraform plan, so a check must not write what either reads: a Terraform check needs its own `TF_DATA_DIR`, and a check that builds what a lane packages needs its own output folder (`lint_lock` covers a build, not the packaging after it). The kit's `bin` is on the checks' `PATH`, so a check can be one of its commands: `go-build|go|-|deploykit lambda-check`.

## Lambdas

With `dk_config lambdas <dir>`, the Go API in `<dir>` is laid out the same way in every app:

| Path | What |
| --- | --- |
| `functions/<fn>/` | one Go main package per function |
| `scripts/build.sh` | every function into `$DIST_DIR/<fn>/bootstrap` (and any file it reads beside it), printing `built: <fn>` or `FAILED: <fn>`; reproducible (`CGO_ENABLED=0`, `-trimpath -buildvcs=false -ldflags "-s -w -buildid="`), with nothing in the binary that changes from one deploy to the next (the version reaches a function as an environment variable) |
| `scripts/package.sh` | each into `$DIST_DIR/<fn>/<fn>.zip`, printing `Packaged: <fn>` or `FAILED: <fn>`, the files' mtimes pinned and extra attributes dropped (`zip -X`) |

`DIST_DIR` is `dist-deploy` for a deploy (the only folder Terraform reads: `filename` `<dir>/dist-deploy/<fn>/<fn>.zip`, `source_code_hash` its `filebase64sha256`), `dist` for the checks and `dist-local` for a dev server, so neither can wipe the zips mid-apply. Terraform redeploys a function exactly when its zip's hash changes.

`deploykit lambda-check [<dir>]` (default `api`) is the check: everything builds into `dist`, no binary holds Go's build ID, and a second build, from a copy of the repository's files at another path with a comment appended to every Go file, gives the same SHA-256 for every bootstrap and zip. A new type in a shared package can still move the linker's layout in functions that don't use it (Go 1.27), so that, unlike a comment edit, may redeploy them.

## What the UI reads (between the kit's own parts; listed for completeness)

Files under `$WORK`:
- `status/`: `stages`, `plan`, `mode`, `lanes_planned`, `bg/<Name>/`, `threads/<key>/`
- `ask/question` and `ask/answer-<id>`
- `<name>-result`, `lint/<check>.log` and `threads/<key>.log`

Elsewhere:
- timings: `~/.cache/<slug>/deploy-timings`
- logs: `~/.cache/<slug>/deploy-logs/`, keeping the last `DEPLOY_KEEP_LOGS`
