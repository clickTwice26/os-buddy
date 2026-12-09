#!/usr/bin/env bash
# tests/test_text.sh: deterministic text formatting helpers.
source "$(dirname "$0")/helpers.sh"
load_libs

assert_eq "hello world" "$(trim $'  hello world  \n')" "trim removes surrounding whitespace"
assert_eq "abc..." "$(shorten 'abcdefghi' 6)" "shorten preserves exact limit"
assert_eq "1.0G" "$(human_kb 1048576)" "human_kb formats gigabytes"
assert_eq "5m" "$(human_age 300)" "human_age formats minutes"
assert_regex "$(human_kb 0)" '^[0-9]' "human_kb handles zero"

finish
