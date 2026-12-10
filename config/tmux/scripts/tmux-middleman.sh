#!/usr/bin/env bash

# Coding agent sessions, one window each, in the tmux session "middleman".
#
#   spawn NAME PROMPT [DIR] [SESSION_ID]
#                            reuse the open window, else resume SESSION_ID or the
#                            past session with that title, else start a new agent;
#                            the resumed session takes NAME as its title
#   find NAME [DIR]          "open TARGET", "resume SESSION_ID" or nothing
#   session NAME [DIR]       id of the past session titled NAME
#   name TEXT                canonical name: <prefix><id> by MIDDLEMAN_PREFIXES,
#                            else the text as a slug
#   send NAME TEXT           type TEXT into the window and press Enter
#   key NAME KEY...          raw tmux keys (Escape, Enter, 1, 2...)
#   peek NAME [LINES]        last lines of the window
#   list                     windows and their state
#   kill NAME                close the window
#   adopt WINDOW NAME        list a window the user opened in the session by hand:
#                            rename it, mark its first pane as the agent's, set the
#                            item URL and the done state (the hooks take over from there)
#   restart NAME PROMPT [SESSION_ID]
#                            close and spawn again (picks up new hooks), resuming SESSION_ID
#                            or the session titled NAME; whoever was viewing the
#                            window is brought back to it. Called from inside the
#                            window itself, it waits 20 s so the agent's turn ends
#   serve NAME front|back DIR CMD
#                            run a dev server in a pane right of the agent's pane,
#                            fronts stacked on top, backends below
#   unserve NAME [front|back]
#                            close the window's server panes (all, or of one role)
#   ask                      send tmux buffer "middleman" to the window "mm"
#   menu CLIENT              menu on CLIENT (prefix a): m asks the middleman, o opens
#                            the current window's item page, 1-9 jump
#                            to the agent windows from any session
#   hook STATE               called by the agent's hooks: working, done, waiting, asking
#
# The agent runs in the window's left pane (@agent_primary); send, key and peek
# always go there, whatever pane is active. Servers it starts live right of it.
# When the agent exits, the pane keeps a shell whose history (Up, Enter) resumes
# the same session, so closing claude does not close the window.
#
# Each window keeps its status bar label in the window option @agent_state, so
# a closed window leaves the bar with it.
#
# Project specifics come from the caller's environment, set by the project profile:
#   MIDDLEMAN_DIR          folder of new agents and of "mm" (default: the
#                          caller's folder; for ask, the folder of the last mm,
#                          kept in ~/.local/state/tmux-middleman/mm-dir)
#   MIDDLEMAN_URLS         "c:https://x/cards/ t:https://x/tickets/": spawn keeps
#                          the item page of c838 / t5304 in @agent_url, and the
#                          menu's "o" opens it in the browser
#   MIDDLEMAN_PREFIXES     "c:card|cards t:ticket|chamado" turns "card 838" and
#                          "Chamado 5304" into c838 and t5304
#
# Status bar states and the Claude Code hook that sets each one. spawn passes the
# hooks with `claude --settings "$(hooks)"`; the same set in ~/.claude/settings.json
# also covers agents opened by hand (both firing is harmless). `hook` does nothing
# outside the tmux session "middleman". Claude reads hooks only at start: an agent
# started without them needs `restart`.
#
#   NAME~  cyan    working  UserPromptSubmit; PostToolUse (any tool: closes a box)
#   NAME.  gray    done     Stop
#   NAME?  yellow  asking   PreToolUse on AskUserQuestion (multiple-choice box)
#   NAME!  yellow  waiting  Notification permission_prompt (tool approval box;
#                           only this type: idle sessions also notify after ~60s)
#
# Each hook runs `bash ~/.config/tmux/scripts/tmux-middleman.sh hook <state>`
# with the hook JSON on stdin.
#
# The middleman's own window (mm) always comes first in list, menu and bar.
#
# Another machine needs: tmux, iconv, claude on PATH, this script linked at
# ~/.config/tmux/scripts/, the status bar printing each window's @agent_state,
# a "prefix a" binding that runs `menu '#{client_name}'`, a MouseDown1Status
# binding that switches to the label's #{mouse_status_range}, and the env
# the agents need (API keys...) exported in ~/.bashrc: windows start claude
# through `bash -ic`, because tmux does not carry the user's env.

