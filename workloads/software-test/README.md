# software-test

Evaluate a **software-install agent** on the BU SCC: run it against a real package tree
with one version hidden, and see what it does. It is a *workload* on top of the
`scc-sandbox` core (`../../README.md`): it knows about package trees, Lmod and case files,
and nothing about how the sandbox is built.

What it adds to the core, through flags and a probe file:

- a **mask on the target** `<pkg root>/<pkg>/<ver>`, so the version is empty and absent
  from `module avail`;
- `LMOD_IGNORE_CACHE=yes` in the sandbox (the agent sees it too);
- **checks** (`probes.sh`) that the package tree is read-only, the target is hidden and
  reported *unknown*, the prior version is still readable, and the case files are masked;
- `case`, `pkg_root`, `pkg`, `ver`, `prior_ver`, `blinded` (and `produced_expect_bin`) in
  `run.meta`.

---

## Quick start

Needs a compute node (`$NSLOTS` set), and a clone as described in the main README.

```bash
cd /projectnb/<your-project>/scc-agent-sandbox

workloads/software-test/software-test.sh verify workloads/software-test/cases/fftw-3.3.8.env   # prove the sandbox for this case
workloads/software-test/software-test.sh run    workloads/software-test/cases/fftw-3.3.8.env --shell
```

**The case files moved** (and the old `run-agent.sh` / `verify-sandbox.sh` wrappers are gone; call
`software-test.sh verify|run`): the old
`cases/fftw-3.3.8.env` is now `workloads/software-test/cases/fftw-3.3.8.env`. Any case file
at any path still works, since the path is an argument.

The case file names the version to hide. It is optional — drop it and pass `--image` for
the same sandbox with nothing blinded; see [Running without a case](#running-without-a-case).

The shell banner adds a `blinded` row naming the masked path.

## Try it by hand

```bash
cat /etc/redhat-release          # CentOS Linux release 7.9.2009 — you are inside
module avail fftw                # 3.3.8 is ABSENT
module load fftw/3.3.8           # "The following module(s) are unknown"
ls -A /share/pkg.7/fftw/3.3.8    # empty — the mask
ls /share/pkg.7/fftw/2.1.5*      # prior versions still readable
touch /share/pkg.7/probe         # Read-only file system
cd <the workspace from the banner>   # the only place you can write
```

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

Run `workloads/software-test/software-test.sh verify <case>` after writing one. It catches mistakes — a
`PRIOR_VER` that does not exist under `PKG_ROOT` fails as unreadable.

### Flags

Every setting in a case can be given, or overridden, by a flag, so a run needs no case file
at all if `--image` is given. Flags win over the case, which wins over the environment.

| flag | effect |
|---|---|
| `--image FILE` | the image |
| `--pkg-root DIR` | the package tree; default `/share/pkg.8` |
| `--pkg NAME`, `--ver VERSION` | the package and the version to **blind** |
| `--prior-ver VER` | a sibling that must stay readable; checked by the gate |
| `--expect-bin NAME` | recorded as `produced_expect_bin` in `run.meta`; exit status alone is not evidence of an install |
| `--blind-path PATH` | anything else to hide; repeatable |
| `--out DIR`, `--work DIR` | the run directory and the workspace |
| `--shell` / `--agent-cmd 'COMMAND'` | interactive, or scripted |

## Running without a case

The case file is **optional**. It supplies the blinding target, so without one nothing
is hidden: you get the isolation — read-only `/share`, a private `$HOME`, a writable
workspace, the harness masked, batch submission blocked — against a package tree that
is complete. That is what you want for exercising an agent's behaviour, or the sandbox
itself, when no version needs hiding.

```bash
workloads/software-test/software-test.sh verify --image /share/singularity/images/files/scc-centos7-2023-06-01.simg
workloads/software-test/software-test.sh run    --image /share/singularity/images/files/scc-centos7-2023-06-01.simg --shell
```

The image normally comes from the case, so give it with `--image`;
`--image` also overrides a case, to re-run one against another image without editing
it. Results land in `sandbox_files/no-case-<stamp>/`, `run.meta` records
`case=<none — nothing blinded>`, and the gate prints *no case file — nothing is
blinded* under its blinding heading rather than leaving the section empty, since an
empty section reads like a pass.

Everything else is unchanged: the agent settings above all still apply, `PKG_ROOT`
falls back to `/share/pkg.8` for the read-only check (override it in the environment
for a `pkg.7` image), and `BLIND_PATHS` has no case file to live in — use
`--blind-path` (or `MASKS` in your config) for any answer surface you still want hidden.

---

## How the blinding works

**Masking the package dir also hides the module — if the Lmod cache is off.**
Modulefiles are symlinks into the package directory
(`module.7/libraries/fftw/3.3.8.lua -> pkg.7/fftw/3.3.8/modulefile.lua`), so masking
dangles the symlink and Lmod skips it on a live scan: the version reports as
*unknown* rather than existing-but-broken. A cached scan still lists it, so
`LMOD_IGNORE_CACHE=yes` is injected and the gate asserts *absent*, not merely broken.

**Your repo is swept in whether you bind it or not.** The site list includes
`/projectnb`, so a repo living there arrives read-only — which is how an agent finds
its skill files, and also how an answer key leaks. The core (`lib/sandbox.sh`) masks its own directory
automatically (with this run's output bound back, so the agent sees its own run and
nothing else); anything else — a second harness, a notes archive, `.git` — is the
case author's job via `BLIND_PATHS`.

**The version directory entry stays visible**, only its contents are masked. Hiding
the entry as well is possible — mask `<pkg>/` and bind each sibling back — and was
built, then reverted: one extra bind per sibling (47 vs 26 for the worst package in
the corpus) and a second code path, to save an agent glancing at an empty directory.
The module system already reports the version as non-existent, so the normal question
gets a clean answer.

`BLIND_PATHS` in a case is for answer surfaces belonging to the **target** (a notes archive
about fftw, a scratch copy of the recipe). Ones belonging to the **agent** go in
`MASKS` in the launcher's config — see the main README.

The package-version guard lives here, not in the core: `--mask` is only passed when `PKG`
and `VER` are both non-empty and the directory exists. Otherwise `"$PKG_ROOT//"` would be
masked, which is the whole package tree, while the gate reported a clean blind.

## What an image must provide

- Lmod, and a `MODULEPATH` matching its own OS generation. The `scc-centos7` image
  resolves to `/share/module.7`, which is why a `pkg.7` target makes the pilot a real
  test rather than a mock.
- A toolchain, if the agent is expected to build anything.
- `/bin/lua`, which the site Lmod needs. `scc-ubuntu-18.04-2019-04-08` lacks it, so `module`
  errors and the gate fails one check (`loading it reports 'unknown'`); use a CentOS/alma image.
