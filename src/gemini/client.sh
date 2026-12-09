#!/usr/bin/env bash
# =====================================================================
# src/gemini/client.sh
#
# Purpose:
#   Gemini API client wrapper for OS-Buddy:
#     - Secure GEMINI_API_KEY loading (env or .env file, never hardcoded)
#     - Request payload construction with system prompt & tools schema
#     - HTTP transport via curl (API key passed via stdin, with retries)
#     - Clean JSON response parsing into structured tool calls or text
# =====================================================================

GEMINI_CLIENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

GEMINI_API_BASE="${GEMINI_API_BASE:-https://generativelanguage.googleapis.com/v1beta}"
GEMINI_MODEL="${GEMINI_MODEL:-gemini-2.5-flash}"
GEMINI_CURL="${GEMINI_CURL:-curl}"
GEMINI_RETRIES="${GEMINI_RETRIES:-4}"
GEMINI_RETRY_DELAY="${GEMINI_RETRY_DELAY:-2}"
GEMINI_TIMEOUT="${GEMINI_TIMEOUT:-120}"
GEMINI_TOOLS_SCHEMA="${GEMINI_TOOLS_SCHEMA:-$GEMINI_CLIENT_DIR/tools_schema.json}"

# Source prompt helpers if available alongside client.sh.
if [[ -f "$GEMINI_CLIENT_DIR/prompts.sh" ]]; then
  # shellcheck source=/dev/null
  source "$GEMINI_CLIENT_DIR/prompts.sh"
fi

