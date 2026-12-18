#!/usr/bin/env bash

# Coding agent sessions, one window each, in the tmux session "middleman".
#
#   spawn NAME PROMPT [DIR] [SESSION_ID]
#                            reuse the open window, else resume SESSION_ID, the
#                            remembered session for NAME, or the past session with
#                            that title, else start a new agent; the resumed
#                            session takes NAME as its title and is remembered
#   find NAME [DIR]          "open TARGET", "resume SESSION_ID" or nothing
#   session NAME [DIR]       id of the past session titled NAME
#   search TERM [DIR]        list opencode or kiro sessions matching TERM in title
#                            or messages, across every directory (or just DIR)
#   open ID|NAME [NAME]      open a session by id or by a remembered window name,
#                            in the session's own directory
#   name TEXT                canonical name: <prefix><id> by MIDDLEMAN_PREFIXES,
#                            else the text as a slug
#   send NAME TEXT           type TEXT into the window and press Enter
#   key NAME KEY...          raw tmux keys (Escape, Enter, 1, 2...)
#   peek NAME [LINES]        last lines of the window
#   list                     windows and their state
#   summary [--new]          one line per agent window: state, time in it, and its
#                            last summary; --new only the windows whose state
#                            changed since the last call
#   kill NAME                close the window
#   backend opencode|claude|kiro
#                            make that agent the machine default: tmux local
#                            conf, ~/.bashrc and the live tmux environment
#   adopt WINDOW NAME        list a window the user opened in the session by hand:
#                            rename it, mark its first pane as the agent's, set the
#                            source and the done state (the hooks take over from there)
#   source NAME [REF]        set the page that defines the task (ticket, card, doc
#                            or spec; never a code folder),
#                            or print it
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
#                            the current window's source, 1-9 jump
#                            to the agent windows from any session
#   hook STATE               called by the agent's hooks: working, done, waiting,
#                            asking, session (kiro SessionStart: stores the id)
#
# The agent runs in the window's left pane (@agent_primary); send, key and peek
# always go there, whatever pane is active. Servers it starts live right of it.
# When the agent exits, the pane keeps a shell whose history (Up, Enter) resumes
# the same session, so closing the agent does not close the window.
#
# Each window keeps its status bar label in the window option @agent_state, so
# a closed window leaves the bar with it. @agent_summary holds the last line
# "SUMMARY: ... | NEEDS: ..." the agent wrote (asked by handoff, only when the task
# moved) and @agent_at when the state last changed.
#
# Project specifics come from the caller's environment, set by the project profile:
#   MIDDLEMAN_DIR          folder of new agents and of "mm" (default: the
#                          caller's folder; for ask, the folder of the last mm,
#                          kept in ~/.local/state/tmux-middleman/mm-dir)
#   MIDDLEMAN_SOURCES      "c:https://x/cards/ t:https://x/tickets/": spawn keeps
#                          the page of c838 / t5304 in @agent_source, and the
#                          menu's "o" opens it with the default program; items
#                          without an id get theirs from `source`
#   MIDDLEMAN_PREFIXES     "c:card|cards t:ticket|chamado" turns "card 838" and
#                          "Chamado 5304" into c838 and t5304
#   MIDDLEMAN_AGENT        backend for new sessions and lookups (default: opencode)
#
# Status bar states and the Claude Code hook that sets each one. spawn hands the
# hooks to the `agent` wrapper as AGENT_HOOKS, which passes them as `--settings`;
# the same set in ~/.claude/settings.json also covers agents opened by hand (both
# firing is harmless). `hook` does nothing outside the tmux session "middleman".
# Claude reads hooks only at start: an agent started without them needs `restart`.
# opencode gets the same states from config/opencode/plugin/middleman.ts, which
# calls the same `hook` entry point; spawn marks its panes with MIDDLEMAN_HOOKS=1
# and the wrapper runs opencode with --standalone, so each window keeps its own
# server and pane. Auto-approved permissions are debounced there, so they do not
# blink the "waiting" label.
#
# kiro (kiro-cli) gets the same states from global hooks: spawn and `backend kiro`
# write ${KIRO_HOME:-~/.kiro}/hooks/middleman.json, inert outside the tmux session
# "middleman". SessionStart/UserPromptSubmit/PreToolUse user_input/PostToolUse/
# PermissionRequest/Stop map to session/working/asking/working/waiting/done. Kiro
# has no title flag, so SessionStart stores the session id under the window name
# (that is how the name resumes it later); the handoff is prefixed to the first prompt.
#
# Windows spawned by this script are marked MIDDLEMAN_WORKER=1 and may only
# report states (hook, _run); every other command is reserved for the mm, the
# user's shells and hand-opened windows, which are unmarked.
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
# Another machine needs: tmux, iconv, jq, the `agent` wrapper and its CLI (claude,
# opencode or kiro-cli) on PATH, this script linked at ~/.config/tmux/scripts/, the status bar
# printing each window's @agent_state, a "prefix a" binding that runs
# `menu '#{client_name}'`, a MouseDown1Status binding that switches to the label's
# #{mouse_status_range}, and the env the agents need (API keys...) exported in
# ~/.bashrc: windows start the agent through `bash -ic`, because tmux does not
# carry the user's env.

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------

set -euo pipefail

SELF="$(readlink -f "$0")"
SESSION=middleman
# The middleman's own window is "mm"; its agent session is titled in full.
SELF_WINDOW=mm SELF_TITLE=middleman
DIR="${MIDDLEMAN_DIR:-$PWD}"
# Backend for new sessions and lookups: env, then the tmux machine default,
# then opencode. Reading tmux lets an existing mm pick up `backend` at once.
AGENT="${MIDDLEMAN_AGENT:-}"
# The menu does not use it and has to open fast.
if [[ -z $AGENT && ${1:-} != *menu ]]; then
  AGENT="$(tmux show-environment -g MIDDLEMAN_AGENT 2>/dev/null | sed -n 's/^MIDDLEMAN_AGENT=//p')" || true
