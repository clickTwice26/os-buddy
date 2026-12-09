#!/usr/bin/env bash
# tests/test_isolation.sh: test isolation and Linux/macOS fixture compatibility.
source "$(dirname "$0")/helpers.sh"
load_libs

# Temporary paths must be deterministic for assertions and must not affect the host.
probe="$TEST_TMP/isolation/probe.txt"
mkdir -p "$(dirname "$probe")"
printf 'isolated\n' > "$probe"
assert_file_exists "$probe" "test temporary file exists"

# Environment changes inside a subprocess must not leak into the parent test.
out="$(OSBUDDY_MODEL=isolated-model OSBUDDY_MAX_STEPS=7 bash -c 'printf "%s|%s" "$OSBUDDY_MODEL" "$OSBUDDY_MAX_STEPS"')"
assert_eq "isolated-model|7" "$out" "subprocess receives isolated environment"
assert_not_regex "${OSBUDDY_MODEL:-}" 'isolated-model' "isolated model does not leak to parent"
assert_eq 30 "${OSBUDDY_MAX_STEPS:-30}" "isolated max steps do not leak to parent"

# Test helper exit-code and regex assertions on a known command.
true
assert_rc 0 "$?" "exit-code assertion accepts success"
false || rc=$?
assert_rc 1 "${rc:-0}" "exit-code assertion accepts failure"

text='error: HTTP 429 retry later'
assert_regex "$text" '^error: HTTP [0-9]+ ' "regex assertion matches text"
assert_not_regex "$text" 'HTTP 500' "negative regex assertion rejects mismatch"

missing="$TEST_TMP/missing-file"
assert_file_missing "$missing" "missing file assertion passes for absent file"
printf 'mode check\n' > "$missing"
chmod 600 "$missing"
assert_file_exists "$missing" "file existence assertion passes for present file"
assert_file_mode 600 "$missing" "file mode assertion accepts 600"

# The same health parsers consume Linux and macOS fixtures on every CI platform.
linux_mem='MemTotal: 2000 kB
MemAvailable: 500 kB
SwapTotal: 400 kB
SwapFree: 100 kB'
assert_eq "2000 1500 400 300" "$(printf '%s\n' "$linux_mem" | parse_meminfo)" "Linux memory fixture parses cross-platform"

mac_vm='Mach Virtual Memory Statistics: (page size of 4096 bytes)
Pages active:    100.
Pages wired down:   25.
Pages occupied by compressor:   10.'
assert_eq "540" "$(printf '%s\n' "$mac_vm" | parse_vm_stat)" "macOS memory fixture parses cross-platform"

mac_swap='total = 1024.00M  used = 256.00M  free = 768.00M  (encrypted)'
assert_eq "1048576 262144" "$(printf '%s\n' "$mac_swap" | parse_swapusage)" "macOS swap fixture parses cross-platform"

assert_regex "$(stat -c '%a' "$TEST_TMP" 2>/dev/null || stat -f '%Lp' "$TEST_TMP")" '^7[0-7][0-7]$' "temporary directory is private"

finish
