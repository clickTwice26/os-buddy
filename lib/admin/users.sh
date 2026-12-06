# =====================================================================
# lib/admin/users.sh
#
# Purpose:
#   "os-buddy users": user management.
#
# How each system stores and changes user accounts:
#   Linux:   accounts in /etc/passwd (read with getent);
#            changed with useradd, usermod and userdel
#   Alpine:  the smaller busybox tools adduser, deluser and passwd -l
#   macOS:   a directory service, read with dscl;
#            changed with sysadminctl and pwpolicy
#
# Every change needs administrator rights (sudo), shows the exact
# command and asks first. root, your own account and system accounts
# are protected.
# =====================================================================


# ---------------------------------------------------------------------
# users_usage
#   Prints the help text.
# ---------------------------------------------------------------------
users_usage() {
  cat <<'EOF'
Usage: os-buddy users [ACTION NAME] [--admin] [--yes] [--dry-run]

  (nothing)       people accounts, administrators, who is logged in
  add NAME        create an account with a home folder (--admin: make it an admin)
  lock NAME       block logins for the account (files are kept)
  unlock NAME     allow logins again
  delete NAME     remove the account; the home folder is KEPT

Changes need sudo. root, your own account and system accounts are protected.
Exit code: 0 done, 1 error or refused, 2 usage error.
EOF
}


# =====================================================================
# Reading user information
# =====================================================================

# ---------------------------------------------------------------------
# users_uid_min
#   Prints the smallest user id for real people. Accounts below it are
#   system accounts (for services such as the web server).
# ---------------------------------------------------------------------
users_uid_min() {
  if is_mac; then
    echo 500
  elif [[ -r /etc/login.defs ]]; then
    awk '$1 == "UID_MIN" { print $2; found = 1 } END { if (!found) print 1000 }' /etc/login.defs
  else
    echo 1000
  fi
}


# ---------------------------------------------------------------------
# users_all
#   Prints one line per account, tab-separated: name, uid, home, shell.
# ---------------------------------------------------------------------
users_all() {
  local name uid home shell

  if is_mac; then
    dscl . -list /Users UniqueID | while read -r name uid; do
      if [[ "$name" == _* ]]; then
        continue                     # names starting with "_" are services
      fi
      home="$(dscl . -read "/Users/$name" NFSHomeDirectory 2> /dev/null | awk '{ print $2 }')"
      shell="$(dscl . -read "/Users/$name" UserShell 2> /dev/null | awk '{ print $2 }')"
      printf '%s\t%s\t%s\t%s\n' "$name" "$uid" "$home" "$shell"
    done
  else
    # /etc/passwd fields: name:password:uid:gid:comment:home:shell
    { getent passwd 2> /dev/null || cat /etc/passwd; } |
      awk -F: -v OFS='\t' '{ print $1, $3, $6, $7 }'
  fi
}


# ---------------------------------------------------------------------
# users_people
#   Like users_all, but only accounts for people: root, plus every uid
#   from UID_MIN up. (65534 and above are "nobody" and similar.)
# ---------------------------------------------------------------------
users_people() {
  users_all | awk -F'\t' -v min="$(users_uid_min)" '$2 == 0 || ($2 >= min && $2 < 65534)'
}


# ---------------------------------------------------------------------
# users_admins
#   Prints the members of the administrator groups, one name per line.
# ---------------------------------------------------------------------
users_admins() {
  local group

  if is_mac; then
    # Output: "GroupMembership: root alice"  ->  one name per line
    dscl . -read /Groups/admin GroupMembership 2> /dev/null | tr ' ' '\n' | sed 1d
  else
    # /etc/group fields: name:password:gid:member1,member2,...
    for group in sudo wheel admin; do
      { getent group "$group" 2> /dev/null || grep "^$group:" /etc/group; } |
        cut -d: -f4 | tr ',' '\n'
    done
  fi | grep -v '^$' | sort -u
}


# ---------------------------------------------------------------------
# users_exists NAME
#   Returns 0 (true) when the account exists.
# ---------------------------------------------------------------------
users_exists() {
  id "$1" > /dev/null 2>&1
}