fi
AGENT="${AGENT:-opencode}"
# Folder of the last mm, for ask without a profile env.
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/tmux-middleman/mm-dir"
# Window name -> "id<TAB>dir<TAB>backend", so a name keeps its session across
# tmux restarts and new spawns never invent a different one.
SESSIONS="${XDG_STATE_HOME:-$HOME/.local/state}/tmux-middleman/sessions"

# -----------------------------------------------------------------------------
# Utils
# -----------------------------------------------------------------------------

die() {
  echo "tmux-middleman: $*" >&2
  exit 1
}

usage() { sed -n '3,4p;5,/^#$/p' "$SELF"; }

# -----------------------------------------------------------------------------
# Machine-default backend
# -----------------------------------------------------------------------------

# Replace a file atomically, keeping its mode (600 for a new file).
atomic_write() {
  local target="$1" dir tmp
  dir="$(dirname -- "$target")"
  mkdir -p -- "$dir" || return 1
  tmp="$(mktemp "$dir/.$(basename -- "$target").XXXXXX")" || return 1
  cat >"$tmp" || {
    rm -f -- "$tmp"
    return 1
  }
  chmod --reference="$target" "$tmp" 2>/dev/null || chmod 600 "$tmp"
  mv -f -- "$tmp" "$target"
}

# tmux.local.conf: drop the two managed lines, append the chosen backend.
write_local_conf() {
  local agent="$1" conf="$HOME/.config/tmux/tmux.local.conf"
  {
    if [ -f "$conf" ]; then
      grep -vE '^set-environment -g (MIDDLEMAN_AGENT|AGENT_BACKEND)( |$)' "$conf" || true
    fi
    printf 'set-environment -g MIDDLEMAN_AGENT %s\n' "$agent"
    printf 'set-environment -g AGENT_BACKEND %s\n' "$agent"
  } | atomic_write "$conf" || die "backend: cannot write $conf"
}

# ~/.bashrc: one delimited block, replaced in place, never duplicated.
write_bashrc() {
  local agent="$1" rc="$HOME/.bashrc"
  local begin='# >>> middleman backend >>>'
  local end='# <<< middleman backend <<<'
  {
    if [ -f "$rc" ]; then
      awk -v begin="$begin" -v end="$end" '
        $0 == begin { skip = 1; next }
        $0 == end { skip = 0; next }
        !skip
      ' "$rc"
    fi
    printf '%s\n' "$begin"
    printf 'export MIDDLEMAN_AGENT=%s\n' "$agent"
    printf 'export AGENT_BACKEND=%s\n' "$agent"
    printf '%s\n' "$end"
  } | atomic_write "$rc" || die "backend: cannot write $rc"
}

cmd_backend() {
  local agent="${1:-}"
  [[ $agent == opencode || $agent == claude || $agent == kiro ]] ||
    die "backend: expected opencode, claude or kiro"
  [[ $agent != kiro ]] || install_kiro_hooks
  write_local_conf "$agent"
  write_bashrc "$agent"
  # Apply to the running server; without one, the conf does it at next start.
  tmux list-sessions >/dev/null 2>&1 &&
    tmux set-environment -g MIDDLEMAN_AGENT "$agent" &&
    tmux set-environment -g AGENT_BACKEND "$agent" || true
  echo "middleman backend: $agent"
}

# -----------------------------------------------------------------------------
# Status hooks
# -----------------------------------------------------------------------------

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

kiro_home() { echo "${KIRO_HOME:-$HOME/.kiro}"; }

