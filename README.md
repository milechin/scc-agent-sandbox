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
~/scc-agent-sandbox/install.sh             # symlinks scc-sandbox into ~/bin (or give a DIR)
cp ~/scc-agent-sandbox/scc-sandbox.conf.example ~/myproj/scc-sandbox.conf    # then edit it

scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code   # the agent, live
scc-sandbox run --config ~/myproj/scc-sandbox.conf --workdir ~/myproj/code \
                --cmd "claude -p 'summarise this repo'"                       # scripted
```

`--workdir` is the project. Everything else lives in the config, a shell file you name with
`--config`. `scc-sandbox.conf.example` is commented line by line.

### 1. The default is the most restricted sandbox

With nothing but an image and a `--workdir`, the sandbox contains:

- the image, read-only;
- your **workdir**: the only place on the shared filesystems the agent can write, and the
  directory it starts in (so a project-scope `.claude/` there is found);
- a private, empty `$HOME` (kept in the run directory) and a private `/tmp` (a per-run directory on the run directory's disk, not the host's `/tmp`).

It does **not** contain `/share`, `/project*`, `/restricted`, `/net`, `/usr/local`, your real
home, the host's `/tmp` or your `$TMPDIR`. Host processes are hidden, and `qsub` is blocked.
Before every run the **gate** checks all of this, and `run` refuses to start if it fails.

### 2. Edit the config: three lines are required

Copy `scc-sandbox.conf.example` and check **three lines**. Everything else in it is commented
out, and optional.

| setting | needed when | what to put |
|---|---|---|
| `IMAGE` | always | the Singularity image. The example's `scc-centos7-2023-06-01.simg` works on the SCC as is |
| `AGENT_BIN` | the agent runs inside | the agent binary. The example's `$HOME/.local/bin/claude` is where Claude Code installs itself. It is bound in read-only, because the sandbox replaces your real `$HOME` |
| `TOKEN_FILE` | the agent needs a login | a mode-600 file holding your token. **For Claude Code, create it first:** [one-time `claude setup-token`](docs/claude-code.md#1-create-a-subscription-token-once). Skip it for an agent that needs no credential |

The project directory is the one other required input, and it comes from the command line:
`--workdir DIR` (or `WORKDIR` in the config).

**Optional**, each commented out in the example and covered below: `RO_DIRS` and `LMOD` (what
the sandbox can see, section 3), `HOST_TMPDIR`, `MASKS` (hide paths), `SETENV` (plain
variables), `RO_BINDS`, `PASS_ENV` and `TOKEN_ENV` (other ways to pass a credential),
`AGENT_CMD` (what runs when you give neither `--cmd` nor `--shell`), and `NAME`.

- **The config is always named, never discovered.** It is sourced, so it is code; one found
  in a project directory would run with your credentials. A `.scc-sandbox.conf` sitting in
  the workdir is not read.
- **What runs:** with neither `--cmd` nor `--shell`, `run` starts the agent on your terminal;
  `--shell` gives a bare shell, `--shell --cmd STR` runs STR live, `--cmd STR` alone runs it
  scripted with output captured, and `verify` runs the gate and nothing else.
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
| `qsub` | `SANDBOX_ALLOW_BATCH=1` in the environment, with `@scc` | see below |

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

### 4. Three ways to set a setting

A setting can come from the **config file**, a **flag**, or an **environment variable**. They
are meant to line up, and the table shows where each exists (`—` means not available there):

| setting | config | flag | environment |
|---|---|---|---|
| image | `IMAGE` | `--image` | `SANDBOX_IMAGE` |
| project directory | `WORKDIR` | `--workdir` | — |
| run name | `NAME` | `--name` | — |
| agent binary | `AGENT_BIN` | — | `SANDBOX_AGENT_DIR` (a whole directory) |
| what to run | `AGENT_CMD` | `--cmd`, `--shell` | — |
| credential | `TOKEN_FILE`, `TOKEN_ENV`, `PASS_ENV` | — | `SANDBOX_PASS_ENV` |
| module command | `LMOD=1` | `--lmod` | — |
| read-only drives | `RO_DIRS` | `--ro-dir` | `SANDBOX_RO_DIRS` |
| hide paths | `MASKS` | `--mask` | — |
| plain variables | `SETENV` | `--setenv` | — |
| extra read-only binds | `RO_BINDS` | — | `SANDBOX_RO_BINDS` |
| host `$TMPDIR` | `HOST_TMPDIR=1` | `--host-tmpdir` | `SANDBOX_HOST_TMPDIR` |
| allow `qsub` | — | — | `SANDBOX_ALLOW_BATCH=1` |
| process cap, verbosity, answer-key paths, instruction dirs | — | — | `SANDBOX_MAX_PROCS`, `SANDBOX_PROC_HEADROOM`, `SANDBOX_VERBOSE`, `SANDBOX_BLIND_EXTRA`, `SANDBOX_AUTOBIND_*` |

The config's names are the environment variable's name without the `SANDBOX_` prefix, except
that the config uses lists where an environment variable can only hold a string. How they
combine:

- **A single value** (image, project directory, name): a flag beats the config, which beats the
  environment.
- **A list** (`RO_DIRS`, `MASKS`, `SETENV`): the config and the flags **add up**. If either gives
  any `RO_DIRS`, an environment `SANDBOX_RO_DIRS` is replaced, not extended.
- **An on/off switch** (`LMOD`, `HOST_TMPDIR`): on if any layer that has it turns it on.
- Relative paths in the config are relative to the config's directory; on the command line, to
  where you are.

For a normal project, use the config and a `--workdir`. Flags are for a one-off change, and
the environment is for the few settings that have no config key.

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

Three steps, all in [docs/claude-code.md](docs/claude-code.md):

1. Create a subscription token once: `claude setup-token`, stored in a mode-600 file
   (`~/.config/claude/claude-oauth-token`), never exported from `~/.bashrc`.
2. In the config: `AGENT_BIN=$HOME/.local/bin/claude` and `TOKEN_FILE=…` (see
   `scc-sandbox.conf.example`).
3. `scc-sandbox run --config my.conf --workdir ~/myproj/code`.

That logs in for both `claude -p` and the interactive TUI. The sandbox's home is clean on
purpose, so the TUI shows its first-run setup screens on each run. Without a config, the same
is done with `SANDBOX_AGENT_DIR` / `SANDBOX_RO_BINDS` and `SANDBOX_PASS_ENV`; the page shows how.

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

## Configuration

Flags on `scc-sandbox` (`--ro-dir`, `--mask`, `--setenv`, `--probe`, `--probe-env`, `--meta`
and `--note` repeat):

| flag | effect |
|---|---|
| `--config FILE` | project settings, a sourced shell file; see `scc-sandbox.conf.example`. Always named, never discovered |
| `--workdir DIR` | shorthand for `--work DIR --cwd DIR`: the writable workspace, and where the agent starts |
| `--host-tmpdir` | also bind the host's `$TMPDIR` (the node's job scratch) read-write, for work that wants the node's local scratch disk rather than the private `/tmp` (which lives on the run directory's disk). The host's `/tmp` is never bound, and a `$TMPDIR` that *is* `/tmp` is refused. Config: `HOST_TMPDIR=1`; environment: `SANDBOX_HOST_TMPDIR=1` |
| `--lmod` | make `module` work inside: mounts `/usr/local` (Lmod and its profile) and `/share` (module files and package trees) read-only, and nothing else. Config: `LMOD=1`. Included in `@scc`, and repeats are dropped. The image's own `/usr/local` is replaced by the host's, and the image needs `/bin/lua` (the ubuntu 18.04 image has none) |
| `--ro-dir PATH` | (repeats) mount `PATH` read-only, nested mounts included; `@scc` is the SCC's standard list. With none, no site directory is mounted |
| `--image FILE` | the image; or `SANDBOX_IMAGE` |
| `--cwd DIR` | `run` only: start the shell or command in DIR (normally `--work`, or below it). Refused if it does not exist on the host |
| `--shell` with `--cmd STR` | `run`: STR runs attached to your terminal (an interactive agent) instead of a bare shell. `--cmd` alone is scripted and captured |
| `--out DIR`, `--work DIR`, `--name NAME` | `run` only: the run directory (default `$PWD/sandbox_files/<name>-<stamp>/`), the writable workspace (default `$OUT/work`), and the label used in the default directory name |
| `--shell` / `--cmd 'STR'` | `run` only: interactive, or scripted with output in `$OUT/agent.stdout` and `.stderr` |
| `--mask PATH` | hide the **contents** of `PATH`: an empty directory is bound over it. Applied last. An absent path is skipped and reported; a path that *is* a site dir is a gate failure (see [How it works](docs/how-it-works.md)) |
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
| `SANDBOX_BLIND_EXTRA` | extra paths to **mask**, **one path per line** — the agent's own `sandbox_files/` and test harness |
| `SANDBOX_PASS_ENV` | names of variables to let through the clean environment, **space-separated**; how an agent gets its token. See [docs](docs/agent-settings.md#sandbox_pass_env-a-credential-by-environment) |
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

### Per-agent settings and credentials

- **`SANDBOX_BLIND_EXTRA`** masks paths that belong to the *agent*, not the task — above all its
  own `sandbox_files/`, so run N+1 cannot read run N's transcript (done for you when the run
  directory lies inside `--workdir`). `--mask` is for the task's answer surfaces.
- **Instructions are found automatically:** run from a directory with a `.claude/` and each
  populated subdirectory (`skills`, `agents`, …) is mounted read-only under the private
  `$HOME`. `SANDBOX_AUTOBIND_DIRS` renames or disables it.
- **A credential** goes through `SANDBOX_PASS_ENV` (names only; the value is never on a command
  line, in `ps`, `argv.txt` or `run.meta`). Keep the token in a mode-600 file and let
  `TOKEN_FILE` read it at launch.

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

