#!/usr/bin/env bash
# tests/test_report.sh: plain report sections and status rendering.
source "$(dirname "$0")/helpers.sh"
load_libs

out="$(report_title 'Health')"
assert_contains "$out" "Health" "report_title includes title"

out="$(report_section 'Memory')"
assert_contains "$out" "Memory" "report_section includes heading"

OSBUDDY_WARN_PCT=70
OSBUDDY_CRIT_PCT=90
out="$(report_level 92)"
assert_eq "crit" "$out" "report_level maps critical threshold"

out="$(report_level_word 92)"
assert_eq "CRIT" "$out" "report_level_word labels critical"

out="$(printf 'Item\tValue\nDisk\t80\nMemory\t55' | report_table)"
assert_regex "$out" 'Disk.*80|Item.*Value' "report_table renders rows"

finish