# Path of a kiro session's session.json, whatever its workspace folder.
kiro_session_file() {
  local f
  for f in "$(kiro_home)"/sessions/*/"$1"/session.json; do
    [[ -f $f ]] && { echo "$f"; return; }
  done
  return 0
}

# Kiro adds a hook's stdout to the agent's context and a non-zero exit blocks
# PreToolUse and UserPromptSubmit, so every command stays silent and succeeds.
kiro_hooks() {
  local cmd
  printf -v cmd 'bash %q hook' "$SELF"
  jq -n --arg c "$cmd" '
    def h($name; $trigger; $state; $matcher):
      {name: $name, trigger: $trigger,
       action: {type: "command", command: "\($c) \($state) >/dev/null 2>&1 || true"},
       timeout: 10} + (if $matcher == "" then {} else {matcher: $matcher} end);
    {version: "v1", hooks: [
      h("middleman-session"; "SessionStart"; "session"; ""),
      h("middleman-working"; "UserPromptSubmit"; "working"; ""),
      h("middleman-asking"; "PreToolUse"; "asking"; "user_input"),
      h("middleman-tool-done"; "PostToolUse"; "working"; ""),
      h("middleman-waiting"; "PermissionRequest"; "waiting"; ""),
      h("middleman-done"; "Stop"; "done"; "")]}'
}

install_kiro_hooks() {
  local file new
  file="$(kiro_home)/hooks/middleman.json"
  new="$(kiro_hooks)" || die "kiro: cannot build hooks"
  [[ -f $file ]] && cmp -s <(printf '%s\n' "$new") "$file" && return 0
  printf '%s\n' "$new" | atomic_write "$file" || die "kiro: cannot write $file"
}

# -----------------------------------------------------------------------------
# Windows and panes
# -----------------------------------------------------------------------------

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
  tmux list-windows -t "=$SESSION" -F '#{window_name}' 2>/dev/null | grep -qxF "$1"
}

# -----------------------------------------------------------------------------
# Names, sources and sessions
# -----------------------------------------------------------------------------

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

item_source() {
  local rule
  for rule in ${MIDDLEMAN_SOURCES:-}; do
    [[ $1 =~ ^${rule%%:*}([0-9]+)$ ]] && {
      echo "${rule#*:}${BASH_REMATCH[1]}"
      return
    }
  done
  return 0
}

cmd_source() {
  local t ref="${2:-}"
  t="$(target "$1")"
  if [[ -z $ref ]]; then
    tmux show -wqv -t "$t" @agent_source
    return
  fi
  if [[ ! $ref =~ ^[a-z][a-z0-9+.-]*: ]]; then
    [[ -e $ref ]] || die "source: no file $ref"
    ref="$(realpath -- "$ref")"
  fi
  tmux set -w -t "$t" @agent_source "$ref"
}

title_of() { if [[ $1 == "$SELF_WINDOW" ]]; then echo "$SELF_TITLE"; else echo "$1"; fi; }

# The wrapper knows where each backend keeps its sessions; hand it the title.
# Remember which session a window name owns, so spawing/opening the same name
# later resumes that exact session regardless of cwd or tmux restarts.
map_file() { printf '%s/%s' "$SESSIONS" "$1"; }
map_line() { [ -s "$(map_file "$1")" ] && cat -- "$(map_file "$1")"; }
mapped_id() {
  local l
  l="$(map_line "$1")" || return 0
  [ -n "$l" ] && printf '%s' "${l%%$'\t'*}"
}
mapped_dir() {
  local l
  l="$(map_line "$1")" || return 0
  [ -n "$l" ] && printf '%s' "${l#*$'\t'}" | cut -f1
}
mapped_backend() {
  local l
  l="$(map_line "$1")" || return 0
  [ -n "$l" ] && printf '%s' "$l" | cut -f3
}
mapped_ok() { # name id
  local db n
  [ "$(mapped_backend "$1")" = "$AGENT" ] || return 1
  if [ "$AGENT" = kiro ]; then
    [ -n "$(kiro_session_file "$2")" ]
    return
  fi
  [ "$AGENT" = opencode ] || return 0
  db="$(oc_db)"
  [ -f "$db" ] || return 0
  n="$(sqlite3 -readonly "$db" "select count(*) from session_v2 where id='$2';" 2>/dev/null)" || return 0
  [ "$n" != 0 ]
}
remember() { # name id dir
  [ -n "$2" ] || return 0
  mkdir -p "$SESSIONS" || return 0
  printf '%s\t%s\t%s\n' "$2" "$3" "$AGENT" >"$(map_file "$1")" 2>/dev/null || true
}

past_session() {
  # The middleman always starts clean; only item windows keep a session id.
  [[ $1 == "$SELF_WINDOW" ]] && return 0
  local mid
  mid="$(mapped_id "$1")"
  if [[ -n $mid ]] && mapped_ok "$1" "$mid"; then
    echo "$mid"
    return
  fi
  AGENT_BACKEND="$AGENT" agent session-id "$(title_of "$1")" "${2:-$DIR}"
}

cmd_session() { past_session "$(cmd_name "$1")" "${2:-}"; }

cmd_find() {
  local name id
  name="$(cmd_name "$1")"
  if exists "$name"; then
    echo "open $(target "$name")"
    return
  fi
  id="$(past_session "$name" "${2:-}")"
  [[ -z $id ]] || echo "resume $id"
}

# OpenCode sessions live in one DB for every directory. Search is a read-only
# scan (fast enough at this size; the FTS sidecar is the upgrade path).
oc_db() { echo "${OPENCODE_DB:-$HOME/.local/share/opencode/opencode.db}"; }

oc_search() {
  local term="${1:?search needs a term}" dir="${2:-}"
  local q d filter="" db
  db="$(oc_db)"
  [[ -f $db ]] || die "search: no opencode db at $db"
  q="$(printf '%s' "$term" | sed "s/'/''/g")"
  if [[ -n $dir ]]; then
    d="$(realpath -m -- "$dir")"
    d="$(printf '%s' "$d" | sed "s/'/''/g")"
    filter="AND (s.directory = '$d' OR s.directory LIKE '$d/%')"
  fi
  sqlite3 -readonly -separator $'\t' "$db" <<SQL
SELECT s.id,
       s.directory,
       replace(replace(s.title, char(9), ' '), char(10), ' '),
       datetime(s.time_updated / 1000, 'unixepoch', 'localtime'),
       coalesce(json_extract(s.model, '$.providerID') || '/' || json_extract(s.model, '$.id'), '')
FROM session_v2 s
WHERE s.time_archived IS NULL
  AND s.parent_id IS NULL
  AND (s.title LIKE '%$q%' OR EXISTS (
    SELECT 1 FROM session_message m
    WHERE m.session_id = s.id AND m.data LIKE '%$q%'))
  $filter
ORDER BY s.time_updated DESC
LIMIT 25;
SQL
}

oc_open() {
  local arg="${1:?open needs a session id or a remembered window name}" name="${2:-}"
  local db row dir title model id="$arg" mid
  db="$(oc_db)"
  [[ -f $db ]] || die "open: no opencode db at $db"
  id="${id//\'/\'\'}"
  row="$(sqlite3 -readonly -separator $'\x1f' "$db" "SELECT directory, replace(replace(title, char(9), ' '), char(10), ' '), coalesce(json_extract(model, '\$.providerID') || '/' || json_extract(model, '\$.id'), '') FROM session_v2 WHERE id = '$id';")"
  if [[ -z $row ]]; then
    mid="$(mapped_id "$arg")"
    [[ -n $mid ]] || die "open: no session $arg and no remembered window named $arg"
    id="$mid"
    row="$(sqlite3 -readonly -separator $'\x1f' "$db" "SELECT directory, replace(replace(title, char(9), ' '), char(10), ' '), coalesce(json_extract(model, '\$.providerID') || '/' || json_extract(model, '\$.id'), '') FROM session_v2 WHERE id = '$id';")"
    [[ -n $row ]] || die "open: remembered session $id is gone"
    [[ -n $name ]] || name="$arg"
  fi
  IFS=$'\x1f' read -r dir title model <<<"$row"
  [[ -d $dir ]] || die "open: session directory missing: $dir"
  [[ -n $name ]] || name="ses-${id: -6}"
  remember "$name" "$id" "$dir"
  cmd_spawn "$name" "" "$dir" "$id" >/dev/null
  printf 'opened %s\n  %s\n  %s\n  %s\n' "$name" "$title" "$dir" "${model:-?}"
}

# Kiro keeps one folder per session under sessions/<workspace-hash>/. Main
# sessions only (subagents have a parent), newest first, optionally under DIR:
# "file,id,dir,title,updated,model" per line, separated by \x1f (empty fields
# must not collapse).
kiro_sessions() {
  local root
  root="$(kiro_home)/sessions"
  compgen -G "$root/*/sess_*/session.json" >/dev/null || return 0
  jq -r --arg d "${1:-}" '
    select((.parentSessionId // "") == "" and .createdReason != "subagent")
    | ((.workspacePaths // []) + (.rootPaths // [])) as $p
    | select($d == "" or ($p | any(. == $d or startswith($d + "/"))))
    | [input_filename, .id, ($p[0] // ""), ((.title // "") | gsub("[\t\n]"; " ")),
       (.lastModifiedAt // ""), (.modelId // "")] | join("\u001f")' \
    "$root"/*/sess_*/session.json 2>/dev/null | sort -t$'\x1f' -k5,5 -r
}

kiro_search() {
  local term="$1" dir="${2:-}" file id d title upd model n=0 shown
  [[ -n $dir ]] && dir="$(realpath -m -- "$dir")"
  while IFS=$'\x1f' read -r file id d title upd model; do
    if [[ ${title,,} != *"${term,,}"* ]] &&
      ! grep -qiF -- "$term" "$(dirname -- "$file")/messages.jsonl" 2>/dev/null; then
      continue
    fi
    shown="$(date -d "$upd" '+%F %T' 2>/dev/null)" || shown="$upd"
    printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$d" "$title" "$shown" "$model"
    ((++n < 25)) || break
  done < <(kiro_sessions "$dir")
}

kiro_open() {
  local arg="$1" name="${2:-}" id="$1" f mid dir title model
  f="$(kiro_session_file "$id")"
  if [[ -z $f ]]; then
    mid="$(mapped_id "$arg")"
    [[ -n $mid ]] || die "open: no session $arg and no remembered window named $arg"
    id="$mid"
    f="$(kiro_session_file "$id")"
    [[ -n $f ]] || die "open: remembered session $id is gone"
    [[ -n $name ]] || name="$arg"
  fi
  dir="$(jq -r '(.workspacePaths // [])[0] // (.rootPaths // [])[0] // ""' "$f")"
  title="$(jq -r '(.title // "") | gsub("[\t\n]"; " ")' "$f")"
  model="$(jq -r '.modelId // ""' "$f")"
  [[ -d $dir ]] || die "open: session directory missing: $dir"
  [[ -n $name ]] || name="ses-${id: -6}"
  remember "$name" "$id" "$dir"
  cmd_spawn "$name" "" "$dir" "$id" >/dev/null
  printf 'opened %s\n  %s\n  %s\n  %s\n' "$name" "$title" "$dir" "${model:-?}"
}

cmd_search() {
  local term="${1:?search needs a term}"
  case "$AGENT" in
  opencode) oc_search "$@" ;;
  kiro) kiro_search "$@" ;;
  *) oc_search "$@" ;;
  esac
}

cmd_open() {
  : "${1:?open needs a session id or a remembered window name}"
  case "$AGENT" in
  opencode) oc_open "$@" ;;
  kiro) kiro_open "$@" ;;
  *) oc_open "$@" ;;
  esac
}

# -----------------------------------------------------------------------------
# State and handoff
# -----------------------------------------------------------------------------

set_state() {
  local name label
  name="$(tmux display -p -t "$1" '#{window_name}')"
  case "$2" in
  working) label="#[fg=cyan]$name~ " ;;
  done) label="#[fg=colour244]$name. " ;;
  waiting) label="#[fg=yellow bold]$name! #[nobold]" ;;
  asking) label="#[fg=yellow bold]$name? #[nobold]" ;;
  esac
  [[ $(tmux show -wqv -t "$1" @agent_state) == "$label" ]] || tmux set -w -t "$1" @agent_at "$(date +%s)"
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
the agents menus, the status bar or this tmux setup), do not do it yourself: tell
the user to ask the middleman with prefix a, then m.
When something you did in the turn changes where the task stands (code done, tests
run, PR opened, cause found, now blocked on the user), end the turn with one last
line, a quick report for the middleman's overview. A turn that only talks, answers
or explains has no such line:
SUMMARY: <where it stands, up to 10 words> | NEEDS: <what you need from the user, or nothing>
Write it from what you already know: no analysis, no extra commands. Labels in
English, the rest in the user's language. Skip it when the message is a text for
the user to copy.
EOF
}

