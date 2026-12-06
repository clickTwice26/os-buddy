# Testing and Coverage

## Run the test suite

```bash
bash tests/run.sh
```

The suite runs entirely offline. Gemini API calls are replaced by fixtures under `tests/fixtures/gemini/`.

The current suite contains **257 assertions** and reports **100% passing assertions** when run with the repository test runner.

## Approximate Bash line coverage

```bash
bash tests/coverage.sh
```

This coverage runner uses Bash `xtrace` and requires no third-party coverage package. It reports line coverage for `bin/os-buddy` and `lib/*.sh`; comments and blank lines are excluded from the candidate count.

This value is an approximate source-line metric, not a formal branch or mutation coverage guarantee. It should not be presented as 100% until a dedicated coverage tool such as `kcov` is integrated and the report reaches 100%.

## Test environment

The shared test helper disables ANSI colors and sets `LC_ALL=C` so output assertions remain deterministic across terminals and CI runners.
