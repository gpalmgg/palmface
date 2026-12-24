# Test stubs

Stand-ins that keep the tests off the real machine. Tracked as small files with extensions;
`make_stubs` copies them to a temp dir at test time under the names the code calls.

| File | Installed as | What it does |
|---|---|---|
| `cmux.stub.py` | `cmux` | Accepts only the spellings in `../cmux-0.65.x-surface.tsv` (copied next to it as `cmux-surface.tsv`; matched by leading words). `--version` prints `cmux 0.65.2`; `list --json` (also spelled `workspace list --json`, as `cmuxcli.py` calls it), `identify` and `workspace-group list --json` (two invented groups, `Demo Group` and `Other Group`, for the picker) print valid JSON; `settings path` prints a `primary:` line naming `$STUB_CMUX_SETTINGS` when it is set (the shape `cmuxcli.py` reads); other known spellings exit 0 silently; anything else prints `stub: unknown cmux spelling: <argv>` and exits 64. Python 3.9, stdlib only. |
| `launchctl.stub.sh` | `launchctl` | `bootstrap` loads a plist's Label (else its file name), `bootout` unloads, `print` exits 0 when loaded else 113, `enable`, `kickstart` and the rest exit 0. The loaded labels live in `$STUB_LOG.launchctl`. |
| `claude.stub.sh` | `claude` | Records its full argv. With `-p` (the namer's call) it prints `$STUB_CLAUDE_REPLY`, or `stub-session-name` when that is unset. No network, never execs anything. |
| `deny-real.sb` | (profile) | `sandbox-exec` profile: everything allowed except executing the real cmux app, `/bin/launchctl`, `/usr/bin/osascript` and any `claude` outside the stub dir. |

No stub falls through to a real `cmux`, `launchctl`, `osascript` or `claude`.

## Stub log

Every call appends one line to `$STUB_LOG`: `tool<TAB>argv (space-joined)<TAB>cwd`.
`make_stubs` sets `STUB_LOG=<dir>/stub.log` when it is unset.

## Helpers (`tests/lib.sh`)

- `make_stubs <dir>`: copy the three stubs and the surface file into `<dir>`, mode 0755; sets `STUB_DIR` and, if unset, `STUB_LOG`.
- `clean_env [VAR=val ...] cmd...`: `env -i` with an allow-list: `HOME`, `PATH` (`$STUB_DIR` first when set, then `/usr/bin:/bin:/usr/sbin:/sbin`), `TMPDIR`, `LANG`, `TERM`, `STUB_LOG`. Nothing else (no `CMUX_*`, `TMUX`, `CLAUDECODE`, `AUTONOMOUS`, `CHAIN_*`, `PALMFACE_*`) unless passed as a leading `VAR=val`.
- `with_stubs <home> cmd...`: guard the home, make a stub dir if `STUB_DIR` is unset, run `cmd` in a subshell with cwd = `<home>` under `clean_env HOME=<home>`.
- `sealed_cmux <home> cmd...`: `with_stubs` wrapped in `sandbox-exec -f deny-real.sb -D HOME_REAL=<real home from dscl> -D STUB_DIR=<dir>`. A call to a real denied binary fails with `Operation not permitted` (python: `PermissionError`).
- `sealed_ready`: probes sandbox-exec once (a profile denying `/usr/bin/true` must make it fail) and prints one counted `  skip  ` line when it cannot run; `sealed_cmux` then falls back to `with_stubs`. Call it in the main shell before redirecting output so the line is seen.

SBPL exec denial applies to the resolved path, so the profile denies a final `/claude` path
component outside the stub dir and the common install dirs by location.

## Sandbox nesting

`sandbox-exec` works nested in the environment these were built in (it runs inside a
terminal multiplexer and a chain session); `tests/stubs.sh` proves it with canaries on every run.
