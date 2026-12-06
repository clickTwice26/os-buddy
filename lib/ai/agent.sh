# =====================================================================
# lib/ai/agent.sh
#
# Purpose:
#   The agent loop. For one goal it repeats these steps:
#
#     1. send the conversation history to Gemini
#     2. save Gemini's reply in the history, exactly as received
#     3. if the reply asks for no tools, print the answer: done
#     4. otherwise run each tool call, add all the results to the
#        history, and go back to step 1
#
#   The loop stops after OSBUDDY_MAX_STEPS rounds.
#
#   The history file is the agent's memory (its "internal state").
#   All working files live in a temporary folder, AGENT_DIR:
#     history.json   the conversation (JSON array of {role, parts})
#     system.txt     the system prompt
#     request.json   the last request sent to Gemini
#     response.json  the last reply from Gemini
#     calls.jsonl    the tool calls of the last reply, one per line
#     call.json, args.json, result.json   the tool call being run
# =====================================================================

AGENT_DIR=""          # temporary folder for this run, deleted on exit
AGENT_HISTORY=""      # path of history.json

# For stuck detection (see agent_check_stuck).
AGENT_LAST_CALL=""
AGENT_SAME_COUNT=0


# ---------------------------------------------------------------------
# agent_init
#   Creates the working folder, the empty history and the system prompt.
# ---------------------------------------------------------------------
agent_init() {
  AGENT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/os-buddy.XXXXXX")"
  AGENT_HISTORY="$AGENT_DIR/history.json"

  trap 'rm -rf "$AGENT_DIR"' EXIT                        # always clean up
  trap 'echo >&2; ui_warn "interrupted"; exit 130' INT   # Ctrl-C stops os-buddy

  agent_reset
  agent_build_system_prompt
}


# ---------------------------------------------------------------------
# agent_reset
#   Forgets the conversation (chat command /reset).
# ---------------------------------------------------------------------
agent_reset() {
  echo '[]' > "$AGENT_HISTORY"
}


# ---------------------------------------------------------------------
# agent_build_system_prompt
#   System prompt = share/system-prompt.txt + facts about this machine.
#   The facts are added because the model cannot see the machine until
#   it runs commands.
# ---------------------------------------------------------------------
agent_build_system_prompt() {
  {
    cat "$OSBUDDY_SHARE/system-prompt.txt"
    echo
    echo "Facts about this machine:"
    echo "- OS: $(uname -sr)"
    echo "- Shell for commands: bash $BASH_VERSION"
    echo "- Current directory: $PWD"
    echo "- User: $(id -un)"
    echo "- Date: $(date '+%Y-%m-%d %H:%M')"
    if ui_is_interactive; then
      echo "- A human is at the terminal (ask_user works)."
    else
      echo "- No human is present (ask_user fails; changes are denied unless --yes)."
    fi
  } > "$AGENT_DIR/system.txt"
}


# ---------------------------------------------------------------------
# agent_push ITEM_FILE
#   Appends one turn (a JSON object stored in ITEM_FILE) to the history.
# ---------------------------------------------------------------------
agent_push() {
  local item_file="$1"

  jq --slurpfile item "$item_file" '. + $item' "$AGENT_HISTORY" > "$AGENT_HISTORY.tmp"
  mv "$AGENT_HISTORY.tmp" "$AGENT_HISTORY"
}


# ---------------------------------------------------------------------
# agent_add_user_text TEXT
#   Adds a plain text message from the user to the history.
# ---------------------------------------------------------------------
agent_add_user_text() {
  jq -n --arg text "$1" '{role: "user", parts: [ {text: $text} ]}' > "$AGENT_DIR/item.json"
  agent_push "$AGENT_DIR/item.json"
}


# ---------------------------------------------------------------------
# agent_trim
#   Keeps the cost bounded. When the history is bigger than 300 KB, the
#   results of old tool calls (all but the last 6 turns) are replaced
#   by "[trimmed]". The call/result pairs themselves stay, because the
#   API needs a result for every call.
# ---------------------------------------------------------------------
agent_trim() {
  local size
  size=$(wc -c < "$AGENT_HISTORY")
  if (( size <= 300000 )); then
    return 0
  fi

  ui_debug "trimming history ($size bytes)"
  jq '(length - 6) as $keep_from
      | [ to_entries[]
          | if .key < $keep_from then
              .value | .parts |= map(
                if has("functionResponse")
                then .functionResponse.response = {result: "[trimmed]"}
                else . end)
            else .value end ]' "$AGENT_HISTORY" > "$AGENT_HISTORY.tmp"
  mv "$AGENT_HISTORY.tmp" "$AGENT_HISTORY"
}


# ---------------------------------------------------------------------
# agent_ask_model
#   Sends the history to Gemini. The reply is saved in response.json.
#   Returns 1 when there is no usable reply (the error is printed).
# ---------------------------------------------------------------------
agent_ask_model() {
  local request="$AGENT_DIR/request.json"
  local response="$AGENT_DIR/response.json"
  local reason

  if ! gemini_build_request "$AGENT_HISTORY" "$AGENT_DIR/system.txt" \
         "$OSBUDDY_SHARE/tools.json" "$request"; then
    ui_error "could not build the request"
    return 1
  fi
  gemini_call "$request" "$response" || return 1

  # A reply with no parts was blocked by Google's safety filters, or failed.
  if ! jq -e '.candidates[0].content.parts | length > 0' "$response" > /dev/null 2>&1; then
    reason="$(jq -r '.promptFeedback.blockReason // .candidates[0].finishReason // "empty response"' \
              "$response" 2> /dev/null)"
    ui_error "Gemini returned no answer (reason: ${reason:-unreadable response})"
    return 1
  fi
}


