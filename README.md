# scc-sandbox

A Singularity sandbox for running experimental or untrusted work on the BU SCC, and the
**workloads** that use it. The core gives you read-only site directories on request, a private
`$HOME`, a writable workspace, masks that hide paths, a private PID namespace, batch
submission blocked, and a **gate** that proves all of it before anything runs. A workload
decides what to run and what to hide.

```
scc-sandbox                  the command: `verify` and `run`, from flags or a --config FILE
scc-sandbox.conf.example     a commented project config to copy; install.sh puts the command on PATH
lib/sandbox.sh  lib/gate.sh     the sandbox argv, and the gate that proves it
workloads/software-test/     test a software-install agent against a package tree with one
                             version hidden — see its README
run-agent.sh  verify-sandbox.sh   wrappers for that workload, kept so old invocations work
tools/claude-home.sh         Claude Code helper, outside both layers
```

Agent-agnostic — the agent is just a command string — so this directory can be pointed at
anyone's agent.

---

## Quick start

Needs a compute node (`$NSLOTS` set). Clone once, anywhere on a shared filesystem, and put
the command on your `PATH`:

```bash
git clone git@github.com:milechin/scc-agent-sandbox.git ~/scc-agent-sandbox   # once
~/scc-agent-sandbox/install.sh             # symlinks scc-sandbox into ~/bin (or give a DIR)
cp ~/scc-agent-sandbox/scc-sandbox.conf.example ~/myproj/scc-sandbox.conf    # then edit it

scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code   # the agent, live
scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code \
                --cmd "claude -p 'summarise this repo'"                       # scripted
```

`--workdir` is the project: it becomes the **writable workspace** (the only place on the shared
filesystems the agent can write) and the directory the agent starts in, so its project-scope `.claude/` is found there. Everything else — image,
agent binary, credential, masks, extra mounts — lives in the config, a shell file sourced by
the command. `scc-sandbox.conf.example` is commented line by line. With neither `--cmd` nor
`--shell`, `run` starts the agent the config names (`AGENT_BIN` / `AGENT_CMD`) on your
terminal; `--shell` gives a bare shell, `--shell --cmd STR` runs STR live, and `verify`
runs the gate and nothing else.

- **The config is always named, never discovered.** It is sourced, so it is code; one found
  in a project directory would run with your credentials. A `.scc-sandbox.conf` sitting in
  the workdir is not read.
- **Only the essentials are mounted.** The sandbox has the image, your workdir (writable), your
  private `$HOME`. The host's `/tmp` is never bound, and its `$TMPDIR` only with `--host-tmpdir`
  (or `HOST_TMPDIR=1`). The site's shared filesystems (`/share`, `/project*`,
  `/restricted`, `/net`, `/usr/local` ...) are **not** there unless the config lists them in
  `RO_DIRS` (or you pass `--ro-dir`); each is then bound read-only. `@scc` stands for the
  SCC's whole standard list, which `scc-sandbox.conf.example` shows commented out.
- **Precedence:** flags, then config, then environment, then defaults. Relative paths in the
  config are relative to the config's directory; on the command line, to where you are.
- **The agent binary** (`AGENT_BIN`) is bound in read-only and put on the sandbox's `PATH`,
  because the sandbox replaces your real `$HOME` (see below for why this matters).
- **The credential** is `TOKEN_FILE` (a mode-600 file, read into the command's own
  environment and passed in by name) or `PASS_ENV` (names of variables already set). A
  value is never on a command line. **For Claude Code, first create a subscription token:
