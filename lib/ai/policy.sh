# =====================================================================
# lib/ai/policy.sh
#
# Purpose:
#   The safety policy: the layer between the AI model and the operating
#   system. Every shell command the AI wants to run gets one decision:
#
#     block   never runs, not even with --yes
#     allow   runs at once (it is known to only read information)
#     ask     runs only after the human says "yes"
#
#   The policy "fails closed": anything not clearly safe is "ask".
#
# How policy_check_command decides:
#   1. Does the command match a dangerous pattern?         -> block
#   2. Does it mention a private file (keys, .env, ...)?   -> ask
#   3. Hide quoted text, so a "|" inside quotes is not
#      mistaken for a real pipe; drop harmless redirects.
#   4. Is anything risky left (>, <, $( ), backticks, &)?  -> ask
#   5. Split at | || && ; into simple commands. If every
#      one of them is on the read-only list                -> allow
#      otherwise                                           -> ask
# =====================================================================


# ---------------------------------------------------------------------
# Programs that only read information. A command line is allowed only
# if every part of it starts with one of these.
# ---------------------------------------------------------------------
POLICY_READ_ONLY="ls cat head tail wc grep df du ps uname whoami id date pwd uptime
free stat file which sort uniq cut echo find git
lsblk lscpu lsusb lspci lsmod blkid findmnt nproc getconf hostname w who groups
vmstat iostat mpstat ss netstat ip systemctl journalctl smartctl sysctl top
sw_vers vm_stat diskutil basename dirname realpath readlink tree printf tr column
dmesg lsof getent swapon"

# ---------------------------------------------------------------------
# Programs that never get "always allow": every use must be approved.
# ---------------------------------------------------------------------
POLICY_NEVER_ALWAYS="sudo su doas rm dd mkfs chmod chown kill pkill killall
shutdown reboot halt poweroff mv cp bash sh zsh eval exec"

# ---------------------------------------------------------------------
# Private files. Tool results are sent to Google, so reading these
# always asks first.
# ---------------------------------------------------------------------
POLICY_SENSITIVE_RE='(\.ssh|\.aws|\.gnupg|\.env([^[:alnum:]]|$)|/etc/shadow|id_rsa|id_ed25519|\.pem([^[:alnum:]]|$)|\.key([^[:alnum:]]|$)|os-buddy/config)'

# ---------------------------------------------------------------------
# Harmless redirects: throwing output away (>/dev/null, 2>/dev/null,
# &>/dev/null) or joining stderr into stdout (2>&1).
# ---------------------------------------------------------------------
POLICY_NULL_RE='^(.*)([[:space:]]|^)([12]?>|&>)[[:space:]]*/dev/null([[:space:]].*|$)'
POLICY_JOIN_RE='^(.*)([[:space:]]|^)2>&1([[:space:]].*|$)'

# ---------------------------------------------------------------------
# Patterns that are always blocked. Each is a regular expression that
# is searched for anywhere in the command.
# ---------------------------------------------------------------------
POLICY_BLOCK_RES=(
  # rm -r or -f on /, the home folder, or a system folder
  '(^|[;&|[:space:]])rm[[:space:]]+(-[[:alpha:]-]*[[:space:]]+)*(/|/\*|~|~/|\$HOME|/(etc|usr|bin|sbin|boot|lib|lib64|var|dev|proc|sys|root|home))/?([[:space:]]|$)'
  # format a disk
  '(^|[^[:alnum:]_])mkfs'
  # write raw data onto a device
  '(^|[^[:alnum:]_])dd[[:space:]].*of=/dev/'
  # redirect output onto a disk
  '>[[:space:]]*/dev/(sd|nvme|hd|vd|mmcblk)'
  # fork bomb  :(){ :|:& };:
  ':\(\)[[:space:]]*\{'
  # change owner or permissions of everything under /
  '(chmod|chown)[[:space:]]+-[[:alpha:]]*R.*[[:space:]]/([[:space:]]|$)'
)


# ---------------------------------------------------------------------
# policy_in_list WORD LIST
#   Returns 0 (true) when WORD is in LIST (words separated by spaces or
#   newlines). Example: policy_in_list ls "$POLICY_READ_ONLY"
# ---------------------------------------------------------------------
policy_in_list() {
  local word="$1"
  local list=" ${2//$'\n'/ } "       # newlines -> spaces, spaces at both ends
  [[ "$list" == *" $word "* ]]
}


# ---------------------------------------------------------------------
# policy_is_sensitive TEXT
#   Returns 0 (true) when TEXT mentions a private file.
# ---------------------------------------------------------------------
policy_is_sensitive() {
  [[ "$1" =~ $POLICY_SENSITIVE_RE ]]
}


