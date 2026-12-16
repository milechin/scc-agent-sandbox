# Running Claude Code in the sandbox

Part of the [scc-sandbox README](../README.md).

This section is specific to Claude Code; the core itself is agent-agnostic (see the end of
the section for another agent). Claude Code needs three things inside: its **binary**, its
**credential**, and its **instructions** (`.claude/` in the directory you start from, mounted
automatically).

### 1. Create a subscription token (once)

Needs a Claude subscription. A subscription does not give you an API key, but it
can give you a long-lived OAuth token meant for scripts:

```bash
claude setup-token        # interactive: sign in in the browser; it prints a token once
```

Copy the token it prints (about one year's validity) and store it in a mode-600 file in your
real home, without it passing through a command line or your shell history:

```bash
umask 077; mkdir -p ~/.config/claude
read -rsp 'Paste token: ' T; echo; printf %s "$T" > ~/.config/claude/claude-oauth-token; unset T
chmod 600 ~/.config/claude/claude-oauth-token
```

Do **not** `export` it from `~/.bashrc`: the variable outranks your saved `/login`, so it would
change your ordinary Claude sessions. The sandbox replaces `$HOME`, so the agent cannot see this
file; `TOKEN_FILE` (below) reads it only at launch. The token is a credential the agent holds
while it runs and the network is open, so see
[SANDBOX_PASS_ENV](agent-settings.md#sandbox_pass_env-a-credential-by-environment) for what that does and
does not protect.

### 2. Run it

**With a config, the binary and credential are two lines** and nothing needs exporting:

```bash
AGENT_BIN=$HOME/.local/bin/claude                    # the binary, bound in and put on PATH
TOKEN_FILE=$HOME/.config/claude/claude-oauth-token   # a `claude setup-token` token
```

```bash
scc-sandbox run --config my.conf --workdir ~/myproj/code                       # interactive
scc-sandbox run --config my.conf --workdir ~/myproj/code --cmd 'claude -p "…"' # scripted
```

That is enough for both `claude -p` and the interactive TUI: the token logs you in. The
sandbox's home is **clean on purpose** — none of your local Claude settings are carried in — so
the TUI shows its first-run setup (the theme picker, and the folder-trust prompt the first time
it sees a directory) on each run.

**With flags and environment only** (no config), the same three needs are met like this:

```bash
S=/projectnb/<your-project>/scc-agent-sandbox            # the clone
cd /projectnb/<your-project>/my-agent                    # ./.claude/skills is picked up

export SANDBOX_AGENT_DIR=$HOME/.local                    # the binary; its bin/ goes on PATH
export CLAUDE_CODE_OAUTH_TOKEN="$(cat ~/.config/claude/claude-oauth-token)"   # this shell only
export SANDBOX_PASS_ENV=CLAUDE_CODE_OAUTH_TOKEN          # the NAME is passed in; see below

IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
"$S/scc-sandbox" run --image "$IMG" --work "$PWD/work" --shell           # by hand
"$S/scc-sandbox" run --image "$IMG" --work "$PWD/work" \
    --cmd 'claude -p "install fftw 3.3.8" --allowedTools Bash'           # or scripted
```

What the lines do:

| line | job | needed when |
|---|---|---|
| `SANDBOX_AGENT_DIR` | puts the binary in the sandbox | always, in some form (`AGENT_BIN` in a config) |
| `SANDBOX_PASS_ENV` + the token | the credential, passed by name | always (`TOKEN_FILE` in a config) |

**The agent binary must be bound in, or the run fails with `command not found` (rc=127).**
The sandbox replaces your real `$HOME`, so `~/.local/bin/claude` does not exist inside it.
`SANDBOX_AGENT_DIR` (above) binds a whole directory and puts its `bin/` on `PATH`. To bind
only the one file — Claude Code's installer leaves `~/.local/bin/claude` as a symlink to a
single native binary — use `SANDBOX_RO_BINDS` and call it by absolute path:

```bash
export SANDBOX_RO_BINDS="$(readlink -f ~/.local/bin/claude):$HOME/.local/bin/claude"
CLAUDE_CODE_OAUTH_TOKEN="$(cat ~/.config/claude/claude-oauth-token)" \
SANDBOX_PASS_ENV=CLAUDE_CODE_OAUTH_TOKEN \
"$S/scc-sandbox" run --image "$IMG" --cmd "$HOME/.local/bin/claude -p 'Reply AUTHOK'"
```

`readlink -f` matters: binding the symlink itself would leave it dangling inside. Measured
with Claude Code 2.1.348: `claude --version` runs in the sandbox, and `claude -p` authenticates
from the environment token alone. `PATH` inside is clean, which is why
the command is an absolute path. A version upgrade changes the symlink target, so
resolve it at launch as above rather than hard-coding it. See
[SANDBOX_PASS_ENV](agent-settings.md#sandbox_pass_env-a-credential-by-environment) for the token.

The private `$HOME` starts empty, so Claude Code re-runs first-time setup on every run: the
theme picker, and the folder-trust prompt. The token (measured) satisfies the login itself, and
`claude -p` skips the setup screens. This is deliberate: the sandbox does not inherit your local
settings, so a run is not contaminated by them.

Verified with Claude Code 2.1.348: `claude -p` and the interactive TUI authenticate inside the
sandbox from the environment token alone.
`SINGULARITYENV_ANTHROPIC_API_KEY` replaces the credential line if you use an API key.

For another agent, the same two settings apply with different values;
`SANDBOX_AUTOBIND_DIRS` changes the instruction directory name.

Scripted output lands in `$OUT/agent.stdout` / `agent.stderr`, with `run.meta` and
`argv.txt` recording exactly what ran — including `autobound=`, so a run says what it was given.

