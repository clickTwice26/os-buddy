# =====================================================================
# lib/load.sh
#
# Purpose:
#   Loads every library file, in the right order. It is used by
#   bin/os-buddy and by the tests, so the list lives in one place.
#
# Folders:
#   core/   shared basics: messages, text helpers, settings, reports
#   admin/  the admin reports (disk, health, ...): no AI, no API key
#   ai/     the AI agent: safety policy, Gemini API, tools, agent loop
#
# A file may use functions from the files listed before it.
# =====================================================================

OSBUDDY_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

OSBUDDY_LIB_FILES=(
  core/ui
  core/text
  core/config
  core/report

  admin/common
  admin/disk
  admin/health
  admin/proc
  admin/backup
  admin/users
  admin/status

  ai/policy
  ai/gemini
  ai/tools
  ai/agent
)

for lib_file in "${OSBUDDY_LIB_FILES[@]}"; do
  # shellcheck source=/dev/null
  if ! source "$OSBUDDY_LIB/$lib_file.sh"; then
    echo "os-buddy: cannot load lib/$lib_file.sh" >&2
    exit 1
  fi
done
unset lib_file
