# Changelog

All notable changes to this project are listed here.
Format: [Keep a Changelog](https://keepachangelog.com), versions: [Semantic Versioning](https://semver.org).

## [Unreleased]

### Added
- `os-buddy disk [PATH]`: disk monitoring report with use %, alert levels
  (exit code 4 warning, 5 critical) and the biggest items in a folder. Needs no API key.
- `os-buddy health`: uptime, CPU usage, load, memory, swap and the fullest disk
  and one verdict (exit code 4 warning, 5 critical). Works on Linux (/proc) and macOS
  (sysctl, vm_stat); macOS parsing is tested with sample output.
- `os-buddy proc`: process summary and top 10 by CPU and memory; `proc find WORD`;
  `proc kill PID [--force]` asks first and never stops PID 1 or os-buddy itself.
- `os-buddy backup`: `create` (tar.gz + SHA-256, keeps the newest N), `list`, `verify`
  (exit code 5 for a damaged backup), `restore` (only into a new or empty folder, never
  from a damaged backup), `schedule`/`unschedule` with cron.
- `os-buddy users`: people accounts, administrators, who is logged in, recent logins;
  `add NAME [--admin]`, `lock`, `unlock`, `delete` (home folder kept). Uses useradd/usermod
  (Linux), busybox tools (Alpine) or sysadminctl/pwpolicy (macOS). root, your own account
  and system accounts are refused.
- `os-buddy status`: one dashboard with health, top 5 processes, users and backups, and one
  verdict (warns when there are no backups or the newest is older than 7 days).
- AI tool `system_report` (status, health, disk, proc, users, backup): exact reports for the
  model, read-only, no approval. The system prompt points the model to it and to the safe
  admin commands for changes.
- Chat shortcuts: `/status`, `/health`, `/disk`, `/proc ...`, `/users`, `/backup ...` run the
  reports directly, without an AI call.
- Health alerts above 100% read as "N x what the cores can run".
- `--yes` and `--dry-run` work for every admin command; changes show the exact command first.
- `lib/core/report.sh`: plain-text report parts (titles, sections, aligned tables,
  `[OK]` / `[WARNING]` / `[CRITICAL]` lines).

### Changed
- Fewer approval prompts: read-only commands no longer ask, including `2>/dev/null`,
  `2>&1`, `&&`, `||`, `;` chains of read-only parts, `|` inside quotes, and more read-only
  programs (lsblk, lscpu, free, ss, ip, systemctl status, journalctl, smartctl -H, ...).
- Smarter prompt: `[y]es [n]o [a]lways (this program, this chat) [?] why`, with the
  model's reason. "Always" is never offered for sudo, rm, kill and similar.
- Tool calls are shown as one short line each, instead of the full command.
- Plain, readable code and output: every file and function has a header comment in the
  same format, clever one-liners are written out step by step, and the terminal output
  has no colours, box drawing, bars or Markdown rendering. The AI is asked to answer in
  plain text. Removed: `lib/core/viz.sh` (replaced by `report.sh`), `lib/ai/render.sh`,
  and the "approve several actions at once" prompt (each change is now asked on its own).

## [0.1.0] - 2026-11-12

### Added
- First minimal working version (MVP).
- Chat mode and one-shot mode (`os-buddy "goal"`).
- Agent loop with Gemini function calling: run_command, read_file, write_file, edit_file, ask_user.
- Safety policy: allow read-only commands, ask for changes, always block dangerous patterns.
- API retries with backoff, step limit, stuck detection, output cap, history trimming.
- API key kept out of `ps` output and out of commands the agent runs.
- Offline test suite with a fake Gemini API (`make test`).
