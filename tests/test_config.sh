#!/usr/bin/env bash
# tests/test_config.sh: config precedence, quoting, aliases and permission checks.
source "$(dirname "$0")/helpers.sh"
load_libs

# Private config permissions are repaired automatically.
cfg="$TEST_TMP/config-private"
printf 'GEMINI_API_KEY=from-file\nOSBUDDY_MODEL="model-from-file"\nOSBUDDY_MAX_STEPS=12\nUNKNOWN_VALUE=ignored\n' > "$cfg"
chmod 644 "$cfg"
out=$(env -u GEMINI_API_KEY -u OSBUDDY_MODEL -u OSBUDDY_MAX_STEPS \
  OSBUDDY_CONFIG_FILE="$cfg" bash -c 'source "$1/lib/load.sh"; config_load; printf "%s|%s|%s|%s" "$GEMINI_API_KEY" "$OSBUDDY_MODEL" "$OSBUDDY_MAX_STEPS" "${UNKNOWN_VALUE:-}"' _ "$ROOT")
assert_eq "from-file|model-from-file|12|" "$out" "config reads quoted known values"
assert_eq 600 "$(stat -c '%a' "$cfg" 2>/dev/null || stat -f '%Lp' "$cfg")" "config file permissions become 600"

# Google key alias is accepted and environment values win.
alias_cfg="$TEST_TMP/google-config"
printf 'export GOOGLE_API_KEY=alias-key\nOSBUDDY_MODEL=\047model-from-file\047\n' > "$alias_cfg"
chmod 600 "$alias_cfg"
out="$(env -u GEMINI_API_KEY -u OSBUDDY_MODEL OSBUDDY_CONFIG_FILE="$alias_cfg" bash -c 'source "$1/lib/load.sh"; config_load; printf "%s|%s" "$GEMINI_API_KEY" "$OSBUDDY_MODEL"' _ "$ROOT")"
assert_eq "alias-key|model-from-file" "$out" "GOOGLE_API_KEY alias and export syntax work"

out="$(env GEMINI_API_KEY=environment-key OSBUDDY_MODEL=environment-model OSBUDDY_CONFIG_FILE="$alias_cfg" bash -c 'source "$1/lib/load.sh"; config_load; printf "%s|%s" "$GEMINI_API_KEY" "$OSBUDDY_MODEL"' _ "$ROOT")"
assert_eq "environment-key|environment-model" "$out" "environment overrides config file"

# Missing values receive documented defaults.
empty_cfg="$TEST_TMP/empty-config"
: > "$empty_cfg"
chmod 600 "$empty_cfg"
out="$(env -u GEMINI_API_KEY -u OSBUDDY_MODEL -u OSBUDDY_MAX_STEPS OSBUDDY_CONFIG_FILE="$empty_cfg" bash -c 'source "$1/lib/load.sh"; config_load; printf "%s|%s|%s" "$OSBUDDY_MODEL" "$OSBUDDY_MAX_STEPS" "$OSBUDDY_API_BASE"' _ "$ROOT")"
assert_eq "gemini-3.6-flash|30|https://generativelanguage.googleapis.com/v1beta" "$out" "missing config uses defaults"

# Argument validation fails safely.
GEMINI_API_KEY=x OSBUDDY_CONFIG_FILE=/nonexistent "$OSBUDDY" -n 0 "goal" > /dev/null 2>&1
assert_eq 2 "$?" "zero max steps is rejected"
GEMINI_API_KEY=x OSBUDDY_CONFIG_FILE=/nonexistent "$OSBUDDY" -m > /dev/null 2>&1
assert_eq 2 "$?" "missing model value is rejected"

finish
