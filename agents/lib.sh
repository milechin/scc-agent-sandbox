#!/bin/bash
# agents/lib.sh — the agent-settings loader. SOURCED by scc-sandbox, never executed.
#
# An agent is a small settings file (agents/claude.sh, agents/TEMPLATE.sh). `scc-sandbox run
# --agent claude` sources it and turns its settings into the same flags you could give by hand,
# so the sandbox is still composed in one place and the gate verifies exactly what runs. The
# sandbox config (scc-sandbox.conf) stays about the sandbox; everything about one agent is here.
#
# A settings file sets:
#   AGENT_NAME         label, used in messages
#   AGENT_EXECUTABLE   the agent's executable (a binary or a script); required. A relative path is
#                      relative to the settings file.
#   AGENT_ARGS         array of arguments it is always started with (may be empty)
#   TOKEN_FILE         a mode-600 file holding the agent's token (optional)
#   TOKEN_ENV          the variable the agent reads the token from (needed with TOKEN_FILE)
#   AGENT_AUTOBIND     array of instruction directory names to mount from the start directory
#
# `--agent NAME` is looked up in THIS clone's agents/ directory only, never in the current or the
# working directory: the file is sourced shell, and the agent can write the workdir, so a lookup
# there would let it plant code that runs with your credentials. `--agent ./path/file.sh`
# (anything containing a /) names a file explicitly.

# scc_agent_load SPEC MODE EXTRA_ARGS...
#   SPEC  an agent name or a path; MODE is run or verify (verify never reads the token).
# Appends to the caller's RO_BINDS, SANDBOX_SETENV, A_PASS and A_AUTOBIND, exports the token into
# the caller's environment (by name only; never on a command line), and sets AGENT_START_CMD to
# the shell-quoted command line that starts the agent. Dies (the caller's die) on a bad setting.
scc_agent_load() {
  local spec=$1 mode=$2 file a; shift 2
  local post=( "$@" )
  if [[ $spec == */* ]]; then file=$(abs "$spec" "$PWD")
  else
    [[ $spec =~ ^[A-Za-z0-9_-]+$ ]] || die "--agent '$spec' is not an agent name or a path"
    file=$HERE/agents/$spec.sh
  fi
  [ -f "$file" ] || die "no such agent settings file: $file (agents available: $(cd "$HERE/agents" 2>/dev/null && ls *.sh 2>/dev/null | grep -v '^lib.sh$\|^TEMPLATE.sh$' | sed 's/\.sh$//' | tr '\n' ' '))"

  # Every setting initialised first, so a variable of the same name in your environment cannot
  # leak in as if the file had set it.
  AGENT_NAME=""; AGENT_EXECUTABLE=""; AGENT_ARGS=(); TOKEN_FILE=""; TOKEN_ENV=""; AGENT_AUTOBIND=()
  # shellcheck disable=SC1090
  set +u; . "$file"; set -u
  [ -n "$AGENT_NAME" ] || AGENT_NAME=$(basename "$file" .sh)
  [ -n "$AGENT_EXECUTABLE" ] || die "$file: AGENT_EXECUTABLE is not set"
  AGENT_EXECUTABLE=$(abs "$AGENT_EXECUTABLE" "$(dirname "$file")")
  [ -x "$AGENT_EXECUTABLE" ] || die "$AGENT_NAME: AGENT_EXECUTABLE is not an executable file: $AGENT_EXECUTABLE"

  # The sandbox replaces your real $HOME, so an agent installed under it is simply absent
  # (rc=127). Bind the real file in at the same path and put its directory on the sandbox's PATH.
  # readlink -f: binding a symlink would leave it dangling.
  case "$AGENT_EXECUTABLE" in
    "$HOME"/*) RO_BINDS+=( "$(readlink -f "$AGENT_EXECUTABLE"):$AGENT_EXECUTABLE" ) ;;
  esac
  SANDBOX_SETENV+=( "PREPEND_PATH=$(dirname "$AGENT_EXECUTABLE")" )

  # The credential: read from its file into THIS process's environment and handed over by NAME.
  # `verify` runs nothing as the agent, so it does not read the file at all.
  if [ -n "$TOKEN_FILE" ]; then
    [ -n "$TOKEN_ENV" ] || die "$AGENT_NAME: TOKEN_FILE is set but TOKEN_ENV is not"
    valid_name "$TOKEN_ENV" || die "$AGENT_NAME: TOKEN_ENV '$TOKEN_ENV' is not a variable name"
    TOKEN_FILE=$(abs "$TOKEN_FILE" "$(dirname "$file")")
    A_PASS+=( "$TOKEN_ENV" )
    if [ "$mode" = run ]; then
      [ -f "$TOKEN_FILE" ] && [ -r "$TOKEN_FILE" ] || die "$AGENT_NAME: TOKEN_FILE is not a readable file: $TOKEN_FILE"
      case "$(stat -c %a "$TOKEN_FILE" 2>/dev/null)" in
        ?00) ;;
        *) echo "scc-sandbox: WARNING: $TOKEN_FILE is readable by others; chmod 600 it" >&2 ;;
      esac
      local _tok; _tok=$(<"$TOKEN_FILE")
      [ -n "$_tok" ] || die "$AGENT_NAME: TOKEN_FILE is empty: $TOKEN_FILE"
      export "$TOKEN_ENV=$_tok"
      unset _tok
    fi
  fi

  for a in "${AGENT_AUTOBIND[@]:-}"; do
    [ -n "$a" ] || continue
    [[ $a =~ ^[A-Za-z0-9._-]+$ ]] || die "$AGENT_NAME: AGENT_AUTOBIND '$a' is not a directory name"
    A_AUTOBIND+=( "$a" )
  done

  # What `run` starts when you give no --cmd/--shell: the executable, its settings' arguments,
  # then the ones after `--`; shell-quoted so a space or a quote reaches the agent as written.
  local argv=( "$AGENT_EXECUTABLE" )
  [ "${#AGENT_ARGS[@]}" -eq 0 ] || argv+=( "${AGENT_ARGS[@]}" )
  [ "${#post[@]}" -eq 0 ] || argv+=( "${post[@]}" )
  AGENT_START_CMD=$(printf '%q ' "${argv[@]}")
}
