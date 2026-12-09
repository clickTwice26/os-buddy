#!/usr/bin/env bash
# tests/test_tools_json.sh: tool declarations remain valid and complete.
source "$(dirname "$0")/helpers.sh"

assert_file_exists "$ROOT/share/tools.json" "tools.json exists"
assert_eq 0 "$(jq empty "$ROOT/share/tools.json" >/dev/null 2>&1; echo $?)" "tools.json is valid JSON"
count="$(jq 'length' "$ROOT/share/tools.json" 2>/dev/null || echo 0)"
assert_regex "$count" '^[0-9]+$' "tools declaration count is numeric"
assert_regex "$(jq -r '.[].name' "$ROOT/share/tools.json" 2>/dev/null)" 'run_command|read_file|write_file|edit_file|ask_user|system_report' "tools declarations include core tools"

finish