# -----------------------------------------------------------------------------
# Agent windows
# -----------------------------------------------------------------------------

# The window's program: the agent, then a shell in the same pane whose history
# holds the command that resumes the same session (Up, Enter).
cmd__run() {
  AGENT_SYSTEM=""
  # A resumed window with no prompt (open <session>) stays clean: the handoff
  # only makes sense for a new worker task, where it is prepended to the prompt.
  if [[ $AGENT_NAME != "$SELF_TITLE" && -n ${AGENT_PROMPT:-} ]]; then
    AGENT_SYSTEM="$(handoff "$AGENT_NAME")"
  fi
  export AGENT_SYSTEM
  agent || true
  local rc
  rc="$(mktemp)"
  {
    echo '[ -f ~/.bashrc ] && . ~/.bashrc'
    # Resumed by hand (claude --resume ID), it must still report its state.
    [[ $AGENT != claude || -z ${AGENT_HOOKS:-} ]] ||
      echo 'claude() { command claude --settings "$AGENT_HOOKS" "$@"; }'
    printf 'history -s %q\n' "agent"
    printf 'rm -f %q\n' "$rc"
  } >"$rc"
  exec bash --rcfile "$rc" -i
}

cmd_spawn() {
  local name prompt="$2" dir="${3:-$DIR}" t id="${4:-}"
  name="$(cmd_name "$1")"
  if exists "$name"; then
    echo "open $(target "$name")"
    return
  fi
  local mid mdir
  if [[ -z $id ]]; then
    mid="$(mapped_id "$name")"
    if [[ -n $mid ]] && mapped_ok "$name" "$mid"; then
      id="$mid"
      mdir="$(mapped_dir "$name")"
      [[ -n $mdir && -d $mdir ]] && dir="$mdir"
    fi
  fi
  if [[ -z $id && $name != "$SELF_WINDOW" ]]; then
    id="$(past_session "$name" "$dir")"
  fi
  [[ $AGENT != kiro ]] || install_kiro_hooks
  # tmux runs this without the user's shell env (keys such as TERMINAL_API_KEY);
  # an interactive bash loads it from ~/.bashrc before the agent starts.
  local seed=""
  if [[ $name == "$SELF_WINDOW" ]]; then
    case "$AGENT" in
    claude) seed="/middleman" ;;
    opencode) seed="@middleman" ;;
    kiro) seed="Read ~/Core/vault/src/skills/middleman.md and act as the middleman it describes." ;;
    *) seed="Load the middleman skill." ;;
    esac
  fi
  local args=(-d -P -F '#{session_name}:#{window_index}' -n "$name" -c "$dir"
    -e "AGENT_BACKEND=$AGENT" -e "AGENT_SESSION=$id" -e "AGENT_NAME=$(title_of "$name")"
    -e "AGENT_PROMPT=$prompt" -e "AGENT_HOOKS=$(hooks)" -e "MIDDLEMAN_HOOKS=1"
    -e "AGENT_SEED=$seed")
  # Workers are marked; mm stays unmarked so it keeps every command.
  [[ $name == "$SELF_WINDOW" ]] || args+=(-e "MIDDLEMAN_WORKER=1")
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
  if [[ $name == "$SELF_WINDOW" ]]; then
    mkdir -p "${STATE%/*}"
    echo "$dir" >"$STATE"
  fi
  local src
  src="$(item_source "$name")"
  [[ -z $src ]] || tmux set -w -t "$t" @agent_source "$src"
  # Both backends report states: claude through hooks, opencode through the
  # middleman plugin (MIDDLEMAN_HOOKS=1 above).
  set_state "$t" working
  remember "$name" "$id" "$dir"
  if [[ -n $id ]]; then echo "resumed $t $id"; else echo "new $t"; fi
}

