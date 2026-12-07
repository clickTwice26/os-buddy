# =====================================================================
# src/security/redact.sh
#
# Purpose:
#   Sensitive output redactor for OS-Buddy. Scrubs API keys, tokens,
#   private key blocks, credential URLs, and secret env assignments
#   before command output or audit records leave the local machine.
#
#   Portable across Linux and macOS (uses standard awk and sed -E;
#   avoids GNU-only sed -i).
#
# Usage:
#   source "src/security/redact.sh"
#   clean="$(redact_secrets "$raw_output")"
#   printf '%s\n' "$raw_output" | redact_secrets
#   redact_file "/tmp/tool_stdout"
# =====================================================================

[[ -n "${_OSBUDDY_SECURITY_REDACT_LOADED:-}" ]] && return 0
_OSBUDDY_SECURITY_REDACT_LOADED=1

# ---------------------------------------------------------------------
# _redact_stream
#   Reads text from stdin and prints redacted text to stdout.
#   1. Collapses multi-line PEM private key blocks into a single marker.
#   2. Scrubs inline API keys, tokens, URL passwords, and KEY=VALUE
#      credential assignments.
# ---------------------------------------------------------------------
_redact_stream() {
  awk '
    /-----BEGIN ([A-Z0-9 ]+ )?PRIVATE KEY-----/ {
      in_key = 1
      print "[REDACTED_PRIVATE_KEY_BLOCK]"
      next
    }
    in_key {
      if (/-----END ([A-Z0-9 ]+ )?PRIVATE KEY-----/) {
        in_key = 0
      }
      next
    }
    { print }
  ' | sed -E \
    -e 's/AIza[0-9A-Za-z_-]{16,}/[REDACTED_GOOGLE_KEY]/g' \
    -e 's/(gh[pousr]_[0-9A-Za-z_]{16,}|github_pat_[0-9A-Za-z_]{16,})/[REDACTED_GITHUB_TOKEN]/g' \
    -e 's/AKIA[0-9A-Z]{16}/[REDACTED_AWS_KEY]/g' \
    -e 's/xox[baprs]-[0-9A-Za-z-]{10,}/[REDACTED_SLACK_TOKEN]/g' \
    -e 's/sk-[0-9A-Za-z_-]{16,}/[REDACTED_API_KEY]/g' \
    -e 's/((Bearer|Basic)[[:space:]]+)[A-Za-z0-9._~+\/=-]{8,}/\1[REDACTED]/g' \
    -e 's#(https?://[^/:[:space:]]+:)[^@[:space:]]+(@)#\1[REDACTED]\2#g' \
    -e 's/([A-Za-z0-9_]*([Aa][Pp][Ii]_[Kk][Ee][Yy]|[Aa][Cc][Cc][Ee][Ss][Ss]_[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt](_[Kk][Ee][Yy])?|[Pp][Rr][Ii][Vv][Aa][Tt][Ee]_[Kk][Ee][Yy]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Tt][Oo][Kk][Ee][Nn])[A-Za-z0-9_]*=)"[^"]*"/\1"[REDACTED]"/g' \
    -e "s/([A-Za-z0-9_]*([Aa][Pp][Ii]_[Kk][Ee][Yy]|[Aa][Cc][Cc][Ee][Ss][Ss]_[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt](_[Kk][Ee][Yy])?|[Pp][Rr][Ii][Vv][Aa][Tt][Ee]_[Kk][Ee][Yy]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Tt][Oo][Kk][Ee][Nn])[A-Za-z0-9_]*=)'[^']*'/\1'[REDACTED]'/g" \
    -e 's/([A-Za-z0-9_]*([Aa][Pp][Ii]_[Kk][Ee][Yy]|[Aa][Cc][Cc][Ee][Ss][Ss]_[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt](_[Kk][Ee][Yy])?|[Pp][Rr][Ii][Vv][Aa][Tt][Ee]_[Kk][Ee][Yy]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Tt][Oo][Kk][Ee][Nn])[A-Za-z0-9_]*=)[^[:space:]"'\'']+/\1[REDACTED]/g'
}

# ---------------------------------------------------------------------
# redact_secrets [TEXT]
#   If TEXT is passed as an argument, prints the redacted text (without
#   adding an unwanted trailing newline when TEXT had none).
#   If called with no arguments, filters stdin to stdout.
# ---------------------------------------------------------------------
redact_secrets() {
  if (( $# > 0 )); then
    local input="$1"
    local redacted
    # Append a sentinel character so command substitution preserves trailing newlines.
    redacted="$(printf '%s\n' "$input" | _redact_stream; printf x)"
    redacted="${redacted%x}"
    printf '%s' "${redacted%$'\n'}"
  else
    _redact_stream
  fi
}

# ---------------------------------------------------------------------
# redact_has_secrets TEXT
#   Returns 0 if TEXT contains detectable secret material, 1 otherwise.
# ---------------------------------------------------------------------
redact_has_secrets() {
  local input="${1:-}"
  [[ -n "$input" ]] || return 1
  [[ "$(redact_secrets "$input")" != "$input" ]]
}

# ---------------------------------------------------------------------
# redact_file FILE
#   Redacts secrets in FILE in-place using a temporary file.
#   Refuses symlinks and non-regular files.
# ---------------------------------------------------------------------
redact_file() {
  local file="${1:-}"
  local tmp dir

  [[ -n "$file" && -f "$file" && ! -L "$file" && -r "$file" && -w "$file" ]] || return 1

  dir="$(dirname "$file")"
  tmp="$(mktemp "$dir/.redact.XXXXXX")" || return 1
  if _redact_stream < "$file" > "$tmp"; then
    mv "$tmp" "$file"
    return 0
  fi
  rm -f "$tmp"
  return 1
}
