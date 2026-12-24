# Dependencies

Template: none
Changes land by: push to main
Checks: (cd tui && test -z "$(gofmt -l .)" && go vet ./... && go test ./...) && shellcheck -x -S warning deploykit.sh lib/*.sh stages/*.sh drivers/*.sh bin/*.sh bin/deploykit scripts/*.sh test/run.sh test/stubs/* && bash test/run.sh

## Held back

| Upgrade | Why | Revisit when |
| --- | --- | --- |

## Notes

- An update's push is released by CI like any other (the next patch, its notes from the commits); use `[skip release]` in the commit message to hold it back.
- The apps pin the kit by major (`github:SeligLabs/deploykit#v1`, a tag each release moves), and `yarn.lock` holds the commit: `yarn up -R @seliglabs/deploykit` moves an app to the newest release, never to an unreleased commit.
- README.md carries two versions CI doesn't write: the example pin (`#v1`, the current major) and the CI snippet's `webfactory/ssh-agent`.
- A dependency update leaves CONTRACT.md alone: any change there is a major.
- The Go version has one source, the `go` line in `tui/go.mod` (CI reads it with `go-version-file`).
- `github.com/rivo/uniseg` rides an untagged commit because bubbles 2.2.2 requires it, and `github.com/charmbracelet/ultraviolet` has no tags at all: let `go get` and `go mod tidy` choose both.
- Bubble Tea and `github.com/charmbracelet/x/ansi` move as one: each Bubble Tea release requires an `ansi` version.
- `go test` drives the UI's model, not Bubble Tea's runtime. After a Bubble Tea move, run the UI once on a terminal: `DEPLOYKIT_DEV=../deploykit yarn deploy demo` in an app (it touches nothing).
- `go list -m -u all` also names modules that aren't in `tui/go.mod` (other modules' test dependencies: `x/exp/golden`, `go-udiff`, `bitset`, `go-humanize`, `golang.org/x/exp`). The build doesn't use them; there is nothing to move.
- `bash test/run.sh` deploys nothing, but on a machine with a Gradle under `~/.gradle/wrapper/dists` its Android preflight runs that Gradle's `--status` and `--stop` (the kit's daemon stop: idle daemons on the machine end, busy ones are spared). With `HOME` pointed at an empty folder it stays inside its scratch copy.

## Log

- 2026-11-27: routine (bubbles 2.2.2, `x/ansi` 0.11.10, current `ultraviolet` and `uniseg`); the committed build `tui/deploytui` (Go 1.27.3) removed; Bubble Tea 2.2.0 with `x/ansi` 0.12.0; README's snippets (the pin at v0.0.6, `webfactory/ssh-agent` v0.10.0).
- 2026-12-20: routine; Bubble Tea 2.4.1 with `x/ansi` 0.12.1, `x/sys` 0.51.0, `go-runewidth` 0.0.33, current `ultraviolet`; Go 1.27.5.
- 2026-12-24: routine; `x/ansi` 0.12.2, `bitset` 1.30.2, `go-colorful` 1.5.0, `go-runewidth` 0.0.34. Bubble Tea unchanged at 2.4.1. Test-only `x/exp`, `go-udiff` and `charm.land/cvt` (not in `tui/go.mod`) left alone.
