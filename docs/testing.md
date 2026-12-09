# Testing and Coverage

## Run the suite

```bash
make test
# or
bash tests/run.sh
```

The suite is offline: Gemini API calls are replayed from `tests/fixtures/gemini/`, and no API key or network access is required.

## Add a test

1. Create `tests/test_<feature>.sh` or extend the matching existing file.
2. Source `tests/helpers.sh` and call `load_libs()` when testing functions directly.
3. Use `assert_eq`, `assert_contains`, and `assert_not_contains`.
4. Keep temporary files under `TEST_TMP`; the shared helper removes them after the test file exits.
5. Never call real destructive commands or the real Gemini API.
6. Run `bash tests/run.sh` and `make lint` before opening a pull request.

## Coverage

```bash
bash tests/coverage.sh
```

The coverage script uses Bash `xtrace` and reports approximate source-line coverage for `bin/`, `lib/`, and `src/`. Blank lines and comment-only lines are excluded from candidate lines. This metric is not branch coverage and may not represent every runtime platform.

A dedicated tool such as `kcov` should be integrated before publishing coverage as a formal 100% guarantee.

## CI expectations

Pull requests and pushes run:

- the offline suite on supported Linux and macOS environments;
- ShellCheck for scripts and test files;
- coverage generation on Ubuntu;
- real `health` and `disk` report smoke checks where the environment permits them.

## Test environment

Tests set `LC_ALL=C` and `NO_COLOR=1` to keep assertions deterministic. The suite also skips or isolates environment-dependent behavior through fixtures and temporary directories.

## Test quality rules

- Test files run in isolated subprocesses with `LC_ALL=C`, `NO_COLOR=1`, and `set -Eeuo pipefail`.
- Temporary state is created only under `TEST_TMP` and cleaned after each test file.
- Fixture names and scenario state are deterministic; tests must not use random names or shared host state.
- API retry, timeout, malformed response, authentication, and blocked-response cases use files under `tests/fixtures/gemini/`.
- Linux and macOS output parsers are tested with stored fixtures on both CI platforms.
- New assertions include exit codes, regular expressions, file existence, missing files, and file modes.

## Running one test

```bash
bash tests/test_gemini.sh
bash tests/test_isolation.sh
```

A test file must not depend on environment variables or files left by another test file.

## Troubleshooting

- Run only one file while debugging: `bash tests/test_<feature>.sh`
- Reproduce CI locale/color differences by exporting `LC_ALL=C NO_COLOR=1`.
- Use `OSBUDDY_TEST_REAL_USERS=1` only in disposable containers for real user-management tests.
- If a test fails, treat application source changes as a separate teammate-owned task; testing changes should document the failure and add a deterministic regression test.

## Debugging one failure

Run `bash tests/test_<feature>.sh` for an isolated failure, export `LC_ALL=C NO_COLOR=1` for deterministic output, then rerun `bash tests/run.sh`. Report application regressions separately without changing implementation code in testing commits.

## Fixture guide

Gemini fixtures use `NN-HHH.json`, where `NN` is call order and `HHH` is the HTTP status. Each scenario folder contains one response for one API call. Keep fixtures deterministic and exclude real API keys or personal paths.

## Platform test matrix

Linux and macOS runs must pass the same parser assertions. macOS-only and Linux-only system commands should stay in smoke checks, while pure parsing uses fixture input. Bash 4.4 compatibility is required for every test file.

## Pull-request checklist

Before requesting review: add a fixture or test for each changed behavior, run all offline tests, run Bash syntax checks, and confirm no real API key or host-specific path is committed.
