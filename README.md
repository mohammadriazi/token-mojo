# TokenMojo

**Mo tokens, mo mojo.** A macOS menu bar app and Windows tray app that keeps your Claude Code rate limits, context window and cost in view — with a dashboard of every recent session and a pop-out window that stays on top. See [TokenMojo: macOS menu bar app](#tokenmojo-macos-menu-bar-app) or [TokenMojo: Windows tray app](#tokenmojo-windows-tray-app) to install it.

TokenMojo is built on [cctokmon](https://github.com/ramon-webdevpro-nl/cctokmon) (MIT), whose statusline bridge supplies its data. The cctokmon terminal dashboard is documented below and still works as before.

---

# cctokmon

**Live token usage, cost, and context window monitor for Claude Code.**

Runs in a dedicated terminal pane alongside your Claude Code session. Data comes directly from Claude Code's billing engine — not from JSONL logs, which are known to undercount tokens by up to 174×.

```
┌──────────────────────────────────────────────────────┐
│  CCTOKMON · Live                    ↻ 10s  04/08 09:14 │
├──────────────────────────────────────────────────────┤
│  Model: Sonnet 4.6                  Session: 56m 12s │
│  Project: ~/Documents/myapp                          │
├──────────────────────────────────────────────────────┤
│  CONTEXT WINDOW                                      │
│  █████████████████████████░░░░░░░░░░░░░░░░  63%     │
│  Input:   8,500 tok       Output:  1,200 tok         │
│  Cache R: 2,000 tok       Cache W: 5,000 tok         │
│  Total:   126,700 / 200,000 tok                      │
├──────────────────────────────────────────────────────┤
│  COST & USAGE                                        │
│  Session cost:    $5.3621                            │
│  Lines: +1,842 / -437                               │
│  Burn rate:       $5.66/hr                           │
├──────────────────────────────────────────────────────┤
│  RATE LIMIT (5hr window)                             │
│  ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░  0.0%   │
├──────────────────────────────────────────────────────┤
│  ▲ Updated 3s ago                                    │
└──────────────────────────────────────────────────────┘
```

---

## Why cctokmon

Most Claude Code usage monitors (ccusage, Claude-Code-Usage-Monitor) parse the JSONL session logs in `~/.claude/projects/`. This works for session history and activity counts, but the token fields in those logs are **unreliable**:

- `usage.input_tokens` in JSONL is a streaming placeholder — roughly 75% of entries contain `0` or `1`, never updated after streaming completes
- Input tokens are undercounted by **100–174×**
- Output tokens are undercounted by **10–17×**
- The `costUSD` field was removed from JSONL entirely as of Claude Code v1.0.9 for Max plan users

cctokmon avoids this by hooking into Claude Code's **statusline API** — a feature that sends a full billing-accurate JSON payload to a companion script on every interaction. Cost and token counts come from the same source Claude Code uses for its own billing display.

**Polling mode** (no setup required) reads `~/.claude/stats-cache.json`, which contains accurate aggregated totals that Claude Code maintains separately from the JSONL logs.

---

## Requirements

| Dependency | Version | Notes |
|---|---|---|
| Bash | 4.0+ | macOS ships with Bash 3 — see below |
| jq | any | JSON parsing |
| tput | any | Terminal control (ncurses) — standard on Linux/macOS |
| awk | any | Float arithmetic |

**macOS note:** The system Bash on macOS is 3.2 (GPLv2 licensing restriction). Install a current version:
```bash
brew install bash
```
jq and tput are available via Homebrew if missing:
```bash
brew install jq ncurses
```

**Linux:** jq may not be pre-installed:
```bash
sudo apt install jq        # Debian/Ubuntu
sudo dnf install jq        # Fedora/RHEL
```

**Windows:** run everything from Git Bash ([Git for Windows](https://gitforwindows.org/)), which ships Bash, tput and awk. Claude Code runs the statusline through Git Bash when it is installed (otherwise PowerShell, which cannot run the bridge). The installer offers to install jq with winget:
```bash
winget install --exact --id jqlang.jq
```
Restart Claude Code afterwards so it picks up jq on its PATH. If you run Claude Code inside WSL instead, follow the Linux steps inside WSL.

---

## Installation

```bash
git clone https://github.com/mohammadriazi/token-mojo.git
cd token-mojo
bash install.sh
```

The installer will:

1. Check all dependencies and offer to install any that are missing via your system package manager (apt / dnf / brew / winget)
2. Copy your config to `~/.config/cctokmon/config`
3. Symlink `cctokmon` to `~/.local/bin/cctokmon` (on Windows, a small launcher script, since Git Bash cannot reliably symlink)
4. Copy the statusline companion script to `~/.claude/cctokmon-statusline.sh`
5. Optionally configure the statusline bridge in `~/.claude/settings.json`

If `~/.local/bin` is not in your PATH, add this to your `~/.bashrc` or `~/.zshrc`:
```bash
export PATH="$HOME/.local/bin:$PATH"
```

---

## Usage

Open cctokmon in a separate terminal pane while Claude Code runs in another:

```bash
cctokmon                      # bridge mode (default, billing-accurate)
cctokmon --mode polling       # polling mode (stats-cache.json, no setup needed)
cctokmon --refresh 5          # refresh every 5 seconds
cctokmon --theme minimal      # reduced color output
cctokmon --check              # verify setup and data sources
cctokmon --setup              # re-run the installer
```

Press `Ctrl+C` to exit cleanly.

### Options

| Flag | Default | Description |
|---|---|---|
| `-m, --mode MODE` | `bridge` | `bridge` or `polling` |
| `-r, --refresh SECS` | `10` | Seconds between refreshes |
| `-t, --theme THEME` | `default` | `default`, `minimal`, or `none` |
| `-s, --scope SCOPE` | `session` | `session`, `daily`, or `cumulative` |
| `-c, --config FILE` | `~/.config/cctokmon/config` | Path to config file |
| `--check` | | Validate dependencies and data sources |
| `--setup` | | Run the installer |

---

## Modes

### Bridge mode (recommended)

The installer configures `cctokmon-statusline.sh` as your Claude Code statusline script by setting `statusLine` in `~/.claude/settings.json`. Claude Code calls this script on every interaction, passing a JSON payload via stdin. The script writes it atomically to `~/.claude/cctokmon-state.json`. cctokmon reads that file every `REFRESH_INTERVAL` seconds.

Data displayed in bridge mode:
- Session cost (exact, from billing engine)
- Context window usage with per-request token breakdown
- Input / output / cache read / cache write tokens for the current request
- Session duration and burn rate ($/hr)
- Rate limit window usage (5-hour rolling)
- Lines added / removed

The statusline script also outputs a compact one-line summary to Claude Code's own status bar: `$0.053 | ctx 63%`.

### Polling mode

Reads `~/.claude/stats-cache.json` directly. No bridge configuration needed — works out of the box. Useful if you prefer not to configure a statusline, or as a fallback.

Data displayed in polling mode:
- Today's message count, session count, and tool call count
- All-time token totals per model (input, output, cache read, cache write)
- Estimated cost (calculated from the embedded pricing table)

Polling mode shows aggregated history, not per-request live data.

---

## Configuration

Edit `~/.config/cctokmon/config`:

```bash
# Refresh interval in seconds
REFRESH_INTERVAL=10

# Mode: bridge or polling
MODE=bridge

# Color theme: default, minimal, none
THEME=default

# Cost display scope: session, daily, cumulative
COST_SCOPE=session
```

CLI flags take precedence over the config file. The config path can be overridden with the `CCTOKMON_CONFIG` environment variable.

---

## How the statusline bridge works

```
Claude Code
    │  (on every interaction)
    │  pipes JSON billing payload to stdin
    ▼
cctokmon-statusline.sh
    │  writes atomically to
    ▼
~/.claude/cctokmon-state.json
    │  read every REFRESH_INTERVAL seconds by
    ▼
cctokmon.sh  →  terminal dashboard
```

The statusline script must complete in under 100ms (Claude Code requirement). It reads stdin, writes to a temp file, and atomically renames it. It also keeps a per-session copy in `~/.claude/cctokmon-sessions/<session_id>.json` (pruned after 7 days) so the menu bar app can list every recent session.

---

## TokenMojo: macOS menu bar app

`menubar/` contains TokenMojo, a native menu bar companion (macOS 13+). The menu bar shows ring gauges for the 5-hour limit, 7-day limit and context window plus session cost; clicking it opens a dashboard with the active session's details and a list of every open session, one row per terminal, titled by its folder with the session name beneath. **Pop Out Window** opens the same dashboard in a floating window that stays on top. Each session row also shows the memory its Claude Code process uses, measured the way Activity Monitor's Memory column does; the row leaves it out once that process has exited.

It reads the bridge files, so complete the [Installation](#installation) with the statusline bridge enabled first. Then build it (needs the Xcode command line tools: `xcode-select --install`):

```bash
bash menubar/build.sh        # builds ~/Applications/TokenMojo.app
open ~/Applications/TokenMojo.app
```

Enable **Launch at Login** from its menu to start it automatically. Re-run `build.sh` after pulling updates.

The context gauge measures tokens in use against the session's real context window (for example 1M). Two menu items act on that:

- **Context Alert** sets a token limit (100k to 800k, or Off). The context gauge turns red once a session reaches it.
- **Session Actions** lists each running session by terminal. **Compact** types `/compact` into it; **Clear…** asks first, then types `/clear`. Inside [herdr](https://herdr.dev) it sends the command with `herdr agent prompt`; otherwise it types into the iTerm2 tab (iTerm2 only), and macOS asks once for permission to control iTerm2. Sessions appear here after the updated bridge script has run in them (re-run `install.sh` or copy `cctokmon-statusline.sh` to `~/.claude/`).

If you already use your own statusline script, keep it and chain the bridge from inside it instead of replacing it:

```bash
input=$(cat)
printf '%s' "$input" | "$HOME/.claude/cctokmon-statusline.sh" >/dev/null 2>&1
# ...rest of your statusline, reading "$input"
```

---

## TokenMojo: Windows tray app

`windows/` contains the same dashboard for Windows 10 and 11, as a notification-area (system tray) app. It follows the Windows light/dark theme.

It reads the same bridge files as the Mac app, so complete the [Installation](#installation) with the statusline bridge enabled first, wherever Claude Code runs:

- **Native Windows** — run `install.sh` from Git Bash (see the Windows note under [Requirements](#requirements)). The bridge writes to `%USERPROFILE%\.claude`.
- **WSL** — run `install.sh` inside WSL. TokenMojo reads `~/.claude` in every running WSL distro over `\\wsl.localhost`; stopped distros are never started just to be read.

If you use both, sessions from all of them appear in one list. If you already have your own statusline script, chain the bridge from it as shown in the [macOS section](#tokenmojo-macos-menu-bar-app) instead of replacing it.

### Build

Needs the [.NET 10 SDK](https://dotnet.microsoft.com/download) on the machine that builds it. The result is self-contained, so the machine that runs it needs no .NET runtime. From Git Bash:

```bash
bash windows/build.sh        # runs the tests, builds %LOCALAPPDATA%\Programs\TokenMojo\TokenMojo.exe
"$LOCALAPPDATA/Programs/TokenMojo/TokenMojo.exe" &
```

Or from WSL, with the .NET 10 SDK installed there, passing the Windows folder to build into:

```bash
bash windows/build.sh "/mnt/c/Users/<you>/AppData/Local/Programs/TokenMojo"
"/mnt/c/Users/<you>/AppData/Local/Programs/TokenMojo/TokenMojo.exe" &
```

Quit TokenMojo before re-running `build.sh` after pulling updates.

### Using it

Windows hides new tray icons under the **^** arrow beside the clock at first; drag the ring onto the taskbar to keep it visible.

- **The icon** is one ring for whichever of the 5-hour limit, 7-day limit and context window is highest, with that percentage inside: green under 50%, orange from 50%, red from 80%. `!` means 100% or more, and `–` means there is no data yet. A limit whose window has reset shows "Reset — awaiting update" in the dashboard until your next Claude Code interaction refreshes it.
- **Hover** for all three gauges plus the session cost.
- **Left-click** opens the dashboard beside the taskbar; click elsewhere to close it. It shows the current session's model, name and folder, the 5-hour and 7-day rings with their reset times, the context window, cost, lines changed and tokens, and every session from the last 12 hours. In that list a green dot means the session was active in the last 10 minutes, grey means idle, and the highlighted row is the current session.
- **Pop Out Window** opens the same dashboard in a window that stays on top; closing it remembers where it was.
- **Launch at Login** (in the dashboard or the right-click menu) starts it automatically. **Quit** is in both too.

The 5-hour and 7-day rings appear only for Claude Pro and Max subscribers; with an API key there are no rate limits, so only the context window shows.

### Troubleshooting

- **"No bridge data yet"** — the bridge has not written anything. Check that `statusLine` is set in `~/.claude/settings.json` (re-run `install.sh` if not), then send any message in Claude Code; the dashboard updates within 5 seconds. For WSL, the distro must be running, and a newly started distro is picked up within a minute.
- **Native Windows only:** Claude Code needs Git Bash to run the bridge, and needs restarting after jq is installed so it finds jq.

---

## Uninstall

```bash
bash uninstall.sh
```

Removes the symlink (or Windows launcher) at `~/.local/bin/cctokmon`, the statusline script at `~/.claude/cctokmon-statusline.sh`, the state file at `~/.claude/cctokmon-state.json`, the per-session files in `~/.claude/cctokmon-sessions/`, and the `statusLine` entry from `~/.claude/settings.json`. Optionally removes `~/.config/cctokmon`.

On Windows, turn off **Launch at Login** and quit TokenMojo, then delete `%LOCALAPPDATA%\Programs\TokenMojo` and `%LOCALAPPDATA%\TokenMojo` (the saved pop-out position).

---

## Comparison with other tools

| | cctokmon | ccusage | Claude-Code-Usage-Monitor |
|---|---|---|---|
| Data source | Statusline API / stats-cache | JSONL logs | JSONL logs |
| Token accuracy | Exact (billing engine) | ⚠ Unreliable | ⚠ Unreliable |
| Cost accuracy | Exact | ⚠ Estimated | ⚠ Estimated |
| Real-time | Yes (bridge mode) | No (historical) | Yes (polling JSONL) |
| Context window | Yes | No | Yes |
| Rate limit | Yes | No | Yes |
| Runtime | Bash + jq | Node.js | Python |
| Install | `bash install.sh` | `npm install -g` | `pip install` |

---

## Pricing table

The pricing table in `cctokmon.sh` is used in polling mode only. In bridge mode, `cost.total_cost_usd` from the statusline JSON is authoritative and no calculation is needed. Update the table near the top of `cctokmon.sh` when Anthropic changes pricing:

```bash
PRICE_INPUT["claude-sonnet-4-6"]=3.00   # USD per 1M input tokens
PRICE_OUTPUT["claude-sonnet-4-6"]=15.00  # USD per 1M output tokens
```

---

## License

MIT
