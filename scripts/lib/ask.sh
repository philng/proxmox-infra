# shellcheck shell=bash
# Prompts that never hang. Every script that asks something sources this:
#
#   . "$repo/scripts/lib/ask.sh"
#
# A script only asks when a person can answer: stdin is a terminal,
# /dev/tty opens, and it isn't running under Claude Code (CLAUDECODE is set
# there, e.g. in a Remote Control session) or with ASK_NONINTERACTIVE=1.
# Otherwise each helper answers on its own or stops at once (exit 3) with a
# line starting "NEEDS YOU:" that says what it wanted and how to give it:
#
#   ask_yn QUESTION [Y|N]   yes/no. Without a person: ASK_YES=1 answers yes
#                           (set it only after the change was approved),
#                           otherwise it stops.
#   ask_value PROMPT DEFAULT HINT
#                           a plain value. Without a person: the default if
#                           there is one, otherwise it stops and prints HINT
#                           (e.g. "re-run with --node <address>").
#   ask_secret PROMPT [KEY] a secret, never echoed. Without a person it prints
#                           nothing (the caller's "skipped") and says to add
#                           KEY in the Bitwarden app instead. A secret is
#                           never passed through Claude.
#   ask_person WHAT         for a step only a person can do (a password
#                           prompt, a browser sign-in): returns when a person
#                           is there, otherwise stops and suggests running the
#                           script through scripts/needs-you.sh.
#
# ASK_INTERACTIVE=1 forces asking (a person at a terminal inside Claude Code).

ask_can_prompt() {
  [[ "${ASK_INTERACTIVE:-}" == 1 ]] && return 0
  [[ "${ASK_NONINTERACTIVE:-}" == 1 || -n "${CLAUDECODE:-}" ]] && return 1
  [[ -t 0 ]] || return 1
  { : </dev/tty; } 2>/dev/null
}

ask_stop() { # what, how
  printf '\nNEEDS YOU: %s\n  %s\n' "$1" "$2" >&2
  exit 3
}

ask_yn() { # question [Y|N]
  local q=$1 def=${2:-N} ans hint="[y/N]"
  [[ "$def" == Y ]] && hint="[Y/n]"
  if [[ "${ASK_YES:-}" == 1 ]]; then
    echo "    $q yes (ASK_YES=1)" >&2
    return 0
  fi
  ask_can_prompt || ask_stop "a yes/no answer: $q" \
    "Re-run with ASK_YES=1 once that's approved, or run it in a terminal."
  read -r -p "    $q $hint " ans </dev/tty
  if [[ "$def" == Y ]]; then [[ ! "$ans" =~ ^[Nn] ]]; else [[ "$ans" =~ ^[Yy] ]]; fi
}

ask_value() { # prompt default hint
  local v
  if ! ask_can_prompt; then
    [[ -n "$2" ]] && { printf '%s' "$2"; return 0; }
    ask_stop "a value: $1" "$3"
  fi
  read -r -p "$1${2:+ [$2]}: " v </dev/tty
  printf '%s' "${v:-$2}"
}

ask_secret() { # prompt [bitwarden key]
  local v
  if ! ask_can_prompt; then
    echo "    No terminal, so not asking for: $1" >&2
    [[ -n "${2:-}" ]] && echo "    Add it in the Bitwarden app as $2 (proxmox-infra project), then re-run." >&2
    return 0
  fi
  read -r -s -p "$1: " v </dev/tty
  echo >&2
  printf '%s' "$v"
}

ask_person() { # what needs a person
  ask_can_prompt && return 0
  ask_stop "$1" \
    "Run it where you can type: scripts/needs-you.sh $(basename "$0") ..., then attach with: tmux attach -t needs-you"
}
