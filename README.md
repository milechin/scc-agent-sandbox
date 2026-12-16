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
docs/                        claude-code.md, agent-settings.md, how-it-works.md — the long form
```

Agent-agnostic — the agent is just a command string — so this directory can be pointed at
anyone's agent.

---

## Quick start

Needs a compute node (`$NSLOTS` set). Clone once, anywhere on a shared filesystem, and put
the command on your `PATH`:

```bash
git clone git@github.com:milechin/scc-agent-sandbox.git ~/scc-agent-sandbox   # once
~/scc-agent-sandbox/install.sh             # symlinks scc-sandbox into ~/bin (or a DIR)
cp ~/scc-agent-sandbox/scc-sandbox.conf.example ~/myproj/scc-sandbox.conf    # then edit it

scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code --shell   # a shell inside
scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code --agent claude   # Claude Code inside
scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code --agent claude -- -p 'summarise this repo'
```

`--workdir` is the project. The sandbox's settings live in the config, a shell file you name
with `--config`; `scc-sandbox.conf.example` is commented line by line. **Which agent runs** (its
executable, arguments and token) lives in a small settings file per agent, chosen with
`--agent` (`agents/claude.sh` today; see [Agents](#agents)). The config is only about the sandbox.

### 1. The default is the most restricted sandbox

With nothing but an image and a `--workdir`, the sandbox contains:

- the image, read-only;
- your **workdir**: the only place on the shared filesystems the agent can write, and the
  directory it starts in (so a project-scope `.claude/` there is found);
- a private, empty `$HOME` (kept in the run directory) and a private `/tmp` (a per-run directory on the run directory's disk, not the host's `/tmp`).

It does **not** contain `/share`, `/project*`, `/restricted`, `/net`, `/usr/local`, your real
home, the host's `/tmp` or your `$TMPDIR`. Host processes are hidden, and `qsub` is blocked.
Before every run the **gate** checks all of this, and `run` refuses to start if it fails.

### 2. Edit the config: one line is required

Copy `scc-sandbox.conf.example` and check **one line**. Everything else in it is commented
out, and optional.

| setting | needed when | what to put |
|---|---|---|
| `IMAGE` | always | the Singularity image. The example's `scc-centos7-2023-06-01.simg` works on the SCC as is |

The project directory is the one other required input, and it comes from the command line:
`--workdir DIR` (or `WORKDIR` in the config).

**Optional**, each commented out in the example and covered below: `RO_DIRS` and `LMOD` (what
the sandbox can see, section 3), `HOST_TMPDIR`, `MASKS` (hide paths), `SETENV` (plain
variables), `RO_BINDS` and `NAME`.

- **The config is always named, never discovered.** It is sourced, so it is code; one found
  in a project directory would run with your credentials. A `.scc-sandbox.conf` sitting in
  the workdir is not read.
- **What runs:** `scc-sandbox run` needs a mode: `--shell` gives a shell, `--shell --cmd STR`
  runs STR live, `--cmd STR` alone runs it scripted with output captured, and `verify` runs the
  gate and nothing else. To start an agent, add `--agent NAME` ([Agents](#agents)).
- **Run directories** go to `$PWD/sandbox_files/<project>-<stamp>/` (`--out` overrides). When
  that lies inside the workdir it is **masked** from the agent, or the second run could read
  the first run's transcript; `run.meta` says so.

### 3. Adding features, least exposure first

Each feature is a line in the config or a flag, and each adds exactly what the table says.
Nothing is on unless you ask.

| to get | add (config / flag) | what the agent can then see or do |
|---|---|---|
| the `module` command | `LMOD=1` / `--lmod` | `/usr/local` and `/share`, read-only |
| specific shared drives | `RO_DIRS=( /projectnb/myproj )` / `--ro-dir DIR` | those directories, read-only, and everything under them that you can read |
| **all** the SCC's shared drives | `RO_DIRS=( @scc )` / `--ro-dir @scc` | `/share`, `/project*`, `/rproject*`, `/restricted`, `/net`, `/ad`, `/usr1`–`/usr4`, `/usr/local`, all read-only |
| more scratch space | `HOST_TMPDIR=1` / `--host-tmpdir` | your node's `$TMPDIR`, **read-write** (never the host's `/tmp`) |
| `qsub` | `ALLOW_QSUB=1` / `--allow-qsub` | see below |

```bash
# scc-sandbox.conf: start from the most restricted sandbox, then uncomment what you need
LMOD=1                                  # + the module command
#RO_DIRS=( /projectnb/myproj )          # + one shared drive
#RO_DIRS=( @scc )                       # + every SCC drive (includes what LMOD=1 adds)
```

Everything mounted this way is **read-only**, nested mounts included, and a repeated directory
is bound once. `--mask PATH` then hides a path *under* a mounted directory (the example in
[Without a config](#without-a-config-flags-only) does this). `@scc` is a literal keyword, not
a shell variable.

**`qsub` is the one feature that breaks containment.** It is blocked by default: the SGE root
is masked and its spool is not mounted. A submitted job runs on the host as you, outside every
mask, so with it on the agent can write anywhere you can and read what was hidden. The gate
prints a warning and `run.meta` records `batch_blocked=0`. Whether a live `qsub` works from the
CentOS 7 image is untested: its SGE clients fail to load their libraries there.

### 4. Config first, flags for one-off changes

The config file is the main interface: put a project's settings there once. Flags change one
run without editing the file (`--lmod`, `--ro-dir /extra/dir`, `--max-procs 0`, …). Every
setting has a config key; the [settings reference](#settings-reference) lists each key with its
flag. **Environment variables are not an interface:** any `SANDBOX_*` variable in your shell is
ignored, with a warning, so a stray one cannot change a run. (A variable you *name* as a
credential, with `--pass-env`, is passed in by name; that is a different thing.)

How a flag and the config combine:

- **A single value** (`IMAGE`, `WORKDIR`, `NAME`, `MAX_PROCS`): the flag replaces the config.
- **A list** (`RO_DIRS`, `MASKS`, `SETENV`, `RO_BINDS`): the flags are **added** to
  the config's.
- **An on/off switch** (`LMOD`, `HOST_TMPDIR`, `ALLOW_QSUB`, `VERBOSE`): on if either turns it on.
- Relative paths in the config are relative to the config's directory; on the command line, to
  where you are.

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

### Agents

An agent is a small settings file in `agents/`, one per agent, holding what is specific to it:
its **executable**, its **arguments**, its **token** and the instruction directory it looks for.
`--agent NAME` reads `agents/NAME.sh` and turns those settings into the same flags you could
give by hand (so the sandbox is still composed in one place and the gate checks exactly what
runs). With `--agent` and no `--shell`/`--cmd`, `run` starts the agent live on your terminal:

```bash
scc-sandbox run --config my.conf --workdir ~/myproj/code --agent claude                    # Claude Code, live
scc-sandbox run --config my.conf --workdir ~/myproj/code --agent claude -- -p 'hello'      # after --, arguments for the agent
scc-sandbox run --config my.conf --workdir ~/myproj/code --agent claude --cmd "claude -p hi"   # your own command, captured
```

`agents/claude.sh` is the one shipped; edit its first lines (or copy it): `AGENT_EXECUTABLE`,
`AGENT_ARGS`, `TOKEN_FILE`, `TOKEN_ENV`, `AGENT_AUTOBIND`. For another agent (Gemini, …) copy
`agents/TEMPLATE.sh` to `agents/<agent>.sh` and fill it in. **Nothing is copied into your working
directory:** a bare name is looked up in this clone's `agents/` only, never in the current or
working directory (the file is sourced code and the agent can write the workdir). To keep your own
copy anywhere, give its path: `--agent ./my-claude.sh`.

**Claude Code**, three steps, all in [docs/claude-code.md](docs/claude-code.md):

1. Create a subscription token once: `claude setup-token`, stored in a mode-600 file
   (`~/.config/claude/claude-oauth-token`), never exported from `~/.bashrc`.
2. Check the paths at the top of `agents/claude.sh`.
3. `scc-sandbox run --config my.conf --workdir ~/myproj/code --agent claude`.

That logs in for both `claude -p` and the interactive TUI. The sandbox's home is clean on
purpose, so the TUI shows its first-run setup screens on each run. Without `--agent`, the same
is done with flags (`--ro-bind`, `--pass-env`, `--autobind`); the page shows how.

### Where to clone it, and where to run it from

**Clone it on a shared filesystem** — a project disk or your home directory. Not
`/scratch` or `/tmp`: those are node-local, so a clone made on a login node is not
there when the job lands on a compute node.

**Run it from wherever the results belong.** `sandbox_files/<name>-<stamp>/` is written to
the directory you run *from*, not the clone — the harness is a mechanism, not a data
store. So the usual invocation is from the agent under test, which also gets its
instructions mounted automatically (see [docs/agent-settings.md](docs/agent-settings.md)):

```bash
S=/projectnb/<your-project>/scc-agent-sandbox   # the clone, once
cd /projectnb/<your-project>/my-agent           # the agent under test
IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
"$S/scc-sandbox" run --image "$IMG" --shell
```

`--out <dir>` overrides the location outright. Running from inside the clone, as the
quick start does, puts results in `sandbox_files/`, which is `.gitignored`.

**Symlinks are fine.** Every script finds its real location with `readlink -f`, so
`install.sh` (or your own `ln -s`) can put `scc-sandbox` (or `software-test.sh`) in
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

## Settings reference

One row per setting: the **config key**, and the **flag** that changes it for a single run (`—`
means there is no flag). Lists are written `KEY=( a b )` in the config and repeat as a flag.

| config key | flag | effect |
|---|---|---|
| `IMAGE` | `--image FILE` | the Singularity image |
| `WORKDIR` | `--workdir DIR` | the project: the writable workspace and where the agent starts (`--work DIR --cwd DIR`) |
| `NAME` | `--name NAME` | label used in the default run-directory name |
| — | `--pass-env NAME` | variables already in your environment to pass in, by name |
| `LMOD=1` | `--lmod` | the `module` command: `/usr/local` and `/share`, read-only |
| `RO_DIRS` | `--ro-dir PATH` | site directories to mount read-only, nested mounts included; `@scc` is the SCC's standard list |
| `RO_BINDS` | `--ro-bind SRC:DST` | an extra read-only bind |
| `HOST_TMPDIR=1` | `--host-tmpdir` | also bind the node's `$TMPDIR` read-write (never the host's `/tmp`; refused if `$TMPDIR` is `/tmp`) |
| `MASKS` | `--mask PATH` | hide the **contents** of `PATH`: an empty directory is bound over it, applied last. An absent path is skipped and reported; a path that *is* a mounted drive is a gate failure (see [How it works](docs/how-it-works.md)) |
| `SETENV` | `--setenv K=V` | a **non-secret** variable for the sandbox. It appears in `ps` and `argv.txt`; credentials use `--pass-env` |
| `ALLOW_QSUB=1` | `--allow-qsub` | allow batch submission: mounts `/usr/local` and `/var/spool/sge`. **Breaks containment**; see section 3 |
| `MAX_PROCS` | `--max-procs N` | cap on tasks you may run on the node, threads included; `0` turns it off. Default: what you already have plus 2048 |
| `AUTOBIND_DIRS` | `--autobind NAME` | instruction directory names (like `.claude`) to look for in the working directory (or where you ran from, without --workdir) and mount under the private `$HOME`. Default none; `agents/claude.sh` adds `.claude` |
| `VERBOSE=1` | `--verbose` | show Singularity's INFO/WARNING output while diagnosing |
| — | `--config FILE` | the config to use. Always named, never discovered |
| — | `--shell`, `--shell --cmd STR`, `--cmd STR` | `run`, one is required: a shell; STR live on your terminal (an interactive agent); STR scripted, with output in `$OUT/agent.stdout` and `.stderr` |
| — | `--out DIR`, `--work DIR`, `--cwd DIR` | `run`: the run directory (default `$PWD/sandbox_files/<name>-<stamp>/`), the workspace if it is not the workdir, and the start directory (refused if absent) |
| — | `--agent NAME\|PATH`, `-- ARGS` | `run`/`verify`: load an agent's settings file (`agents/NAME.sh`, or a path); arguments after `--` go to the agent |
| — | `--probe FILE`, `--probe-env K=V`, `--meta K=V`, `--note TEXT` | for workloads: extra gate checks, a variable the probes alone see, a `run.meta` line, a gate-header and banner line. See [Writing a workload](#writing-a-workload) |

### `--ro-dir` and `@scc`: which site directories are mounted

By default none are. `--ro-dir PATH` (or `RO_DIRS` in a config) mounts `PATH` read-only, with any
filesystems mounted beneath it. `@scc` is not a path and not an environment variable: it is a
literal keyword that `scc-sandbox` replaces with the SCC's standard list, so you need not type
it out. It works in `--ro-dir @scc` and `RO_DIRS=( @scc )`, and mixes with ordinary paths:
`--ro-dir @scc --ro-dir /other/dir`.

```
/share  /usr1 /usr2 /usr3 /usr4  /var/spool/sge  /project  /projectnb  /projectnb2
/restricted  /rproject  /rprojectnb  /rprojectnb2  /net  /ad  /usr/local
```

One entry is never mounted: `/var/spool/sge`, the batch-system spool. It is in the list but
skipped unless `ALLOW_QSUB` is set, so jobs cannot be submitted. A directory that does
not exist on the host is skipped too. The list is `_SANDBOX_SCC_DIRS` in `lib/sandbox.sh`, and
`scc-sandbox.conf.example` shows it commented out so you can keep only what you need.

A `--mask` has to name a path *under* a mounted directory, not the directory itself. In the
example in [Without a config](#without-a-config-flags-only), `--ro-dir @scc` mounts `/share`
and `--mask /share/some/dir` hides a directory inside it. Without the mount, the mask has
nothing to sit on and is skipped.

### Per-agent settings and credentials

- **An agent's own prior runs** are an answer key: its `sandbox_files/` is masked for you when
  the run directory lies inside `--workdir`, and any other path of that kind goes in `MASKS`.
- **Instructions are found automatically, when an agent asks:** `agents/claude.sh` asks for `.claude`,
  so a project's `.claude/` has each populated subdirectory (`skills`, `agents`, …) mounted
  read-only under the private `$HOME`. `AUTOBIND_DIRS` / `--autobind` name others.
- **A credential** goes in by name (an agent's `TOKEN_FILE`, or `--pass-env`); the value is never
  on a command line, in `ps`, `argv.txt` or `run.meta`. Keep the token in a mode-600 file.

Details, with the reasoning and the measurements: [docs/agent-settings.md](docs/agent-settings.md).

## What the sandbox guarantees

| | |
|---|---|
| the site dirs (`/share`, `/project*`, … — **only those you mount**) | read-only — writes return `EROFS` |
| filesystems mounted *inside* a site dir | read-only too — each gets its own `:ro` bind (`/restricted/project`, `/restricted/projectnb`) |
| every `--mask` path | contents hidden, and not readable through `/proc/<pid>/root` either — **only if you pass one**; with none, nothing is hidden |
| `$HOME` | private per-run directory, writable, isolated from the real one |
| this harness (`lib/`, `workloads/`, `sandbox_files/`) | masked where its filesystem is mounted — a workload's answer key is not readable. A run directory inside the workdir is masked too |
| the workspace | the only writable path *on the shared filesystems*. Also writable: the private `$HOME`, `/tmp` and `/var/tmp` (per-run directories on the run directory's disk, never the host's), and the host's `$TMPDIR` **only if you pass `--host-tmpdir`** |
| batch submission | blocked — `SGE_ROOT` masked, spool unbound, clients dangle |
| host processes | hidden — private PID and IPC namespace (`--pid --ipc`); 5 visible, not ~284 |
| process count | capped — `ulimit -u`, your current tasks plus 2048 by default |
| privileges | none — `CapEff` all zero, `no_new_privs` set (asserted, not enforced by this repo) |

There is no write path from the sandbox back into your real home: the private `$HOME` is a
per-run directory, and a credential is passed by name, never bound as a file.

### How it works, and inspecting mounts

Bind order is the whole mechanism (Singularity has no `--exclude`, so a mask is an empty
directory bound over a path, and it must come after its parent). `:ro` does not reach nested
mounts, so each gets its own bind. The PID/IPC namespaces are private. Every claim in the
guarantees table above was measured, and `scc-sandbox verify` re-checks it. The measurements,
the surprises, and how to inspect mounts from inside are in
[docs/how-it-works.md](docs/how-it-works.md).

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

