# Claude Code, for `scc-sandbox run --agent claude`. Settings only: sourced by scc-sandbox, which
# builds the sandbox flags from them (agents/lib.sh explains each).
#
#   scc-sandbox run --config ~/proj/scc-sandbox.conf --workdir ~/proj/code --agent claude
#   scc-sandbox run --config ~/proj/scc-sandbox.conf --workdir ~/proj/code --agent claude -- -p "summarise this repo"
#
# Everything about Claude lives HERE; the sandbox config is only about the sandbox. Edit the
# settings below, or copy this file and name it with --agent ./my-claude.sh. Create the token once
# with `claude setup-token` and keep it in a mode-600 file (docs/claude-code.md).

AGENT_NAME=claude
AGENT_EXECUTABLE=$HOME/.local/bin/claude             # where Claude Code installs itself
AGENT_ARGS=( )                                       # arguments it always starts with, e.g. ( --model sonnet )
TOKEN_FILE=$HOME/.config/claude/claude-oauth-token   # a `claude setup-token` token
TOKEN_ENV=CLAUDE_CODE_OAUTH_TOKEN                    # the variable Claude Code reads it from
AGENT_AUTOBIND=( .claude )                           # its skills/agents, found in the working directory
