#!/usr/bin/env bash
# cctokmon-statusline.sh — Companion statusline script for cctokmon
#
# Claude Code pipes a JSON payload to this script's stdin on every interaction.
# We write it atomically to a shared state file for cctokmon.sh to read.
#
# Install: set "statusLine": "/path/to/cctokmon-statusline.sh" in ~/.claude/settings.json
# (Run: cctokmon --setup  to configure this automatically)

STATE_FILE="${CCTOKMON_STATE_FILE:-$HOME/.claude/cctokmon-state.json}"
TMP_FILE="${STATE_FILE}.tmp"

# Read all of stdin into a variable
input=$(cat)

# Atomically write to state file
printf '%s\n' "$input" > "$TMP_FILE" && mv "$TMP_FILE" "$STATE_FILE"

# Per-session copies let the menu bar app list every recent session
SESSIONS_DIR="${CCTOKMON_SESSIONS_DIR:-$HOME/.claude/cctokmon-sessions}"
if command -v jq >/dev/null 2>&1; then
    sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)
    # session_id becomes a filename, so accept only UUID-style characters
    if [[ "$sid" =~ ^[A-Za-z0-9-]+$ ]]; then
        # Claude Code runs this detached from its terminal, so walk up to the
        # first ancestor that has one; the menu bar app types /compact there.
        session_tty="" claude_pid="" pid=$$
        while [[ "$pid" -gt 1 ]]; do
            read -r parent tty_name command <<< "$(ps -o ppid=,tty=,comm= -p "$pid" 2>/dev/null)"
            [[ -z "$claude_pid" && "${command##*/}" == claude ]] && claude_pid=$pid
            [[ "$tty_name" == ttys* ]] && { session_tty=$tty_name; break; }
            [[ -n "$parent" ]] || break
            pid=$parent
        done
        mkdir -p "$SESSIONS_DIR"
        # Inside a herdr pane the app sends /compact through herdr instead of iTerm2
        printf '%s' "$input" | jq -c --arg tty "$session_tty" --arg claude_pid "$claude_pid" \
            --arg pane "${HERDR_PANE_ID:-}" --arg socket "${HERDR_SOCKET_PATH:-}" --arg bin "${HERDR_BIN_PATH:-}" \
            '. + {cctokmon_tty: $tty}
               + (if $claude_pid != "" then {cctokmon_pid: ($claude_pid | tonumber)} else {} end)
               + (if $pane != "" and $socket != "" and $bin != ""
                  then {cctokmon_herdr: {pane: $pane, socket: $socket, bin: $bin}} else {} end)' \
            > "$SESSIONS_DIR/$sid.json.tmp" && mv "$SESSIONS_DIR/$sid.json.tmp" "$SESSIONS_DIR/$sid.json"
        find "$SESSIONS_DIR" -name '*.json' -mtime +7 -delete 2>/dev/null
    fi
fi

# Output a compact one-line status for Claude Code's own statusbar
if command -v jq >/dev/null 2>&1; then
    read -r cost pct <<< "$(printf '%s' "$input" | jq -r '
        [
            (.cost.total_cost_usd          // 0 | tostring),
            (.context_window.used_percentage // 0 | tostring)
        ] | @tsv
    ' 2>/dev/null)"
    LC_NUMERIC=C printf '$%.3f | ctx %s%%' "${cost:-0}" "${pct:-0}"
else
    printf 'cctokmon'
fi
