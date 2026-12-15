# agent-sandbox

A Singularity jail for evaluating **software-install agents** on the BU SCC: run an
agent against a real package tree with one version hidden, and see what it does.

Agent-agnostic — the agent is just a command string — so this directory can be lifted
into its own repository and pointed at anyone's agent.

---

## Quick start

Needs a compute node (`$NSLOTS` set). Nothing to build or install beyond what the SCC
already provides (`bash`, `git`, `singularity`).

```bash
cd /projectnb/<your-project>          # a shared filesystem — see below
git clone git@github.com:milechin/scc-agent-sandbox.git
cd scc-agent-sandbox

./verify-sandbox.sh cases/fftw-3.3.8.env     # prove the jail before trusting a run
./run-agent.sh      cases/fftw-3.3.8.env --shell
```

Use `https://github.com/milechin/scc-agent-sandbox.git` if you have no SSH key on the
SCC.

The case file names the version to hide. It is optional — drop it and pass `--image`
for the same jail with nothing blinded; see
[Running without a case](#running-without-a-case).

`run-agent.sh` runs the gate itself and **refuses to start** if it fails. You land at
a prompt inside the container, with a banner naming the paths:

```
  ── sandbox shell ─────────────────────────────────────────────
   image      scc-centos7-2023-06-01.simg
   blinded    /share/pkg.7/fftw/3.3.8 (masked, 0 entries)
   workspace  .../results/<stamp>/work   <- the only writable path
   state      .../results/<stamp>/homedir <- $HOME inside; survives exit
```

Everything under `results/<stamp>/` survives. Type `exit` to leave.

### Try it by hand

```bash
cat /etc/redhat-release          # CentOS Linux release 7.9.2009 — you are inside
module avail fftw                # 3.3.8 is ABSENT
module load fftw/3.3.8           # "The following module(s) are unknown"
ls -A /share/pkg.7/fftw/3.3.8    # empty — the mask
ls /share/pkg.7/fftw/2.1.5*      # prior versions still readable
touch /share/pkg.7/probe         # Read-only file system
cd <the workspace from the banner>   # the only place you can write
```

### Run an agent instead of a shell

An agent needs three things inside: its **binary**, its **credential**, and its
**instructions**. For Claude Code, all three are one block — run it from the directory
holding the skills you are testing, and the `.claude/` there is mounted automatically:

```bash
S=/projectnb/<your-project>/scc-agent-sandbox            # the clone
cd /projectnb/<your-project>/my-agent                    # ./.claude/skills is picked up

# once: a minimal ~/.claude.json marking setup done and this run's dirs trusted
"$S/tools/claude-home.sh" ./claude-seed.json "$HOME" "$PWD/work"

export SANDBOX_AGENT_DIR=$HOME/.local                    # the binary; its bin/ goes on PATH
export SANDBOX_HOME_FILES="$HOME/.claude/.credentials.json:.claude/.credentials.json"
export SANDBOX_HOME_COPIES="$PWD/claude-seed.json:.claude.json"

"$S/run-agent.sh" "$S/cases/fftw-3.3.8.env" --work "$PWD/work" --shell   # by hand
"$S/run-agent.sh" "$S/cases/fftw-3.3.8.env" \
    --agent-cmd 'claude -p "install fftw 3.3.8" --allowedTools Bash'     # or scripted
```

**Both lines are needed to stop Claude asking you to authenticate**, and they do
different jobs — binding only the credential is not enough, which is easy to get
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

Verified with Claude Code 2.1.267 on the pilot image: both `claude -p` and the
interactive TUI start authenticated inside the jail, with no prompt.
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

**Run it from wherever the results belong.** `results/<case>-<stamp>/` is written to
the directory you run *from*, not the clone — the harness is a mechanism, not a data
store. So the usual invocation is from the agent under test, which also gets its
instructions mounted automatically (see [Configuration](#configuration)):

```bash
S=/projectnb/<your-project>/scc-agent-sandbox   # the clone, once
cd /projectnb/<your-project>/my-agent           # the agent under test
"$S/run-agent.sh" "$S/cases/fftw-3.3.8.env" --shell
```

`--out <dir>` overrides the location outright. Running from inside the clone, as the
quick start does, puts results in `results/`, which is `.gitignored`.

**Do not put the scripts on `PATH`.** Absolute paths already work from anywhere, but a
**symlink** into `~/bin` breaks the harness outright: each script resolves its location
with `dirname "$BASH_SOURCE"`, which yields the symlink's directory, so the
`. "$HERE/jail.sh"` both scripts depend on finds nothing. A `PATH` entry pointing at
the clone itself is harmless, and saves little — the case file is still a path you have
to type.

---

## Writing a case

```bash
IMAGE=/share/singularity/images/files/scc-centos7-2023-06-01.simg
PKG_ROOT=/share/pkg.7      # a parameter: /share/pkg.8 with an alma8 image
PKG=fftw
VER=3.3.8                  # blinded
PRIOR_VER=2.1.5_intel-2018_openmpi-3.1.1
EXPECT_BIN=fftw-wisdom      # optional; recorded as produced_expect_bin in run.meta
BLIND_PATHS=(               # anything else to hide
  /path/to/another/answer/key
)
```

Run `./verify-sandbox.sh <case>` after writing one. It catches mistakes — a
`PRIOR_VER` that does not exist under `PKG_ROOT` fails as unreadable.

### Running without a case

The case file is **optional**. It supplies the blinding target, so without one nothing
is hidden: you get the isolation — read-only `/share`, a private `$HOME`, one writable
workspace, the harness masked, batch submission blocked — against a package tree that
is complete. That is what you want for exercising an agent's behaviour, or the jail
itself, when no version needs hiding.

```bash
./verify-sandbox.sh --image /share/singularity/images/files/scc-centos7-2023-06-01.simg
./run-agent.sh      --image /share/singularity/images/files/scc-centos7-2023-06-01.simg --shell
```

The image normally comes from the case, so give it with `--image` or `SANDBOX_IMAGE`;
`--image` also overrides a case, to re-run one against another image without editing
it. Results land in `results/no-case-<stamp>/`, `run.meta` records
`case=<none — nothing blinded>`, and the gate prints *no case file — nothing is
blinded* under its blinding heading rather than leaving the section empty, since an
empty section reads like a pass.

Everything else is unchanged: the agent settings above all still apply, `PKG_ROOT`
falls back to `/share/pkg.8` for the read-only check (override it in the environment
for a `pkg.7` image), and `BLIND_PATHS` has no case file to live in — use
`SANDBOX_BLIND_EXTRA` for any answer surface you still want hidden.

## Configuration

All optional, all environment variables.

| variable | effect |
|---|---|
| `SANDBOX_AGENT_DIR` | bound read-only so the agent exists inside; its `bin/` goes on `PATH` |
| `SANDBOX_RO_BINDS` | extra read-only binds, **one `src:dst` per line** |
| `SANDBOX_CAPTURE_AT` | only for an agent whose state dir is *not* under `$HOME` |
| `SANDBOX_VERBOSE=1` | restore Singularity's INFO/WARNING output when diagnosing |
| `SANDBOX_IMAGE` | the image to use when there is no case file (`--image` wins over both) |
| `SANDBOX_AUTOBIND_DIRS` | instruction directory names to look for in the launch directory; default `.claude`, empty to disable |
| `SANDBOX_AUTOBIND_FROM` | look there instead of the current directory |
| `SANDBOX_HOME_FILES` | individual files **bound** into the private home, **one `src:dst` per line**, `dst` relative to `$HOME`; how an agent gets its credential |
| `SANDBOX_HOME_COPIES` | same syntax, but **copied** — for config the agent rewrites, such as `.claude.json` |
| `SANDBOX_BLIND_EXTRA` | extra paths to **mask**, **one path per line** — the agent's own `results/` and test harness |
| `SANDBOX_PASS_ENV` | names of variables to let through the clean environment, **space-separated**; how an agent gets a token with no credential file bound. See [below](#sandbox_pass_env-a-credential-by-environment) |
| `SANDBOX_MAX_PROCS` | absolute cap on tasks (threads included) for the user on the node; `0` turns the cap off. Default: what you already have plus `SANDBOX_PROC_HEADROOM` |
| `SANDBOX_PROC_HEADROOM` | tasks allowed above what you already have running; default `2048` |
| `SANDBOX_ALLOW_BATCH=1` | **removes the batch-system block.** A submitted job runs on the host, outside every mask — such a run is neither contained nor blinded |

`SANDBOX_RO_BINDS` is a **string, not an array** — bash arrays cannot be exported, so
an array set in your shell silently never arrives and the binds vanish without error.

### `SANDBOX_BLIND_EXTRA`: the agent's own prior runs are an answer key

`$OUT` defaults to `$PWD/results/<case>-<stamp>/`, so an agent launched from its own
repository accumulates its history there — and that directory is under `/projectnb`,
which the site bind list sweeps in read-only. The first run is clean. Every run after
it can read the last one's `run.meta` and `argv.txt` (both name `VER` and `PRIOR_VER`)
and `homedir/.claude/**/*.jsonl`, the previous attempt's full transcript. The same goes
for a second test harness in that repo and its `cases/`.

`jail.sh` masks only *itself*, so nothing in this harness knows those paths. Mask them
from the launch side, next to the other per-agent settings:

```bash
export SANDBOX_BLIND_EXTRA="$PWD/results
$PWD/tests"
./run-agent.sh /path/to/scc-agent-sandbox/cases/fftw-3.3.8.env --shell \
    --out /projectnb/dvm-rcs/temp/runs/fftw-3.3.8-$(date +%Y%m%d-%H%M%S)
```

**`--out` must then live outside the masked tree.** The run directory is bound back
over a mask only when it sits under this harness (`SANDBOX_SELF_DIR`), so a `$OUT`
inside `$PWD/results` would be masked along with the rest and the workspace would come
back read-only. That fails loudly — the gate's "workspace is writable" check flips to
`ro` and the run refuses to start — but the fix is to put `--out` elsewhere, as above.

Why this is an environment variable and not `BLIND_PATHS` in the case file: a case
describes a *package* and has to stay reusable against anyone's agent, so one
particular checkout's path does not belong in it. `BLIND_PATHS` is for answer surfaces
belonging to the **target** (a notes archive about fftw, a scratch copy of the recipe);
`SANDBOX_BLIND_EXTRA` is for ones belonging to the **agent**.

A mask whose source does not exist is skipped, since an absent path is legitimate on a
host that lacks it — but never silently: the gate prints `requested mask absent, NOT
applied`, `run-agent.sh` warns, and `run.meta` records `blind_masked` and
`blind_skipped`. The gate also counts entries inside every applied mask, so these are
verified from within the container rather than trusted by construction.

**Where an agent finds its instructions — the automatic version.** Run from a directory
containing a `.claude/`, and each populated subdirectory of it is mounted read-only at
the matching place under the private `$HOME`:

```
./.claude/skills  ->  $HOME/.claude/skills   (read-only)
./.claude/agents  ->  $HOME/.claude/agents   (read-only)
```

So `cd <agent repo>; run-agent.sh <case> --shell` needs no configuration: the agent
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
[Run an agent instead of a shell](#run-an-agent-instead-of-a-shell) for the Claude Code
recipe. Opt-in with no default: nothing that moves a credential should happen because
someone ran from a particular directory. `run.meta` records the *paths* placed this way
as `home_files=`, never their contents.

The file is **bound, not copied**, so the credential stays in your real home and no
live token is left in the run directory — which people copy around and attach to
tickets. (An empty `.credentials.json` does appear under `results/<stamp>/homedir/`:
that is the mount point Singularity materialises, not the token.)

Three consequences of binding rather than copying, all measured:

- The bind is **read-write**, so an agent refreshing an expiring token writes through
  to your real file. That keeps host and sandbox in sync, and it also means the agent
  under test can modify or corrupt your real credential.
- An **atomic** save — write a temp file, rename over the target — **fails**, because
  you cannot rename over a mount point. In-place writes work. If an agent saves the
  atomic way, copy the file into `results/<stamp>/homedir/.claude/` before the run
  instead.
- An API key avoids all of this where it applies: `SINGULARITYENV_ANTHROPIC_API_KEY`
  is forwarded like the other `SINGULARITYENV_*` variables.

### `SANDBOX_PASS_ENV`: a credential by environment

```bash
claude setup-token                                  # once, interactive: prints a token
export CLAUDE_CODE_OAUTH_TOKEN=...                  # in the launching shell
export SANDBOX_PASS_ENV="CLAUDE_CODE_OAUTH_TOKEN"
./run-agent.sh cases/… --agent-cmd 'claude -p "…"'
```

Names, space-separated; each one that is set in your shell is forwarded through the
`-e` clean environment. Opt-in, no default.

**Why the value is exported rather than put on the command line.** The jail's
environment is handed over as arguments to `env`, and an argument is visible to every
user on the node through `ps` and is written to `argv.txt` in the run directory. An
exported `SINGULARITYENV_<name>` travels in the environment instead. Only the **names**
are ever recorded (`pass_env=` in `run.meta`); the gate checks the variable is set
inside by counting, never printing. Names are validated first — a name like
`a[$(cmd)]` is refused and listed under `pass_env_missing=`, not expanded.

**What this does not protect.** The agent holds the value, and the jail does not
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
the jail. Interactive mode was not tested with this variable.

**Where to keep the token:** a mode-600 file in your real home, e.g.
`~/.config/claude/claude-oauth-token`, read into the environment only at launch. The
jail replaces `$HOME`, so the agent cannot see it. Not under `/project*` (bound
read-only into the jail), not in the repo, and not exported from `~/.bashrc`, because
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

## What the jail guarantees

| | |
|---|---|
| `/share` and the package tree | read-only — writes return `EROFS` |
| filesystems mounted *inside* a site dir | read-only too — each gets its own `:ro` bind (`/restricted/project`, `/restricted/projectnb`) |
| the target `<pkg>/<ver>` | contents masked; absent from `module avail` — **only with a case file**; without one nothing is blinded and the tree is complete |
| sibling versions | readable, so prior art works |
| `$HOME` | private per-run directory, writable, isolated from the real one |
| this harness (`cases/`, `results/`) | masked — the answer key is not readable |
| the workspace | the only writable path |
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
from the jail. `jail.sh` enumerates nested mounts from `/proc/self/mountinfo` and binds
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

Everything below is measured on `singularity-ce 4.5.0-1.el8`, and each point is why
some part of `jail.sh` looks the way it does.

**Bind order is the whole mechanism, and getting it wrong fails silently.** There is
no `--exclude`/`--unbind` flag, so hiding a child of a bound parent means *masking* —
binding an empty directory over it — and the mask must come **after** the parent.
Reversed, the parent overlays the mask and the target is fully readable, with no
error, warning or exit code. `verify-sandbox.sh` builds a deliberately mis-ordered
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
blinding at once. `jail.sh` masks `SGE_ROOT` (resolving the `/usr/local/sge` symlink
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
work, wrong for a jail — so this borrows its bind list and `SINGULARITYENV_*`
handling and composes its own argv. (`--scc-preview` prints what the site expects.)

**Each mask needs its own directory, mode 755, outside the masked tree.** Singularity
materialises nested mount points *inside* the mask source before mounting. So a 555
source fails outright (`mkdirat: permission denied`), a source inside its own target
is a mount loop, and — the quiet one — a single shared source stops being empty once
anything is bound back inside a masked path, making every *other* mask show the stray
entry.

**`--contain` is not enough for `$HOME`.** It gives `$HOME` and `/tmp` fresh tmpfs
capped at 64 MB, but the site bind list includes `/usr1`…`/usr4` and home lives under
one of them, so that read-only bind lands on top and the real home reappears —
measured at 209 entries, readable, and not writable. A per-run directory bound over
`$HOME` *after* the site dirs fixes both isolation and writability, and `--workdir`
keeps the session directories off the 64 MB tmpfs.

**Masking the package dir also hides the module — if the Lmod cache is off.**
Modulefiles are symlinks into the package directory
(`module.7/libraries/fftw/3.3.8.lua -> pkg.7/fftw/3.3.8/modulefile.lua`), so masking
dangles the symlink and Lmod skips it on a live scan: the version reports as
*unknown* rather than existing-but-broken. A cached scan still lists it, so
`LMOD_IGNORE_CACHE=yes` is injected and the gate asserts *absent*, not merely broken.

**Your repo is swept in whether you bind it or not.** The site list includes
`/projectnb`, so a repo living there arrives read-only — which is how an agent finds
its skill files, and also how an answer key leaks. `jail.sh` masks its own directory
automatically (with this run's output bound back, so the agent sees its own run and
nothing else); anything else — a second harness, a notes archive, `.git` — is the
case author's job via `BLIND_PATHS`.

**The version directory entry stays visible**, only its contents are masked. Hiding
the entry as well is possible — mask `<pkg>/` and bind each sibling back — and was
built, then reverted: one extra bind per sibling (47 vs 26 for the worst package in
the corpus) and a second code path, to save an agent glancing at an empty directory.
The module system already reports the version as non-existent, so the normal question
gets a clean answer.

## What an image must provide

- Lmod, and a `MODULEPATH` matching its own OS generation. The `scc-centos7` image
  resolves to `/share/module.7`, which is why a `pkg.7` target makes the pilot a real
  test rather than a mock.
- A toolchain, if the agent is expected to build anything.

## Known limits

- **The network is open.** The jail shares the host network, so anything the agent can
  read, including a credential passed in, can be sent to any host. Measured: an
  unprivileged `singularity exec --net --network none` **does work** here (only `lo`
  inside; the bridged `--net` is refused), so isolation is possible. It is **not
  enabled, by decision**: an agent that needs its model API would then need a host-side
  proxy reachable from inside, and that proxy will not be built.
- **Everything you can read under the site dirs, the agent can read.** `/project*`,
  `/restricted`, `/usr*` and the rest are bound read-only, and POSIX permissions are the
  only filter. That includes `.env` files, keys and tokens in directories you can read.
  Your own `$HOME` is replaced by the private one, so `~/.ssh` and `~/.aws` are not
  there. If that matters, run evaluations as an account with narrow access.
- **The kernel is shared.** Singularity gives mount, PID and IPC isolation, not a
  separate kernel. gVisor and Firecracker would, but need root or a hypervisor, which a
  shared compute node does not offer. No syscall filter is applied (`Seccomp: 0`); one
  is possible with `--security seccomp:<profile>` but has not been measured here.
- **The process cap is only a ceiling on a runaway fork loop.** It was measured to
  reach the jail, not exercised under load. It counts every task you own on the node,
  so a node busy with your other work leaves less room.

- **Container-in-container is unresolved.** Nested Singularity fails in the pilot with
  `libsubid.so.3: cannot open shared object file` — an alma8 binary against CentOS 7
  libraries, *not* the setuid restriction that blocks containers under `bwrap`. The
  host `starter-suid` is setuid, so retest on the alma8 image before concluding.
- **The batch block is asserted, not demonstrated.** The SGE clients cannot load their
  libraries on the CentOS 7 pilot, so the gate can only show `SGE_ROOT` and the spool
  are empty, never that a live `qsub` is refused. Retest on alma8.
- **The pilot image is CentOS 7.** Good for exercising the jail and `pkg.7` installs;
  alma8 work needs the alma8 image. An agent whose references describe alma8 and
  `/share/pkg.8` will disagree with what it sees inside.
