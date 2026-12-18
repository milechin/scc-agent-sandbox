# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# scc-agent-sandbox

A general Singularity sandbox for running experimental or untrusted work on the BU SCC
(`scc-sandbox`), plus **workloads** that sit on top of it. The first and only workload,
`workloads/software-test/`, evaluates **software-install agents**: run an agent against a
real package tree with one version hidden and see what it does.

`README.md` is the short guide; `docs/how-it-works.md` (every gotcha, all measured rather than
assumed), `docs/agent-settings.md`, `docs/claude-code.md` and `docs/writing-a-workload.md` hold the long form; `workloads/software-test/README.md` documents the workload. This file carries
what they do not: how to work on it, what is still open, and what was tried and rejected.

## Origin

Prototyped inside <https://github.com/bu-rcs/scc-agents> (branch
`install_software_v2`, directory `agent-sandbox/`) and extracted with
`git filter-branch --subdirectory-filter`, so the first 11 commits predate this repo
and reference that context. That repo keeps its own **bwrap**-based harness under
`tests/`, which is specific to one skill and its references; this one is deliberately
agent-agnostic and was never meant to replace it.

## Architecture

Three layers: the core, the agent settings files in `agents/`, and the workloads. No build, no dependency install, no test framework — everything runs from a
compute node with `$NSLOTS` set.

**One command, two ways to drive it.** `scc-sandbox` takes either flags (how a workload calls
it) or `--config FILE` plus `--workdir DIR` (how a person does). The config is sourced shell,
**always named, never discovered**, because it is code that would run with the user's
credentials. `--workdir` is the writable workspace *and* the cwd (`--work` + `--cwd`). The
config is resolved **once**, in `scc-sandbox` itself, into flags and `SANDBOX_*` variables (an
**internal** channel to `lib/` and to the child gate; see below):
masks, binds, `RO_DIRS`, `--pass-env` names. `run` then hands the gate those *resolved* settings, not the raw
flags — forwarding the raw flags would source the config a second time and could disagree
with the run. `run` is the default verb (`scc-sandbox --config … --agent claude`; `scc-sandbox run …` means the same); `verify` is the explicit other one. `install.sh` symlinks the command onto `PATH`; every script resolves its location
with `readlink -f`, so a symlink works (it used to be the documented failure).

