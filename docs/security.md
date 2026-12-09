# Security and Policy Architecture (`src/security/`)

OS-Buddy places a deterministic, fail-closed Bash security layer between the AI planner and the operating system. All modules under `src/security/` are designed to be sourced cleanly on Bash 4.4+ (Linux and macOS) without altering caller shell options.

## Components

| Module | Responsibility |
|---|---|
| `src/security/gate.sh` | Unified middleware (`security_run_tool`, `security_gate_tool`, `security_sanitize_tool_result`, `security_self_check`) loading the full security stack |
| `src/security/cli.sh` | Operator CLI and sourceable `security_cli` entrypoint (`check`, `self-check`, `audit`, `redact`) |
| `src/security/policy.sh` | Command/action classifier (`check_safety`, `policy_list_rules`) returning `ALLOW`, `ASK`, or `BLOCK` |
| `src/security/approval.sh` | Interactive `[y/N]` user prompt, session allowlist, and `authorize_action` execution gate |
| `src/security/audit.sh` | Owner-only (`0600`) UTC audit logger (`audit_log_event`, `audit_summary`, `audit_filter`, `audit_rotate`) with symlink & log-injection protection |
| `src/security/redact.sh` | Secret scrubber (`redact_secrets`, `redact_file`) for keys, tokens, and PEM blocks |

## Three-Tier Verdict Model (`check_safety`)

Every shell command or structured tool action (`run_command: ...`, `write_file: ...`, `edit_file: ...`, `read_file: ...`, `list_dir: ...`, `search_text: ...`) is classified fail-closed into one of three verdicts:

1. **`ALLOW`** — Read-only inspection commands (e.g., `ls`, `df`, `du`, `ps`, `cat`, `git status`/`log`/`diff`/`show`, `find` without mutators, `systemctl status`, `top -b`), including safe chains (`&&`, `||`, `;`, `|`) and harmless redirects (`>/dev/null`, `2>/dev/null`, `2>&1`). Runs immediately without prompting.
2. **`ASK`** — State-modifying, sensitive, or unrecognized actions (e.g., writing/editing files, `rm`, `kill`, `chmod`, `sudo`, redirects, command substitutions `$(...)`/backticks, subshells, unclosed or ANSI-C `$'...'` quotes, or references to `.ssh`, `.aws`, `.gnupg`, `.env`, private keys, `/etc/shadow`). Triggers an interactive `[y/N]` prompt on `stderr` (defaulting to **No** on Enter, EOF, or non-interactive terminals).
3. **`BLOCK`** — Destructive or critical-system-compromising actions. Always denied with exit code `2` and **never bypassable**, even with `OSBUDDY_YES=1`. Covers:
   - `rm` or `find -delete`/`-exec rm` targeting `/`, `/*`, `~`, `$HOME`, or top-level system directories
   - Filesystem formatting/wiping (`mkfs*`, `mke2fs`, `mkswap`, `wipefs`, `blkdiscard`)
   - Raw block/memory device writes (`dd ... of=/dev/...`, `> /dev/...`, `tee /dev/...`)
   - Fork bombs (`:(){ :|:& };:` and recursive background pipe functions)
   - Recursive `chmod`/`chown`/`chgrp` on `/` or system directories
   - Writes/mutations to critical system files (`/etc/passwd`, `/etc/shadow`, `/etc/group`, `/etc/gshadow`, `/etc/sudoers*`, `/etc/fstab`, `/etc/ld.so.preload`, `/etc/pam.d*`, `/boot/`)
   - Root account mutations (`passwd root`, `usermod`/`userdel`/`deluser`/`chage` targeting `root`, `chpasswd`)
   - `/proc/sysrq-trigger` writes, `curl`/`wget` piped to a shell, and `base64 -d | sh`/`bash`

## Bypass & Leakage Defenses