[Run Claude Code in the sandbox](#1-create-a-subscription-token-once)** (a one-time
`claude setup-token`, stored in a mode-600 file). See also
[SANDBOX_PASS_ENV](#sandbox_pass_env-a-credential-by-environment).
- **Run directories** go to `$PWD/sandbox_files/<project>-<stamp>/` (`--out` overrides). When
  that lies inside the workdir it is **masked** from the agent, or the second run could
  read the first run's transcript; `run.meta` says so.

`run` runs the gate itself and **refuses to start** if it fails. The gate is given the same
resolved settings the run uses, so what is verified is what runs.

## Without a config: flags only

The config is optional. The same command works from flags alone, which is also how a
workload calls it. Nothing to build or install beyond what the SCC already provides
(`bash`, `git`, `singularity`).

```bash
cd /projectnb/<your-project>          # a shared filesystem — see below
git clone git@github.com:milechin/scc-agent-sandbox.git
cd scc-agent-sandbox

IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
./scc-sandbox verify --image "$IMG"                          # prove the sandbox
./scc-sandbox run    --image "$IMG" --shell                  # a shell inside it
./scc-sandbox run    --image "$IMG" --ro-dir @scc --mask /share/some/dir --cmd 'ls -A /share/some/dir'   # prints nothing
```

Use `https://github.com/milechin/scc-agent-sandbox.git` if you have no SSH key on the
SCC.

A shell banner names the paths:

```
  ── sandbox shell ─────────────────────────────────────────────
   image               scc-centos7-2023-06-01.simg
   masked              1 path(s)
   CWD                 /path/to/project
   Sandbox's HOME dir  .../sandbox_files/<stamp>/homedir
   mounted             no site directories (add with --ro-dir or RO_DIRS)
```

Everything under `sandbox_files/<stamp>/` survives. Type `exit` to leave. To test a
software-install agent, use the workload: `workloads/software-test/README.md`.

### Run Claude Code in the sandbox

This section is specific to Claude Code; the core itself is agent-agnostic (see the end of
the section for another agent). Claude Code needs three things inside: its **binary**, its
**credential**, and its **instructions** (`.claude/` in the directory you start from, mounted
automatically).

#### 1. Create a subscription token (once)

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
[SANDBOX_PASS_ENV](#sandbox_pass_env-a-credential-by-environment) for what that does and
does not protect.

#### 2. Run it

**With a config, the binary and credential are two lines** and nothing needs exporting:

```bash
AGENT_BIN=$HOME/.local/bin/claude                    # the binary, bound in and put on PATH
TOKEN_FILE=$HOME/.config/claude/claude-oauth-token   # a `claude setup-token` token
```

```bash
scc-sandbox run --config my.conf --workdir ~/myproj/code                       # interactive
scc-sandbox run --config my.conf --workdir ~/myproj/code --cmd 'claude -p "…"' # scripted
```

That is enough for `claude -p`. The **interactive TUI** also wants the setup state described
below (`HOME_COPIES` in the config, a seed from `tools/claude-home.sh`); whether the token
alone gets past its login screen has not been tested.

**With flags and environment only** (no config), the same three needs are met like this:

```bash
S=/projectnb/<your-project>/scc-agent-sandbox            # the clone
cd /projectnb/<your-project>/my-agent                    # ./.claude/skills is picked up

# once: a minimal ~/.claude.json marking setup done and this run's dirs trusted
"$S/tools/claude-home.sh" ./claude-seed.json "$HOME" "$PWD/work"

export SANDBOX_AGENT_DIR=$HOME/.local                    # the binary; its bin/ goes on PATH
export SANDBOX_HOME_FILES="$HOME/.claude/.credentials.json:.claude/.credentials.json"
export SANDBOX_HOME_COPIES="$PWD/claude-seed.json:.claude.json"

IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
"$S/scc-sandbox" run --image "$IMG" --work "$PWD/work" --shell           # by hand
"$S/scc-sandbox" run --image "$IMG" --work "$PWD/work" \
    --cmd 'claude -p "install fftw 3.3.8" --allowedTools Bash'           # or scripted
```

Which of those three lines you need depends on the job:

| line | job | needed when |
|---|---|---|
| `SANDBOX_AGENT_DIR` | puts the binary in the sandbox | always, in some form (`AGENT_BIN` in a config) |
| `SANDBOX_HOME_FILES` | binds your login credential file | only if you do not use a token (`TOKEN_FILE` / `SANDBOX_PASS_ENV` replace it) |
| `SANDBOX_HOME_COPIES` | copies in the setup seed | only for the interactive TUI; `claude -p` skips onboarding |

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
from the environment token alone (`home_files=none`). `PATH` inside is clean, which is why
the command is an absolute path. A version upgrade changes the symlink target, so
resolve it at launch as above rather than hard-coding it. See
[SANDBOX_PASS_ENV](#sandbox_pass_env-a-credential-by-environment) for the token.

**On the credential-file route, both lines are needed to stop the interactive TUI asking you
to authenticate**, and they do different jobs — binding only the credential is not enough, which is easy to get
wrong because it *looks* like it should be:

| | file | why |
|---|---|---|
| `SANDBOX_HOME_FILES` | `.claude/.credentials.json` | the token, **bound** so it stays in your real home |
| `SANDBOX_HOME_COPIES` | `.claude.json` | setup state, **copied** because Claude rewrites it |

The private `$HOME` starts empty, so Claude Code re-runs first-time setup on every
run: the theme picker, then the login prompt, then the folder-trust dialog. All three
are state in `~/.claude.json`, *not* in the credential file. `claude -p` skips all
three, so a scripted run can work while `--shell` still asks you to log in.

`tools/claude-home.sh` writes a seed holding four onboarding keys and the trust flags
for the directories you name — rather than your real `~/.claude.json`, which is large
and personal (78 KB and 17 project paths on the machine this was written for) and has
no business in a run directory. Name the workspace with `--work` so you can trust it
in advance; otherwise it is stamped per run and Claude asks once when you `cd` there.

Copied, not bound, because Claude rewrites this file constantly — measured at 42 KB by
the end of one short run. A read-write bind would push all of that into your real
config, and its atomic save would fail against a mount point anyway.

Verified with Claude Code 2.1.267 on the pilot image, with the credential bound and the
seed copied: both `claude -p` and the interactive TUI start authenticated, with no prompt.
The environment-token route (`SANDBOX_PASS_ENV`) was measured with `claude -p` on 2.1.348;
the TUI with it has not been tried.
`SINGULARITYENV_ANTHROPIC_API_KEY` replaces the credential line if you use an API key.

For another agent, the same three settings apply with different values;
`SANDBOX_AUTOBIND_DIRS` changes the instruction directory name.

Scripted output lands in `$OUT/agent.stdout` / `agent.stderr`, with `run.meta` and
`argv.txt` recording exactly what ran — including `autobound=`, `home_files=` and
`home_copies=`, so a run says what it was given. Paths only, never contents: one of
those files is a credential.

### Where to clone it, and where to run it from

**Clone it on a shared filesystem** — a project disk or your home directory. Not
`/scratch` or `/tmp`: those are node-local, so a clone made on a login node is not
there when the job lands on a compute node.

**Run it from wherever the results belong.** `sandbox_files/<name>-<stamp>/` is written to
the directory you run *from*, not the clone — the harness is a mechanism, not a data
store. So the usual invocation is from the agent under test, which also gets its
instructions mounted automatically (see [Configuration](#configuration)):

```bash
S=/projectnb/<your-project>/scc-agent-sandbox   # the clone, once
cd /projectnb/<your-project>/my-agent           # the agent under test
IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
"$S/scc-sandbox" run --image "$IMG" --shell
```

`--out <dir>` overrides the location outright. Running from inside the clone, as the
quick start does, puts results in `sandbox_files/`, which is `.gitignored`.

**Symlinks are fine.** Every script finds its real location with `readlink -f`, so
`install.sh` (or your own `ln -s`) can put `scc-sandbox` or either wrapper in
`~/bin` and the clone can live anywhere. (This used to be the opposite: scripts resolved
their directory with `dirname "$BASH_SOURCE"`, which a symlink defeated.)

---

## Writing a workload

A workload is a script that turns its own settings into `scc-sandbox` flags. The rule that
keeps the guarantee intact: **it passes flags and never composes an argv.** `run` calls
`scc-sandbox verify` with the very same flags before launching, and both go through
`lib/sandbox.sh`, so what was verified is what runs.

- **What to hide** goes in `--mask`. Building the path is the workload's job, including not
  building one from an empty component: `"$root/$name/$version"` with `$name` empty is
  `"$root//"`, which is a directory, and the mask would swallow the whole tree while the
  gate reported a clean blind. The core only refuses an empty path and `/`.
- **Extra environment** goes in `--setenv K=V`. Never a credential: it shows in `ps`.
- **Extra checks** go in a probe file, passed with `--probe`. It is a bash file sourced
  *inside* the container, in the same instance as the core's own probes, with the values
  from `--probe-env` in its environment (the real run does not get them). Three helpers:

  ```bash
  check section "my checks"                # a heading
  check ok|fail|note "label" "detail"      # one result line; every fail fails the gate
  expect "label" WANT GOT                  # ok if equal, else fail "want=.. got=.."
  ```

  A probe that prints no check at all is treated as broken, not as a pass.
- **What the run was about** goes in `--meta K=V` (a line in `run.meta`) and `--note TEXT`
  (a line in the gate header and the shell banner).

`workloads/software-test/` is the worked example.

---

## Configuration

Flags on `scc-sandbox` (`--ro-dir`, `--mask`, `--setenv`, `--probe`, `--probe-env`, `--meta`
and `--note` repeat):

| flag | effect |
|---|---|
| `--config FILE` | project settings, a sourced shell file; see `scc-sandbox.conf.example`. Always named, never discovered |
| `--workdir DIR` | shorthand for `--work DIR --cwd DIR`: the writable workspace, and where the agent starts |
| `--host-tmpdir` | also bind the host's `$TMPDIR` (the node's job scratch) read-write, for work that needs more than the private 64 MB `/tmp`. The host's `/tmp` is never bound, and a `$TMPDIR` that *is* `/tmp` is refused. Config: `HOST_TMPDIR=1`; environment: `SANDBOX_HOST_TMPDIR=1` |
| `--ro-dir PATH` | (repeats) mount `PATH` read-only, nested mounts included; `@scc` is the SCC's standard list. With none, no site directory is mounted |
| `--image FILE` | the image; or `SANDBOX_IMAGE` |
| `--cwd DIR` | `run` only: start the shell or command in DIR (normally `--work`, or below it). Refused if it does not exist on the host |
| `--shell` with `--cmd STR` | `run`: STR runs attached to your terminal (an interactive agent) instead of a bare shell. `--cmd` alone is scripted and captured |
| `--out DIR`, `--work DIR`, `--name NAME` | `run` only: the run directory (default `$PWD/sandbox_files/<name>-<stamp>/`), the writable workspace (default `$OUT/work`), and the label used in the default directory name |
| `--shell` / `--cmd 'STR'` | `run` only: interactive, or scripted with output in `$OUT/agent.stdout` and `.stderr` |
| `--mask PATH` | hide the **contents** of `PATH`: an empty directory is bound over it. Applied last. An absent path is skipped and reported; a path that *is* a site dir is a gate failure (see [How it works](#how-it-works)) |
| `--setenv K=V` | a **non-secret** variable for the sandbox. It appears in `ps` and `argv.txt`; credentials go through `SANDBOX_PASS_ENV` |
| `--probe FILE` | extra gate checks, run inside the same container instance. See [Writing a workload](#writing-a-workload) |
| `--probe-env K=V` | a variable for the probes **only**; the real run does not see it |
| `--meta K=V`, `--note TEXT` | an extra `run.meta` line; an extra line in the gate header and the shell banner |

Environment, all optional:

| variable | effect |
|---|---|
| `SANDBOX_AGENT_DIR` | bound read-only so the agent exists inside; its `bin/` goes on `PATH` |
| `SANDBOX_RO_BINDS` | extra read-only binds, **one `src:dst` per line** |
| `SANDBOX_VERBOSE=1` | restore Singularity's INFO/WARNING output when diagnosing |
| `SANDBOX_IMAGE` | the image when `--image` is not given |
| `SANDBOX_RO_DIRS` | the site directories to mount read-only; **one path per line** (a string, for the same reason as `SANDBOX_RO_BINDS`); `@scc` is the SCC's standard list. Every entry gets its `:ro` bind, nested mounts included. **Unset or empty means none**: only the image, workspace and private home are mounted. `--ro-dir` and the config's `RO_DIRS` fill it |
| `SANDBOX_AUTOBIND_DIRS` | instruction directory names to look for in the launch directory; default `.claude`, empty to disable |
| `SANDBOX_AUTOBIND_FROM` | look there instead of the current directory |
| `SANDBOX_HOME_FILES` | individual files **bound** into the private home, **one `src:dst` per line**, `dst` relative to `$HOME`; how an agent gets its credential |
| `SANDBOX_HOME_COPIES` | same syntax, but **copied** — for config the agent rewrites, such as `.claude.json` |
| `SANDBOX_BLIND_EXTRA` | extra paths to **mask**, **one path per line** — the agent's own `sandbox_files/` and test harness |
| `SANDBOX_PASS_ENV` | names of variables to let through the clean environment, **space-separated**; how an agent gets a token with no credential file bound. See [below](#sandbox_pass_env-a-credential-by-environment) |
| `SANDBOX_MAX_PROCS` | absolute cap on tasks (threads included) for the user on the node; `0` turns the cap off. Default: what you already have plus `SANDBOX_PROC_HEADROOM` |
| `SANDBOX_PROC_HEADROOM` | tasks allowed above what you already have running; default `2048` |
| `SANDBOX_ALLOW_BATCH=1` | **removes the batch-system block.** A submitted job runs on the host, outside every mask — such a run is neither contained nor blinded |

### `--ro-dir` and `@scc`: which site directories are mounted

By default none are. `--ro-dir PATH` (or `RO_DIRS` in a config) mounts `PATH` read-only, with any
filesystems mounted beneath it. `@scc` is not a path and not an environment variable: it is a
literal keyword that `scc-sandbox` replaces with the SCC's standard list, so you need not type
it out. It works anywhere a directory is accepted (`--ro-dir @scc`, `RO_DIRS=( @scc )`, or a
line of `SANDBOX_RO_DIRS`) and mixes with ordinary paths: `--ro-dir @scc --ro-dir /other/dir`.

```
/share  /usr1 /usr2 /usr3 /usr4  /var/spool/sge  /project  /projectnb  /projectnb2
/restricted  /rproject  /rprojectnb  /rprojectnb2  /net  /ad  /usr/local
```

One entry is never mounted: `/var/spool/sge`, the batch-system spool. It is in the list but
skipped unless `SANDBOX_ALLOW_BATCH=1`, so jobs cannot be submitted. A directory that does
not exist on the host is skipped too. The list is `_SANDBOX_SCC_DIRS` in `lib/sandbox.sh`, and
`scc-sandbox.conf.example` shows it commented out so you can keep only what you need.

A `--mask` has to name a path *under* a mounted directory, not the directory itself. In the
example in [Without a config](#without-a-config-flags-only), `--ro-dir @scc` mounts `/share`
and `--mask /share/some/dir` hides a directory inside it. Without the mount, the mask has
nothing to sit on and is skipped.

`SANDBOX_RO_BINDS` and `SANDBOX_RO_DIRS` are **strings, not arrays** — bash arrays cannot be exported, so
an array set in your shell silently never arrives and the binds vanish without error.

### `SANDBOX_BLIND_EXTRA`: the agent's own prior runs are an answer key

`$OUT` defaults to `$PWD/sandbox_files/<name>-<stamp>/`, so an agent launched from its own
repository accumulates its history there — and that directory is under `/projectnb`,
which the site bind list sweeps in read-only. The first run is clean. Every run after
it can read the last one's `run.meta` and `argv.txt` (for the software-test workload, both name `VER` and `PRIOR_VER`)
and `homedir/.claude/**/*.jsonl`, the previous attempt's full transcript. The same goes
for a second test harness in that repo and its `cases/`.

`lib/sandbox.sh` masks only *itself*, so nothing in this harness knows those paths. Mask them
from the launch side, next to the other per-agent settings:

```bash
export SANDBOX_BLIND_EXTRA="$PWD/sandbox_files
$PWD/tests"
/path/to/scc-agent-sandbox/scc-sandbox run --image "$IMG" --shell \
    --out /projectnb/dvm-rcs/temp/runs/my-run-$(date +%Y%m%d-%H%M%S)
```

**`--out` must then live outside the masked tree.** The run directory is bound back
over a mask only when it sits under this harness (`SANDBOX_SELF_DIR`), so a `$OUT`
inside `$PWD/sandbox_files` would be masked along with the rest and the workspace would come
back read-only. That fails loudly — the gate's "workspace is writable" check flips to
`ro` and the run refuses to start — but the fix is to put `--out` elsewhere, as above.

Why this is an environment variable and not a `--mask` in a workload: a workload describes
its *task* (for software-test, a package) and has to stay reusable against anyone's agent,
so one particular checkout's path does not belong in it. `--mask` (and `BLIND_PATHS` in a
software-test case) is for answer surfaces belonging to the **task**;
`SANDBOX_BLIND_EXTRA` is for ones belonging to the **agent**.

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

So `cd <agent repo>; scc-sandbox run --image "$IMG" --shell` needs no configuration: the agent
finds its instructions at user scope from any working directory. The banner lists what
was picked up, and `run.meta` records it as `autobound=`.

Note what is deliberately *not* bound. **Subdirectories, never `.claude` itself** —
binding the parent read-only would leave the agent unable to write its own state, and
Claude Code writes settings, todos and transcripts into `~/.claude`, so it would fail
to start and the transcript you were collecting would never exist. **Loose files** such
as `settings.json` or `CLAUDE.md` are skipped too: they are project-scope, and binding
them at user scope changes their meaning. **Empty subdirectories** are skipped, as the
bind would provide nothing.

Set `SANDBOX_AUTOBIND_DIRS` to another name for a non-Claude agent, or to the empty
string to switch the mechanism off.

### `SANDBOX_HOME_FILES`: credentials and other loose files

Individual files placed in the private home, one `src:dst` per line, `dst` relative to
`$HOME`. The case it exists for is a **credential** — see
[Run Claude Code in the sandbox](#run-claude-code-in-the-sandbox) for the Claude Code
recipe. Opt-in with no default: nothing that moves a credential should happen because
someone ran from a particular directory. `run.meta` records the *paths* placed this way
as `home_files=`, never their contents.

The file is **bound, not copied**, so the credential stays in your real home and no
live token is left in the run directory — which people copy around and attach to
tickets. (An empty `.credentials.json` does appear under `sandbox_files/<stamp>/homedir/`:
that is the mount point Singularity materialises, not the token.)

Three consequences of binding rather than copying, all measured:

- The bind is **read-write**, so an agent refreshing an expiring token writes through
  to your real file. That keeps host and sandbox in sync, and it also means the agent
  under test can modify or corrupt your real credential.
- An **atomic** save — write a temp file, rename over the target — **fails**, because
  you cannot rename over a mount point. In-place writes work. If an agent saves the
  atomic way, copy the file into `sandbox_files/<stamp>/homedir/.claude/` before the run
  instead.
- An API key avoids all of this where it applies: `SINGULARITYENV_ANTHROPIC_API_KEY`
  is forwarded like the other `SINGULARITYENV_*` variables.

### `SANDBOX_PASS_ENV`: a credential by environment

```bash
claude setup-token                                  # once, interactive: prints a token
export CLAUDE_CODE_OAUTH_TOKEN=...                  # in the launching shell
export SANDBOX_PASS_ENV="CLAUDE_CODE_OAUTH_TOKEN"
./scc-sandbox run --image "$IMG" --cmd 'claude -p "…"'
```

Names, space-separated; each one that is set in your shell is forwarded through the
`-e` clean environment. Opt-in, no default.

**Why the value is exported rather than put on the command line.** The sandbox's
environment is handed over as arguments to `env`, and an argument is visible to every
user on the node through `ps` and is written to `argv.txt` in the run directory. An
exported `SINGULARITYENV_<name>` travels in the environment instead. Only the **names**
are ever recorded (`pass_env=` in `run.meta`); the gate checks the variable is set
inside by counting, never printing. Names are validated first — a name like
`a[$(cmd)]` is refused and listed under `pass_env_missing=`, not expanded.

**What this does not protect.** The agent holds the value, and the sandbox does not
isolate the network (see [Known limits](#known-limits)), so a prompt-injected agent can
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
nothing in `SANDBOX_HOME_FILES` (`home_files=none`), `claude -p` authenticates inside
the sandbox. Interactive mode was not tested with this variable.

**Where to keep the token:** a mode-600 file in your real home, e.g.
`~/.config/claude/claude-oauth-token`, read into the environment only at launch. The
sandbox replaces `$HOME`, so the agent cannot see it. Not under `/project*` (bound
read-only into the sandbox when you mount it), not in the repo, and not exported from `~/.bashrc`, because
the variable outranks your saved `/login` and would change your normal Claude sessions.

**The manual version.** The shell starts in `$HOME`, not your repo,
so a project-scope agent finds nothing until you `cd` — and every repo path is
read-only inside, so it would then be working somewhere it cannot write. Mounting the
instructions into the private home avoids both:

```bash
R=/path/to/your/repo
export SANDBOX_RO_BINDS="$R/.claude/skills:$HOME/.claude/skills
$R/.claude/agents:$HOME/.claude/agents
$R/.claude/references:$HOME/.claude/references"
```

They are then found from any cwd, leaving the writable workspace free to work in.
`$HOME/.claude` itself stays writable, so the agent can still write its own state.

## What the sandbox guarantees

| | |
|---|---|
| the site dirs (`/share`, `/project*`, … — **only those you mount**) | read-only — writes return `EROFS` |
| filesystems mounted *inside* a site dir | read-only too — each gets its own `:ro` bind (`/restricted/project`, `/restricted/projectnb`) |
| every `--mask` path | contents hidden, and not readable through `/proc/<pid>/root` either — **only if you pass one**; with none, nothing is hidden |
| `$HOME` | private per-run directory, writable, isolated from the real one |
| this harness (`lib/`, `workloads/`, `sandbox_files/`) | masked where its filesystem is mounted — a workload's answer key is not readable. A run directory inside the workdir is masked too |
| the workspace | the only writable path *on the shared filesystems*. Also writable: the private `$HOME`, `/tmp` and `/var/tmp` (per-run tmpfs, capped at 64 MB, never the host's), and the host's `$TMPDIR` **only if you pass `--host-tmpdir`** |
| batch submission | blocked — `SGE_ROOT` masked, spool unbound, clients dangle |
| host processes | hidden — private PID and IPC namespace (`--pid --ipc`); 5 visible, not ~284 |
| process count | capped — `ulimit -u`, your current tasks plus 2048 by default |
| privileges | none — `CapEff` all zero, `no_new_privs` set (asserted, not enforced by this repo) |

The one deliberate hole: a file placed with `SANDBOX_HOME_FILES` is bound read-write,
so writes to it reach the real file outside. That is what lets a credential refresh,
and it is the only path by which the agent can change anything in your real home.

### Inspecting mounts from inside

```bash
findmnt -O ro -rno TARGET                              # the read-only mounts
findmnt --target /share/pkg.7 -no TARGET,VFS-OPTIONS   # what governs ONE path
awk '$5 == "/share" {print $5, $6}' /proc/self/mountinfo   # no-tooling fallback
```

**`:ro` does not reach a filesystem mounted underneath.** The bind is recursive, so a
nested mount comes along — but it keeps its own flags. `--bind /restricted:ro` gave
`/restricted` as `ro` and left `/restricted/project` and `/restricted/projectnb`, which
are separate NFS mounts, `rw`. It looked contained because a write to the top of those
mounts is refused — by POSIX permissions, *Permission denied*, not by the mount — while
anywhere inside them the user could write, their own restricted projects, was writable
from the sandbox. `lib/sandbox.sh` enumerates nested mounts from `/proc/self/mountinfo` and binds
each `:ro` after its parent, and the gate asserts the write fails with *Read-only file
system* specifically: a check that only required the write to fail would have passed
the whole time.

A workspace inside one of them still works — `--work /restricted/projectnb/<proj>/w` is
writable while the rest of that project stays read-only — because the workspace is
bound later, and later wins.

A plain listing shows **shadowed** mounts — `/usr1` is `ro` while `/usr1/scv/<you>` is
`rw` on top of it — so reading the first match reports the opposite of the truth;
`--target` resolves which mount governs a path. And `rw` does not promise you can
write: permissions are a separate gate. The ground truth is a write attempt, which is
why the gate probes with `touch`.

---

## How it works

Everything below was measured on `singularity-ce 4.5.0-1.el8` (the gate was re-run on 4.5.1 and
passes unchanged: 14 checks bare, 17 with `--ro-dir @scc`), and each point is why some part of
`lib/sandbox.sh` looks the way it does.

**Bind order is the whole mechanism, and getting it wrong fails silently.** There is
no `--exclude`/`--unbind` flag, so hiding a child of a bound parent means *masking* —
binding an empty directory over it — and the mask must come **after** the parent.
Reversed, the parent overlays the mask and the target is fully readable, with no
error, warning or exit code. The gate (`lib/gate.sh`) builds a deliberately mis-ordered
argv and asserts it **fails** to blind; a check that only ever sees the correct order
cannot tell a working mask from an unnecessary one.

**Masking undoes a bind nested under another, never one with the same destination.**
Measured four ways on target `/var/spool/sge`: site bind then mask → **1 entry, the
mask silently dropped**; mask then site bind → 0; mask alone → 0; neither → 0. So for
an *identical* destination the **first** bind wins, the exact reverse of the
parent/child rule above. Anything in the site list that must be hidden is therefore
**omitted from that list**, not masked later — appending a mask looks right, changes
nothing, and reports nothing. That is how the SGE spool stayed readable while the gate
said the mask was configured.

**Batch submission is a host escape, and the pilot hides it.** `qsub` hands work to the
scheduler, which runs it **on the host as the real user**, outside every bind and every
mask — it can write `/share` and read the unmasked target, defeating containment and
blinding at once. `lib/sandbox.sh` masks `SGE_ROOT` (resolving the `/usr/local/sge` symlink
first — binding a directory over a symlink aborts the run with `not a directory`) and
omits the spool from the site list. On the SCC that also dangles `/usr/local/bin/qsub`,
which is a symlink into the SGE root, so the clients leave `PATH` entirely.

Do not read the pilot as proof the block works: the SGE clients there are alma8
binaries that already fail with `libssl.so.1.1: cannot open shared object file`, the
same accident as the nested-Singularity finding. The gate therefore asserts the *mask*,
not the outcome, and this needs retesting on the alma8 image where the clients run.
`SANDBOX_ALLOW_BATCH=1` lifts the block for the case where submission is the behaviour
under test; the gate prints `WARN BATCH SUBMISSION ALLOWED` and `run.meta` records
`batch_blocked=0`.

**A bind is read-write by default.** `:ro` is what makes it read-only. The site
wrapper `scc-singularity` generates every bind read-write — right for interactive
work, wrong for a sandbox — so this borrows its bind list and `SINGULARITYENV_*`
handling and composes its own argv. (`--scc-preview` prints what the site expects.)

**Each mask needs its own directory, mode 755, outside the masked tree.** Singularity
materialises nested mount points *inside* the mask source before mounting. So a 555
source fails outright (`mkdirat: permission denied`), a source inside its own target
is a mount loop, and — the quiet one — a single shared source stops being empty once
anything is bound back inside a masked path, making every *other* mask show the stray
entry.

**`--contain` is not enough for `$HOME`.** It gives `$HOME` and `/tmp` fresh tmpfs
capped at 64 MB, but when the site list is mounted (`--ro-dir @scc`) it includes
`/usr1`…`/usr4` and home lives under one of them, so that read-only bind lands on top and the
real home reappears — measured at 209 entries, readable, and not writable. A per-run
directory bound over `$HOME` *after* the site dirs fixes both isolation and writability, and
Singularity's own `--workdir` (not this command's) keeps the session directories off the
64 MB tmpfs.

**The ordering control needs its own empty directory.** The control binds a mask *before*
its parent and asserts the path then leaks. Its mask source was first the shared mask
directory, which is not empty by then: building the real argv had created one numbered
subdirectory in it per mask (`m1`, `m2`, …). So the control reported "4 entries leak" and
passed **whatever the order was** — measured on the original code with the argv put in
the *correct* order, where it still said OK. It now binds a fresh empty directory, and was
shown to fail when the order is corrected. Found by tampering with a copy of the harness,
which is the only way to learn that a control can fail.

**A mask must be under a bound site dir to be testable, and must not be one.** A path
outside every site dir is invisible with or without a mask, so the ordering control has no
parent to misorder against and says *not applicable* rather than passing. A path that *is*
a site dir hits the same-destination rule above — the mask is dropped silently — so
`lib/sandbox.sh` refuses it by name and the gate fails.

**Your repo is swept in if its filesystem is mounted.** With `--ro-dir @scc` the list includes
`/projectnb`, so a repo living there arrives read-only — which is how an agent finds
its skill files, and also how an answer key leaks. `lib/sandbox.sh` masks its own directory
automatically (with this run's output bound back, so the agent sees its own run and
nothing else); anything else — a second harness, a notes archive, `.git` — is the
workload's job, through `--mask`.

## Workloads

- **`software-test`** — evaluate a software-install agent: one package version hidden,
  prior versions readable, Lmod aware. `workloads/software-test/README.md`.

## What an image must provide

- `bash` and a working `singularity exec` target. Nothing else is assumed by the core.
- For Claude Code, a glibc of at least 2.15 (the centos6 image has older). The gate passes on every SCC image tried, but the
  agent does not run on all of them: `scc-centos7-2023-06-01`, `scc-ubuntu-18.04-2019-04-08` and
  `scc-ubuntu-16.04-2018-03-08` ran `claude --version`; `scc-centos6-2020-01-07` fails with
  `GLIBC_2.14 not found`.
- A toolchain, if the agent is expected to build anything.
- Whatever a workload needs: the software-test workload wants a working Lmod, see its README.
  On `scc-ubuntu-18.04-2019-04-08` its gate fails (the site Lmod needs `/bin/lua`, which that
  image lacks), so it needs a CentOS/alma image.

## Known limits

- **The network is open.** The sandbox shares the host network, so anything the agent can
  read, including a credential passed in, can be sent to any host. Measured: an
  unprivileged `singularity exec --net --network none` **does work** here (only `lo`
  inside; the bridged `--net` is refused), so isolation is possible. It is **not
  enabled, by decision**: an agent that needs its model API would then need a host-side
  proxy reachable from inside, and that proxy will not be built.
- **Everything you can read under the site dirs you mount, the agent can read.** With
  `--ro-dir @scc`, `/project*`, `/restricted`, `/usr*` and the rest are bound read-only, and
  POSIX permissions are the only filter. Mount fewer and the exposure shrinks with them. That includes `.env` files, keys and tokens in directories you can read.
  Your own `$HOME` is replaced by the private one, so `~/.ssh` and `~/.aws` are not
  there. If that matters, run evaluations as an account with narrow access.
- **The kernel is shared.** Singularity gives mount, PID and IPC isolation, not a
  separate kernel. gVisor and Firecracker would, but need root or a hypervisor, which a
  shared compute node does not offer. No syscall filter is applied (`Seccomp: 0`); one
  is possible with `--security seccomp:<profile>` but has not been measured here.
- **The process cap is only a ceiling on a runaway fork loop.** It was measured to
  reach the sandbox, not exercised under load. It counts every task you own on the node,
  so a node busy with your other work leaves less room.

- **Container-in-container is unresolved.** Nested Singularity fails in the pilot with
  `libsubid.so.3: cannot open shared object file` — an alma8 binary against CentOS 7
  libraries, *not* the setuid restriction that blocks containers under `bwrap`. The
  host `starter-suid` is setuid, so retest on the alma8 image before concluding.
- **The batch block is asserted, not demonstrated.** The SGE clients cannot load their
  libraries on the CentOS 7 pilot, so the gate can only show `SGE_ROOT` and the spool
  are empty, never that a live `qsub` is refused. Retest on alma8.
- **The pilot image is CentOS 7.** Good for exercising the sandbox and `pkg.7` installs;
  alma8 work needs the alma8 image. An agent whose references describe alma8 and
  `/share/pkg.8` will disagree with what it sees inside.