# ---------------------------------------------------------------------
# users_set_sudo
#   Commands that change users need root rights. Sets the array
#   USERS_SUDO to (sudo), or to nothing when we are root already.
#   (An empty array adds no word to a command line.)
# ---------------------------------------------------------------------
users_set_sudo() {
  if (( EUID == 0 )); then
    USERS_SUDO=()
  else
    USERS_SUDO=(sudo)
  fi
}


# ---------------------------------------------------------------------
# users_admin_group
#   Prints the administrator group of this system:
#   "sudo" (Debian, Ubuntu) or "wheel" (Fedora, Alpine).
# ---------------------------------------------------------------------
users_admin_group() {
  if getent group sudo > /dev/null 2>&1 || grep -q '^sudo:' /etc/group 2> /dev/null; then
    echo sudo
  else
    echo wheel
  fi
}


# ---------------------------------------------------------------------
# users_who_table
#   Prints who is logged in now: user, terminal, since, from.
# ---------------------------------------------------------------------
users_who_table() {
  local rows user terminal since from

  # A "who" line looks like:  alice  pts/0  2026-11-13 09:12 (10.0.0.5)
  rows="$(who 2> /dev/null | awk -v OFS='\t' '{
    from = "local"
    if (match($0, /\(.*\)/)) from = substr($0, RSTART + 1, RLENGTH - 2)
    since = $3 " " $4
    if ($5 !~ /^\(/ && $5 != "") since = since " " $5
    print $1, $2, since, from
  }')"

  if [[ -z "$rows" ]]; then
    report_message info "nobody is logged in on a terminal"
    return 0
  fi

  {
    printf 'User\tTerminal\tSince\tFrom\n'
    while IFS=$'\t' read -r user terminal since from; do
      # Some systems print a user id instead of the name.
      if [[ "$user" =~ ^[0-9]+$ ]]; then
        user="$(id -nu "$user" 2> /dev/null || echo "$user")"
      fi
      printf '%s\t%s\t%s\t%s\n' "$user" "$terminal" "$since" "$from"
    done <<< "$rows"
  } | report_table
}


# ---------------------------------------------------------------------
# users_overview
#   The "os-buddy users" report: accounts, admins, logins.
# ---------------------------------------------------------------------
users_overview() {
  local admins me name uid home shell status
  local rows=""

  admins="$(users_admins)"
  me="$(id -un)"

  report_title "Users"

  report_section "Accounts for people"
  while IFS=$'\t' read -r name uid home shell; do
    status="active"
    if [[ "$shell" == */nologin || "$shell" == */false ]]; then
      status="no login"
    fi
    if grep -qx "$name" <<< "$admins"; then
      status="$status, admin"
    fi
    if (( uid == 0 )); then
      status="superuser"
    fi
    if [[ "$name" == "$me" ]]; then
      name="$name (you)"
    fi
    rows+="$name"$'\t'"$uid"$'\t'"$home"$'\t'"${shell:--}"$'\t'"$status"$'\n'
  done < <(users_people)
  printf 'User\tUID\tHome\tShell\tStatus\n%s' "$rows" | report_table

  report_item "All accounts" "$(users_all | grep -c .) (including system accounts)"
  report_item "Administrators" "$(echo "$admins" | tr '\n' ' ')"

  report_section "Logged in now"
  users_who_table

  if command -v last > /dev/null 2>&1; then
    report_section "Recent logins"
    # Linux "last" takes -n 5, older systems take -5.
    { last -n 5 2> /dev/null || last -5 2> /dev/null; } |
      grep -v -e '^$' -e 'begins' | head -n 5 | sed 's/^/  /'
  fi
  return 0
}


# =====================================================================
# Changing user accounts
# =====================================================================

