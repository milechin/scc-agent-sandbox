# Running Claude Code in the sandbox

Part of the [scc-sandbox README](../README.md).

This section is specific to Claude Code; the core itself is agent-agnostic (see the end of
the section for another agent). Claude Code needs three things inside: its **binary**, its
**credential**, and its **instructions** (a `.claude/` in `--workdir` is found there as project scope; nothing
is mounted for it).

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
file; `--agent claude` (below) reads it only at launch. The token is a credential the agent holds
while it runs and the network is open, so see
[passing a credential](agent-settings.md#passing-a-credential-by-name) for what that does and
does not protect.

### 2. Run it

**With `--agent claude`, the executable and credential are two lines** at the top of
`agents/claude.sh`, and nothing needs exporting:

```bash
AGENT_EXECUTABLE=$HOME/.local/bin/claude             # bound in, put on PATH, and what it starts
AGENT_ARGS=( )                                       # optional: e.g. ( --model sonnet )
TOKEN_FILE=$HOME/.config/claude/claude-oauth-token   # a `claude setup-token` token
TOKEN_ENV=CLAUDE_CODE_OAUTH_TOKEN                    # the variable Claude Code reads it from
```

```bash
scc-sandbox --config my.conf --workdir ~/myproj/code --agent claude                    # interactive
scc-sandbox --config my.conf --workdir ~/myproj/code --agent claude -- -p "…"          # arguments for claude
scc-sandbox --config my.conf --workdir ~/myproj/code --agent claude --cmd 'claude -p "…"'   # scripted, captured
```

`my.conf` is the [sandbox config](../scc-sandbox.conf.example): image, mounts, masks. It knows
nothing about Claude. Anything before `--` goes to `scc-sandbox`; anything after goes to
Claude Code.

That is enough for both `claude -p` and the interactive TUI: the token logs you in. The
sandbox's home is **clean on purpose** — none of your local Claude settings are carried in — so
the TUI shows its first-run setup (the theme picker, and the folder-trust prompt the first time
it sees a directory) on each run.

**Without `--agent`** (flags only, no settings file), the same two needs are met like this:

```bash
cd /projectnb/<your-project>/my-agent                    # its ./.claude/skills is found (project scope)
IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
CLAUDE=$(readlink -f ~/.local/bin/claude)                # readlink -f: binding the symlink would dangle

export CLAUDE_CODE_OAUTH_TOKEN="$(cat ~/.config/claude/claude-oauth-token)"   # this shell only
scc-sandbox --image "$IMG" --workdir "$PWD" \
    --ro-bind "$CLAUDE:$HOME/.local/bin/claude" --setenv PREPEND_PATH=$HOME/.local/bin \
    --pass-env CLAUDE_CODE_OAUTH_TOKEN \
    --shell --cmd 'claude -p "install fftw 3.3.8" --allowedTools Bash'
```

`--pass-env` passes the variable by *name*: the value is never on a command line. What each
piece does:

| flag | `agents/claude.sh` setting | job |
|---|---|---|
| `--ro-bind` + `--setenv PREPEND_PATH` | `AGENT_EXECUTABLE` | puts the binary in the sandbox and on its `PATH` |
| `--pass-env` | `TOKEN_FILE` + `TOKEN_ENV` | the credential, passed by name |

**The agent binary must be bound in, or the run fails with `command not found` (rc=127).**
The sandbox replaces your real `$HOME`, so `~/.local/bin/claude` does not exist inside it.
`--agent` does this for you (from `AGENT_EXECUTABLE`). Claude Code's installer leaves `~/.local/bin/claude` as a
symlink to a single native binary, so bind the *resolved* file (`readlink -f`); binding the
symlink itself would leave it dangling inside. A version upgrade changes the symlink target, so
resolve it at launch as above rather than hard-coding it. Measured with Claude Code 2.1.348:
`claude --version` runs in the sandbox, and `claude -p` authenticates from the environment
token alone. See [passing a credential](agent-settings.md#passing-a-credential-by-name).

The private `$HOME` starts empty, so Claude Code re-runs first-time setup on every run: the
theme picker, and the folder-trust prompt. The token (measured) satisfies the login itself, and
`claude -p` skips the setup screens. This is deliberate: the sandbox does not inherit your local
settings, so a run is not contaminated by them.

Verified with Claude Code 2.1.348: `claude -p` and the interactive TUI authenticate inside the
sandbox from the environment token alone.
For an API key instead, export `ANTHROPIC_API_KEY` and add `--pass-env ANTHROPIC_API_KEY`, and empty `TOKEN_FILE` in your copy of the agent file.

**Which images it runs on.** The gate passes on every SCC image tried, but Claude Code needs
glibc 2.15 or newer: `scc-centos7-2023-06-01`, `scc-ubuntu-18.04-2019-04-08` and
`scc-ubuntu-16.04-2018-03-08` ran `claude --version`; `scc-centos6-2020-01-07` fails with
`GLIBC_2.14 not found`.

For another agent, copy `agents/TEMPLATE.sh`: the same settings, different values.

Scripted output lands in `$OUT/agent.stdout` / `agent.stderr`, with `run.meta` and
`argv.txt` recording exactly what ran.

## Loading a plugin (`--plugin-dir`)

Claude Code loads a plugin with `--plugin-dir DIR`. Inside the sandbox that takes two things:
the argument, and the plugin directory bound in read-only (the sandbox mounts no site
directories, so `/projectnb/...` is absent until you bind it). Both already work with the
generic flags. Example: the `install_agent` plugin and the wiki clone its references read:

```bash
P=/projectnb/dvm-rcs/projects/git/install_agent
W=/projectnb/dvm-rcs/projects/git/software_installation.wiki
scc-sandbox --config my.conf --workdir ~/myproj/code --agent claude \
    --ro-bind $P:$P --ro-bind $W:$W -- --plugin-dir $P
scc-sandbox ...same... -- --plugin-dir $P -p "/install-agent:scc-install-from-source …"   # scripted
```

To avoid retyping the binds, put them in your own config: `RO_BINDS=( "$P:$P" "$W:$W" )`
(your config is sourced shell, so the variables work there too). `--plugin-dir` stays on the
command line, or in `AGENT_ARGS` of your own copy of `agents/claude.sh`.

Measured with Claude Code 2.1.348 and the CentOS 7 image: the plugin loads (1 skill and 1
sub-agent from the read-only directory), and a write into it fails with `EROFS`. Things to know:

- **Read-only is a feature:** the agent cannot edit its own skills or references.
- **Plugin components are namespaced**, so the skill is `/install-agent:scc-install-from-source`
  and the sub-agent `install-agent:scc-build`. A plain `claude` in the directory no longer finds them.
- **Generate anything the plugin writes first, on the host.** `references/wiki-index.md` is
  rebuilt by `scripts/wiki-sync.sh index`, which cannot write under a read-only bind; run it
  before the sandboxed session.
- **The plugin's `wiki-sync.sh info` fails on the CentOS 7 image:** it uses `git -C`, and that
  image's git (1.8) has no `-C`. The wiki files themselves are readable. Use an image with a
  newer git, or change the script.