# ---------------------------------------------------------------------
# policy_mask_quotes COMMAND
#   Replaces every quoted string with the letter Q, so that a "|" or
#   ";" inside quotes is not mistaken for a real one:
#       grep -E 'a|b' file   ->   grep -E Q file
#
#   The text is read from left to right, as the shell reads it.
#   A double-quoted string that contains $ or ` can run code, so it is
#   kept as it is (the later checks for $( and ` will then ask).
# ---------------------------------------------------------------------
policy_mask_quotes() {
  local text="$1"
  local result=""
  local quote=""          # the open quote character, or "" outside quotes
  local quoted=""         # the quoted string read so far
  local char i

  for (( i = 0; i < ${#text}; i++ )); do
    char="${text:i:1}"

    if [[ -z "$quote" ]]; then
      # Outside quotes: a quote character starts a quoted string.
      if [[ "$char" == "'" || "$char" == '"' ]]; then
        quote="$char"
        quoted="$char"
      else
        result+="$char"
      fi
    else
      # Inside quotes: collect characters until the closing quote.
      quoted+="$char"
      if [[ "$char" == "$quote" ]]; then
        if [[ "$quote" == '"' && ( "$quoted" == *'$'* || "$quoted" == *'`'* ) ]]; then
          result+="$quoted"              # may run code: keep it visible
        else
          result+="Q"
        fi
        quote=""
        quoted=""
      fi
    fi
  done

  # A quote that was never closed: keep its text as it is.
  if [[ -n "$quote" ]]; then
    result+="$quoted"
  fi
  printf '%s' "$result"
}


# ---------------------------------------------------------------------
# policy_strip_harmless COMMAND
#   Removes redirects that cannot change anything:
#   2>/dev/null, >/dev/null, &>/dev/null and 2>&1.
# ---------------------------------------------------------------------
policy_strip_harmless() {
  local text="$1"

  while [[ "$text" =~ $POLICY_NULL_RE ]]; do
    text="${BASH_REMATCH[1]} ${BASH_REMATCH[4]}"
  done
  while [[ "$text" =~ $POLICY_JOIN_RE ]]; do
    text="${BASH_REMATCH[1]} ${BASH_REMATCH[3]}"
  done
  printf '%s' "$text"
}


# ---------------------------------------------------------------------
# policy_segment_read_only SIMPLE_COMMAND
#   Returns 0 (true) when one simple command (no pipes, no chains) only
#   reads information.
#
#   Its first word must be on the read-only list. Some of those programs
#   also have options that write or act (find -delete, sort -o, ...);
#   those options make the command not read-only.
# ---------------------------------------------------------------------
policy_segment_read_only() {
  local program rest
  read -r program rest <<< "$1"      # the first word, then the rest

  if [[ -z "$program" ]]; then
    return 1
  fi
  if ! policy_in_list "$program" "$POLICY_READ_ONLY"; then
    return 1
  fi

  # Spaces are added around $rest so that an option is matched as a
  # whole word, also at the start or the end.
  case "$program" in
    find)
      [[ " $rest " =~ [[:space:]]-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)[[:space:]] ]] && return 1 ;;
    sort)
      [[ " $rest " =~ [[:space:]](-o|--output) ]] && return 1 ;;           # writes a file
    date)
      [[ " $rest " =~ [[:space:]](-s|--set) ]] && return 1 ;;              # sets the clock
    git)
      [[ "$rest" =~ ^(status|log|diff|show)([[:space:]]|$) ]] || return 1 ;;   # only these
    tree)
      [[ " $rest " =~ [[:space:]]-o[[:space:]] ]] && return 1 ;;           # writes a file
    swapon)
      [[ "$rest" =~ ^(--show|-s|--summary)([[:space:]=]|$) ]] || return 1 ;;   # only listing
    ss)
      [[ " $rest " =~ [[:space:]](-K|--kill)[[:space:]] ]] && return 1 ;;
    hostname)
      # Only "hostname" or read options; -F/-b/--file/--boot set the name.
      [[ -z "$rest" || ( "$rest" == -* && ! " $rest " =~ [[:space:]](-F|-b|--file|--boot)[[:space:]] ) ]] || return 1 ;;
    ip)
      [[ " $rest " =~ [[:space:]](add|del|delete|set|flush|change|replace|append)[[:space:]] ]] && return 1 ;;
    systemctl)
      [[ "$rest" =~ ^(status|list-units|list-unit-files|list-timers|is-active|is-enabled|is-failed|show|--failed)([[:space:]]|$) ]] || return 1 ;;
    journalctl)
      [[ " $rest " =~ [[:space:]](--vacuum|--rotate|--flush) ]] && return 1 ;;
    smartctl)
      [[ " $rest " =~ [[:space:]](-t|--test|-s|--smart|-o|--offlineauto|-S|--saveauto|-X|--abort) ]] && return 1 ;;
    sysctl)
      [[ " $rest " =~ [[:space:]](-w|--write|-p|--load) || "$rest" == *=* ]] && return 1 ;;
    top)
      [[ " $rest " =~ [[:space:]](-b|-l)[[:space:]0-9] ]] || return 1 ;;   # batch mode only
    diskutil)
      [[ "$rest" =~ ^(list|info|apfs[[:space:]]+list)([[:space:]]|$) ]] || return 1 ;;
    dmesg)
      [[ " $rest " =~ [[:space:]](-c|-C|--clear|--read-clear|-n|--console-level) ]] && return 1 ;;
  esac
  return 0
}


