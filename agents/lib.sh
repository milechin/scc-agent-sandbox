#!/bin/bash
# agents/lib.sh — shared by the agent launchers (scc-claude, ...). SOURCED, not executed.
#
# An agent launcher is a few lines of settings plus `scc_agent_launch "$@"`. It turns those
# settings into FLAGS for `scc-sandbox run` and never composes an argv itself, which is what keeps
# "what the gate verified is what runs" true. The sandbox config (scc-sandbox.conf) stays about
# the sandbox; everything about one particular agent lives in that agent's launcher.
#
# The launcher sets, before calling scc_agent_launch:
#   AGENT_NAME         label, used in messages
#   AGENT_EXECUTABLE   the agent's executable (a binary or a script); required
#   AGENT_ARGS         array of arguments it is always started with (may be empty)
#   TOKEN_FILE         a mode-600 file holding the agent's token (optional)
#   TOKEN_ENV          the environment variable the agent reads the token from (with TOKEN_FILE)
#   AGENT_AUTOBIND     array of instruction directories to mount from the start directory
#
# Usage of a launcher:
#   scc-claude --config my.conf --workdir ~/proj            # the agent, live on your terminal
#   scc-claude --config my.conf --workdir ~/proj -- -p hi   # arguments after -- go to the agent
#   scc-claude --config my.conf --workdir ~/proj --cmd 'claude -p hi'   # scripted, output captured
# Everything before `--` is handed to `scc-sandbox run` unchanged.

scc_agent_launch() {
  local here sandbox a
  here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
  sandbox=$here/../scc-sandbox
  [ -x "$sandbox" ] || { echo "${AGENT_NAME:-agent}: cannot find scc-sandbox at $sandbox" >&2; return 1; }
  [ -n "${AGENT_NAME:-}" ] && [ -n "${AGENT_EXECUTABLE:-}" ] || {
    echo "agent launcher: AGENT_NAME and AGENT_EXECUTABLE must be set" >&2; return 1; }
  [ -x "$AGENT_EXECUTABLE" ] || {
    echo "$AGENT_NAME: AGENT_EXECUTABLE is not an executable file: $AGENT_EXECUTABLE" >&2; return 1; }

  # Split the arguments: before `--` for scc-sandbox, after it for the agent.
  local pre=() post=() have_mode=0 seen_dd=0
  for a in "$@"; do
    if [ "$seen_dd" = 1 ]; then post+=( "$a" )
    elif [ "$a" = -- ]; then seen_dd=1
    else
      pre+=( "$a" )
      case "$a" in --cmd|--shell) have_mode=1 ;; esac
    fi
  done
  if [ "$have_mode" = 1 ] && [ "${#post[@]}" -gt 0 ]; then
    echo "$AGENT_NAME: give agent arguments after -- OR your own --cmd/--shell, not both" >&2; return 1
  fi

  local fl=()

  # The sandbox replaces your real $HOME with an empty one, so an agent installed under it is
  # simply absent (rc=127). Bind the real file in at the same path and put its directory on the
  # sandbox's PATH. readlink -f: binding a symlink would leave it dangling.
  case "$AGENT_EXECUTABLE" in
    "$HOME"/*) fl+=( --ro-bind "$(readlink -f "$AGENT_EXECUTABLE"):$AGENT_EXECUTABLE" ) ;;
  esac
  fl+=( --setenv "PREPEND_PATH=$(dirname "$AGENT_EXECUTABLE")" )

  # The credential: read from its file into THIS process's environment and handed over by
  # NAME. It is never an argument of any command, so it is not in `ps`, argv.txt or run.meta.
  if [ -n "${TOKEN_FILE:-}" ]; then
    [ -n "${TOKEN_ENV:-}" ] || { echo "$AGENT_NAME: TOKEN_FILE is set but TOKEN_ENV is not" >&2; return 1; }
    [[ $TOKEN_ENV =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "$AGENT_NAME: TOKEN_ENV '$TOKEN_ENV' is not a variable name" >&2; return 1; }
    [ -f "$TOKEN_FILE" ] && [ -r "$TOKEN_FILE" ] || {
      echo "$AGENT_NAME: TOKEN_FILE is not a readable file: $TOKEN_FILE" >&2; return 1; }
    case "$(stat -c %a "$TOKEN_FILE" 2>/dev/null)" in
      ?00) ;;
      *) echo "$AGENT_NAME: WARNING: $TOKEN_FILE is readable by others; chmod 600 it" >&2 ;;
    esac
    local _tok
    _tok=$(<"$TOKEN_FILE")
    [ -n "$_tok" ] || { echo "$AGENT_NAME: TOKEN_FILE is empty: $TOKEN_FILE" >&2; return 1; }
    export "$TOKEN_ENV=$_tok"
    unset _tok
    fl+=( --pass-env "$TOKEN_ENV" )
  fi

  for a in "${AGENT_AUTOBIND[@]:-}"; do
    [ -n "$a" ] && fl+=( --autobind "$a" )
  done

  # Start the agent live on your terminal unless you named your own --cmd/--shell. Shell-quoted
  # so an argument with a space or a quote reaches the agent as written.
  if [ "$have_mode" = 0 ]; then
    local argv=( "$AGENT_EXECUTABLE" )
    [ "${#AGENT_ARGS[@]}" -eq 0 ] || argv+=( "${AGENT_ARGS[@]}" )
    [ "${#post[@]}" -eq 0 ] || argv+=( "${post[@]}" )
    fl+=( --shell --cmd "$(printf '%q ' "${argv[@]}")" )
  fi

  if [ "${#pre[@]}" -gt 0 ]; then
    exec "$sandbox" run "${pre[@]}" "${fl[@]}"
  fi
  exec "$sandbox" run "${fl[@]}"
}