# ---------------------------------------------------------------------
# users_check NAME MODE
#   Refuses unsafe names and accounts that must not be touched.
#     MODE "new":      the account must not exist yet
#     MODE "existing": the account must exist and must not be protected
#   Returns: 0 = fine, 1 = refused, 2 = invalid name.
# ---------------------------------------------------------------------
users_check() {
  local name="$1"
  local mode="$2"
  local uid

  if [[ -z "$name" ]]; then
    ui_error "a user NAME is needed"
    return 2
  fi
  # Lowercase letters, digits, - and _ only, starting with a letter or
  # _, at most 32 characters. This also keeps shell characters out.
  if [[ ! "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    ui_error "invalid name '$name': use lowercase letters, digits, - or _ (max 32), starting with a letter"
    return 2
  fi

  if [[ "$mode" == new ]]; then
    if users_exists "$name"; then
      ui_error "user '$name' already exists"
      return 1
    fi
    return 0
  fi

  if ! users_exists "$name"; then
    ui_error "no user named '$name'"
    return 1
  fi
  uid="$(id -u "$name")"
  if (( uid == 0 )); then
    ui_error "refusing to change root"
    return 1
  fi
  if [[ "$name" == "$(id -un)" ]]; then
    ui_error "refusing to change your own account while you use it"
    return 1
  fi
  # Below UID_MIN are system accounts; 65534 and up are "nobody" and similar.
  if (( uid < $(users_uid_min) || uid >= 65534 )); then
    ui_error "refusing to change system account '$name' (uid $uid)"
    return 1
  fi
  return 0
}


# ---------------------------------------------------------------------
# users_add NAME ADMIN
#   Creates an account with a home folder. ADMIN is 1 to also make it
#   an administrator.
# ---------------------------------------------------------------------
users_add() {
  local name="$1"
  local admin="$2"
  local -a cmd_line

  users_check "$name" new || return $?
  users_set_sudo
  report_title "Add user $name"

  if is_mac; then
    cmd_line=("${USERS_SUDO[@]}" sysadminctl -addUser "$name" -fullName "$name" -password -)
    if [[ "$admin" == 1 ]]; then
      cmd_line+=(-admin)
    fi
    admin_exec "Create the account (you will type its password)" "${cmd_line[@]}" || return 1

  elif command -v useradd > /dev/null 2>&1; then
    admin_exec "Create the account with a home folder" \
      "${USERS_SUDO[@]}" useradd -m -s /bin/bash "$name" || return 1
    if [[ "$admin" == 1 ]]; then
      admin_exec "Make it an administrator" \
        "${USERS_SUDO[@]}" usermod -aG "$(users_admin_group)" "$name" || return 1
    fi

  else
    # Busybox (Alpine): -D means "no password yet".
    admin_exec "Create the account with a home folder" \
      "${USERS_SUDO[@]}" adduser -D -s /bin/sh "$name" || return 1
    if [[ "$admin" == 1 ]]; then
      admin_exec "Make it an administrator" \
        "${USERS_SUDO[@]}" addgroup "$name" "$(users_admin_group)" || return 1
    fi
  fi

  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    return 0
  fi
  report_message ok "user $name created"

  # On Linux the new account has no password yet. Offer to set one.
  if ! is_mac; then
    report_message info "the account has no password yet, so nobody can log in with one"
    if [[ "$ADMIN_YES" != 1 ]] && ui_is_interactive && ui_confirm "Set a password now?"; then
      "${USERS_SUDO[@]}" passwd "$name"
    else
      echo "  Set one later with: ${USERS_SUDO[*]} passwd $name"
    fi
  fi
}


# ---------------------------------------------------------------------
# users_busybox_passwd COMMAND...
#   Runs a busybox "passwd -l" or "passwd -u" command.
#   Busybox fails with "already locked" (or similar) when the account is
#   already in the wanted state. That is the state we want, so it
#   counts as success. (A new account has no password, so it starts
#   locked.)
# ---------------------------------------------------------------------
users_busybox_passwd() {
  local output exit_code

  output="$("$@" 2>&1)"
  exit_code=$?
  if [[ -n "$output" ]]; then
    echo "    $output"
  fi

  if (( exit_code != 0 )) &&
     [[ "$output" == *already* || "$output" == *unchanged* || "$output" == *"not locked"* ]]; then
    report_message info "no change needed: the account was already in that state"
    return 0
  fi
  return "$exit_code"
}


# ---------------------------------------------------------------------
# users_lock NAME ACTION
#   ACTION "lock" blocks logins, "unlock" allows them again.
#   The account and its files are kept.
# ---------------------------------------------------------------------
users_lock() {
  local name="$1"
  local action="$2"
  local description title is_busybox=false
  local -a cmd_line

  users_check "$name" existing || return $?
  users_set_sudo

  if [[ "$action" == lock ]]; then
    description="Block logins"
    title="Lock"
  else
    description="Allow logins"
    title="Unlock"
  fi
  report_title "$title user $name"

  # The same job has a different command on each system.
  if is_mac; then
    if [[ "$action" == lock ]]; then
      cmd_line=(pwpolicy -u "$name" disableuser)
    else
      cmd_line=(pwpolicy -u "$name" enableuser)
    fi
  elif command -v usermod > /dev/null 2>&1; then
    if [[ "$action" == lock ]]; then
      cmd_line=(usermod -L "$name")
    else
      cmd_line=(usermod -U "$name")
    fi
  else
    is_busybox=true
    if [[ "$action" == lock ]]; then
      cmd_line=(passwd -l "$name")
    else
      cmd_line=(passwd -u "$name")
    fi
  fi
  cmd_line=("${USERS_SUDO[@]}" "${cmd_line[@]}")

  if $is_busybox; then
    # Show and ask as usual, but run it through users_busybox_passwd.
    admin_should_run "$description" "${cmd_line[@]}"
    case $? in
      0) users_busybox_passwd "${cmd_line[@]}" || return 1 ;;
      2) return 0 ;;                 # dry run
      *) return 1 ;;                 # not approved
    esac
  else
    admin_exec "$description" "${cmd_line[@]}" || return 1
  fi

  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    return 0
  fi
  report_message ok "user $name ${action}ed"
  if [[ "$action" == lock ]]; then
    echo "  Note: SSH keys can still work; remove ~$name/.ssh/authorized_keys to block them too."
  fi
  return 0
}


