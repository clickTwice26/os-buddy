#!/usr/bin/env bash
# tests/test_fixture_contract.sh: Gemini fixture naming and reusable JSON contracts.
source "$(dirname "$0")/helpers.sh"

for fixture in tests/fixtures/gemini/*/*.json; do
  [[ "$fixture" == *malformed-response* ]] && continue
  base="$(basename "$fixture")"
  assert_regex "$base" '^[0-9]{2}-[0-9]{3}(\.json)?$' "fixture name has order/status format: $base"
  assert_eq 0 "$(jq empty "$fixture" >/dev/null 2>&1; echo $?)" "fixture is valid JSON: $base"
done

assert_file_exists "tests/fixtures/fake-curl.sh" "fake curl fixture exists"
assert_regex "$(stat -c '%A' "tests/fixtures/fake-curl.sh" 2>/dev/null || stat -f '%Sp' "tests/fixtures/fake-curl.sh")" 'x' "fake curl has an executable bit"

finish
