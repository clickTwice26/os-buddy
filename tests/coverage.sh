#!/usr/bin/env bash
# tests/coverage.sh: approximate line coverage for Bash source files.
# Uses Bash xtrace (no extra package or network access required).

set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

export LC_ALL=C NO_COLOR=1
TRACE="$(mktemp "${TMPDIR:-/tmp}/os-buddy-coverage.XXXXXX")"
trap 'rm -f "$TRACE"' EXIT

bash tests/run.sh >/tmp/os-buddy-test-output 2>&1 || {
  cat /tmp/os-buddy-test-output
  rm -f /tmp/os-buddy-test-output
  exit 1
}
cat /tmp/os-buddy-test-output
rm -f /tmp/os-buddy-test-output

for test_file in tests/test_*.sh; do
  PS4='+${BASH_SOURCE}:${LINENO}: ' BASH_XTRACEFD=3 \
    bash -x "$test_file" 3>>"$TRACE" </dev/null >/dev/null 2>&1 || exit 1
done

printf '\nApproximate Bash line coverage:\n'
covered_total=0
candidate_total=0

while IFS= read -r source_file; do
  candidate_lines="$(awk '!/^[[:space:]]*$/ && !/^[[:space:]]*#/ { n++ } END { print n+0 }' "$source_file")"
  covered_lines="$(grep -E "^\+${source_file}:[0-9]+:" "$TRACE" | sed -E "s#^\+${source_file}:([0-9]+):.*#\\1#" | sort -n -u | while read -r line; do
    sed -n "${line}p" "$source_file" | awk '!/^[[:space:]]*$|^[[:space:]]*#/ { print }'
  done | wc -l)"

  if (( candidate_lines > 0 )); then
    percent=$(awk -v c="$covered_lines" -v t="$candidate_lines" 'BEGIN { printf "%.1f", (c/t)*100 }')
  else
    percent="100.0"
  fi

  printf '%-32s %5.1f%%  (%s/%s executable candidates)\n' \
    "${source_file#$ROOT/}" "$percent" "$covered_lines" "$candidate_lines"
  covered_total=$(( covered_total + covered_lines ))
  candidate_total=$(( candidate_total + candidate_lines ))
done < <(printf '%s\n' "$ROOT/bin/os-buddy" "$ROOT"/lib/*.sh)

total_percent=$(awk -v c="$covered_total" -v t="$candidate_total" 'BEGIN { printf "%.1f", t ? (c/t)*100 : 100 }')
printf '\nOverall candidate coverage: %s%% (%s/%s)\n' "$total_percent" "$covered_total" "$candidate_total"