# ---------------------------------------------------------------------
# users_delete NAME
#   Removes the account. The home folder is always kept.
# ---------------------------------------------------------------------
users_delete() {
  local name="$1"
  local home
  local -a cmd_line

  users_check "$name" existing || return $?
  users_set_sudo
  home="$(users_all | awk -F'\t' -v name="$name" '$1 == name { print $3 }')"

  report_title "Delete user $name"
  report_item "Home folder" "${home:--} (kept)"

  if who | awk '{ print $1 }' | grep -qx "$name"; then
    ui_error "$name is logged in right now; log them out first"
    return 1
  fi

  if is_mac; then
    cmd_line=(sysadminctl -deleteUser "$name" -keepHome)
  elif command -v userdel > /dev/null 2>&1; then
    cmd_line=(userdel "$name")        # without -r, the home folder stays
  else
    cmd_line=(deluser "$name")        # busybox: keeps the home folder too
  fi
  admin_exec "Delete the account, keep the home folder" "${USERS_SUDO[@]}" "${cmd_line[@]}" || return 1

  if [[ "$ADMIN_DRY_RUN" == 1 ]]; then
    return 0
  fi
  report_message ok "user $name deleted; files are still in ${home:-its home folder}"
}


# ---------------------------------------------------------------------
# admin_cmd_users [ACTION NAME] [--admin]
#   The "os-buddy users" command.
# ---------------------------------------------------------------------
admin_cmd_users() {
  local admin=0
  local argument
  local -a arguments=()

  # Take out the --admin flag; keep every other word.
  for argument in "$@"; do
    if [[ "$argument" == --admin ]]; then
      admin=1
    else
      arguments+=("$argument")
    fi
  done
  set -- "${arguments[@]}"

  case "${1:-}" in
    "")        users_overview ;;
    add)       users_add "${2:-}" "$admin" ;;
    lock)      users_lock "${2:-}" lock ;;
    unlock)    users_lock "${2:-}" unlock ;;
    delete)    users_delete "${2:-}" ;;
    -h|--help) users_usage ;;
    *)         admin_usage_error "unknown users action: $1" users_usage ;;
  esac
}
