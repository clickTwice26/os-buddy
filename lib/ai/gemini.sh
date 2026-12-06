# =====================================================================
# lib/ai/gemini.sh
#
# Purpose:
#   One call to the Gemini "generateContent" REST API.
#
#   The request and the response are kept in files, so big JSON never
#   passes through command-line arguments (which have size limits and
#   quoting problems).
# =====================================================================

OSBUDDY_CURL="${OSBUDDY_CURL:-curl}"                 # the tests use a fake curl
OSBUDDY_RETRY_DELAY="${OSBUDDY_RETRY_DELAY:-2}"      # first wait in seconds
OSBUDDY_RETRIES="${OSBUDDY_RETRIES:-4}"              # attempts in total


# ---------------------------------------------------------------------
# gemini_build_request HISTORY_FILE SYSTEM_FILE TOOLS_FILE OUTPUT_FILE
#   Writes the request body to OUTPUT_FILE.
#     HISTORY_FILE  the conversation so far (JSON array)
#     SYSTEM_FILE   the system prompt (plain text)
#     TOOLS_FILE    the tool declarations (JSON array)
# ---------------------------------------------------------------------
gemini_build_request() {
  local history_file="$1"
  local system_file="$2"
  local tools_file="$3"
  local output_file="$4"

  jq -n \
    --slurpfile history "$history_file" \
    --rawfile system "$system_file" \
    --slurpfile tools "$tools_file" \
    '{
      systemInstruction: { parts: [ { text: $system } ] },
      contents: $history[0],
      tools: [ { functionDeclarations: $tools[0] } ]
    }' > "$output_file"
}


# ---------------------------------------------------------------------
# gemini_call REQUEST_FILE RESPONSE_FILE
#   Sends the request and saves the response.
#   Temporary problems are retried, waiting longer each time
#   (2 s, 4 s, 8 s: "exponential backoff"):
#     429  rate limit         5xx  server trouble      000  network error
#   Returns: 0 on success, 1 on failure (the error is already printed).
# ---------------------------------------------------------------------
gemini_call() {
  local request_file="$1"
  local response_file="$2"
  local url="$OSBUDDY_API_BASE/models/$OSBUDDY_MODEL:generateContent"
  local attempt=1
  local delay="$OSBUDDY_RETRY_DELAY"
  local http_code message

  while true; do
    # The API key is passed to curl on stdin ("--config -"), so it never
    # appears in the process list ("ps"), where other users could see it.
    http_code="$(printf 'header = "x-goog-api-key: %s"\n' "$GEMINI_API_KEY" |
      "$OSBUDDY_CURL" --silent --show-error --config - \
        --max-time 300 \
        -X POST -H 'Content-Type: application/json' \
        --data-binary @"$request_file" \
        -o "$response_file" -w '%{http_code}' \
        "$url")" || http_code="000"

    ui_debug "HTTP $http_code (attempt $attempt)"
    if [[ "$http_code" == 200 ]]; then
      return 0
    fi

    # A temporary problem: wait, then try again.
    if [[ "$http_code" =~ ^(429|5..|000)$ ]] && (( attempt < OSBUDDY_RETRIES )); then
      ui_warn "Gemini API returned $http_code, retrying in ${delay}s..."
      sleep "$delay"
      delay=$(( delay * 2 ))
      attempt=$(( attempt + 1 ))
      continue
    fi

    # Give up. Show the server's own error message if there is one.
    message="$(jq -r '.error.message // empty' "$response_file" 2> /dev/null)"
    ui_error "Gemini API error (HTTP $http_code): ${message:-no details}"
    return 1
  done
}
