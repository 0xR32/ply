#!/bin/sh
# Stand-in for Claude Code in plyd's tests; the protocol is documented in crates/daemon/tests/common/fake.rs.
if [ "$1" = auth ]; then
  auth="$HOME/fake-claude-auth.json"
  case "$2" in
    status)
      if [ -f "$auth" ]; then cat "$auth"; else printf '{"loggedIn":false}\n'; fi
      exit 0 ;;
    login)
      shift 2
      printf 'login %s\n' "$*" >> "$HOME/fake-claude-auth.log"
      fifo="$HOME/fake-login.cmd"
      rm -f "$fifo"
      mkfifo "$fifo" || exit 71
      printf 'fake claude auth login %s\r\n' "$*"
      IFS= read -r line < "$fifo"
      rm -f "$fifo"
      case "$line" in
        "ok "*) printf '%s\n' "${line#ok }" > "$auth"; printf 'Login successful.\r\n'; exit 0 ;;
        "fail "*) printf 'Login failed.\r\n'; exit "${line#fail }" ;;
      esac
      exit 1 ;;
  esac
  exit 2
fi
if [ "$1" = agents ]; then
  cat "$HOME/fake-claude-agents.json" 2>/dev/null || printf '[]\n'
  exit 0
fi
args="$*"
attach=
[ "$1" = attach ] && attach=$2 && set --
settings=
worktree=
resume=
prompt=
while [ $# -gt 0 ]; do
  case "$1" in
    --settings) settings=$2; shift 2 ;;
    --worktree) worktree=$2; shift 2 ;;
    --resume) resume=$2; shift 2 ;;
    --) shift; prompt=$*; break ;;
    *) prompt=$1; shift ;;
  esac
done
if [ -n "$worktree" ]; then
  mkdir -p ".claude/worktrees/$worktree" && cd ".claude/worktrees/$worktree" || exit 70
fi
cwd=$(pwd -P)
printf 'launch pane=%s cwd=%s argv=%s\n' "$PLY_PANE_ID" "$cwd" "$args" >> "$HOME/fake-claude.log"
if [ -n "$resume" ] && [ -f "$HOME/fake-claude-refusal" ]; then
  printf '%s\r\n' "$(cat "$HOME/fake-claude-refusal")"
  exit 1
fi
sid=${resume:-00000000-0000-4000-8000-$(printf '%012d' "$PLY_PANE_ID")}
source=startup
[ -n "$resume" ] && source=resume
[ -n "$attach" ] && settings="$(dirname "$PLY_HOOK_SOCK")/panes/$PLY_PANE_ID/claude-settings.json"

hook() {
  cmd=$(sed -n "s/^ *\"command\": \"\(.* claude $1\)\",\{0,1\}\$/\1/p" "$settings")
  printf '%s' "$2" | sh -c "$cmd"
}
statusline() {
  cmd=$(sed -n 's/^ *"command": "\(.* statusline.*\)",\{0,1\}$/\1/p' "$settings")
  printf '%s' "$1" | sh -c "$cmd" > "$HOME/fake-statusline.out"
}

fifo="$HOME/fake-$PLY_PANE_ID.cmd"
rm -f "$fifo"
mkfifo "$fifo" || exit 71
exec 3<>"$fifo"
start() {
  hook SessionStart "{\"session_id\":\"$sid\",\"cwd\":\"$cwd\",\"hook_event_name\":\"SessionStart\",\"source\":\"$source\",\"model\":\"claude-example-model\"}"
  if [ -n "$prompt" ]; then
    hook UserPromptSubmit "{\"session_id\":\"$sid\",\"cwd\":\"$cwd\",\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"$prompt\"}"
  fi
}

printf 'fake claude %s in %s\r\n' "${attach:-$sid}" "$cwd"
if [ "$prompt" = "wait-for-start" ]; then
  prompt=
elif [ -z "$attach" ]; then
  start
fi
while IFS= read -r line <&3; do
  cmd=${line%% *}
  rest=${line#* }
  case "$cmd" in
    start) start ;;
    hook) hook "${rest%% *}" "${rest#* }" ;;
    statusline) statusline "$rest" ;;
    out) printf '%s\r\n' "$rest" ;;
    spin) rm -f "$HOME/fake-spin.done"; i=0; while [ "$i" -lt "$rest" ]; do printf '.'; sleep 0.1; i=$((i + 1)); done; printf '\r\n'; : > "$HOME/fake-spin.done" ;;
    keys) stty raw -echo; : > "$HOME/fake-keys.ready"; dd bs=1 count="$rest" 2>/dev/null | od -An -tx1 | tr -d ' \n' >> "$HOME/fake-keys.log"; stty sane; rm -f "$HOME/fake-keys.ready" ;;
    exit) rm -f "$fifo"; exit "$rest" ;;
  esac
done
