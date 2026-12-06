# =====================================================================
# lib/core/report.sh
#
# Purpose:
#   Plain-text building blocks for the admin reports: titles, sections,
#   "label: value" lines, aligned tables and status messages.
#
# Rule:
#   A report is the answer the user asked for, so it is written to
#   stdout (unlike the messages in ui.sh, which go to stderr).
#
# Status levels and exit codes:
#   Every report keeps the worst level it has seen in REPORT_STATUS and
#   ends with:  return "$REPORT_STATUS"
#     0 (STATUS_OK)    everything is fine
#     4 (STATUS_WARN)  something needs attention soon
#     5 (STATUS_CRIT)  something needs attention now
# =====================================================================

STATUS_OK=0
STATUS_WARN=4
STATUS_CRIT=5
REPORT_STATUS=$STATUS_OK

# Percent thresholds for "warning" and "critical". The user may change
# them with the environment variables of the same name.
OSBUDDY_WARN_PCT="${OSBUDDY_WARN_PCT:-70}"
OSBUDDY_CRIT_PCT="${OSBUDDY_CRIT_PCT:-90}"


# ---------------------------------------------------------------------
# report_title TITLE
#   Prints the report title with the host name and the current time.
#
#   ============================================================
#   Disk usage  (myhost, 2026-12-04 10:30:00)
#   ============================================================
# ---------------------------------------------------------------------
report_title() {
  local line="============================================================"
  echo "$line"
  printf '%s  (%s, %s)\n' "$1" "$(uname -n)" "$(date '+%Y-%m-%d %H:%M:%S')"
  echo "$line"
}


# ---------------------------------------------------------------------
# report_section NAME
#   Prints a section heading, underlined with dashes.
# ---------------------------------------------------------------------
report_section() {
  local name="$1"
  local underline

  # One "-" for every character of the name.
  underline="$(printf '%*s' "${#name}" '' | tr ' ' '-')"
  printf '\n%s\n%s\n' "$name" "$underline"
}


# ---------------------------------------------------------------------
# report_item LABEL VALUE
#   Prints one "label: value" line, with the values lined up.
#   Example:  "  Uptime:           3 days"
# ---------------------------------------------------------------------
report_item() {
  printf '  %-17s %s\n' "$1:" "$2"
}


# ---------------------------------------------------------------------
# report_table
#   Reads tab-separated rows from stdin and prints them as a table with
#   aligned columns. The first row is the header.
#
#   Example:
#     printf 'Name\tSize\nroot\t40G\n' | report_table
#   prints (two spaces before and between the columns):
#     Name  Size
#     ----  ----
#     root  40G
# ---------------------------------------------------------------------
report_table() {
  awk -F'\t' '
    # Pass 1 (every input line): store each cell and remember the
    # widest cell of each column.
    {
      if (NF > columns) columns = NF
      for (c = 1; c <= NF; c++) {
        cell[NR, c] = $c
        if (length($c) > width[c]) width[c] = length($c)
      }
    }

    # Pass 2 (after the last line): print every row, each cell padded
    # to the width of its column. A dashed line goes under the header.
    END {
      for (r = 1; r <= NR; r++) {
        line = ""
        for (c = 1; c <= columns; c++) {
          line = line "  " sprintf("%-" width[c] "s", cell[r, c])
        }
        sub(/ +$/, "", line)
        print line

        if (r == 1) {
          line = ""
          for (c = 1; c <= columns; c++) {
            dashes = sprintf("%" width[c] "s", "")
            gsub(/ /, "-", dashes)
            line = line "  " dashes
          }
          print line
        }
      }
    }'
}


# ---------------------------------------------------------------------
# report_level PERCENT
#   Prints the level for a percentage: ok, warn or crit.
# ---------------------------------------------------------------------
report_level() {
  local percent="$1"

  if (( percent >= OSBUDDY_CRIT_PCT )); then
    echo crit
  elif (( percent >= OSBUDDY_WARN_PCT )); then
    echo warn
  else
    echo ok
  fi
}


# ---------------------------------------------------------------------
# report_level_word PERCENT
#   Prints the level as an upper-case word for a table: OK, WARN, CRIT.
# ---------------------------------------------------------------------
report_level_word() {
  local level
  level="$(report_level "$1")"
  echo "${level^^}"                  # ^^ turns the text into upper case
}


# ---------------------------------------------------------------------
# report_message LEVEL TEXT
#   Prints one status line. LEVEL is ok, warn, crit or info.
#   Example:  "[WARNING] / is 85% full"
# ---------------------------------------------------------------------
report_message() {
  local level="$1"
  local text="$2"
  local label

  case "$level" in
    ok)   label="OK" ;;
    warn) label="WARNING" ;;
    crit) label="CRITICAL" ;;
    *)    label="INFO" ;;
  esac
  printf '[%s] %s\n' "$label" "$text"
}


# ---------------------------------------------------------------------
# report_alert LEVEL TEXT
#   Prints a problem (LEVEL is warn or crit) and remembers the worst
#   level seen so far in REPORT_STATUS.
# ---------------------------------------------------------------------
report_alert() {
  local level="$1"
  local text="$2"

  report_message "$level" "$text"

  if [[ "$level" == crit ]]; then
    REPORT_STATUS=$STATUS_CRIT
  elif [[ "$level" == warn ]] && (( REPORT_STATUS < STATUS_WARN )); then
    REPORT_STATUS=$STATUS_WARN
  fi
}


# ---------------------------------------------------------------------
# report_verdict OK_TEXT WARN_TEXT CRIT_TEXT
#   Prints the last line of a report: one message that sums up
#   REPORT_STATUS, using the matching one of the three texts.
# ---------------------------------------------------------------------
report_verdict() {
  if (( REPORT_STATUS == STATUS_OK )); then
    report_message ok "$1"
  elif (( REPORT_STATUS == STATUS_WARN )); then
    report_message warn "$2"
  else
    report_message crit "$3"
  fi
}
