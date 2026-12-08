#!/usr/bin/env bash
# src/tools/file_tools.sh: low-level file reading, writing, and exact-match
# editing tools for OS-Buddy.
#
# Portable across Linux and macOS.

if [[ -z "${_OSBUDDY_SRC_TOOLS_FILE_LOADED:-}" ]]; then
  _OSBUDDY_SRC_TOOLS_FILE_LOADED=1

  _TOOLS_FILE_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=src/tools/common.sh
  source "$_TOOLS_FILE_DIR/common.sh"

  # Return 0 if file looks like text (no NUL bytes in the first 8 KB), 1 if binary.
  _tools_is_text_file() {
    local path="$1" nuls
    [[ -s "$path" ]] || return 0
    nuls="$(head -c 8192 "$path" | LC_ALL=C tr -d '\001-\377' | wc -c | tr -d ' ')"
    (( ${nuls:-0} == 0 ))
  }

  # Copy permissions from existing $1 to $2 (GNU stat or BSD stat).
  _tools_copy_mode() {
    local src="$1" dst="$2" mode
    [[ -e "$src" ]] || return 0
    mode="$(stat -c '%a' "$src" 2>/dev/null || stat -f '%Lp' "$src" 2>/dev/null || true)"
    [[ "$mode" =~ ^[0-7]{3,4}$ ]] && chmod "$mode" "$dst" 2>/dev/null || true
  }

  # Unified diff preview between original file and proposed replacement file.
  tool_edit_diff() {
    local orig="$1" proposed="$2"
    diff -u "$orig" "$proposed" 2>/dev/null || true
  }

  # Direct low-level numbered line reader.
  #   $1 path   $2 offset (default 1)   $3 limit (default 400)   $4 output file
  tool_exec_read_file() {
    local path="$1" offset="${2:-1}" limit="${3:-400}" out_file="$4"
    awk -v s="$offset" -v e="$(( offset + limit - 1 ))" \
      'NR >= s && NR <= e { printf "%6d  %s\n", NR, $0 }' "$path" > "$out_file"
    tools_truncate_file "$out_file"
  }

  # JSON tool: read_file(path, offset, limit)
  tool_read_file() {
    local args="$1" out="$2" path offset limit tmp total end_line truncated=false raw_size
    tools_require_json "$args" "$out" || return 1

    path="$(jq -r '.path // ""' "$args")"
    offset="$(jq -r '.offset // 1' "$args")"
    limit="$(jq -r '.limit // 400' "$args")"

    [[ "$offset" =~ ^[0-9]+$ && "$limit" =~ ^[0-9]+$ ]] || {
      tools_error "offset and limit must be non-negative integers" "$out"
      return 1
    }
    (( offset >= 1 )) || { tools_error "offset must be >= 1" "$out"; return 1; }
    [[ -n "$path" ]] || { tools_error "path is empty" "$out"; return 1; }
    [[ -f "$path" ]] || { tools_error "not a file: $path" "$out"; return 1; }
    [[ -r "$path" ]] || { tools_error "permission denied: $path" "$out"; return 1; }
    _tools_is_text_file "$path" || { tools_error "cannot read binary file: $path" "$out"; return 1; }

    tmp="$(mktemp)"
    awk -v s="$offset" -v e="$(( offset + limit - 1 ))" \
      'NR >= s && NR <= e { printf "%6d  %s\n", NR, $0 }' "$path" > "$tmp"
    raw_size="$(wc -c < "$tmp" | tr -d ' ')"
    (( raw_size > TOOLS_OUTPUT_CAP )) && truncated=true
    tools_truncate_file "$tmp"

    total="$(wc -l < "$path" | tr -d ' ')"
    end_line=$(( offset + limit - 1 ))
    (( end_line > total )) && end_line="$total"
    (( total == 0 )) && end_line=0

    jq -n \
      --rawfile c "$tmp" \
      --argjson total "$total" \
      --argjson start "$offset" \
      --argjson end "$end_line" \
      --argjson trunc "$truncated" \
      '{content: $c, total_lines: $total, start_line: $start, end_line: $end, truncated: $trunc}' > "$out"
    rm -f "$tmp"
    return 0
  }

  # Direct low-level atomic file writer (creates parent directories if absent).
  #   $1 path   $2 content string
  tool_exec_write_file() {
    local path="$1" content="$2" parent tmp
    parent="$(dirname "$path")"
    [[ -d "$parent" ]] || mkdir -p "$parent" 2>/dev/null || return 1
    tmp="$(mktemp "$parent/.osb-write.XXXXXX")" || return 1
    _tools_copy_mode "$path" "$tmp"
    if printf '%s' "$content" > "$tmp" 2>/dev/null && mv "$tmp" "$path" 2>/dev/null; then
      return 0
    fi
    rm -f "$tmp"
    return 1
  }

  # JSON tool: write_file(path, content)
  #   $1 args JSON file   $2 out JSON file   $3 optional approved flag (0|1)
  tool_write_file() {
    local args="$1" out="$2" approved="${3:-0}" path parent tmp rc
    tools_require_json "$args" "$out" || return 1

    path="$(jq -r '.path // ""' "$args")"
    [[ -n "$path" ]] || { tools_error "path is empty" "$out"; return 1; }
    [[ ! -d "$path" ]] || { tools_error "path is a directory: $path" "$out"; return 1; }

    tools_check_approval "write_file: $path" "$approved"
    rc=$?
    if (( rc == 2 )); then
      tools_error "blocked by policy" "$out"
      return 2
    elif (( rc != 0 )); then
      tools_error "denied by the user" "$out"
      return 1
    fi

    parent="$(dirname "$path")"
    if [[ ! -d "$parent" ]]; then
      mkdir -p "$parent" 2>/dev/null || {
        tools_error "cannot write $path (cannot create parent directory)" "$out"
        return 1
      }
    fi

    tmp="$(mktemp "$parent/.osb-write.XXXXXX" 2>/dev/null || true)"
    if [[ -z "$tmp" ]]; then
      tools_error "cannot write $path (permission or missing folder)" "$out"
      return 1
    fi
    _tools_copy_mode "$path" "$tmp"
    if jq -j '.content // ""' "$args" > "$tmp" 2>/dev/null && mv "$tmp" "$path" 2>/dev/null; then
      jq -n --arg p "$path" '{ok: true, path: $p}' > "$out"
      return 0
    else
      rm -f "$tmp"
      tools_error "cannot write $path (permission or missing folder)" "$out"
      return 1
    fi
  }

  # JSON tool: edit_file(path, old_text, new_text)
  # Exact literal string replacement; requires old_text to appear exactly once.
  #   $1 args JSON file   $2 out JSON file   $3 optional approved flag (0|1)
  tool_edit_file() {
    local args="$1" out="$2" approved="${3:-0}" path count parent tmp rc
    tools_require_json "$args" "$out" || return 1

    path="$(jq -r '.path // ""' "$args")"
    [[ -n "$path" ]] || { tools_error "path is empty" "$out"; return 1; }
    [[ -f "$path" ]] || { tools_error "not a file: $path" "$out"; return 1; }
    [[ -r "$path" ]] || { tools_error "permission denied: $path" "$out"; return 1; }
    _tools_is_text_file "$path" || { tools_error "cannot edit binary file: $path" "$out"; return 1; }

    count="$(jq -Rs --slurpfile a "$args" '($a[0].old_text // "") as $o
      | if $o == "" then -1 else (split($o) | length - 1) end' "$path" 2>/dev/null || true)"
    if [[ -z "$count" ]]; then
      tools_error "cannot read $path as text" "$out"
      return 1
    fi
    if [[ "$count" == -1 ]]; then
      tools_error "old_text is empty" "$out"
      return 1
    fi
    if [[ "$count" == 0 ]]; then
      tools_error "old_text not found in $path" "$out"
      return 1
    fi
    if [[ "$count" != 1 ]]; then
      tools_error "old_text matches $count times; add more context to make it unique" "$out"
      return 1
    fi

    parent="$(dirname "$path")"
    tmp="$(mktemp "$parent/.osb-edit.XXXXXX" 2>/dev/null || true)"
    if [[ -z "$tmp" ]]; then
      tools_error "cannot create temp file in $parent" "$out"
      return 1
    fi
    _tools_copy_mode "$path" "$tmp"
    jq -Rsj --slurpfile a "$args" 'split($a[0].old_text) | join($a[0].new_text // "")' "$path" > "$tmp"

    tools_check_approval "edit_file: $path" "$approved"
    rc=$?
    if (( rc == 2 )); then
      rm -f "$tmp"
      tools_error "blocked by policy" "$out"
      return 2
    elif (( rc != 0 )); then
      rm -f "$tmp"
      tools_error "denied by the user" "$out"
      return 1
    fi

    if mv "$tmp" "$path" 2>/dev/null; then
      jq -n --arg p "$path" '{ok: true, path: $p}' > "$out"
      return 0
    else
      rm -f "$tmp"
      tools_error "cannot write $path" "$out"
      return 1
    fi
  }

  # Direct low-level directory lister.
  #   $1 path   $2 max_depth (default 2)   $3 output file
  tool_exec_list_dir() {
    local path="$1" depth="${2:-2}" out_file="$3"
    [[ "$depth" =~ ^[0-9]+$ ]] && (( depth >= 1 && depth <= 6 )) || depth=2
    find "$path" -maxdepth "$depth" \
      \( -name .git -o -name node_modules \) -prune -o \
      -print 2>/dev/null | sort | head -n 500 > "$out_file" || true
    tools_truncate_file "$out_file"
  }

  # JSON tool: list_dir(path, [max_depth])
  tool_list_dir() {
    local args="$1" out="$2" path depth tmp count
    tools_require_json "$args" "$out" || return 1

    path="$(jq -r '.path // "."' "$args")"
    depth="$(tools_json_int "$args" max_depth 2)"
    [[ -n "$path" ]] || path="."
    [[ -d "$path" ]] || { tools_error "not a directory: $path" "$out"; return 1; }
    [[ -r "$path" ]] || { tools_error "permission denied: $path" "$out"; return 1; }

    tmp="$(mktemp)"
    tools_register_tmp "$tmp"
    tool_exec_list_dir "$path" "$depth" "$tmp"
    count="$(wc -l < "$tmp" | tr -d ' ')"
    jq -n --rawfile e "$tmp" --argjson c "$count" '{entries: $e, count: $c}' > "$out"
    rm -f "$tmp"
    return 0
  }

  # Direct low-level literal text search (skips .git and binary files).
  #   $1 path   $2 pattern   $3 max_results (default 50)   $4 output file
  tool_exec_search_text() {
    local path="$1" pattern="$2" max_results="${3:-50}" out_file="$4"
    [[ "$max_results" =~ ^[0-9]+$ ]] && (( max_results >= 1 && max_results <= 500 )) || max_results=50
    grep -rnIF --exclude-dir=.git --exclude-dir=node_modules -- "$pattern" "$path" 2>/dev/null |
      head -n "$max_results" > "$out_file" || true
    tools_truncate_file "$out_file"
  }

  # JSON tool: search_text(path, pattern, [max_results])
  tool_search_text() {
    local args="$1" out="$2" path pattern max_res tmp count
    tools_require_json "$args" "$out" || return 1

    path="$(jq -r '.path // "."' "$args")"
    pattern="$(jq -r '.pattern // ""' "$args")"
    max_res="$(tools_json_int "$args" max_results 50)"
    [[ -n "$pattern" ]] || { tools_error "pattern is empty" "$out"; return 1; }
    [[ -e "$path" ]] || { tools_error "path not found: $path" "$out"; return 1; }

    tmp="$(mktemp)"
    tools_register_tmp "$tmp"
    tool_exec_search_text "$path" "$pattern" "$max_res" "$tmp"
    count="$(wc -l < "$tmp" | tr -d ' ')"
    jq -n --rawfile m "$tmp" --argjson c "$count" '{matches: $m, count: $c}' > "$out"
    rm -f "$tmp"
    return 0
  }
fi