# ---------------------------------------------------------------------
# policy_check_command COMMAND
#   Classifies a shell command. Prints: block, allow or ask.
#   (The steps are explained at the top of this file.)
# ---------------------------------------------------------------------
policy_check_command() {
  local command_line="$1"
  local pattern text part
  local -a parts

  # Step 1: dangerous patterns.
  for pattern in "${POLICY_BLOCK_RES[@]}"; do
    if [[ "$command_line" =~ $pattern ]]; then
      echo block
      return
    fi
  done

  # Step 2: private files.
  if policy_is_sensitive "$command_line"; then
    echo ask
    return
  fi

  # Step 3: hide quoted text and harmless redirects.
  text="$(policy_mask_quotes "$command_line")"
  text="$(policy_strip_harmless "$text")"

  # Step 4: what is left may write files or hide a second command:
  # redirects (> <), command substitution ($( ) and backticks), newlines.
  if [[ "$text" == *[\>\<\`]* || "$text" == *'$('* || "$text" == *$'\n'* ]]; then
    echo ask
    return
  fi

  # Step 5: "a && b", "a || b", "a ; b" and "a | b" all join simple
  # commands, so we split them all the same way: at ";".
  text="${text//&&/;}"
  text="${text//||/;}"
  text="${text//|/;}"

  # A single "&" left over means "run in the background".
  if [[ "$text" == *'&'* ]]; then
    echo ask
    return
  fi

  IFS=';' read -r -a parts <<< "$text"
  if (( ${#parts[@]} == 0 )); then
    echo ask
    return
  fi
  for part in "${parts[@]}"; do
    if ! policy_segment_read_only "$part"; then
      echo ask
      return
    fi
  done
  echo allow
}


# ---------------------------------------------------------------------
# policy_program COMMAND
#   Prints the first program of a command, skipping sudo and its options.
#   Example: "sudo -n apt install x"  ->  "apt"
# ---------------------------------------------------------------------
policy_program() {
  local program rest
  read -r program rest <<< "$1"

  if [[ "$program" == sudo || "$program" == doas ]]; then
    while [[ "$rest" == -* ]]; do
      read -r _ rest <<< "$rest"      # skip one sudo option
    done
    read -r program rest <<< "$rest"
  fi
  printf '%s' "${program##*/}"        # "/usr/bin/apt" -> "apt"
}


# ---------------------------------------------------------------------
# policy_explain COMMAND
#   Prints, in plain English, why the policy made its decision.
#   It is shown to the human as the "risk" of an action.
# ---------------------------------------------------------------------
policy_explain() {
  local command_line="$1"
  local text

  case "$(policy_check_command "$command_line")" in
    block)
      echo "it matches a pattern that can destroy the system, so it never runs"
      ;;
    allow)
      echo "every part only reads information"
      ;;
    *)
      text="$(policy_strip_harmless "$(policy_mask_quotes "$command_line")")"
      if policy_is_sensitive "$command_line"; then
        echo "it touches a private file (keys, passwords or .env); its content would be sent to Gemini"
      elif [[ "$command_line" =~ (^|[;&|[:space:]])sudo[[:space:]] ]]; then
        echo "it runs as administrator (sudo)"
      elif [[ "$text" == *[\>\<]* ]]; then
        echo "it redirects output into a file, which can create or overwrite it"
      elif [[ "$text" == *'$('* || "$text" == *'`'* ]]; then
        echo "it runs a hidden command inside \$( ) or backticks"
      else
        echo "'$(policy_program "$command_line")' is not on the read-only list, so it may change something"
      fi
      ;;
  esac
}


# ---------------------------------------------------------------------
# policy_can_always COMMAND
#   Returns 0 (true) when "always allow this program for this chat" may
#   be offered. It is not offered for chained commands, nor for the
#   programs in POLICY_NEVER_ALWAYS (sudo, rm, kill, ...).
# ---------------------------------------------------------------------
policy_can_always() {
  local command_line="$1"
  local text program

  text="$(policy_mask_quotes "$command_line")"
  if [[ "$text" == *[\;\&\|\>\<\`]* || "$text" == *'$('* || "$text" == *$'\n'* ]]; then
    return 1
  fi

  read -r program _ <<< "$command_line"
  if policy_in_list "${program##*/}" "$POLICY_NEVER_ALWAYS"; then
    return 1
  fi
  return 0
}


# ---------------------------------------------------------------------
# policy_check_read PATH
#   Classifies reading a file: "ask" for private files, else "allow".
# ---------------------------------------------------------------------
policy_check_read() {
  if policy_is_sensitive "$1"; then
    echo ask
  else
    echo allow
  fi
}
