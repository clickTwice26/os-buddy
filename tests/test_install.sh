#!/usr/bin/env bash
# tests/test_install.sh: installer creates private config and an executable symlink.
source "$(dirname "$0")/helpers.sh"

fake_home="$TEST_TMP/home"
mkdir -p "$fake_home"
out="$(HOME="$fake_home" PATH="$PATH" bash "$ROOT/install.sh" 2>&1)"
assert_contains "$out" "linked" "installer reports symlink"
assert_file_exists "$fake_home/.local/bin/os-buddy" "installer creates command link"
assert_file_exists "$fake_home/.config/os-buddy/config" "installer creates config file"
assert_file_mode 600 "$fake_home/.config/os-buddy/config" "installer config is private"
assert_eq "$ROOT/bin/os-buddy" "$(readlink "$fake_home/.local/bin/os-buddy")" "installer link targets project executable"

finish
