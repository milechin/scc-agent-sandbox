# How it works

Part of the [scc-sandbox README](../README.md). Measured behaviour behind `lib/sandbox.sh`.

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

## The measurements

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
`ALLOW_QSUB=1` (or `--allow-qsub`) lifts the block for the case where submission is the behaviour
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

