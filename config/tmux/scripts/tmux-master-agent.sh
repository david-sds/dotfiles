#!/usr/bin/env bash

# Coding agent sessions, one window each, in the tmux session "master".
#
#   spawn NAME PROMPT [DIR]  start an agent in a new window
#   send NAME TEXT           type TEXT into the window and press Enter
#   key NAME KEY...          raw tmux keys (Escape, Enter, 1, 2...)
#   peek NAME [LINES]        last lines of the window
#   list                     windows and their state
#   kill NAME                close the window
#   ask                      send tmux buffer "master" to the window "master" (prefix m)
#   hook STATE               called by the agent's hooks: working, done, waiting
#
# Each window keeps its status bar label in the window option @agent_state, so
# a closed window leaves the bar with it.

set -euo pipefail

SELF="$(readlink -f "$0")"
SESSION=master
DIR="$HOME/Work/lucrorural"

die() { echo "tmux-master-agent: $*" >&2; exit 1; }

# Notification only on permission_prompt: idle sessions also notify after ~60s.
hooks() {
  cat <<EOF
{"hooks": {
  "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "bash $SELF hook working"}]}],
  "Stop": [{"hooks": [{"type": "command", "command": "bash $SELF hook done"}]}],
  "Notification": [{"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "bash $SELF hook waiting"}]}]
}}
EOF
}

target() {
  tmux display -p -t "=$SESSION:$1" '#{session_name}:#{window_index}' 2>/dev/null || die "no window $1 in $SESSION"
}

exists() {
  tmux list-windows -t "=$SESSION" -F '#{window_name}' 2>/dev/null | grep -qx "$1"
}

set_state() {
  local name label
  name="$(tmux display -p -t "$1" '#{window_name}')"
  case "$2" in
    working) label="#[fg=colour244]$name~ " ;;
    done) label="#[fg=cyan]$name. " ;;
    waiting) label="#[fg=yellow bold]$name! #[nobold]" ;;
  esac
  tmux set -w -t "$1" @agent_state "$label"
  tmux list-clients -F '#{client_name}' | xargs -rI{} tmux refresh-client -S -t {}
}

cmd_spawn() {
  local name="$1" prompt="$2" dir="${3:-$DIR}" t
  exists "$name" && die "$name already exists"
  # The tmux server environment lacks the key; the Terminal MCP needs it.
  local args=(-d -P -F '#{session_name}:#{window_index}' -n "$name" -c "$dir"
    -e "AGENT_NAME=$name" -e "AGENT_PROMPT=$prompt" -e "AGENT_HOOKS=$(hooks)"
    -e "TERMINAL_API_KEY=${TERMINAL_API_KEY:-}")
  local run='exec claude -n "$AGENT_NAME" --settings "$AGENT_HOOKS" "$AGENT_PROMPT"'
  if tmux has-session -t "=$SESSION" 2>/dev/null; then
    t="$(tmux new-window "${args[@]}" -t "=$SESSION:" "$run")"
  else
    t="$(tmux new-session "${args[@]}" -s "$SESSION" "$run")"
  fi
  tmux set -w -t "$t" automatic-rename off
  set_state "$t" working
  echo "$t"
}

cmd_send() {
  local t; t="$(target "$1")"
  tmux send-keys -t "$t" -l "$2"
  sleep 0.3  # an Enter right after a long paste gets swallowed
  tmux send-keys -t "$t" Enter
}

cmd_key() {
  tmux send-keys -t "$(target "$1")" "${@:2}"
}

cmd_peek() {
  tmux capture-pane -p -J -t "$(target "$1")" -S -300 | grep -v '^\s*$' | tail -n "${2:-40}"
}

cmd_list() {
  tmux list-windows -t "=$SESSION" -F '#{window_index} #{@agent_state}' | sed 's/#\[[^]]*\]//g'
}

cmd_kill() {
  tmux kill-window -t "$(target "$1")"
}

cmd_ask() {
  local text; text="$(tmux show-buffer -b master)"
  tmux delete-buffer -b master
  if exists master; then cmd_send master "$text"; else cmd_spawn master "/master-agent $text" >/dev/null; fi
}

cmd_hook() {
  cat >/dev/null
  set_state "$TMUX_PANE" "$1"
}

case "${1:-}" in
  spawn | send | key | peek | list | kill | ask | hook) cmd="$1"; shift; "cmd_$cmd" "$@" ;;
  *) sed -n '3,12p' "$SELF"; exit 1 ;;
esac
