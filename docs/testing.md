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

## Troubleshooting

- Run only one file while debugging: `bash tests/test_<feature>.sh`
- Reproduce CI locale/color differences by exporting `LC_ALL=C NO_COLOR=1`.
- Use `OSBUDDY_TEST_REAL_USERS=1` only in disposable containers for real user-management tests.
- If a test fails, treat application source changes as a separate teammate-owned task; testing changes should document the failure and add a deterministic regression test.