- **Obfuscation normalization (`_policy_deobfuscate`)**: Evaluates `BLOCK` rules against both raw commands and deobfuscated forms (stripping `''`/`""` and backslash-escaped letters like `r\m -rf /`).
- **Path-traversal & symlink resolution (`_policy_normalize_path`, `_policy_normalize_command_paths`, `_policy_resolve_real_path`)**: Resolves `/../`, `/./`, `//`, and filesystem symlinks on file targets (`write_file`, `edit_file`, `read_file`, `list_dir`, `search_text`), `run_command.cwd`, and shell command tokens so symlinks pointing to `/etc/passwd` or `~/.ssh` cannot bypass `BLOCK`/`ASK` rules.
- **Custom protected paths (`OSBUDDY_PROTECTED_PATHS`)**: Colon-separated directory/file paths whose modification via `write_file`/`edit_file` is always `BLOCK`ed.
- **Restricted "always allow" (`POLICY_NEVER_ALWAYS`)**: Session-wide `[a]` approval is blocked for chains/redirects, file writes/edits, privilege escalators (`sudo`, `doas`), destructive tools (`rm`, `dd`, `mkfs`), wrappers (`env`, `command`, `xargs`, `timeout`), interpreters (`python*`, `perl`, `ruby`, `node`, `awk`, `sed`), and network tools (`curl`, `wget`, `ssh`).
- **Audit log integrity**: `audit_sanitize` flattens newlines/tabs to block log injection, `redact_secrets` scrubs API keys/tokens/PEM blocks, and `_audit_prepare_file` enforces `0700`/`0600` permissions while refusing symlinks.
- **Tool middleware protections (`gate.sh`)**: Gates `list_dir` and `search_text` against sensitive paths, escalates `run_command` to `ASK` when `cwd` points into a sensitive directory, shows redacted change previews before interactive `write_file`/`edit_file` prompts, and scrubs secrets from `stdout`, `stderr`, `content`, `report`, `matches`, and `entries` in tool output JSON.

## Integrating with `src/tools/`

`src/security/gate.sh` loads the full security stack and wraps any JSON tool dispatcher (such as `tools_dispatch` in `src/tools/dispatcher.sh`) with policy enforcement, `[y/N]` approval, audit logging, and output redaction:

```bash
source "src/security/gate.sh"
source "src/tools/dispatcher.sh"
security_run_tool tools_dispatch "$tool_name" "$args_json" "$out_json"
```

Alternatively, `src/tools/common.sh` delegates tool approval checks to `TOOLS_APPROVAL_HOOK`, which can be wired directly with:

```bash
source "src/security/approval.sh"
source "src/tools/common.sh"
security_register_tools_hook   # sets TOOLS_APPROVAL_HOOK="authorize_action"
```

Exit codes returned by `authorize_action`:
- `0`: Approved (`ALLOW`, valid session `always`, `OSBUDDY_YES=1`, or user answered `y`)
- `1`: Denied (user declined, or non-interactive terminal without `--yes`)
- `2`: Blocked by policy (hard denial; never overridden)

## Environment Variables

| Variable | Default | Purpose |
|---|---|---|
| `OSBUDDY_YES` | `0` | Set to `1` to auto-approve `ASK` actions (`BLOCK` stays blocked) |
| `SECURITY_NON_INTERACTIVE` / `OSBUDDY_NON_INTERACTIVE` | `0` | Set to `1` to force non-interactive denial for `ASK` |
| `SECURITY_ALLOW_PIPED_PROMPT` | `0` | Set to `1` in controlled tests reading `[y/N]` from piped stdin |
| `OSBUDDY_AUDIT_ENABLED` | `1` | Set to `0` to disable security audit logging |
| `OSBUDDY_AUDIT_LOG` | `${XDG_STATE_HOME:-$HOME/.local/state}/os-buddy/security-audit.log` | Audit log destination path |
| `OSBUDDY_AUDIT_MAX_BYTES` | `1048576` | Rotate audit log once it reaches this size in bytes (`0` disables auto-rotation) |
| `OSBUDDY_AUDIT_KEEP` | `3` | Number of rotated audit log backups (`.1` .. `.N`) to retain |
| `OSBUDDY_REDACT_OUTPUT` | `1` | Set to `0` to disable automatic secret redaction in `security_sanitize_tool_result` |
| `OSBUDDY_PROTECTED_PATHS` | `""` | Colon-separated list of extra file/directory paths whose writes are always `BLOCK`ed |
| `OSBUDDY_BLOCK_PATTERNS` | `""` | Newline-separated list of extra regex patterns that are always `BLOCK`ed |
| `OSBUDDY_SHOW_PREVIEW` | `1` | Set to `0` to suppress file content/diff previews before interactive `write_file`/`edit_file` prompts |

## Verification

Run the security test suite directly or as part of the repository runner:

```bash
bash tests/test_security.sh
bash tests/run.sh
```

Or inspect verdicts and audit summaries directly with the security CLI:

```bash
bash src/security/cli.sh check --json --explain "ls -la"
bash src/security/cli.sh self-check --json
bash src/security/cli.sh rules --json
bash src/security/cli.sh audit summary --json
bash src/security/cli.sh audit filter --verdict BLOCK --limit 10
```