**The core knows no agent; settings files do.** `AGENT_EXECUTABLE`, `AGENT_ARGS`, `TOKEN_FILE` and
`TOKEN_ENV` used to be config keys; the maintainer moved them out so the sandbox config is only
about the sandbox (they now die with a pointer). `agents/<name>.sh` is a settings-only file and
`agents/lib.sh` (sourced by `scc-sandbox`) loads it for `--agent NAME`. It only adds *flag values*
to the lists `scc-sandbox` already has — `--ro-bind` + `PREPEND_PATH` for an executable under
`$HOME` (`readlink -f`, bound at the same path), a `--pass-env` name for the token (read from
`TOKEN_FILE` into `scc-sandbox`'s own environment, `run` only, never a flag), and a
live `--shell --cmd` start — so it never composes an argv and "verified is what runs" holds.
Arguments after `--` go to the agent. **`--agent NAME` is looked up in the clone's `agents/` only,
never in the cwd or workdir**: it is sourced code and the agent can write the workdir. A path
(`--agent ./x.sh`) is the explicit alternative. There was a separate `scc-claude` command first;
the maintainer had it folded into `--agent` ("one command") and no shortcut kept. To add an agent,
copy `agents/TEMPLATE.sh`. Never test with `agents/claude.sh` as-is: it reads the real token file;
use a scratch settings file with a dummy token.

**The environment is not an interface.** The config is the main way to set things and flags are for
one-off changes; every setting has a config key (`ALLOW_QSUB`, `MAX_PROCS`,
`VERBOSE`, `RO_BINDS`, ... each with a flag where a one-off makes sense). `scc-sandbox`
**unsets any `SANDBOX_*` variable it inherits** (warning with the names) before reading anything, so
a stray one in a user's shell cannot silently change a run. The `SANDBOX_*` variables that `lib/`
reads still exist, but only as the internal channel `scc-sandbox` fills from the config and flags.
The one exception is the gate: `run` calls `scc-sandbox verify` as a direct child with
`_SBX_PARENT=$$` and the child honors the inherited variables only if that equals its `$PPID`
(a spoofed value does not match). Do not add a user-facing environment variable; add a config key.
Combining rules: a single value is flag > config; a list is config + flags; a switch is on if
either turns it on.

**The sandbox mounts no site directories by default** — only the image, the workspace, the private
`$HOME`; the host's `/tmp` is never bound and its `$TMPDIR` only with `--host-tmpdir` / `HOST_TMPDIR=1`
(refused if `$TMPDIR` is `/tmp` itself; the software-test workload passes it for build scratch). `RO_DIRS` / `--ro-dir` opts them in read-only,
and `@scc` is the SCC's standard list. `--lmod` (`LMOD=1`) is the minimal pair for the `module` command: `/usr/local` + `/share`, measured sufficient (1180 modules listed, `fftw` found). The software-test workload passes `--ro-dir @scc`. If the
run directory (`$PWD/sandbox_files/…`, renamed from `results/`) lies inside the workdir it is
added to the masks (internally `SANDBOX_BLIND_EXTRA`), or the second run could read the first's transcript. `--cwd`
sets `SANDBOX_START_DIR` → `singularity --pwd` (run only, deliberately not applied to the gate,
whose workspace differs), and `--shell --cmd COMMAND` runs a live, uncaptured command, which is how
an interactive agent starts.

**The core** knows nothing about packages, Lmod or case files. A workload talks to it only
through the `scc-sandbox` CLI:

- **`scc-sandbox`** — `run` (the default; the word may be left out) and `verify`. `run` calls `scc-sandbox verify` with the *same
  resolved settings* before launching and refuses to start if it fails; flags are listed in the
  usage header (`--config --workdir --image --agent … -- ARGS --ro-dir --lmod --mask --setenv --pass-env
  --probe …`).
  `verify` accepts and ignores `--out/--work/--cwd/--shell/--cmd`. `run` forwards the
  *resolved* image, masks, env, probes and notes to the gate.
- **`lib/sandbox.sh`** — the only place that composes an argv. Sourced (not executed) by
  `scc-sandbox`, so verification and running use literally the same mounts; if they
  diverge, the gate stops proving anything about the run. `build_sandbox_args <image>
  <work> <out> <emptydir> [mask…]` fills `SANDBOX_ARGS` (the `singularity exec …` argv,
  image last), `SANDBOX_ENV` (`SINGULARITYENV_*` pairs passed via `env`), and
  `SANDBOX_MASKED` / `SANDBOX_MASK_SKIPPED` / `SANDBOX_MASK_SAMEDST`. Its second function,
  `build_sandbox_args_misordered`, exists solely as the gate's negative control.
- **`lib/gate.sh`** — the gate. Runs every probe inside *one* container instance so it
  tests the real composed mount set. Core probes are a heredoc fed by `SBX_*` environment
  variables and list files under `$OUT/probes/` (never spliced into a quoted string);
  workload probes are sourced from `$OUT/probes/NN.sh`. Exit non-zero means do not run.

**A workload** passes flags and never composes an argv — the rule that keeps the
"verified is what runs" guarantee. `workloads/software-test/`:

- **`software-test.sh`** — `run`/`verify`; turns a case (or flags) into a target mask,
  `--setenv LMOD_IGNORE_CACHE=yes`, `--probe probes.sh`, `--probe-env`, `--meta`, `--note`.
  Owns the `PKG`/`VER` guard and the `EXPECT_BIN` check.
- **`probes.sh`** — in-container checks: `module`, package root read-only, target hidden
  and reported *unknown*, prior version readable, `cases/` masked. Emits `check`/`expect`.
- **`cases/*.env`** — sourced shell: `IMAGE`, `PKG_ROOT`, `PKG`, `VER`, `PRIOR_VER`,
  optional `EXPECT_BIN` and `BLIND_PATHS=()`. **Optional**: a run works without one given
  `--image`, blinding nothing and verifying everything else — and the
  no-case path *says* it blinded nothing. Empty `PKG`/`VER` are a live input:
  `"$PKG_ROOT/$PKG/$VER"` collapses to `"$PKG_ROOT//"`, which exists, so an unguarded `-d`
  test masks the entire package tree while the gate reports a clean blind. The core cannot
  catch this (it only sees a path), which is why the guard lives in the workload.
- The bundled case moved from `cases/` to `workloads/software-test/cases/` and the old path is
  intentionally gone. The root wrappers `run-agent.sh` / `verify-sandbox.sh` were removed: call
  `software-test.sh run|verify` directly.

**Workload probes must not leak into the real run.** `--probe-env` values reach the gate's
container only; `--setenv` reaches both. Putting a value the agent must not see (a version
name, a prior version) in `--setenv` would hand it over. Credentials never go through
either flag: they sit on the `env` command line and show in `ps` and `argv.txt`.

**Bind order is the entire security model.** Singularity has no `--exclude`; hiding a
child of a bound parent means binding an empty directory over it, and the mask must be
appended *after* the parent or it silently does nothing. Hence the section numbering in
`build_sandbox_args`: 1 isolate → 2 read-only site dirs → 3 private `$HOME` over them →
4 workspace → 5 scratch → 6 agent runtime and `SANDBOX_RO_BINDS` → **7 masks, last**.
Any new bind must be placed by asking whether it should shadow or be shadowed.

**A `:ro` bind does not reach filesystems mounted under it.** Nested mounts keep their
own flags, so section 2 enumerates them from `/proc/self/mountinfo` and binds each
`:ro` after its parent. This was live: `/restricted/project` and
`/restricted/projectnb` were `rw` inside, and the sandbox could write any restricted
project the user could. It read as contained because the obvious probe — a write at
the mount root — fails with `EACCES` on permissions, so the gate must assert `EROFS`
specifically. Nothing else in the site list has nested mounts *today*; the enumeration
is per-host and per-run for that reason, and must not be turned back into a list.

**Mounts are not the only view of the filesystem.** `--contain` does not unshare PID, so
the sandbox saw ~284 host processes, and `/proc/<pid>/root/share/pkg.7/<pkg>/<ver>` of any
same-user process outside listed the **unmasked** target (a process's root is its own
mount namespace, where no mask exists); `/proc/<pid>/environ` of those processes was
readable too. Every other probe asked about a path in the sandbox's own view, so the gate
passed throughout. `lib/sandbox.sh` passes `--pid --ipc`, and the gate asserts the leak through
`/proc` plus a negative control that rebuilds the argv without them and requires the leak
to reappear. When adding an isolation control, ask what *other* route reaches the thing
it guards.

Two consequences that are easy to break:

- Each mask gets its **own** directory under `$emptydir` (`_mask` numbers them). A
  shared source stops being empty as soon as anything is bound back inside a masked
  path, and the stray entry then appears in every other mask.
- The harness masks **itself** (`SANDBOX_SELF_DIR`) because the site bind list sweeps
  in `/projectnb`, `/usr1`, `/project`; the current run's `$OUT` is bound back on top
  so the agent sees its own run and no other. `$emptydir` must therefore be mode 755
  and live outside the harness tree.

**There is no instruction-directory autobind.** `lib/sandbox.sh` used to find an agent's `.claude/`
in the launch directory and bind each populated subdirectory read-only under the private `$HOME`
(`--autobind`, `AUTOBIND_DIRS`, `AGENT_AUTOBIND`, the gate's readable/writable-parent checks,
`autobound=` in `run.meta`). Measured with Claude Code 2.1.x and its debug log: the agent starts in
`--workdir`, finds the project's `.claude/skills` as project scope on its own, and with the autobind
on it listed each skill twice (user 1 + project 1) and skipped the sub-agent as a duplicate. The
maintainer had it removed. Only a launch directory that differs from `--workdir` (the old
software-test habit) would need it back; do not re-add it without that need.

**There is no `SANDBOX_HOME_FILES`.** It bound a credential file read-write into the private
home, which made it the only write path from the sandbox back into the real home. Once the token
route was measured to log in (`claude -p` and the interactive TUI, no credential file bound) it had
no remaining use, so it was removed rather than kept as a hole. Do not re-add a bind of a real-home
file without a new reason.

`--pass-env` (an agent file's `TOKEN_FILE` feeds it) is the route for a credential (internally `SANDBOX_PASS_ENV`): names of variables to let through
`-e`, exported as `SINGULARITYENV_<name>` in `scc-sandbox`'s own environment. **Never** add
a value to `SANDBOX_ENV` — it becomes the argument list of `env`, so it would show in
`ps` for every user on the node and be written to `argv.txt`. Only names are recorded.
Names are validated before `${!name}`, which would otherwise expand `a[$(cmd)]`.

`apply_sandbox_limits` (a `ulimit -u`, called by both scripts) is a ceiling on a runaway
fork loop. The default is *current threads + headroom*, not a constant: RLIMIT_NPROC
counts every task of the real user on the node, threads included, so a fixed number can
break the launch itself.

**There is no `SANDBOX_HOME_COPIES` and no seed builder.** The private home starts empty and stays
that way: none of the user's local settings are carried in, so a run is not contaminated by them,
and a user who wants some can arrange it themselves (settings formats change over time). They were
removed together: the token logs in, and the only thing the seed bought was skipping Claude's theme
picker and trust prompt, at the cost of copying part of the real `~/.claude.json` and maintaining a
helper (`tools/claude-home.sh`). If a file ever must be copied in, copy rather than bind — the agent
rewrites its state (`~/.claude.json` grew from 1.3 KB to 42 KB in one short run). Do not re-add
either without a new reason.

`$OUT` defaults to `$PWD/sandbox_files/<case>-<stamp>/`, not the clone: the harness is a
mechanism, not a data store. The gate still verifies with `$OUT` under the harness
directory on purpose — that is the nested layout where the run directory is restored
inside the harness mask, strictly harder than the un-nested default and still live
whenever anyone runs from the clone. Do not "align" it to `$PWD`. The one exception is a **shared install** whose clone the user cannot write (found when a colleague ran
the command from `/projectnb/dvm-rcs/apps/`: `mkdir: cannot create directory .../.verify.NNN`): the gate then
falls back to a private `mktemp -d` under `$TMPDIR`, which is exactly the un-nested layout such a user's real runs
have. **The clone must never need to be writable to run**; the gate was the only thing that wrote there.

The run directory holds `work/` (the writable workspace), `homedir/` (`$HOME`
inside), `run.meta`, `argv.txt` (the exact argv, for auditing a disputed run),
`verify.log`, and `agent.stdout`/`.stderr` for scripted runs.

## Commands

```bash
IMG=/share/singularity/images/files/scc-centos7-2023-06-01.simg
./scc-sandbox verify --image $IMG                         # the core gate, bare sandbox: 14 checks
./scc-sandbox verify --image $IMG --ro-dir @scc           # …with the SCC dirs mounted: 17 — run after ANY lib/ change
./scc-sandbox        --image $IMG --ro-dir @scc --mask DIR --cmd '…'   # a workload-free run (`run` is the default verb)
./scc-sandbox        --config my.conf --workdir DIR --agent claude   # an agent from a config, in DIR (see scc-sandbox.conf.example)
ST=workloads/software-test/software-test.sh; C=workloads/software-test/cases/fftw-3.3.8.env
$ST verify $C                                    # the gate with the software-test checks
$ST run    $C --shell                            # interactive, inside the sandbox
$ST run    $C --agent-cmd '…'                    # scripted; output captured to $OUT
$ST verify $C --verbose                          # restore Singularity INFO/WARNING
shellcheck scc-sandbox lib/*.sh workloads/software-test/*.sh   # sources carry shellcheck directives; not installed by default
```

The gate needs a compute node (`$NSLOTS` set) and the pilot image; it is read-only with
respect to `/share`. There is no single-test runner: the gate is one function and prints
per-check `ok`/`FAIL` lines. To iterate on one check, edit the probe heredoc in
`lib/gate.sh` (core) or `workloads/software-test/probes.sh` (workload) — all probes share
one container invocation on purpose.

**Check a refactor against a baseline.** Save the gate's output from the commit you start
from (with and without a case), then compare the *check labels*, not just the pass count:
a moved check can vanish while the count still looks right.

## Working agreements

These came out of building it, usually the hard way.

- **Measure, then write.** Every claim in the README was verified by running it. The
  ones that were "obvious" are exactly the ones that turned out wrong: `--contain`
  looked like it isolated `$HOME` (it did not, `/usr1` was bound over it); nested
  Singularity looked like a setuid problem (it was a missing library); a shared
  "empty" mask directory looked empty (it was not, once a nested mount point was
  materialised in it).
- **Masking is not subtraction.** A mask only shadows a path *nested under* a bound
  one. Against an identical destination Singularity keeps the FIRST bind and drops the
  later one silently, so anything in `RO_DIRS` that must be hidden has to be
  omitted from that list instead — measured four ways when the SGE spool stayed
  readable with a mask sitting in the argv doing nothing. Before adding a mask, check
  whether its target is its own bind destination.
- **A gate that cannot fail proves nothing.** `lib/gate.sh` builds a deliberately
  mis-ordered argv and asserts it *fails* to blind. Any new check should be able to
  answer "would this fire if the thing it guards broke?" — three times a check passed
  while the failure it existed to catch was live. The third was this very control: its
  mask source was the shared mask directory, which holds `m1…mN` by then, so it "leaked"
  whatever the order was. It was only found by **tampering with a throwaway copy** of the
  harness (putting the argv in the correct order) and watching the gate stay green. Do
  that for any new control: break the thing it guards in a copy, and see it go red.
- **Test the default configuration.** Two bugs shipped because testing always passed
  `--out` somewhere convenient, so the default path — the one everyone actually uses —
  was the single configuration never exercised. The gate now runs in the same layout
  as a real run for this reason.
- **Stay agent-agnostic.** The agent is an executable plus arguments, described in a settings file
  under `agents/` that the core only loads. No knowledge of a particular
  skill, prompt, or reference layout belongs here, or the repo stops being liftable
  to someone else's agent. Anything task-specific (a package tree, Lmod, a case) belongs
  in a workload, never in `lib/` or `scc-sandbox`; the core takes masks, environment
  pairs and probe files and does not know what they are for.
- **Corrections belong in the file, not just the fix.** Where an earlier claim was
  wrong, the file says so (see the correction note in
  `workloads/software-test/cases/fftw-3.3.8.env`), so
  nobody re-derives a conclusion that was already tested and discarded.

## Open items

1. **The alma8 image.** The pilot is CentOS 7, which exercises the sandbox machinery
   honestly but cannot test an agent whose references describe alma8 and
   `/share/pkg.8`. When that image exists, a case only needs `IMAGE=` and
   `PKG_ROOT=/share/pkg.8` changed.
2. **The batch block needs alma8 to be proven.** `qsub` is a host escape — a job runs
   outside every mask, so it breaks containment and blinding together — and `lib/sandbox.sh`
   now masks `SGE_ROOT` and omits the spool. But on the CentOS 7 pilot the SGE clients
   already fail with `libssl.so.1.1: cannot open shared object file`, so the gate
   asserts the mask is in place and cannot assert that a live `qsub` is refused. Same
   alma8-binary-on-CentOS-7 accident as item 3. Retest there; until then the block is
   configuration, not a measured guarantee.
3. **Container-in-container is unresolved, not disproven.** Nested Singularity failed
   in the pilot with `libsubid.so.3: cannot open shared object file` — an alma8 binary
   against CentOS 7 libraries, *not* the setuid restriction that blocks containers
   under bwrap. `starter-suid` is setuid on the host. Retest on the alma8 image before
   concluding either way; it is the main capability this backend might add.
4. **`RO_BINDS` is unchecked.** Optional and per-agent, so a typo in a source
   path fails silently. An assertion that each `src` exists would be cheap.
5. **BU-specific by construction, and now deliberately so.** The core is named
   `scc-sandbox`; the site bind list (`@scc`) is opt-in through
   `RO_DIRS`; `/share/pkg.N` and image paths live in the software-test workload
   and its cases. Making the site profile fully external for other institutions was
   considered and declined for now — scope is other SCC uses only.
6. **Interactive login with an agent-file token works** (the maintainer ran the TUI with a real
   token, no credential file and no seed). It shows the theme picker on each run, because the home
   is clean by design.

7. **The `--agent` path was measured with a dummy token, `claude --version` and Claude's debug log, not a live login.**
   Interactive mode (`--agent claude`, a real TTY and the TUI) against the real credential need the user to run them; the token file is never read by the
   assistant. Known quirk when testing from `/scratch` with `--host-tmpdir`: `$TMPDIR` is bound read-write, so a
   write beside the workdir succeeds there. That is the scratch bind, not the workdir.

8. **The process cap (`MAX_PROCS`) is only a ceiling on a runaway fork loop.** The gate checks that it
   reaches the sandbox; it was never exercised under load, and it counts every task the user owns on
   the node, so a node busy with other work leaves less room.

## Decided and reverted — do not relitigate without new information

- **Auto-discovering a project config** (`./.scc-sandbox.conf`) was declined by the maintainer: the
  config is sourced, so finding one in a project directory would execute it outside the sandbox
  with the user's credentials. `--config` is always explicit.
- **Hiding the version directory *entry*** (not just its contents) was built, worked,
  and was reverted deliberately. It costs one bind per sibling version — 47 versus 26
  for the worst package in the corpus — and adds a second code path, to stop an agent
  glancing at an empty directory. The module system already reports the version as
  non-existent, so the normal question gets a clean answer. `lib/sandbox.sh` keeps a comment
  where the code would go.
- **Network isolation and a credential proxy** were measured and declined by the
  maintainer: no proxy will be built. Unprivileged `--net --network none` works on
  singularity-ce 4.5.0 (only `lo`; bridged `--net` is refused), but it cuts the agent off
  from its model API, so using it needs a host-side proxy reachable from inside. The
  network therefore stays open and a credential passed in (an agent-file token) can be exfiltrated; the README states this under "Before you run an agent".
- **Ideas from Anthropic's secure-deployment guide that were considered and not built**
  (the page's container recipe is Docker; this is Singularity on a shared node with no
  root). gVisor/Firecracker/VMs need root or a hypervisor. `--userns-remap` is a dockerd
  setting. A `noexec` workspace would break the task, since the agent builds and runs
  what it compiles. Claude Code's own permission/sandbox mode would change the agent
  under test, against the agent-agnostic rule. Capability drop, `no_new_privs` and
  seccomp were checked: `CapEff` already 0 and `NoNewPrivs` 1, `Seccomp` 0 (no filter).
- **The core as a sourced library instead of a CLI** was considered; the maintainer chose
  the CLI so workloads are decoupled from `lib/`. The cost is that the "verify and run share
  one argv" guarantee now rests on `scc-sandbox run` forwarding its exact flags to
  `scc-sandbox verify`, and on workloads never composing an argv.
- **Case files in `cases/` at the root** (kept via a symlink or left in place) were
  declined: they moved into the workload with no symlink, so `cases/fftw-3.3.8.env` is
  now `workloads/software-test/cases/fftw-3.3.8.env`. `software-test.sh` takes a case at any path.
- **`SANDBOX_*` environment variables as a user interface** were removed by the maintainer in
  favour of the config plus flags; `SANDBOX_AGENT_DIR` (redundant with an agent file's executable bind and `RO_BINDS`),
  `SANDBOX_IMAGE`, `SANDBOX_PROC_HEADROOM` (now fixed at 2048) and the rest no longer work from the
  shell. The ambient ones are ignored with a warning.
- **The `PASS_ENV` config key** was removed at the maintainer's request: it was an environment-as-interface
  setting (export a secret, then name it) and agent-specific in the example. `--pass-env NAME` stays,
  and an agent file's token feeds it. The old key dies with a pointer.
- **A separate `scc-claude` command** and the instruction-directory **autobind** were removed (see
  Architecture): one command, `--agent` for the agent, and the project's `.claude/` is just in the workdir.
- **Calling `scc-singularity` directly** was rejected: every bind it generates is
  read-write, which is right for interactive work and wrong for a sandbox. Its bind list
  and `SINGULARITYENV_*` handling are borrowed; the argv is composed here.