# The user may be typing there: a client shows the window, or the agent's input
# line already has text. With "typed", only the text counts: ask comes from the
# user, who may be looking at mm. busy TARGET [typed] [BACKEND]
busy() {
  local win line
  win="$(tmux display -p -t "$1" '#{window_id}')"
  [[ ${2:-} == typed ]] || ! tmux list-clients -F '#{window_id}' | grep -qxF "$win" || return 0
  case "${3:-$AGENT}" in
  claude)
    # The input line is the last "❯" line, the marker padded with a no-break
    # space. An empty prompt shows a dim placeholder ("Try ..."): drop dim runs,
    # then all styling, before reading it.
    line="$(tmux capture-pane -e -p -t "$1" |
      sed 's/\x1b\[2m[^\x1b]*//g; s/\x1b\[[0-9;]*m//g' |
      grep '^❯' | tail -1 | sed 's/^❯//; s/\xc2\xa0//g; s/[[:space:]]//g')"
    ;;
  *)
    # opencode and kiro (unchanged): no "❯" input line, so only the client check applies.
    line="$(tmux capture-pane -p -t "$1" | grep '^❯' | tail -1 | sed 's/^❯//; s/\xc2\xa0//g; s/[[:space:]]//g')"
    ;;
  esac
  [[ -n $line ]]
}

# A window in an approval or multiple-choice box (@agent_box) takes keystrokes as
# choices: typed text could pick an option, so send refuses and key must be used.
cmd_send() {
  local t
  t="$(target "$1")"
  [[ -z "$(tmux show -wv -t "$t" @agent_box 2>/dev/null)" ]] ||
    die "$1 is in an approval or choice box; answer it with key, then send"
  busy "$t" "${3:-}" "$(mapped_backend "$1")" && die "$1: the user is in this window or has text in its prompt; not sending"
  tmux send-keys -t "$t" -l "$2"
  sleep 0.3 # an Enter right after a long paste gets swallowed
  tmux send-keys -t "$t" Enter
}

cmd_key() {
  tmux send-keys -t "$(target "$1")" "${@:2}"
}

cmd_peek() {
  tmux capture-pane -p -J -t "$(target "$1")" -S -300 | grep -v '^\s*$' | tail -n "${2:-40}"
}

# -----------------------------------------------------------------------------
# Listing
# -----------------------------------------------------------------------------

# "INDEX ID LABEL" per labeled window, the middleman first.
windows() {
  tmux list-windows -t "=$SESSION" -F $'#{window_index}\t#{window_id}\t#{@agent_state}\t#{window_name}' 2>/dev/null |
    awk -F'\t' -v OFS='\t' -v me="$SELF_WINDOW" '
      $3 == "" { next }
      $4 == me { print $1, $2, $3; next }
      { rest = rest $1 OFS $2 OFS $3 "\n" }
      END { printf "%s", rest }'
}

cmd_list() {
  windows | cut -f1,3 | tr '\t' ' ' | sed 's/#\[[^]]*\]//g'
}

cmd_summary() {
  local id label at text read age now
  now="$(date +%s)"
  read="$(tmux show -qv -t "=$SESSION:" @summary_read)"
  while IFS=$'\t' read -r _ id label; do
    label="$(sed 's/#\[[^]]*\]//g; s/ *$//' <<<"$label")"
    [[ $label != "$SELF_WINDOW"? ]] || continue
    at="$(tmux show -wqv -t "$id" @agent_at)"
    [[ ${1:-} != --new || ${at:-$now} -ge ${read:-0} ]] || continue
    text="$(tmux show -wqv -t "$id" @agent_summary)"
    age=$(((now - ${at:-$now}) / 60))
    ((age < 60)) && age="${age}min" || age="$((age / 60))h$(printf '%02d' $((age % 60)))"
    printf '%s %s %s\n' "$label" "$age" "${text:-(no summary yet)}"
  done < <(windows)
  tmux set -t "=$SESSION:" @summary_read "$now"
}

