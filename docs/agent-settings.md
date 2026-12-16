# Per-agent settings and credentials

Part of the [scc-sandbox README](../README.md). Covers keeping an agent's own prior runs out of
its view (`MASKS`), where it finds its instructions, and passing a credential. Settings here are
config keys, with flags for one-off changes; environment variables are not read.

## Hiding the agent's own prior runs (`MASKS`)

`$OUT` defaults to `$PWD/sandbox_files/<name>-<stamp>/`, so an agent launched from its own
repository accumulates its history there — and that directory is under `/projectnb`,
which the site bind list sweeps in read-only. The first run is clean. Every run after
it can read the last one's `run.meta` and `argv.txt` (for the software-test workload, both name `VER` and `PRIOR_VER`)
and `homedir/.claude/**/*.jsonl`, the previous attempt's full transcript. The same goes
for a second test harness in that repo and its `cases/`.

`lib/sandbox.sh` masks only *itself*, so nothing in this harness knows those paths. When the run
directory lies inside `--workdir`, `scc-sandbox` masks it for you (and says so in `run.meta`).
Anything else of that kind, such as a second test harness, goes in the config:

```bash
MASKS=( $CONFIG_DIR/sandbox_files $CONFIG_DIR/tests )     # in scc-sandbox.conf
```
```bash
scc-sandbox run --config my.conf --workdir ~/proj \
    --out /projectnb/dvm-rcs/temp/runs/my-run-$(date +%Y%m%d-%H%M%S)
```

**`--out` must then live outside the masked tree.** The run directory is bound back
over a mask only when it sits under this harness (`SANDBOX_SELF_DIR`), so a `$OUT`
inside `$PWD/sandbox_files` would be masked along with the rest and the workspace would come
back read-only. That fails loudly — the gate's "workspace is writable" check flips to
`ro` and the run refuses to start — but the fix is to put `--out` elsewhere, as above.

Why this belongs in the sandbox config and not in a workload: a workload describes its *task*
(for software-test, a package) and has to stay reusable against anyone's agent, so one
particular checkout's path does not belong in it. A workload's `--mask` (and `BLIND_PATHS` in a
software-test case) is for answer surfaces belonging to the **task**; the `MASKS` in your config
are for ones belonging to the **agent**.

A mask whose source does not exist is skipped, since an absent path is legitimate on a
host that lacks it — but never silently: the gate prints `requested mask absent, NOT
applied`, `scc-sandbox run` warns, and `run.meta` records `masked` and
`mask_skipped`. The gate also counts entries inside every applied mask, so these are
verified from within the container rather than trusted by construction.

**Where an agent finds its instructions — the automatic version.** Run from a directory
containing a `.claude/`, and each populated subdirectory of it is mounted read-only at
the matching place under the private `$HOME`:

```
./.claude/skills  ->  $HOME/.claude/skills   (read-only)
./.claude/agents  ->  $HOME/.claude/agents   (read-only)
```

So `cd <agent repo>; scc-sandbox run --config my.conf --agent claude` needs nothing extra: the agent
finds its instructions at user scope from any working directory. The banner lists what
was picked up, and `run.meta` records it as `autobound=`.

Note what is deliberately *not* bound. **Subdirectories, never `.claude` itself** —
binding the parent read-only would leave the agent unable to write its own state, and
Claude Code writes settings, todos and transcripts into `~/.claude`, so it would fail
to start and the transcript you were collecting would never exist. **Loose files** such
as `settings.json` or `CLAUDE.md` are skipped too: they are project-scope, and binding
them at user scope changes their meaning. **Empty subdirectories** are skipped, as the
bind would provide nothing.

The core mounts nothing by default. An agent's settings file asks for its directory (`agents/claude.sh` sets
`AGENT_AUTOBIND=( .claude )`, which becomes `--autobind .claude`); `AUTOBIND_DIRS` in the sandbox
config or `--autobind NAME` add more, e.g. `--autobind .myagent` for another agent.

## Passing a credential by name

```bash
# agents/claude.sh: the token lives in a mode-600 file, read at launch and passed in by name
TOKEN_FILE=$HOME/.config/claude/claude-oauth-token
TOKEN_ENV=CLAUDE_CODE_OAUTH_TOKEN
# or, for a one-off, a variable already in your shell: scc-sandbox run … --pass-env ANTHROPIC_API_KEY
```

For a one-off, `--pass-env NAME` passes a variable that is set in your shell (the *name* goes on
the command line, never the value). Each name that is set is forwarded through the `-e` clean
environment. Opt-in, no default.

**Why the value is exported rather than put on the command line.** The sandbox's
environment is handed over as arguments to `env`, and an argument is visible to every
user on the node through `ps` and is written to `argv.txt` in the run directory. An
exported `SINGULARITYENV_<name>` travels in the environment instead. Only the **names**
are ever recorded (`pass_env=` in `run.meta`); the gate checks the variable is set
inside by counting, never printing. Names are validated first — a name like
`a[$(cmd)]` is refused and listed under `pass_env_missing=`, not expanded.

**What this does not protect.** The agent holds the value, and the sandbox does not
isolate the network (see [Known limits](../README.md#known-limits)), so a prompt-injected agent can
send it anywhere. Prefer a scoped credential you can revoke. For Claude Code, per its
documentation:

- A subscription does **not** include an API key. API keys come from the Anthropic
  Console and are billed per token, separately.
- `claude setup-token` prints a one-year OAuth token for `CLAUDE_CODE_OAUTH_TOKEN`,
  documented for CI and scripts. The docs do not say whether it can be revoked, and
  `--bare` ignores it.
- `ANTHROPIC_API_KEY` outranks it. Passing only the names you list means a key in your
  own shell is **not** carried in, which avoids a surprise per-token bill.
- The Claude Code legal page limits subscription OAuth to ordinary individual use. A
  service run for other people should use a Console API key instead.

Measured on the pilot image: with only `CLAUDE_CODE_OAUTH_TOKEN` passed this way and
no credential file bound, both `claude -p` and the interactive TUI log in inside the
sandbox (the TUI shows its first-run setup screens, since the home is clean).

**Where to keep the token:** a mode-600 file in your real home, e.g.
`~/.config/claude/claude-oauth-token`, read into the launcher's environment only at launch (by `--agent`). The
sandbox replaces `$HOME`, so the agent cannot see it. Not under `/project*` (bound
read-only into the sandbox when you mount it), not in the repo, and not exported from `~/.bashrc`, because
the variable outranks your saved `/login` and would change your normal Claude sessions.

**The manual version.** The shell starts in `$HOME`, not your repo,
so a project-scope agent finds nothing until you `cd` — and every repo path is
read-only inside, so it would then be working somewhere it cannot write. Mounting the
instructions into the private home avoids both (this is what the automatic version above does):

```bash
RO_BINDS=( "$R/.claude/skills:$HOME/.claude/skills"        # in the config, one entry each
           "$R/.claude/agents:$HOME/.claude/agents" )
```

They are then found from any cwd, leaving the writable workspace free to work in.
`$HOME/.claude` itself stays writable, so the agent can still write its own state.

