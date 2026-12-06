# =====================================================================
# lib/core/text.sh
#
# Purpose:
#   Small text and number helpers used by the other files.
#
# Each helper prints its result to stdout, so it is used like this:
#   name="$(trim "$name")"
# =====================================================================


# ---------------------------------------------------------------------
# trim TEXT
#   Prints TEXT without white space at the start and at the end.
#   Example: "  hello  "  ->  "hello"
# ---------------------------------------------------------------------
trim() {
  local text="$1"

  # Group 1 is everything from the first to the last non-space character.
  if [[ "$text" =~ ^[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
  # A text with only spaces does not match, so nothing is printed.
}


# ---------------------------------------------------------------------
# shorten TEXT MAX
#   Prints TEXT, cut to at most MAX characters. A cut text ends in "...".
#   Example: shorten "abcdefghij" 6  ->  "abc..."
# ---------------------------------------------------------------------
shorten() {
  local text="$1"
  local max="$2"

  if (( ${#text} > max )); then
    printf '%s...' "${text:0:max-3}"
  else
    printf '%s' "$text"
  fi
}


# ---------------------------------------------------------------------
# human_kb KILOBYTES
#   Prints a size in a short, human-readable form.
#   Example: 47980468  ->  "45.8G"
# ---------------------------------------------------------------------
human_kb() {
  awk -v size="$1" 'BEGIN {
    split("K M G T P", unit, " ")
    i = 1
    while (size >= 1024 && i < 5) {
      size = size / 1024
      i++
    }
    if (i == 1) printf "%d%s", size, unit[i]
    else        printf "%.1f%s", size, unit[i]
  }'
}


# ---------------------------------------------------------------------
# human_age SECONDS
#   Prints a time span in a short form.
#   Examples: 93784 -> "1d 2h",  3700 -> "1h 1m",  59 -> "59s"
# ---------------------------------------------------------------------
human_age() {
  local seconds="${1:-0}"
  local days=$(( seconds / 86400 ))
  local hours=$(( seconds % 86400 / 3600 ))
  local minutes=$(( seconds % 3600 / 60 ))

  if   (( seconds >= 86400 )); then printf '%dd %dh' "$days" "$hours"
  elif (( seconds >= 3600 ));  then printf '%dh %dm' "$hours" "$minutes"
  elif (( seconds >= 60 ));    then printf '%dm' "$minutes"
  else                              printf '%ds' "$seconds"
  fi
}


# ---------------------------------------------------------------------
# is_mac
#   Returns 0 (true) on macOS. Linux and macOS keep many system facts
#   in different places, so some functions need to know which it is.
# ---------------------------------------------------------------------
is_mac() {
  [[ "$(uname -s)" == Darwin ]]
}
