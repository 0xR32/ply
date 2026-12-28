#!/bin/sh
# Stand-in for Codex in plyd's tests; the protocol is documented in crates/daemon/tests/common/fake.rs.
if [ "$1" = login ]; then
  printf '%s\n' "$*" >> "$HOME/fake-codex-auth.log"
  fifo="$HOME/fake-login.cmd"
  rm -f "$fifo"
  mkfifo "$fifo" || exit 71
  printf 'fake codex %s\r\n' "$*"
  IFS= read -r line < "$fifo"
  rm -f "$fifo"
  home=${CODEX_HOME:-$HOME/.codex}
  case "$line" in
    "ok "*) mkdir -p "$home" && printf '%s\n' "${line#ok }" > "$home/auth.json"; printf 'Successfully logged in\r\n'; exit 0 ;;
    "fail "*) printf 'Login failed.\r\n'; exit "${line#fail }" ;;
  esac
  exit 1
fi
args="$*"
hook=
resume=
prompt=
while [ $# -gt 0 ]; do
  case "$1" in
    -c)
      case "$2" in notify=*) hook=$(printf '%s' "$2" | sed -n 's/^notify=\["\(.*\)","codex"\]$/\1/p') ;; esac
      shift 2 ;;
    resume) resume=$2; shift 2 ;;
    --) shift; prompt=$*; break ;;
    *) prompt=$1; shift ;;
  esac
done
cwd=$(pwd -P)
printf 'launch pane=%s cwd=%s argv=%s\n' "$PLY_PANE_ID" "$cwd" "$args" >> "$HOME/fake-codex.log"
home=${CODEX_HOME:-$HOME/.codex}
thread=${resume:-00000000-0000-7000-8000-$(printf '%012d' "$PLY_PANE_ID")}
rollout=
forked=
if [ -n "$resume" ]; then
  rollout=$(find "$home/sessions" -name "rollout-*-$resume.jsonl" 2>/dev/null | head -n 1)
fi

record() {
  printf '%s\n' "$1" >> "$rollout"
}

session() {
  dir="$home/sessions/$(date +%Y/%m/%d)"
  mkdir -p "$dir"
  rollout="$dir/rollout-$(date +%Y-%m-%dT%H-%M-%S)-$thread.jsonl"
  record "{\"timestamp\":\"$(date -u +%Y-%m-%dT%H:%M:%S.000Z)\",\"ordinal\":0,\"type\":\"session_meta\",\"payload\":{\"id\":\"$thread\",\"session_id\":\"$thread\",\"cwd\":\"$cwd\",\"cli_version\":\"0.156.1\"$forked}}"
}

notify() {
  "$hook" codex "{\"type\":\"agent-turn-complete\",\"thread-id\":\"$1\",\"turn-id\":\"00000000-0000-7000-8000-00000000ffff\",\"cwd\":\"$cwd\",\"last-assistant-message\":\"done\"}"
}

fifo="$HOME/fake-$PLY_PANE_ID.cmd"
rm -f "$fifo"
mkfifo "$fifo" || exit 71
exec 3<>"$fifo"
printf 'fake codex %s in %s\r\n' "$thread" "$cwd"
while IFS= read -r line <&3; do
  cmd=${line%% *}
  rest=${line#* }
  [ "$rest" = "$line" ] && rest=
  case "$cmd" in
    session) session ;;
    newthread) thread=$rest; forked=; session ;;
    cd) forked=",\"source\":\"cli\",\"forked_from_id\":\"$thread\""; thread=${rest%% *}; cwd=${rest#* }; session ;;
    record) record "$rest" ;;
    turn) record "{\"type\":\"event_msg\",\"payload\":{\"type\":\"${rest%% *}\",\"turn_id\":\"${rest#* }\"}}" ;;
    notify) notify "${rest:-$thread}" ;;
    osc9) printf '\033]9;%s\007' "$rest" ;;
    out) printf '%s\r\n' "$rest" ;;
    exit) rm -f "$fifo"; exit "$rest" ;;
  esac
done