# ---------------------------------------------------------------------
# _gemini_trim STRING
#   Removes leading and trailing ASCII whitespace.
# ---------------------------------------------------------------------
_gemini_trim() {
  local str="$1"
  str="${str#"${str%%[![:space:]]*}"}"
  str="${str%"${str##*[![:space:]]}"}"
  printf '%s' "$str"
}

# ---------------------------------------------------------------------
# _gemini_log_error MESSAGE
#   Prints a consistent error message to stderr.
# ---------------------------------------------------------------------
_gemini_log_error() {
  printf 'os-buddy [gemini]: error: %s\n' "$1" >&2
}

# ---------------------------------------------------------------------
# _gemini_log_warn MESSAGE
#   Prints a consistent warning message to stderr.
# ---------------------------------------------------------------------
_gemini_log_warn() {
  printf 'os-buddy [gemini]: warning: %s\n' "$1" >&2
}

# ---------------------------------------------------------------------
# gemini_check_dependencies
#   Verifies required CLI tools (jq, curl) are available.
# ---------------------------------------------------------------------
gemini_check_dependencies() {
  if ! command -v jq > /dev/null 2>&1; then
    _gemini_log_error "jq is required but not installed"
    return 1
  fi
  if ! command -v "$GEMINI_CURL" > /dev/null 2>&1; then
    _gemini_log_error "curl ($GEMINI_CURL) is required but not available"
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------
# _gemini_read_env_file ENV_FILE
#   Safely parses GEMINI_API_KEY (or GOOGLE_API_KEY) and GEMINI_MODEL
#   from ENV_FILE line by line without sourcing/executing the file.
#   Existing non-empty environment variables take precedence.
# ---------------------------------------------------------------------
_gemini_read_env_file() {
  local env_file="$1"
  local line key value perms

  [[ -f "$env_file" ]] || return 0

  # Warn if the .env file is readable by group or others.
  perms="$(stat -c '%a' "$env_file" 2> /dev/null || stat -f '%Lp' "$env_file" 2> /dev/null || true)"
  if [[ -n "$perms" && "$perms" != "600" && "$perms" != "400" ]]; then
    _gemini_log_warn "$env_file has permissions $perms; recommend chmod 600 $env_file"
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="$(_gemini_trim "$line")"
    [[ -z "$line" || "$line" == \#* ]] && continue

    if [[ "$line" != *=* ]]; then
      continue
    fi

    key="$(_gemini_trim "${line%%=*}")"
    key="${key#export }"
    key="$(_gemini_trim "$key")"
    value="$(_gemini_trim "${line#*=}")"

    # Strip matching outer single or double quotes.
    if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    fi

    case "$key" in
      GEMINI_API_KEY|GOOGLE_API_KEY)
        if [[ -z "${GEMINI_API_KEY:-}" && -n "$value" ]]; then
          export GEMINI_API_KEY="$value"
        fi
        ;;
      GEMINI_MODEL)
        if [[ -n "$value" ]]; then
          GEMINI_MODEL="$value"
        fi
        ;;
    esac
  done < "$env_file"
}

# ---------------------------------------------------------------------
# gemini_load_api_key [ENV_FILE]
#   Loads GEMINI_API_KEY from environment variables (including
#   GOOGLE_API_KEY fallback) or from a .env file.
#   Search order for .env if ENV_FILE is not explicitly given:
#     1. $PWD/.env
#     2. <repo_root>/.env (two levels up from src/gemini/)
#     3. $HOME/.config/os-buddy/.env
#   Fails gracefully with a clear error message if the key is missing.
# ---------------------------------------------------------------------
gemini_load_api_key() {
  local explicit_env="${1:-}"
  local repo_root

  if [[ -z "${GEMINI_API_KEY:-}" && -n "${GOOGLE_API_KEY:-}" ]]; then
    export GEMINI_API_KEY="$GOOGLE_API_KEY"
  fi

  if [[ -z "${GEMINI_API_KEY:-}" ]]; then
    if [[ -n "$explicit_env" ]]; then
      _gemini_read_env_file "$explicit_env"
    else
      repo_root="$(cd "$GEMINI_CLIENT_DIR/../.." 2> /dev/null && pwd || true)"
      for candidate in \
        "$PWD/.env" \
        "${repo_root:+$repo_root/.env}" \
        "${HOME:-}/.config/os-buddy/.env"; do
        if [[ -n "$candidate" && -f "$candidate" ]]; then
          _gemini_read_env_file "$candidate"
          [[ -n "${GEMINI_API_KEY:-}" ]] && break
        fi
      done
    fi
  fi

  if [[ -z "${GEMINI_API_KEY:-}" ]]; then
    _gemini_log_error "GEMINI_API_KEY is not set. Export GEMINI_API_KEY in your environment or add GEMINI_API_KEY=... to a .env file."
    return 1
  fi

  return 0
}

# ---------------------------------------------------------------------
# gemini_build_request HISTORY_FILE SYSTEM_FILE TOOLS_FILE OUTPUT_FILE
#   Builds a Gemini generateContent JSON request payload.
#     HISTORY_FILE  JSON array of conversation turns ([{role, parts}, ...])
#     SYSTEM_FILE   Plain-text system instruction file
#     TOOLS_FILE    JSON array of functionDeclarations
#     OUTPUT_FILE   Destination path for the JSON request body
# ---------------------------------------------------------------------
gemini_build_request() {
  local history_file="$1"
  local system_file="$2"
  local tools_file="$3"
  local output_file="$4"

  if [[ ! -f "$history_file" ]]; then
    _gemini_log_error "history file not found: $history_file"
    return 1
  fi
  if [[ ! -f "$system_file" ]]; then
    _gemini_log_error "system prompt file not found: $system_file"
    return 1
  fi
  if [[ ! -f "$tools_file" ]]; then
    _gemini_log_error "tools schema file not found: $tools_file"
    return 1
  fi

  jq -n \
    --slurpfile history "$history_file" \
    --rawfile system "$system_file" \
    --slurpfile tools "$tools_file" \
    '{
      systemInstruction: {
        parts: [ { text: $system } ]
      },
      contents: $history[0],
      tools: [
        { functionDeclarations: $tools[0] }
      ],
      generationConfig: {
        temperature: 0.2
      }
    }' > "$output_file"
}

# ---------------------------------------------------------------------
# gemini_send_request REQUEST_FILE RESPONSE_FILE
#   Sends REQUEST_FILE to the Gemini generateContent endpoint and saves
#   the raw JSON response to RESPONSE_FILE.
#   Retries transient failures (HTTP 429, 5xx, and 000 network errors)
#   using exponential backoff.
# ---------------------------------------------------------------------
gemini_send_request() {
  local request_file="$1"
  local response_file="$2"
  local url="${GEMINI_API_BASE%/}/models/${GEMINI_MODEL}:generateContent"
  local attempt=1
  local delay="$GEMINI_RETRY_DELAY"
  local http_code api_msg

  gemini_check_dependencies || return 1
  gemini_load_api_key || return 1

  if [[ ! -f "$request_file" ]]; then
    _gemini_log_error "request file not found: $request_file"
    return 1
  fi

  while true; do
    # Pass the API key via curl stdin config so it never appears in ps.
    http_code="$(
      printf 'header = "x-goog-api-key: %s"\n' "$GEMINI_API_KEY" |
        "$GEMINI_CURL" --silent --show-error --config - \
          --max-time "$GEMINI_TIMEOUT" \
          -X POST \
          -H 'Content-Type: application/json' \
          --data-binary @"$request_file" \
          -o "$response_file" \
          -w '%{http_code}' \
          "$url"
    )" || http_code="000"

    if [[ "$http_code" == "200" ]]; then
      return 0
    fi

    if [[ "$http_code" =~ ^(429|5[0-9][0-9]|000)$ ]] && (( attempt < GEMINI_RETRIES )); then
      _gemini_log_warn "Gemini API returned HTTP $http_code; retrying in ${delay}s (attempt $attempt/$GEMINI_RETRIES)"
      sleep "$delay"
      delay=$(( delay * 2 ))
      attempt=$(( attempt + 1 ))
      continue
    fi

    api_msg="$(jq -r '.error.message // empty' "$response_file" 2> /dev/null || true)"
    _gemini_log_error "Gemini API request failed (HTTP $http_code): ${api_msg:-no details}"
    return 1
  done
}

# ---------------------------------------------------------------------
# gemini_parse_response RESPONSE_FILE [OUTPUT_FILE]
#   Parses a raw Gemini generateContent JSON response into a clean,
#   normalized JSON object for the caller:
#
#   Tool call response:
#     {
#       "type": "tool_call",
#       "name": "run_command" | "read_file" | "edit_file" | "admin_task",
#       "args": { ... },
#       "tool_calls": [ { "name": ..., "args": ... }, ... ],
#       "model_content": { "role": "model", "parts": [ ... ] }
#     }
#
#   Final plain-text answer:
#     {
#       "type": "text",
#       "text": "...",
#       "model_content": { "role": "model", "parts": [ ... ] }
#     }
#
#   Error / blocked / empty response:
#     Returns non-zero and writes {"type":"error","error":"..."} to
#     OUTPUT_FILE (or stdout).
# ---------------------------------------------------------------------
gemini_parse_response() {
  local response_file="$1"
  local output_file="${2:-}"
  local parsed finish_reason

  if [[ ! -f "$response_file" ]]; then
    _gemini_log_error "response file not found: $response_file"
    return 1
  fi

  if ! jq -e '.' "$response_file" > /dev/null 2>&1; then
    _gemini_log_error "invalid JSON in response file: $response_file"
    return 1
  fi

  # Check for top-level API error object.
  if jq -e '.error != null' "$response_file" > /dev/null 2>&1; then
    parsed="$(jq '{type: "error", error: (.error.message // "unknown API error")}' "$response_file")"
    if [[ -n "$output_file" ]]; then
      printf '%s\n' "$parsed" > "$output_file"
    else
      printf '%s\n' "$parsed"
    fi
    return 1
  fi

  # Check that at least one candidate with content parts exists.
  if ! jq -e '.candidates[0].content.parts | length > 0' "$response_file" > /dev/null 2>&1; then
    finish_reason="$(jq -r '.candidates[0].finishReason // .promptFeedback.blockReason // "EMPTY"' "$response_file")"
    parsed="$(jq -n --arg reason "$finish_reason" '{type: "error", error: ("no candidate content returned (reason: " + $reason + ")")}')"
    if [[ -n "$output_file" ]]; then
      printf '%s\n' "$parsed" > "$output_file"
    else
      printf '%s\n' "$parsed"
    fi
    return 1
  fi

  parsed="$(
    jq '
      .candidates[0].content as $content
      | [ $content.parts[] | select(.functionCall != null) | {
          name: .functionCall.name,
          args: (.functionCall.args // {})
        } ] as $calls
      | if ($calls | length) > 0 then
          {
            type: "tool_call",
            name: $calls[0].name,
            args: $calls[0].args,
            tool_calls: $calls,
            model_content: $content
          }
        else
          {
            type: "text",
            text: ([ $content.parts[] | select(.text != null) | .text ] | join("\n")),
            model_content: $content
          }
        end
    ' "$response_file"
  )"

  if [[ -n "$output_file" ]]; then
    printf '%s\n' "$parsed" > "$output_file"
  else
    printf '%s\n' "$parsed"
  fi

  return 0
}

# ---------------------------------------------------------------------
# gemini_chat_step HISTORY_FILE [OUTPUT_FILE] [ENV_FILE]
#   Convenience wrapper that:
#     1. Loads GEMINI_API_KEY securely
#     2. Builds the system prompt and request JSON
#     3. Calls Gemini generateContent
#     4. Parses the response into a structured tool_call or text JSON
# ---------------------------------------------------------------------
gemini_chat_step() {
  local history_file="$1"
  local output_file="${2:-}"
  local env_file="${3:-}"
  local tmp_dir system_file request_file response_file rc=0

  gemini_check_dependencies || return 1
  gemini_load_api_key "$env_file" || return 1

  tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/os-buddy-gemini.XXXXXX")"
  system_file="$tmp_dir/system.txt"
  request_file="$tmp_dir/request.json"
  response_file="$tmp_dir/response.json"

  gemini_build_system_prompt "$system_file"
  if ! gemini_build_request "$history_file" "$system_file" "$GEMINI_TOOLS_SCHEMA" "$request_file"; then
    rm -rf "$tmp_dir"
    return 1
  fi

  if ! gemini_send_request "$request_file" "$response_file"; then
    rm -rf "$tmp_dir"
    return 1
  fi

  if ! gemini_parse_response "$response_file" "$output_file"; then
    rc=1
  fi

  rm -rf "$tmp_dir"
  return "$rc"
}