set -euo pipefail

SELF="$(readlink -f "$0")"
SESSION=middleman
# The middleman's own window is "mm"; its Claude session is titled in full.
SELF_WINDOW=mm SELF_TITLE=middleman
DIR="${MIDDLEMAN_DIR:-$PWD}"
# Folder of the last mm, for ask without a profile env.
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/tmux-middleman/mm-dir"

die() { echo "tmux-middleman: $*" >&2; exit 1; }

hooks() {
  cat <<EOF
{"hooks": {
  "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "bash $SELF hook working"}]}],
  "PreToolUse": [{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "bash $SELF hook asking"}]}],
  "PostToolUse": [{"hooks": [{"type": "command", "command": "bash $SELF hook working"}]}],
  "Stop": [{"hooks": [{"type": "command", "command": "bash $SELF hook done"}]}],
  "Notification": [{"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "bash $SELF hook waiting"}]}]
}}
EOF
}


# The agent's pane: the one marked at spawn, else the window's first pane.
target() {
  exists "$1" || die "no window $1 in $SESSION"
  local panes
  panes="$(tmux list-panes -t "=$SESSION:$1" -F '#{?@agent_primary,0,1} #{pane_index} #{pane_id}')"
  sort -n <<<"$panes" | head -1 | cut -d' ' -f3
}

# Server panes of a window, top to bottom: "ROLE PANE_ID" per line.
servers() {
  tmux list-panes -t "=$SESSION:$1" -F '#{pane_top} #{?@agent_server,#{@agent_server},-} #{pane_id}' |
    awk '$2 != "-"' | sort -n | cut -d' ' -f2-
}

exists() {
  tmux list-windows -t "=$SESSION" -F '#{window_name}' 2>/dev/null | grep -qx "$1"
}

