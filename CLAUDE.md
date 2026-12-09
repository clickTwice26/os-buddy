# CLAUDE.md

os-buddy is an agentic OS operator written in pure Bash: fixed admin reports (disk, health, proc, backup, users, status) plus a Gemini-driven agent that runs commands behind a safety policy. See README.md for user-facing behaviour and docs/ for design, security and testing notes.

## Commands

```bash
make test                          # = bash tests/run.sh; offline, runs every tests/test_*.sh
bash tests/test_policy.sh          # run one test file (they are plain Bash, no framework)
bash tests/coverage.sh             # pass status + approximate line coverage
make lint                          # ShellCheck (config in .shellcheckrc)
./bin/os-buddy status              # run from the checkout; no API key needed for reports
git config core.hooksPath .githooks   # enable the secret-scanning pre-commit hook (once per clone)
```

Exit codes: 0 ok, 1 error, 2 usage, 3 step limit; reports use 4 = warning, 5 = critical.

## Layout: two code trees (migration in progress)

- `bin/os-buddy` is the entry point. It sources `lib/load.sh`, which loads `lib/{core,admin,ai}/*.sh` in a fixed order (a file may use functions from files listed before it). **This is the code that actually runs.**
- `src/` is a newer, modular rewrite: `src/security/` (policy, approval, audit, redact, gate, cli), `src/tools/` (dispatcher, cmd/file tools), `src/admin/` (near-copy of `lib/admin/`), and untracked `src/gemini/`. `bin/os-buddy` does not load it yet; it is exercised only by `tests/test_security.sh`, `tests/test_tools.sh` and similar.
- When changing behaviour, check whether the same logic exists in both `lib/` and `src/` and keep them consistent, or ask which tree is the target.
- `share/system-prompt.txt` and `share/tools.json` are the agent's prompt and tool schema. The root-level `os-buddy` (one line) and `test.txt` are stray files, not part of the program.

## Conventions

- Bash 4.4+ (macOS needs `brew install bash`); also must work on Alpine/BusyBox and macOS, so avoid GNU-only flags without a fallback. Runtime deps: `curl`, `jq`.
- Scripts use `set -u` and `set -o pipefail`; do not add `set -e` to sourced library files.
- Every file starts with a boxed header comment (Purpose / Usage), and functions get a comment block above them. Keep that style. Two-space indent, LF endings (`.editorconfig`).
- The safety policy (`check_safety`: ALLOW / ASK / BLOCK) is the security boundary between the model and the system. Never loosen it to make a test pass, and keep dangerous-pattern blocks active even with `--yes`.
- Secrets: the API key comes from `GEMINI_API_KEY`, `.env`, or `~/.config/os-buddy/config`. Never commit these; the pre-commit hook rejects them. Audit and tool output must go through `redact_secrets`.

## Testing

- Tests are offline: `tests/fixtures/fake-curl.sh` replaces `curl` and replays `tests/fixtures/gemini/<scenario>/NN-<http-status>.json`. `tests/test_fixture_contract.sh` enforces that naming and JSON validity.
- Each test file does `source tests/helpers.sh` and uses `assert_eq`, `assert_contains`, `pass`, `fail`. New test files must be named `tests/test_*.sh` to be picked up by `run.sh`.
- Tests run with `LC_ALL=C`, `NO_COLOR=1`, and stdin from `/dev/null`, so nothing may block on a prompt.
- CI (`.github/workflows/test.yml`) runs tests on macOS and several Linux distros, plus ShellCheck and `bash -n` jobs. Note that the CI lint covers `src/`, but `make lint` (`SCRIPTS` in the Makefile) currently covers only `lib/`.
