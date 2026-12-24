# deploykit

The shared deploy engine for SeligLabs apps. An app declares what it ships, as groups of targets, and the hooks only it needs. The kit runs the deploy:
- the checklist, the version and one Start
- every target's lane, beside the plan and Lint
- the gate after Infra, the publishes and the release
- the deploy UI over all of it

Start with [CONTRACT.md](CONTRACT.md).

## Using it in an app

1. `package.json`: `"@seliglabs/deploykit": "github:SeligLabs/deploykit#v1"` and `"deploy": "bash scripts/deploy/deploy.sh"`.
2. CI: a read-only deploy key on this repo, added to the app's repo as the secret `DEPLOYKIT_SSH_KEY`, and before `yarn install`:

   ```yaml
   - uses: webfactory/ssh-agent@v0.10.0
     with: { ssh-private-key: "${{ secrets.DEPLOYKIT_SSH_KEY }}" }
   ```

3. `scripts/deploy/deploy.sh` (CONTRACT.md, "An app's deploy") and `scripts/checks.list` (CONTRACT.md, "Checks").
4. On each machine, the release settings in the app's git-ignored base env file (`env/.env`; the names are in `env/.env.example` and CONTRACT.md, Settings). `yarn deploy settings` shows what's missing.

## Working on the kit

- `DEPLOYKIT_DEV=../deploykit yarn deploy demo` points an app at this checkout.
- `bash test/run.sh` runs the scenarios against `test/fixture` with stub tools.
- `cd tui && go test ./...` runs the UI's tests.
- **Releases are CI's:** every push to `main` that passes the checks (gofmt, go vet and go test in `tui/`, shellcheck, the scenarios) is tagged with the next patch and gets a GitHub release, whose notes are what changed. `[release minor]` (or `[release major]`) in the first line of any commit since the last release makes it a bigger step, as does `gh workflow run CI -f bump=minor` with nothing to push: a major changes CONTRACT.md and must raise `DK_API`, or the release stops (except 1.0.0, the first stable release, which kept the 0.0.x contract and `DK_API` 1). `[skip release]` in a commit message pushes without releasing. The tag is the version. Each release also moves the major tag (`v1`), which apps pin: `yarn.lock` keeps the exact commit, `yarn up -R @seliglabs/deploykit` takes the newest, and a full tag (`#v1.2.0`) holds an app at one release. The release writes the version into `package.json` and commits it to `main` as `chore(release): vX.Y.Z [skip ci]`, and the tag is on that commit, so pull before the next push. (Up to v1.2.1 the tag was on a commit of its own beside `main`.)