# With "c:card|cards": "card 838 review", "C838", "c-838" -> c838. The prefix itself
# always matches, so the canonical name maps to itself.
cmd_name() {
  local s="${1,,}" rule
  for rule in ${MIDDLEMAN_PREFIXES:-}; do
    if [[ $s =~ (^|[^a-z])(${rule#*:}|${rule%%:*})[[:space:]#_-]*([0-9]+) ]]; then
      echo "${rule%%:*}${BASH_REMATCH[3]}"
      return
    fi
  done
  iconv -f utf-8 -t ascii//TRANSLIT <<<"$s" | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g'
}

item_url() {
  local rule
  for rule in ${MIDDLEMAN_URLS:-}; do
    [[ $1 =~ ^${rule%%:*}([0-9]+)$ ]] && { echo "${rule#*:}${BASH_REMATCH[1]}"; return; }
  done
  return 0
}

title_of() { if [[ $1 == "$SELF_WINDOW" ]]; then echo "$SELF_TITLE"; else echo "$1"; fi; }

# Claude keeps transcripts per directory; a session's title is its last custom-title line.
past_session() {
  local name="$1" dir="${2:-$DIR}" f title
  local proj="$HOME/.claude/projects/$(sed 's/[^a-zA-Z0-9]/-/g' <<<"$dir")"
  [[ -d $proj ]] || return 0
  while read -r f; do
    title="$(grep -o '"customTitle":"[^"]*"' "$f" | tail -1 | cut -d'"' -f4)"
    [[ -n $title && "$(cmd_name "$title")" == "$(cmd_name "$(title_of "$name")")" ]] && { basename "$f" .jsonl; return; }
  done < <(ls -t "$proj"/*.jsonl 2>/dev/null)
  return 0
}

cmd_session() { past_session "$(cmd_name "$1")" "${2:-}"; }

cmd_find() {
  local name id
  name="$(cmd_name "$1")"
  if exists "$name"; then echo "open $(target "$name")"; return; fi
  id="$(past_session "$name" "${2:-}")"
  [[ -z $id ]] || echo "resume $id"
}

set_state() {
  local name label
  name="$(tmux display -p -t "$1" '#{window_name}')"
  case "$2" in
    working) label="#[fg=cyan]$name~ " ;;
    done) label="#[fg=colour244]$name. " ;;
    waiting) label="#[fg=yellow bold]$name! #[nobold]" ;;
    asking) label="#[fg=yellow bold]$name? #[nobold]" ;;
  esac
  tmux set -w -t "$1" @agent_state "$label"
  tmux list-clients -F '#{client_name}' | xargs -rI{} tmux refresh-client -S -t {}
}

# Told to every agent but mm: requests that belong to the middleman go to it.
handoff() {
  cat <<EOF
You run in the tmux window "$1" of the session "$SESSION", one of several agent
windows coordinated by the middleman agent in the window "$SELF_WINDOW". Your scope is
this window's item. When the user asks for something that belongs to the middleman
(open, close, restart or list agent sessions or windows, the status of other
sessions, relay a message to another window, start work on another card or ticket,
the agents menus, the status bar or this tmux setup), do not do it yourself: forward
the request verbatim with
  bash $SELF send $SELF_WINDOW "[from $1] <the user's request>"
and tell the user in one line that the middleman got it. If that command fails,
tell the user to ask the middleman (prefix a, then m).
EOF
}

# The window's program: the agent, then a shell in the same pane whose history
# holds the command that resumes the same session (Up, Enter).
cmd__run() {
  export AGENT_HANDOFF=""
  [[ $AGENT_NAME == "$SELF_TITLE" ]] || AGENT_HANDOFF="$(handoff "$AGENT_NAME")"
  claude $AGENT_RESUME -n "$AGENT_NAME" --settings "$AGENT_HOOKS" --append-system-prompt "$AGENT_HANDOFF" "$AGENT_PROMPT" || true
  local rc again
  again="claude --resume \"\$(bash $(printf '%q' "$SELF") session $(printf '%q' "$AGENT_NAME"))\" -n \"\$AGENT_NAME\" --settings \"\$AGENT_HOOKS\" --append-system-prompt \"\$AGENT_HANDOFF\""
  rc="$(mktemp)"
  {
    echo '[ -f ~/.bashrc ] && . ~/.bashrc'
    printf 'history -s %q\n' "$again"
    printf 'rm -f %q\n' "$rc"
  } >"$rc"
  exec bash --rcfile "$rc" -i
}

cmd_spawn() {
  local name prompt="$2" dir="${3:-$DIR}" t id="${4:-}" resume=""
  name="$(cmd_name "$1")"
  if exists "$name"; then echo "open $(target "$name")"; return; fi
  [[ -n $id ]] || id="$(past_session "$name" "$dir")"
  [[ -z $id ]] || resume="--resume $id"
  # tmux runs this without the user's shell env (keys such as TERMINAL_API_KEY);
  # an interactive bash loads it from ~/.bashrc before claude starts.
  local args=(-d -P -F '#{session_name}:#{window_index}' -n "$name" -c "$dir"
    -e "AGENT_NAME=$(title_of "$name")" -e "AGENT_PROMPT=$prompt" -e "AGENT_HOOKS=$(hooks)"
    -e "AGENT_RESUME=$resume")
  local run="exec bash -ic $(printf '%q' "exec bash $(printf '%q' "$SELF") _run")"
  if tmux has-session -t "=$SESSION" 2>/dev/null && [[ $name == "$SELF_WINDOW" ]]; then
    t="$(tmux new-window "${args[@]}" -b -t "=$SESSION:^" "$run")"
  elif tmux has-session -t "=$SESSION" 2>/dev/null; then
    t="$(tmux new-window "${args[@]}" -t "=$SESSION:" "$run")"
  else
    t="$(tmux new-session "${args[@]}" -s "$SESSION" "$run")"
  fi
  tmux set -w -t "$t" automatic-rename off
  tmux set -p -t "$t" @agent_primary 1
  if [[ $name == "$SELF_WINDOW" ]]; then mkdir -p "${STATE%/*}"; echo "$dir" >"$STATE"; fi
  local url; url="$(item_url "$name")"
  [[ -z $url ]] || tmux set -w -t "$t" @agent_url "$url"
  set_state "$t" working
  if [[ -n $id ]]; then echo "resumed $t $id"; else echo "new $t"; fi
}

# The user may be typing there: a client shows the window, or the agent's input
# line (the last "❯" line) already has text. With "typed", only the text counts:
# ask comes from the user, who may be looking at mm.
busy() {
  local win line
  win="$(tmux display -p -t "$1" '#{window_id}')"
  [[ ${2:-} == typed ]] || ! tmux list-clients -F '#{window_id}' | grep -qx "$win" || return 0
  # Claude pads the prompt marker with a no-break space.
  line="$(tmux capture-pane -p -t "$1" | grep '^❯' | tail -1 | sed 's/^❯//; s/\xc2\xa0//g; s/[[:space:]]//g')"
  [[ -n $line ]]
}

# A window in an approval or multiple-choice box (@agent_box) takes keystrokes as
# choices: typed text could pick an option, so send refuses and key must be used.
cmd_send() {
  local t; t="$(target "$1")"
  [[ -z "$(tmux show -wv -t "$t" @agent_box 2>/dev/null)" ]] ||
    die "$1 is in an approval or choice box; answer it with key, then send"
  busy "$t" "${3:-}" && die "$1: the user is in this window or has text in its prompt; not sending"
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

# "INDEX ID LABEL" per labeled window, the middleman first.
windows() {
  tmux list-windows -t "=$SESSION" -F $'#{window_index}\t#{window_id}\t#{@agent_state}\t#{window_name}' 2>/dev/null |
    awk -F'\t' -v OFS='\t' -v me="$SELF_WINDOW" '$3 != "" {print ($4 == me ? 0 : 1), $1, $2, $3}' | sort -k1,1n -k2,2n | cut -f2-
}

cmd_list() {
  windows | cut -f1,3 | tr '\t' ' ' | sed 's/#\[[^]]*\]//g'
}

# One column right of the agent: the first server splits it (30%), then a front
# goes above the first backend (or below the last front) and a backend below the
# last server, so fronts stay on top in start order and backends at the bottom.
# When the server stops (Ctrl-C, crash), the pane keeps a shell in its folder.
cmd_serve() {
  local name="$1" role="$2" dir="$3" cmd="$4" list first_back last_front last split pane
  [[ $role == front || $role == back ]] || die "role must be front or back"
  [[ -d $dir ]] || die "no folder $dir"
  list="$(servers "$name")"
  first_back="$(awk '$1 == "back" {print $2; exit}' <<<"$list")"
  last_front="$(awk '$1 == "front" {p = $2} END {print p}' <<<"$list")"
  last="$(tail -1 <<<"$list" | cut -d' ' -f2)"
  if [[ -z $list ]]; then split=(-h -l 30% -t "$(target "$name")")
  elif [[ $role == front && -n $first_back ]]; then split=(-v -b -t "$first_back")
  elif [[ $role == front ]]; then split=(-v -t "$last_front")
  else split=(-v -t "$last"); fi
  pane="$(tmux split-window -d -P -F '#{pane_id}' "${split[@]}" -c "$dir" \
    "exec bash -ic $(printf '%q' "$cmd; exec bash -i")")"
  tmux set -p -t "$pane" @agent_server "$role"
  tmux select-pane -t "$pane" -T "$role: $cmd"
  even_servers "$name"
  echo "$pane"
}
cmd_unserve() {
  local role pane
  while read -r role pane; do
    [[ -n $pane && ( -z ${2:-} || $role == "$2" ) ]] && tmux kill-pane -t "$pane"
  done < <(servers "$1")
  even_servers "$1"
}
# Server column at 30% of the window, its panes at equal heights.
even_servers() {
  local panes n h i=0 pane
  mapfile -t panes < <(servers "$1" | cut -d' ' -f2)
  n=${#panes[@]}
  ((n > 0)) || return 0
  tmux resize-pane -t "${panes[0]}" -x 30%
  h=$(( $(tmux display -p -t "${panes[0]}" '#{window_height}') / n ))
  for pane in "${panes[@]}"; do
    i=$((i + 1))
    ((i < n)) && tmux resize-pane -t "$pane" -y "$h"
  done
  return 0
}
cmd_adopt() {
  local win="=$SESSION:$1" name="$2" pane url
  pane="$(tmux display -p -t "$win.0" '#{pane_id}')" || die "no window $1 in $SESSION"
  tmux rename-window -t "$win" "$name"
  tmux set -w -t "$win" automatic-rename off
  tmux set -p -t "$pane" @agent_primary 1
  url="$(item_url "$name")"
  [[ -z $url ]] || tmux set -w -t "$win" @agent_url "$url"
  set_state "$pane" done
}
cmd_kill() {
  tmux kill-window -t "$(target "$1")"
}

# Runs from tmux (run-shell -b), so it outlives the window it closes.
cmd_restart() {
  local name="$1" wait=0 env
  [[ $(tmux display -p -t "${TMUX_PANE:-none}" '#{window_name}' 2>/dev/null) == "$name" ]] && wait=20
  env="MIDDLEMAN_DIR=$(printf '%q' "$DIR") MIDDLEMAN_PREFIXES=$(printf '%q' "${MIDDLEMAN_PREFIXES:-}") MIDDLEMAN_URLS=$(printf '%q' "${MIDDLEMAN_URLS:-}")"
  tmux run-shell -b "sleep $wait; $env bash $(printf '%q ' "$SELF" _restart "$@") >/dev/null 2>&1"
  echo "restarting $name in ${wait}s"
}
cmd__restart() {
  local name="$1" win clients t
  win="$(tmux display -p -t "$(target "$name")" '#{window_id}')"
  clients="$(tmux list-clients -F '#{client_name} #{window_id}' | awk -v w="$win" '$2 == w {print $1}')"
  tmux kill-window -t "$win"
  t="$(cmd_spawn "$1" "$2" "$DIR" "${3:-}" | awk '{print $2}')"
  while read -r c; do [[ -n $c ]] && tmux switch-client -c "$c" -t "$t"; done <<<"$clients"
}

cmd_ask() {
  local text out; text="$(tmux show-buffer -b middleman)"
  # Without a profile env, mm starts where it last ran (never in a folder Claude
  # has to ask to trust), else in the active pane's folder.
  if [[ -z ${MIDDLEMAN_DIR:-} ]]; then
    DIR="$(cat "$STATE" 2>/dev/null || true)"
    [[ -d $DIR ]] || DIR="$(tmux display -p '#{pane_current_path}')"
  fi
  tmux delete-buffer -b middleman
  if exists "$SELF_WINDOW"; then
    out="$(cmd_send "$SELF_WINDOW" "$text" typed 2>&1)" || tmux display-message "$out"
  else
    cmd_spawn "$SELF_WINDOW" "/middleman $text" >/dev/null
    tmux display-message "middleman: starting in $DIR"
  fi
}

cmd_menu() {
  local args=() i=0 id label key cur name url plain
  cur="$(tmux display -p -c "$1" '#{window_id}')"
  name="$(tmux display -p -c "$1" '#{window_name}')"
  url="$(tmux display -p -c "$1" '#{@agent_url}')"
  args+=("-Middleman" "" "")
  args+=("Ask" m "command-prompt -p 'Ask middleman:' { set-buffer -b middleman '%%%' ; run-shell -b 'bash $SELF ask' }")
  if [[ -n $url ]]; then
    args+=("" "-This window: $name" "" "")
    args+=("Open item in browser" o "run-shell -b 'xdg-open $(printf '%q' "$url") >/dev/null 2>&1'")
  fi
  args+=("" "-Go to" "" "")
  while IFS=$'\t' read -r _ id label; do
    i=$((i + 1)) key=""
    ((i > 9)) || key=$i
    label="${label%% }"
    [[ $id == "$cur" ]] && label="$label <"
    plain="$(sed 's/#\[[^]]*\]//g' <<<"$label")"
    ((${#plain} >= 16)) || label="$label$(printf '%*s' $((16 - ${#plain})) '')"
    args+=("$label" "$key" "switch-client -t $id")
  done < <(windows)
  tmux display-menu -c "$1" -T '#[align=centre]Agents' -x C -y C -- "${args[@]}"
}

# A turn that ends asking the user something waits on a reply, not on a key.

cmd_hook() {
  local state="$1"
  cat >/dev/null
  [[ -n ${TMUX_PANE:-} && $(tmux display -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null) == "$SESSION" ]] || return 0
  # Called as waiting (permission) or asking (AskUserQuestion), a box is open;
  # anything else (prompt, tool done, stop) means it closed.
  if [[ $state == waiting || $state == asking ]]; then
    tmux set -w -t "$TMUX_PANE" @agent_box 1
  else
    tmux set -wu -t "$TMUX_PANE" @agent_box
  fi
  set_state "$TMUX_PANE" "$state"
}

case "${1:-}" in
  spawn | find | name | send | key | peek | list | kill | restart | _restart | _run | session | serve | unserve | ask | menu | hook | adopt) cmd="$1"; shift; "cmd_$cmd" "$@" ;;
  *) sed -n '3,20p' "$SELF"; exit 1 ;;
esac