# -----------------------------------------------------------------------------
# Server panes
# -----------------------------------------------------------------------------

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
  if [[ -z $list ]]; then
    split=(-h -l 30% -t "$(target "$name")")
  elif [[ $role == front && -n $first_back ]]; then
    split=(-v -b -t "$first_back")
  elif [[ $role == front ]]; then
    split=(-v -t "$last_front")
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
    [[ -n $pane && (-z ${2:-} || $role == "$2") ]] && tmux kill-pane -t "$pane"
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
  h=$(($(tmux display -p -t "${panes[0]}" '#{window_height}') / n))
  for pane in "${panes[@]}"; do
    i=$((i + 1))
    ((i < n)) && tmux resize-pane -t "$pane" -y "$h"
  done
  return 0
}
# -----------------------------------------------------------------------------
# Adopt and kill
# -----------------------------------------------------------------------------

cmd_adopt() {
  local win="=$SESSION:$1" name="$2" pane src
  pane="$(tmux display -p -t "$win.0" '#{pane_id}')" || die "no window $1 in $SESSION"
  tmux rename-window -t "$win" "$name"
  tmux set -w -t "$win" automatic-rename off
  tmux set -p -t "$pane" @agent_primary 1
  src="$(item_source "$name")"
  [[ -z $src ]] || tmux set -w -t "$win" @agent_source "$src"
  set_state "$pane" done
}
cmd_kill() {
  tmux kill-window -t "$(target "$1")"
}

# -----------------------------------------------------------------------------
# Restart
# -----------------------------------------------------------------------------

# Runs from tmux (run-shell -b), so it outlives the window it closes. restart
# itself is guarded; _restart is internal and has no pane to check.
cmd_restart() {
  local name="$1" wait=0 env
  [[ $(tmux display -p -t "${TMUX_PANE:-none}" '#{window_name}' 2>/dev/null) == "$name" ]] && wait=20
  env="MIDDLEMAN_DIR=$(printf '%q' "$DIR") MIDDLEMAN_PREFIXES=$(printf '%q' "${MIDDLEMAN_PREFIXES:-}") MIDDLEMAN_SOURCES=$(printf '%q' "${MIDDLEMAN_SOURCES:-}")"
  tmux run-shell -b "sleep $wait; $env bash $(printf '%q ' "$SELF" _restart "$@") >/dev/null 2>&1"
  echo "restarting $name in ${wait}s"
}
cmd__restart() {
  local name="$1" win clients t src
  win="$(tmux display -p -t "$(target "$name")" '#{window_id}')"
  clients="$(tmux list-clients -F '#{client_name} #{window_id}' | awk -v w="$win" '$2 == w {print $1}')"
  src="$(tmux show -wqv -t "$win" @agent_source)"
  tmux kill-window -t "$win"
  t="$(cmd_spawn "$1" "$2" "$DIR" "${3:-}" | awk '{print $2}')"
  [[ -z $src ]] || tmux set -w -t "$t" @agent_source "$src"
  while read -r c; do [[ -n $c ]] && tmux switch-client -c "$c" -t "$t"; done <<<"$clients"
}

# -----------------------------------------------------------------------------
# Ask
# -----------------------------------------------------------------------------

# Wait for the agent's TUI before typing (opencode footer / claude prompt).
wait_ready() {
  local pane i
  pane="$(target "$1")"
  for i in $(seq 1 150); do
    case "$AGENT" in
    opencode)
      tmux capture-pane -p -t "$pane" 2>/dev/null | grep -qE 'ctrl\+p commands|Build ' && return 0
      ;;
    claude)
      tmux capture-pane -p -t "$pane" 2>/dev/null | grep -q '^❯' && return 0
      ;;
    kiro)
      # SessionStart stored the id: the session exists, give the TUI a moment to draw.
      if [[ -n "$(tmux show -pqv -t "$pane" @agent_session)" ]]; then
        sleep 1
        return 0
      fi
      ;;
    esac
    sleep 0.2
  done
  return 0
}

cmd_ask() {
  local text out
  text="$(tmux show-buffer -b middleman 2>/dev/null)" ||
    die "no buffer 'middleman'; ask is run from the menu (prefix a, then m)"
  # Without a profile env, start mm in the caller's pane; the last mm folder is
  # only a fallback (e.g. a run-shell with no client).
  if [[ -z ${MIDDLEMAN_DIR:-} ]]; then
    DIR="$(tmux display -p '#{pane_current_path}' 2>/dev/null || true)"
    [[ -d $DIR ]] || DIR="$(cat "$STATE" 2>/dev/null || true)"
    [[ -d $DIR ]] || DIR="$PWD"
  fi
  tmux delete-buffer -b middleman
  if exists "$SELF_WINDOW"; then
    out="$(cmd_send "$SELF_WINDOW" "$text" typed 2>&1)" || tmux display-message "$out"
  else
    # Fresh mm: the wrapper seeds the session with the remembered model and the
    # middleman skill; the ask is the first real prompt after that.
    cmd_spawn "$SELF_WINDOW" "" >/dev/null
    wait_ready "$SELF_WINDOW"
    out="$(cmd_send "$SELF_WINDOW" "$text" typed 2>&1)" || {
      tmux display-message "$out"
      return
    }
    sleep 0.6
    tmux send-keys -t "$(target "$SELF_WINDOW")" Enter
  fi
}

# -----------------------------------------------------------------------------
# Menu
# -----------------------------------------------------------------------------

