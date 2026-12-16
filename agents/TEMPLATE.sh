# Template for another agent. Copy to agents/<agent>.sh and edit, then run:
#   scc-sandbox run --config my.conf --workdir DIR --agent <agent> [-- agent arguments]
# (or keep your copy anywhere and give its path: --agent ./my-agent.sh). See agents/lib.sh.

AGENT_NAME=myagent
AGENT_EXECUTABLE=$HOME/.local/bin/myagent   # the agent's executable
AGENT_ARGS=( )                              # arguments it always starts with
TOKEN_FILE=                                 # a mode-600 file holding its token (empty: none)
TOKEN_ENV=                                  # the variable the agent reads the token from
AGENT_AUTOBIND=( )                          # instruction dirs to mount from the working dir, e.g. ( .gemini )