# ---------------------------------------------------------------------
# agent_print_answer
#   The model has finished: print its text to stdout, as it is.
#   ("Thought" parts are the model's hidden reasoning; they are skipped.)
# ---------------------------------------------------------------------
agent_print_answer() {
  local response="$AGENT_DIR/response.json"
  local finish_reason

  jq -r '[ .candidates[0].content.parts[]
           | select(.text and (.thought | not))
           | .text ] | join("")' "$response"

  finish_reason="$(jq -r '.candidates[0].finishReason // ""' "$response")"
  if [[ "$finish_reason" == MAX_TOKENS ]]; then
    ui_warn "the answer was cut off (MAX_TOKENS)"
  fi
}


# ---------------------------------------------------------------------
# agent_check_stuck
#   Stuck detection: when the same tool call (same name, same arguments)
#   is made 3 times in a row, a note is added to its result that tells
#   the model to change its approach.
# ---------------------------------------------------------------------
agent_check_stuck() {
  local call
  call="$(jq -c '[.name, .args]' "$AGENT_DIR/call.json")"

  if [[ "$call" == "$AGENT_LAST_CALL" ]]; then
    AGENT_SAME_COUNT=$(( AGENT_SAME_COUNT + 1 ))
  else
    AGENT_LAST_CALL="$call"
    AGENT_SAME_COUNT=1
  fi

  if (( AGENT_SAME_COUNT >= 3 )); then
    ui_warn "same call repeated $AGENT_SAME_COUNT times, telling the model to change approach"
    jq '. + {note: "You made this exact call 3 times in a row. Try a different approach or stop."}' \
      "$AGENT_DIR/result.json" > "$AGENT_DIR/result.tmp"
    mv "$AGENT_DIR/result.tmp" "$AGENT_DIR/result.json"
  fi
}


# ---------------------------------------------------------------------
# agent_run_tools COUNT
#   Runs every tool call of the last reply (there are COUNT of them, one
#   per line in calls.jsonl), in order. All the results are sent back
#   to the model together, as one "user" turn.
# ---------------------------------------------------------------------
agent_run_tools() {
  local count="$1"
  local d="$AGENT_DIR"
  local i name

  echo '[]' > "$d/parts.json"           # the results, as a JSON array

  for (( i = 1; i <= count; i++ )); do
    # Take line i of calls.jsonl: one call, {name, args, id}.
    sed -n "${i}p" "$d/calls.jsonl" > "$d/call.json"
    jq '.args // {}' "$d/call.json" > "$d/args.json"
    name="$(jq -r '.name' "$d/call.json")"
    ui_debug "tool call: $(jq -c . "$d/call.json")"

    tools_dispatch "$name" "$d/args.json" "$d/result.json"
    agent_check_stuck

    # Wrap the result as a "functionResponse" part. It repeats the
    # call's name, and its id when the call had one.
    jq --slurpfile call "$d/call.json" --slurpfile result "$d/result.json" '
        . + [ { functionResponse:
                  ( { name: $call[0].name, response: $result[0] }
                    + (if $call[0].id then { id: $call[0].id } else {} end) ) } ]' \
      "$d/parts.json" > "$d/parts.tmp"
    mv "$d/parts.tmp" "$d/parts.json"
  done

  jq -n --slurpfile parts "$d/parts.json" '{role: "user", parts: $parts[0]}' > "$d/item.json"
  agent_push "$d/item.json"
}


# ---------------------------------------------------------------------
# agent_run_goal GOAL
#   Works on one goal until it is done.
#   Returns: 0 done, 1 error, 3 step limit reached.
# ---------------------------------------------------------------------
agent_run_goal() {
  local goal="$1"
  local d="$AGENT_DIR"
  local step call_count

  AGENT_LAST_CALL=""
  AGENT_SAME_COUNT=0
  agent_add_user_text "$goal"

  for (( step = 1; step <= OSBUDDY_MAX_STEPS; step++ )); do
    ui_debug "step $step of $OSBUDDY_MAX_STEPS"
    agent_trim

    # 1. Ask Gemini.
    agent_ask_model || return 1

    # 2. Save the reply exactly as received. Gemini 3 and newer need
    #    their "thoughtSignature" fields sent back unchanged, so this
    #    object is never rebuilt.
    jq '.candidates[0].content | .role //= "model"' "$d/response.json" > "$d/item.json"
    agent_push "$d/item.json"

    # 3. List the tool calls, one per line. No calls means it is done.
    jq -c '.candidates[0].content.parts[] | select(.functionCall) | .functionCall' \
      "$d/response.json" > "$d/calls.jsonl"
    call_count="$(grep -c . "$d/calls.jsonl")"
    if (( call_count == 0 )); then
      agent_print_answer
      return 0
    fi

    # 4. Run the calls, send the results back, and go round again.
    agent_run_tools "$call_count"
  done

  ui_warn "step limit reached ($OSBUDDY_MAX_STEPS steps) before the goal was finished"
  return 3
}
