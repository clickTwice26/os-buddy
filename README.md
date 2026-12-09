<div align="center">

# os-buddy

**Your computer's check-up and helper, right in the terminal.**
Plain-English reports about your system's health, plus an AI assistant that does tasks for you, and always asks before changing anything.

[![tests](https://github.com/clickTwice26/os-buddy/actions/workflows/test.yml/badge.svg)](https://github.com/clickTwice26/os-buddy/actions/workflows/test.yml)
![Version](https://img.shields.io/badge/version-0.1.0-blue)
![Platforms](https://img.shields.io/badge/platform-Linux%20%7C%20macOS-lightgrey)
![Built with](https://img.shields.io/badge/built%20with-pure%20Bash-4EAA25)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

[What is it?](#what-is-os-buddy) ·
[Install](#get-started-in-5-minutes) ·
[Reports](#part-1-system-reports) ·
[AI assistant](#part-2-the-ai-assistant) ·
[Safety](#how-os-buddy-keeps-you-safe) ·
[FAQ](#frequently-asked-questions)

</div>

<br>

<div align="center">
  <img src="docs/images/status.png" alt="os-buddy status: one dashboard showing health, busiest programs, users and backups" width="640">
  <br>
  <sub>One command, <code>os-buddy status</code>, gives a complete picture of your computer.</sub>
</div>

---

## What is os-buddy?

Running a computer well means answering questions like these:

- *Is my disk about to fill up?*
- *Why is my computer slow? What is using all the memory?*
- *Are my important files backed up, and can I trust those backups?*
- *Who has an account on this machine?*

Normally you would have to know a dozen different technical commands to find out. **os-buddy answers all of them with one simple command each**, in clear tables with a colour-coded verdict (`OK`, `WARNING`, `CRITICAL`).

It has two parts:

| | Part 1: System reports | Part 2: AI assistant |
|---|---|---|
| **What it is** | Ready-made reports and tools for everyday upkeep | You describe a task in plain English and the AI carries it out |
| **Example** | `os-buddy disk` | `os-buddy "find my 3 largest files"` |
| **Needs internet?** | No | Yes (talks to Google Gemini) |
| **Needs an API key?** | **No** | Yes, a free key from Google |
| **Can change things?** | Only after showing you the exact command and asking | Only after showing you the exact action and asking |

> **In one sentence:** os-buddy looks after your computer for you, explains what it finds in plain language, and never makes a change without your permission.

### Who is it for?

- **Everyday users** who want to know their computer is healthy without learning technical commands.
- **Students and learners** who want to see what is happening inside their machine.
- **Small-team admins** who want quick, repeatable checks they can also run automatically.

---

## Get started in 5 minutes

### What you need

| Requirement | Notes |
|---|---|
| **Linux or macOS** | On Windows, use [WSL](https://learn.microsoft.com/windows/wsl/install) (`wsl --install`). Git Bash and Cygwin are not supported. |
| **Bash 4.4 or newer** | Linux already has it. macOS ships an old version, so run `brew install bash`. |
| **`curl` and `jq`** | Small, common helper tools. Install with your package manager, for example `sudo apt install curl jq`. |
| **A Gemini API key** | *Only for the AI assistant.* Free from [Google AI Studio](https://aistudio.google.com/apikey). The reports work without it. |

### Step 1: Download

```bash
git clone https://github.com/clickTwice26/os-buddy.git
cd os-buddy
```

### Step 2: Try your first report

```bash
./bin/os-buddy status
```

That's it. No account, no key, no setup. You should see a dashboard like the one above.

### Step 3 (optional): Run it from anywhere

```bash
./install.sh
```

This adds an `os-buddy` command so you can type it in any folder, without `./bin/`. It needs no administrator rights and is safe to run again.

### Step 4 (optional): Turn on the AI assistant

```bash
echo 'GEMINI_API_KEY=paste-your-key-here' > .env
chmod 600 .env          # makes the file private to you
```

Then try it:

```bash
./bin/os-buddy "find the 3 largest files in this folder"
```

<details>
<summary><b>Where else can I store the key?</b></summary>

os-buddy looks in these places, in this order, and uses the first one it finds:

1. The `GEMINI_API_KEY` environment variable
2. A `.env` file in the project folder (already excluded from git, so it can't be uploaded by accident)
3. `~/.config/os-buddy/config` (created for you by `./install.sh`, see [examples/config.example](examples/config.example))

Never share your key or commit it to a public place. The project even includes a safeguard that refuses commits containing keys (see [For developers](#for-developers)).
</details>

---

## Part 1: System reports

These are fixed, dependable tools. They **need no AI and no API key**. Each one is a single command.

> **How to read a report:** every report ends with a verdict.
> <br>🟢 `[OK]` everything is fine · 🟡 `[WARNING]` needs attention soon · 🔴 `[CRITICAL]` act now

### All commands at a glance

| I want to… | Type this | What I get |
|---|---|---|
| See **everything** at once | `os-buddy status` | Health, busiest programs, users, backups and one overall verdict |
| Check **system health** | `os-buddy health` | Uptime, processor, memory and disk, each with a status |
| Check **disk space** | `os-buddy disk` | Every drive with how full it is, plus what is taking up the most room |
| See **running programs** | `os-buddy proc` | What is using the most processor and memory |
| Find a program | `os-buddy proc find chrome` | Every running program matching the word |
| Stop a stuck program | `os-buddy proc kill 1234` | Shows it, asks you, then stops it |
| **Back up** a folder | `os-buddy backup create ~/Documents` | A compressed, checksum-protected copy |
| See my backups | `os-buddy backup list` | Every backup with its age and size |
| Check backups are healthy | `os-buddy backup verify` | Detects damaged backups |
| Restore a backup | `os-buddy backup restore FILE FOLDER` | Safely unpacks it into a new folder |
| Back up **automatically** | `os-buddy backup schedule ~/Documents daily 02:00` | Sets up a recurring backup |
| See **user accounts** | `os-buddy users` | Who has an account, who is an admin, who is logged in |
| Manage accounts | `os-buddy users add NAME` / `lock` / `unlock` / `delete` | Asks before changing anything |

Add `--dry-run` to any change to **preview what would happen without doing it**, or `--yes` to approve it automatically.

### The reports in detail

#### System health: `os-buddy health`

A quick medical check for your computer: how long it has been running, how hard the processor and memory are working, and how full the disk is.

<div align="center">
  <img src="docs/images/health.png" alt="Health report with CPU, memory, swap and disk status" width="620">
</div>

#### Disk space: `os-buddy disk`

Shows every drive, how full it is, and the biggest folders in any location you point it to, for example `os-buddy disk ~/Downloads`.

<div align="center">
  <img src="docs/images/disk.png" alt="Disk report with usage per drive and the biggest items" width="620">
</div>

#### Running programs: `os-buddy proc`

Counts programs by state, lists the top ten by processor and by memory, and warns about "zombie" programs (stuck leftovers). You can search by name or stop a program safely.

<div align="center">
  <img src="docs/images/proc.png" alt="Process report with top programs by CPU and memory" width="620">
</div>

#### Backups: `os-buddy backup`

Creates compressed backups with a **fingerprint (SHA-256 checksum)** so os-buddy can later prove a backup is not damaged. It keeps the newest 7 copies per folder and removes older ones automatically.

<div align="center">
  <img src="docs/images/backup-list.png" alt="Backup list showing archives, age, size and checksum" width="620">
</div>

#### User accounts: `os-buddy users`

Lists the people accounts on the machine, who the administrators are, who is logged in right now, and recent logins.

<div align="center">
  <img src="docs/images/users.png" alt="Users report with accounts, administrators and recent logins" width="620">
</div>

### Using the reports automatically

Reports finish with a status code, so other tools can react to them:

| Result | Code |
|---|---|
| All fine | `0` |
| Warning | `4` |
| Critical | `5` |

For example, to get a desktop notification when a disk gets too full:

```bash
os-buddy disk || notify-send "Disk is almost full"
```

Warnings start at **70 %** full and become critical at **90 %**. Change this with the settings `OSBUDDY_WARN_PCT` and `OSBUDDY_CRIT_PCT`.

---

## Part 2: The AI assistant

Tell os-buddy what you want in everyday language. It works out the steps, runs them, checks the results, and tells you what it did. It is powered by Google's Gemini model.

```bash
os-buddy "find the 3 largest files in this folder"      # one task, then it exits
os-buddy                                                # open a chat and keep talking
```

<div align="center">
  <img src="docs/images/ai-readonly.png" alt="The AI assistant finding the three largest files" width="640">
  <br>
  <sub>The AI explores with harmless look-only commands. It pauses to ask when something might change things.</sub>
</div>

### Chat commands

Inside the chat you can use short commands starting with `/`:

| Type | Effect |
|---|---|
| `/status` `/health` `/disk` `/users` `/backup` | Show the same reports as Part 1, right in the chat |
| `/proc find ssh` | Search running programs |
| `/reset` | Forget the conversation and start fresh |
| `/help` | Show help |
| `/exit` | Leave the chat |

The AI can also read those reports itself, so asking *"is my system okay?"* gets an answer based on real measurements.

### Options

| Option | Meaning |
|---|---|
| `-y`, `--yes` | Approve routine questions automatically. **Dangerous actions are still blocked.** |
| `-m`, `--model NAME` | Choose a different Gemini model (default: `gemini-3.6-flash`) |
| `-n`, `--max-steps N` | Stop after N steps (default 30) |
| `-v`, `--verbose` | Show extra detail for troubleshooting |
| `-h`, `--help` / `--version` | Show help / version |

---

## How os-buddy keeps you safe

Letting an AI run commands on your computer sounds risky, so os-buddy puts a **strict, fixed safety guard between the AI and your system**. The guard is ordinary code, not AI. The AI **cannot talk its way past it**.

Every action the AI proposes is sorted into one of three lanes:

| | Lane | What happens | Examples |
|---|---|---|---|
| 🟢 | **Allow** | Runs by itself because it only *looks* and changes nothing | `ls`, `df`, `systemctl status` |
| 🟡 | **Ask** | Stops and asks you first. You see the action, the AI's reason and the risk | deleting a file, installing software, writing a file |
| 🔴 | **Block** | **Never runs.** Not even with `--yes` | `rm -rf /`, formatting a disk, fork bombs, overwriting a drive |

<div align="center">
  <img src="docs/images/policy-verdicts.png" alt="Examples of commands and whether they are allowed, asked about, or blocked" width="720">
</div>

### What an approval looks like

When the AI wants to change something, it pauses and shows you exactly what and why:

<div align="center">
  <img src="docs/images/ai-approval.png" alt="Approval prompt showing the action, reason and risk with yes, no and always options" width="640">
</div>

You answer **`y`** (yes), **`n`** (no) or **`a`** (always allow this one program for the rest of this chat). Each change is asked about separately. Pressing Enter on its own, or Ctrl-D, counts as **no**.

### Built-in protections for the reports too

The ready-made tools have their own guard rails. They refuse dangerous requests outright:

<div align="center">
  <img src="docs/images/admin-safety.png" alt="os-buddy refusing to stop the system process and refusing to restore over existing files" width="640">
</div>

- It will **never stop the system's core process** or os-buddy itself.
- It **only restores backups into a new, empty folder**, so nothing is overwritten, and never from a damaged backup.
- Deleting a user account **keeps their files**. The root account and your own account are protected.
- Every change shows the **exact command** first. `--dry-run` previews it without doing anything.

### Good habits

- Read approval prompts before pressing `y`, especially for files you didn't create.
- Avoid `--yes` in folders you don't trust, because it removes the ask step for routine actions.
- Keep your API key private (`chmod 600`).

> Honest note: no safety system is perfect. The known weak spots are listed openly in [docs/limitations.md](docs/limitations.md).

---

## How it works (the big picture)

```mermaid
flowchart LR
    You(["You"]) -->|"a command or a request in English"| CLI["os-buddy"]

    CLI -->|"report commands<br/>(status, disk, health, ...)"| Reports["Ready-made reports<br/>no AI, no key"]
    Reports --> System[("Your computer")]

    CLI -->|"a task in plain English"| Agent["AI assistant"]
    Agent <-->|"asks what to do next"| Gemini["Google Gemini"]
    Agent -->|"proposes an action"| Guard{"Safety guard"}
    Guard -->|"safe, look-only"| System
    Guard -->|"changes something"| Ask["You approve?"]
    Ask -->|"yes"| System
    Ask -->|"no"| Agent
    Guard -->|"dangerous"| Blocked["Blocked, never runs"]
    System -->|"results"| Agent
    Agent -->|"explains in plain words"| You
```

**In plain words:** you ask, os-buddy either runs a ready-made report or asks the AI to plan. Every step the AI wants to take passes through the safety guard before touching your machine. The results flow back so the AI can decide the next step, and finally explain what happened.

Deeper diagrams (every decision, who-talks-to-whom, use cases) are in [docs/flowchart.md](docs/flowchart.md), [docs/sequence-diagram.md](docs/sequence-diagram.md) and [docs/use-case-diagram.md](docs/use-case-diagram.md).

---

## Frequently asked questions

<details>
<summary><b>Do I need to pay for anything?</b></summary>

os-buddy itself is free and open source (MIT license). The reports cost nothing and need no account. The AI assistant uses Google Gemini, and Google offers a free tier through [Google AI Studio](https://aistudio.google.com/apikey). Check Google's current terms for limits.
</details>

<details>
<summary><b>Does it send my files to Google?</b></summary>

The reports never leave your computer. The AI assistant sends your request and the output of the commands it runs (for example a file listing) to Gemini so it can decide the next step. Don't ask the AI to read files containing things you wouldn't want to share.
</details>

<details>
<summary><b>Can the AI delete my files by accident?</b></summary>

Deleting always requires your explicit approval, and catastrophic commands like wiping the whole system are blocked completely. See [How os-buddy keeps you safe](#how-os-buddy-keeps-you-safe).
</details>

<details>
<summary><b>Does it work on Windows?</b></summary>

Yes, through [WSL](https://learn.microsoft.com/windows/wsl/install) (Windows Subsystem for Linux). Run `wsl --install` once, then use os-buddy inside it. Native Windows tools such as Git Bash are not supported.
</details>

<details>
<summary><b>It says "Bash 4.4 or newer is required" on my Mac.</b></summary>

macOS includes a very old Bash. Install a current one with `brew install bash`, then run os-buddy again.
</details>

<details>
<summary><b>The AI says my API key is not set.</b></summary>

Create the `.env` file as described in [Step 4](#step-4-optional-turn-on-the-ai-assistant), or export `GEMINI_API_KEY` in your terminal. The reports in Part 1 keep working without a key.
</details>

<details>
<summary><b>Which computers has it been tested on?</b></summary>

Automatically on every change: macOS 15 (Apple chip and Intel) and Linux (Ubuntu 22.04 and 24.04, Debian 12, Fedora 41, Alpine 3.20, with Bash 4.4 and 5.2).
</details>

---

## For developers

Everything above is for users. This section is for people who want to look inside or contribute.

<details>
<summary><b>Quick commands</b></summary>

```bash
make test                         # offline test suite (or: bash tests/run.sh)
bash tests/test_policy.sh         # run a single test file
bash tests/coverage.sh            # pass status plus approximate line coverage
make lint                         # ShellCheck
git config core.hooksPath .githooks   # once per clone: refuse commits that contain secrets
```

The tests need no internet and no API key. A fake `curl` replays recorded Gemini responses.

<div align="center">
  <img src="docs/images/tests.png" alt="Test suite output" width="560">
</div>

The secret-scanning commit hook refuses commits containing Gemini/Google API keys, private keys, GitHub tokens or `.env` files, and prints only `file:line`, never the secret itself.
</details>

<details>
<summary><b>Project layout</b></summary>

```
os-buddy/
├── bin/os-buddy          the command you run
├── lib/                  the code that runs
│   ├── core/             messages, text helpers, settings, report formatting
│   ├── admin/            the reports: status, health, disk, proc, backup, users
│   └── ai/               the AI assistant: safety policy, Gemini calls, tools, agent loop
├── src/                  newer modular rewrite (security, tools, Gemini client), in progress
├── share/                the AI's instructions and tool definitions
├── tests/                offline tests with recorded Gemini responses
├── docs/                 design, security, testing, diagrams, limitations
├── examples/             sample configuration
├── install.sh            adds `os-buddy` to your PATH
└── Makefile              make test, make lint, make install
```

The tool is written in pure Bash with `curl` and `jq` as the only runtime dependencies. It was designed using the **PEAS** framework (Performance, Environment, Actuators, Sensors), described in [docs/design.md](docs/design.md).
</details>

<details>
<summary><b>Exit codes</b></summary>

| Code | Meaning |
|---|---|
| 0 | Done |
| 1 | Error |
| 2 | Usage error |
| 3 | Step limit reached (AI) |
| 4 | Warning (reports) |
| 5 | Critical (reports) |
</details>

### Documentation

| Document | What's inside |
|---|---|
| [docs/design.md](docs/design.md) | Full design: goals, environment, safety policy, agent loop |
| [docs/security.md](docs/security.md) | The security layer in detail |
| [docs/testing.md](docs/testing.md) | Test suite, coverage, fixtures, CI and how to contribute |
| [docs/limitations.md](docs/limitations.md) | Known gaps and future work |
| [docs/flowchart.md](docs/flowchart.md) | Flow charts of every decision |
| [docs/sequence-diagram.md](docs/sequence-diagram.md) | Who talks to whom, step by step |
| [docs/use-case-diagram.md](docs/use-case-diagram.md) | Who can do what |
| [CHANGELOG.md](CHANGELOG.md) | What changed in each version |

---

## License

Released under the **MIT License**. See [LICENSE](LICENSE).

<div align="center">
  <sub>Looks after your computer. Asks before it touches anything.</sub>
</div>
