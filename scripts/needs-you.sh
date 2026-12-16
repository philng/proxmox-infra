#!/usr/bin/env bash
# Runs a command that needs a person (a password prompt, a sign-in code) in
# a tmux session you can attach to, so a Claude session without a terminal
# can start it and you answer it. What you type isn't shown to Claude:
# secrets are read without echo, and Claude only reads the screen.
#
#   scripts/needs-you.sh scripts/setup-bitwarden.sh   # start it
#   scripts/needs-you.sh --status                     # still running? last lines
#   scripts/needs-you.sh --stop                       # close the session
#
# Then, on this machine:      tmux attach -t needs-you
# or from another computer:   ssh -t <user>@<this machine> tmux attach -t needs-you
# Answer the prompts, then detach with Ctrl+B then D (or let it finish).
# One session at a time; NEEDS_YOU_SESSION picks another name.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
session=${NEEDS_YOU_SESSION:-needs-you}
command -v tmux >/dev/null || { echo "tmux isn't installed (brew install tmux, or apt install tmux)." >&2; exit 1; }

running() { tmux has-session -t "=$session" 2>/dev/null; }
pane() { tmux capture-pane -p -t "=$session:" -S "-$1"; }
finished() { grep -q '^\[needs-you\] finished with exit ' <<<"$(pane 200)"; }

case ${1:-} in
  "" | -h | --help)
    sed -n '2,16p' "$0"
    exit 0
    ;;
  --status)
    running || { echo "No $session session."; exit 0; }
    if finished; then
      echo "Finished. Last lines:"
    else
      echo "Still running (attach: tmux attach -t $session). Last lines:"
    fi
    pane 30 | sed -e '/^$/d' -e 's/^/  /'
    exit 0
    ;;
  --stop)
    running && tmux kill-session -t "=$session"
    exit 0
    ;;
esac

if running; then
  if finished; then
    tmux kill-session -t "=$session" # the last one finished; make room
  else
    echo "A $session session is still running. See: $0 --status" >&2
    exit 1
  fi
fi

# A person answers here, so the prompts must ask: drop Claude Code's marker
# and any yes given for an earlier run. The window stays open after the
# command ends, so its last lines and exit code can still be read.
# shellcheck disable=SC2016 # expanded by the inner bash
tmux new-session -d -s "$session" -c "$repo" -x 200 -y 50 \
  env -u CLAUDECODE -u ASK_NONINTERACTIVE -u ASK_YES \
  bash -c '"$@"; rc=$?; echo; echo "[needs-you] finished with exit $rc"; exec sleep 86400' needs-you "$@"
echo "Started in tmux session '$session': $*"
echo "Attach to answer it:  tmux attach -t $session"
echo "  (from another computer: ssh -t <user>@$(hostname -s) tmux attach -t $session)"
echo "Check on it:          $0 --status"