# No forks here or in _menu's drawing: the menu has to open at once.
# Sets REPLY to $1 without its #[...] styles.
untag() {
  REPLY="$1"
  while [[ $REPLY == *'#['*']'* ]]; do REPLY="${REPLY%%'#['*}${REPLY#*'#['*']'}"; done
}

# Sets REPLY to $1 with the label styles of set_state as terminal colors.
colored() {
  local l="${1//'#[fg=cyan]'/$'\e[36m'}"
  l="${l//'#[fg=yellow bold]'/$'\e[1;33m'}"
  l="${l//'#[fg=colour244]'/$'\e[38;5;244m'}"
  untag "$l"
}

# The menu is a modal floating pane drawn here, not display-menu: there an item's own color
# also wins on the selected row, which must be all yellow with black text.
cmd_menu() {
  local client="$1" labels=() keys=() acts=() i=0 id label key cur name src tmp pick w=16 note part row word at pane cols lines h
  add() { labels+=("$1") keys+=("$2") acts+=("$3"); }
  { read -r pane cols lines cur; IFS= read -r name; IFS= read -r src; IFS= read -r note; } < <(
    tmux display -p -c "$client" '#{pane_id} #{window_width} #{window_height} #{window_id}' \; \
      display -p -c "$client" '#{window_name}' \; display -p -c "$client" '#{@agent_source}' \; \
      display -p -c "$client" '#{@agent_summary}'
  )
  [[ $name != "$SELF_WINDOW" ]] || note=""
  add "-Middleman" "" ""
  add "Ask" m ask
  if [[ -n $src$note ]]; then
    add "" "" ""
    add "-This window: $name" "" ""
    [[ -z $src ]] || add "Open spec" o source
  fi
  at=${#labels[@]}
  add "" "" ""
  add "-Go to" "" ""
  while IFS=$'\t' read -r _ id label; do
    i=$((i + 1)) key=""
    ((i > 9)) || key=$i
    label="${label%% }"
    [[ $id == "$cur" ]] && label="$label <"
    add "$label" "$key" "$id"
  done < <(windows)

  for label in "${labels[@]}"; do
    untag "$label"
    ((${#REPLY} <= w)) || w=${#REPLY}
  done
  w=$((w + 6))

  # The window's summary goes under its header, wrapped to the width the items
  # already take, as header rows (not selectable).
  if [[ -n $note ]]; then
    local wrapped=("-") # the summary opens with a blank row
    set -f
    for part in "${note%% | NEEDS: *}" "needs: ${note##* | NEEDS: }"; do
      [[ $part != needs:* || ($note == *' | NEEDS: '* && ${part,,} != 'needs: nothing') ]] || continue
      row=""
      for word in $part; do
        if [[ -n $row ]] && ((${#row} + ${#word} + 1 > w - 2)); then
          wrapped+=("-$row") row=""
        fi
        row+="${row:+ }$word"
        while ((${#row} > w - 2)); do wrapped+=("-${row:0:w - 2}") row="${row:w - 2}"; done
      done
      [[ -z $row ]] || wrapped+=("-$row")
    done
    set +f
    labels=("${labels[@]:0:at}" "${wrapped[@]}" "${labels[@]:at}")
    keys=("${keys[@]:0:at}" "${wrapped[@]/*/}" "${keys[@]:at}")
    acts=("${acts[@]:0:at}" "${wrapped[@]/*/}" "${acts[@]:at}")
  fi
  tmp="$(mktemp)"
  for i in "${!labels[@]}"; do printf '%s\x1f%s\n' "${labels[i]}" "${keys[i]}"; done >"$tmp"
  w=$((w + 2)) h=$((${#labels[@]} + 2))
  # -O modal, -C closes on a click outside, -A shows it over a zoomed pane, -W waits.
  tmux new-pane -OCAW -t "$pane" -T Agents -x "$w" -y "$h" \
    -X $(((cols - w) / 2)) -Y $(((lines - h) / 2)) \
    -s 'bg=themedarkgrey,fg=themewhite' -S 'bg=themedarkgrey,fg=themelightgrey' \
    bash "$SELF" _menu "$tmp" $((w - 2)) || true
  pick="$(sed -n 's/^pick=//p' "$tmp")"
  rm -f "$tmp"
  [[ -n $pick ]] || return 0
  case "${acts[pick]}" in
  ask) tmux command-prompt -t "$client" -p 'Ask middleman:' "set-buffer -b middleman '%%%' ; run-shell -b 'bash $SELF ask'" ;;
  source) tmux run-shell -b "xdg-open $(printf '%q' "$src") >/dev/null 2>&1" ;;
  *) tmux switch-client -c "$client" -t "${acts[pick]}" ;;
  esac
}

# Runs inside the menu's pane: draws the items of FILE ("label<US>key" per line; an
# empty label is a separator, a leading "-" a header) and appends "pick=INDEX".
cmd__menu() {
  local file="$1" w="$2" labels=() keys=() plain=() ansi=() rows=() cur=0 r i k l rest b y rule
  printf -v rule '%*s' "$w" ''
  rule="${rule// /─}"
  while IFS=$'\x1f' read -r l k; do
    labels+=("$l") keys+=("$k")
    untag "$l"
    plain+=("$REPLY")
    colored "$l"
    ansi+=("$REPLY")
    [[ -z $l || $l == -* ]] || rows+=($((${#labels[@]} - 1)))
  done <"$file"

  line() { # INDEX SELECTED
    local pad hint="${keys[$1]:+(${keys[$1]})}" text="${plain[$1]}"
    printf '\e[%d;1H\e[0m' $(($1 + 1))
    if [[ -z $text ]]; then
      printf '\e[2m%s\e[0m' "$rule"
      return
    fi
    pad=$((w - 2 - ${#text} - ${#hint}))
    if [[ $text == -* ]]; then
      printf ' \e[2m%s\e[0m' "${text#-}"
    elif [[ $2 == 1 ]]; then
      printf '\e[48;2;184;134;11m\e[38;2;0;0;0m %s%*s%s \e[0m' "$text" "$pad" '' "$hint"
    else
      printf ' %s\e[0m%*s%s ' "${ansi[$1]}" "$pad" '' "$hint"
    fi
  }
  move() {
    line "${rows[cur]}" 0
    cur=$((($1 + ${#rows[@]}) % ${#rows[@]}))
    line "${rows[cur]}" 1
  }
  pick() {
    printf 'pick=%s\n' "$1" >>"$file"
    exit 0
  }

  stty -echo
  # Cursor and wrap off, mouse motion reported.
  printf '\e[?25l\e[?7l\e[?1003h\e[?1006h'
  for i in "${!labels[@]}"; do line "$i" 0; done
  move 0
  while IFS= read -rsN1 k; do
    case "$k" in
    $'\e')
      rest=""
      while IFS= read -rsN1 -t 0.02 l; do
        rest+="$l"
        case "$rest" in '[' | O) ;; *[A-Za-z]) break ;; esac
      done
      case "$rest" in
      '[A' | OA) move $((cur - 1)) ;;
      '[B' | OB) move $((cur + 1)) ;;
      '[<'*)
        IFS=';' read -r b _ y <<<"${rest#'[<'}"
        for r in "${!rows[@]}"; do
          ((rows[r] + 1 == ${y%[Mm]})) || continue
          [[ $r == "$cur" ]] || move "$r"
          [[ $b != 0 || $y != *m ]] || pick "${rows[r]}"
        done
        ;;
      '') exit 0 ;;
      esac
      ;;
    q) exit 0 ;;
    k) move $((cur - 1)) ;;
    j) move $((cur + 1)) ;;
    $'\n' | $'\r') pick "${rows[cur]}" ;;
    *)
      for i in "${rows[@]}"; do [[ ${keys[i]} != "$k" ]] || pick "$i"; done
      ;;
    esac
  done
}

# -----------------------------------------------------------------------------
# Hook entry point
# -----------------------------------------------------------------------------

# Called by the claude hooks and by config/opencode/plugin/middleman.ts. A turn
# that ends asking the user something waits on a reply, not on a key.

# Keeps the SUMMARY line of the reply that just ended, from the Stop hook's JSON. A
# reply without it (plain conversation) leaves the last summary in place.
kiro_last_reply() { # session id
  local f
  f="$(kiro_session_file "$1")"
  [[ -n $f ]] || return 0
  jq -rs '
    map(.payload) as $m
    | ([range(0; $m | length) | select($m[.].type == "user")] | last // -1) as $u
    | $m[$u + 1:] | map(select(.type == "assistant" and .operationType != "Reasoning")
      | (.content | if type == "string" then . elif type == "array" then map(.text? // "") | join("") else "" end))
    | join("\n")' < <(tail -n 1000 -- "$(dirname -- "$f")/messages.jsonl") 2>/dev/null || true
}

set_summary() {
  local text reply
  [[ $2 == done ]] || return 0
  reply="$(jq -r '.last_assistant_message // ""' <<<"$3")"
  if [[ -z $reply ]]; then
    reply="$(jq -r '.session_id // ""' <<<"$3")"
    [[ -z $reply ]] || reply="$(kiro_last_reply "$reply")"
  fi
  [[ $reply == *SUMMARY:* ]] || return 0
  text="$(grep '^[*`]*SUMMARY:' <<<"$reply" | tail -1 |
    sed 's/^[*`]*SUMMARY:[*`]* *//; s/[*`]*$//')"
  [[ -n $text ]] || return 0
  tmux set -w -t "$1" @agent_summary "$(tr -d '\000-\037' <<<"$text" | cut -c1-240)"
}

# Kiro's SessionStart: no title flag exists, so the id is stored under the window
# name. The pane option also tells wait_ready the TUI is up (mm included).
hook_session() {
  local id cwd name
  id="$(jq -r '.session_id // ""' <<<"$1")"
  cwd="$(jq -r '.cwd // ""' <<<"$1")"
  [[ -n $id ]] || return 0
  tmux set -p -t "$TMUX_PANE" @agent_session "$id"
  name="$(tmux display -p -t "$TMUX_PANE" '#{window_name}')"
  [[ $name != "$SELF_WINDOW" ]] || return 0
  AGENT=kiro remember "$name" "$id" "$cwd"
}

cmd_hook() {
  local state="$1" payload
  payload="$(cat)"
  [[ -n ${TMUX_PANE:-} && $(tmux display -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null) == "$SESSION" ]] || return 0
  if [[ $state == session ]]; then
    hook_session "$payload"
    return 0
  fi
  # Called as waiting (permission) or asking (AskUserQuestion), a box is open;
  # anything else (prompt, tool done, stop) means it closed.
  if [[ $state == waiting || $state == asking ]]; then
    tmux set -w -t "$TMUX_PANE" @agent_box 1
  else
    tmux set -wu -t "$TMUX_PANE" @agent_box
  fi
  set_state "$TMUX_PANE" "$state"
  set_summary "$TMUX_PANE" "$state" "$payload" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# Dispatch
# -----------------------------------------------------------------------------

# Windows spawned by this script carry MIDDLEMAN_WORKER=1 and may only report
# states. The mm, the user's shells and hand-opened windows are unmarked and may
# run every command.
if [[ ${MIDDLEMAN_WORKER:-} == 1 ]]; then
  case "${1:-}" in
  hook | _run)
    cmd="$1"
    shift
    "cmd_$cmd" "$@"
    ;;
  *)
    die "this session was spawned by the middleman; ask it with prefix a, then m"
    ;;
  esac
else
  case "${1:-}" in
  spawn | find | name | send | key | peek | list | summary | kill | restart | _restart | _run | session | serve | unserve | ask | menu | _menu | hook | adopt | source | backend | search | open)
    cmd="$1"
    shift
    "cmd_$cmd" "$@"
    ;;
  *)
    usage
    exit 1
    ;;
  esac
fi
