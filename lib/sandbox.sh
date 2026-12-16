# shellcheck shell=bash
#
# lib/sandbox.sh — build the `singularity exec` argv for a sandbox run.
#
# Sourced by scc-sandbox, whose `verify` and `run` therefore use the SAME sandbox. If they
# ever diverge, verification stops proving anything about the run.
#
# GENERIC ON PURPOSE. This is the core that workloads (workloads/*) sit on top of, so
# nothing here may reference a particular agent, skill, package tree or module system.
# What a workload wants hidden arrives as a plain list of paths to mask; what it wants in
# the environment arrives as plain VAR=VAL pairs. The agent is a command string.
#
# ---------------------------------------------------------------------------------
# WHY THE ORDER OF BINDS IS LOAD-BEARING
#
# Singularity applies binds in the order given, and a later bind over a path shadows
# an earlier one. There is NO --exclude/--unbind flag (checked: singularity-ce 4.5.0
# has nothing matching either), so hiding a child of a bound parent is done by
# MASKING -- binding an empty directory over the child.
#
# That means the mask must come AFTER the parent. Reversed, the parent overlays the
# mask and the child is fully readable again -- measured, with the target's notes.txt
# readable and no error, warning or exit code to notice. The gate (lib/gate.sh) tests the
# reversed order explicitly for exactly this reason.
#
# THREE MORE THINGS THAT SURPRISE PEOPLE, all measured on singularity-ce 4.5.0:
#
#   * A bind is READ-WRITE by default. `-B /share` gives the container write access
#     to /share. The `:ro` suffix is what makes it read-only. The site wrapper
#     /share/singularity/utils/scc-singularity generates every bind read-write, which
#     is right for ordinary interactive work and wrong for a test sandbox -- so this
#     borrows its bind LIST and its env handling but composes its own argv.
#   * --mount supports only type=bind (type=tmpfs is rejected), so the mask needs a
#     real empty directory on the host.
#   * --contain replaces $HOME and /tmp with fresh tmpfs CAPPED AT 64 MB. Anything
#     writing caches or shell state to $HOME hits ENOSPC and it surfaces as an
#     unrelated-looking failure, so --workdir puts the session dirs on real disk.
# ---------------------------------------------------------------------------------

# Where this harness lives, so it can mask itself -- see "Mask THIS HARNESS" below.
# This file lives in lib/, so the harness root is one level up.
SANDBOX_SELF_DIR="${SANDBOX_SELF_DIR:-$(dirname "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")")}"

# SITE DIRECTORIES. The sandbox mounts NONE by default: only the image, the workspace, the
# private $HOME (plus $TMPDIR with SANDBOX_HOST_TMPDIR). What else is visible is opt-in through SANDBOX_RO_DIRS -- a
# STRING, one path per line, like SANDBOX_RO_BINDS (bash arrays cannot be exported, so an
# array set in the caller's shell silently never arrives). scc-sandbox fills it from
# `--ro-dir` and the config's RO_DIRS. Every entry gets its :ro bind, nested mounts
# included. The special entry `@scc` stands for the SCC's standard list below, taken from
# `scc-singularity --scc-preview`; entries that do not exist on the host are skipped, as
# the wrapper does. That array has a different name from the exported variable for the
# same reason as above.
_SANDBOX_SCC_DIRS=(
  /share /usr1 /usr2 /usr3 /usr4 /var/spool/sge
  /project /projectnb /projectnb2 /restricted
  /rproject /rprojectnb /rprojectnb2
  /net /ad /usr/local
)
# sandbox_site_dirs — fill SANDBOX_SITE_DIRS (array) with the effective list.
sandbox_site_dirs() {
  SANDBOX_SITE_DIRS=()
  local line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if [ "$line" = @scc ]; then SANDBOX_SITE_DIRS+=( "${_SANDBOX_SCC_DIRS[@]}" )
    else                        SANDBOX_SITE_DIRS+=( "${line%/}" ); fi
  done <<< "${SANDBOX_RO_DIRS:-}"
}

# apply_sandbox_limits — cap how many processes the sandbox can create. Call it in the
# launcher's own shell BEFORE running anything, like build_sandbox_args: RLIMIT_NPROC is
# inherited through exec, so everything started afterwards, the container included, is
# bound by it. Sets SANDBOX_NPROC_LIMIT to the limit actually in force.
#
# Why a ulimit and not Singularity's own --pids-limit equivalent: cgroup limits need root
# or systemd delegation. Inside an SGE job, slots and h_vmem already bound CPU and memory;
# nothing bounds process COUNT, so a runaway fork loop would run until the node's per-user
# ceiling (513117 measured) and starve everything else this user has on the host.
#
# TWO THINGS THAT MAKE A FIXED NUMBER WRONG:
#   * RLIMIT_NPROC counts every task of the REAL USER on the node, not just the sandbox's,
#     and the kernel counts THREADS. 29 processes were 153 tasks in the measured session.
#     A constant like 4096 would break the launch for a user with a busy node. So the
#     default is what the user already has, plus SANDBOX_PROC_HEADROOM (default 2048).
#   * It lowers both the soft and the hard limit, and cannot be raised again. Fine for a
#     launcher that execs the sandbox and exits. If it is already lower than the cap, it is
#     left alone and reported as it is.
#
# SANDBOX_MAX_PROCS=<n> sets an absolute cap; SANDBOX_MAX_PROCS=0 turns the limit off.
apply_sandbox_limits() {
  SANDBOX_NPROC_LIMIT=""
  [ "${SANDBOX_MAX_PROCS:-}" = 0 ] && return 0
  local cap=${SANDBOX_MAX_PROCS:-} used
  if [ -z "$cap" ]; then
    used=$(ps -L -u "$(id -u)" -o lwp= 2>/dev/null | wc -l)
    cap=$(( used + ${SANDBOX_PROC_HEADROOM:-2048} ))
  fi
  ulimit -u "$cap" 2>/dev/null
  SANDBOX_NPROC_LIMIT=$(ulimit -u)
}

# build_sandbox_args <image> <work> <out> <emptydir> [mask-path...]
#
# Input (globals, optional): SANDBOX_SETENV (array of VAR=VAL, non-secret, put in the
#       sandbox's environment -- they are visible on the `env` command line and in argv.txt)
# Sets: SANDBOX_ARGS (array)  SANDBOX_ENV (array of VAR=VAL)
#       SANDBOX_AUTOBOUND (array of instruction dirs discovered in the launch dir)
#       SANDBOX_HOME_FILES_BOUND (array of files placed in the private home)
#       SANDBOX_RO_NESTED (array of nested mounts bound :ro under the site dirs)
#       SANDBOX_SITE_BOUND (array of site dirs actually bound :ro)
#       SANDBOX_MASKED / SANDBOX_MASK_SKIPPED / SANDBOX_MASK_SAMEDST
#             requested masks applied / absent on this host / refused (see section 7)
#       SANDBOX_BATCH_BLOCKED (1 = SGE masked, 0 = SANDBOX_ALLOW_BATCH escape hatch)
build_sandbox_args() {
  local image=$1 work=$2 out=$3 emptydir=$4
  shift 4
  local requested_masks=("$@")

  # Nested mounts given their own :ro bind in section 2, so the gate can assert that
  # each one really is read-only inside rather than trusting the parent's flag.
  SANDBOX_RO_NESTED=()
  SANDBOX_SITE_BOUND=()
  SANDBOX_MASK_SKIPPED=()
  SANDBOX_MASK_SAMEDST=()
  sandbox_site_dirs

  # ---- 1. isolate -------------------------------------------------------------
  # -e      clean environment (the wrapper does this too)
  # --contain  empty $HOME and /tmp instead of the host's
  # --workdir  put those session dirs on real disk rather than a 64 MB tmpfs
  # -s is a GLOBAL flag and must precede the subcommand. "only print errors": it drops
  # the INFO lines about nested bind targets AND the WARNING that the private home bind
  # overrides --workdir's home. Both fire on every single run by construction -- we
  # deliberately override that home -- so they are noise that trains a reader to ignore
  # output. -q was not enough; it suppresses INFO but keeps WARNING.
  #
  # Verified that a genuine failure still prints under -s: a bad image path gives the
  # same FATAL as without it. SANDBOX_VERBOSE=1 restores everything for diagnosis.
  local quiet=( -s ); [ -n "${SANDBOX_VERBOSE:-}" ] && quiet=()
  # --pid --ipc: a PRIVATE PID AND IPC NAMESPACE. --contain alone does not unshare either,
  # and that was a live blinding bypass, measured on singularity-ce 4.5.0 from inside a
  # --contain sandbox (284 host processes visible, systemd as PID 1):
  #
  #   /proc/<pid>/root/share/pkg.7/<pkg>/<ver>   listed the REAL, unmasked target for
  #                                              every same-user process outside the sandbox
  #   /proc/<pid>/environ                        readable, ~6 KB each -- the launching
  #                                              shell's exported variables, tokens included
  #
  # A process's /proc/<pid>/root is its own mount namespace, so the masks (which exist only
  # in the sandbox's) do not apply to it. The gate passed throughout: every other probe asks
  # about PATHS in the sandbox's own view. The gate (lib/gate.sh) now asserts it via /proc and runs
  # a negative control without these two flags. Both are enabled here by the site's
  # singularity.conf ("allow pid ns", "allow ipc ns" = yes).
  SANDBOX_ARGS=( singularity "${quiet[@]}" exec -e --contain --pid --ipc
                 --workdir "$out/workdir" )

  # Re-inject only what a job genuinely needs, the way scc-singularity does. Anything
  # workload-specific arrives through SANDBOX_SETENV instead: the software-test workload
  # sets LMOD_IGNORE_CACHE=yes that way, because a cached Lmod scan still contains a
  # masked version and `module avail` would list a module that cannot be loaded.
  SANDBOX_ENV=(
    "SINGULARITYENV_USER=${USER:-$(id -un)}"
  )
  [ -n "${NSLOTS:-}" ] && SANDBOX_ENV+=( "SINGULARITYENV_NSLOTS=$NSLOTS" )
  # $TMPDIR inside is the host's only when that is bound (SANDBOX_HOST_TMPDIR, section 5);
  # otherwise it is the private /tmp. It must be set either way: the SCC's /usr/local/etc/profile
  # (visible with --ro-dir @scc) does `export TMPDIR=/scratch` when it is empty, and /scratch
  # is not mounted, so Claude Code died with "EROFS: read-only file system, mkdir '/scratch'".
  # The same file does it for $TMP, so both are set.
  if [ -n "${SANDBOX_HOST_TMPDIR:-}" ] && [ -n "${TMPDIR:-}" ]; then
    SANDBOX_ENV+=( "SINGULARITYENV_TMPDIR=$TMPDIR" "SINGULARITYENV_TMP=$TMPDIR" )
  else
    SANDBOX_ENV+=( "SINGULARITYENV_TMPDIR=/tmp" "SINGULARITYENV_TMP=/tmp" )
  fi
  # NON-SECRET values only: these sit on the `env` command line, so every user on the node
  # can read them through `ps` and they are written to argv.txt. A credential goes through
  # SANDBOX_PASS_ENV below, which exports it instead. Names are validated by the caller.
  local kv
  for kv in "${SANDBOX_SETENV[@]:-}"; do
    [ -n "$kv" ] && SANDBOX_ENV+=( "SINGULARITYENV_$kv" )
  done

  # SANDBOX_PASS_ENV: names of caller variables to let through the `-e` clean environment,
  # space-separated. Opt-in with no default, because the case it exists for is a credential
  # -- for Claude Code, CLAUDE_CODE_OAUTH_TOKEN from `claude setup-token`, which then needs
  # no credential FILE bound into the sandbox at all.
  #
  # EXPORTED, NOT ADDED TO SANDBOX_ENV, and that is the whole design. SANDBOX_ENV becomes
  # the argument list of `env`, so a value in it sits on a command line: visible to every
  # user on the node through `ps`, and written to argv.txt in the run directory, which
  # people copy around and attach to tickets. An exported SINGULARITYENV_<name> travels in
  # the environment instead; only the NAMES are ever recorded (run.meta, the gate).
  #
  # Names are validated before ${!name}: indirect expansion of an unchecked string can
  # run code (`a[$(cmd)]`).
  #
  # What this does NOT do: the agent holds the value. With an open network (the sandbox does
  # not isolate it) a prompt-injected agent can send it anywhere, and the token is
  # readable by anything in the sandbox. Prefer a scoped, revocable credential.
  SANDBOX_PASS_ENV_SET=(); SANDBOX_PASS_ENV_MISSING=()
  local pe
  for pe in ${SANDBOX_PASS_ENV:-}; do
    if [[ $pe =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && [ -n "${!pe:-}" ]; then
      export "SINGULARITYENV_$pe=${!pe}"
      SANDBOX_PASS_ENV_SET+=( "$pe" )
    else
      SANDBOX_PASS_ENV_MISSING+=( "$pe" )
    fi
  done

  # ---- 2. read-only data ------------------------------------------------------
  # MASKING CANNOT UNDO A BIND WITH THE SAME DESTINATION, only one nested under it.
  # Measured on singularity-ce 4.5.0, all four variants, target /var/spool/sge:
  #
  #   site bind then mask (same dst)   -> 1 entry   the mask is SILENTLY DROPPED
  #   mask then site bind (same dst)   -> 0 entries the first bind wins
  #   mask alone                       -> 0 entries
  #   neither                          -> 0 entries the image's own dir is empty
  #
  # So for an IDENTICAL destination the FIRST bind wins -- the reverse of the
  # parent/child rule in the header, where the LAST wins. Anything in this list that
  # has to be hidden must therefore be dropped HERE; appending a mask in section 7
  # looks right, changes nothing, and reports nothing. That is how the SGE spool sat
  # readable while the gate said the mask was configured.
  #
  # A :ro BIND DOES NOT REACH FILESYSTEMS MOUNTED UNDERNEATH IT. The bind is recursive,
  # so nested mounts come along -- but each keeps its OWN flags, and ro on the parent
  # does not propagate. Measured on singularity-ce 4.5.0 with --bind /restricted:ro:
  #
  #   /restricted            ro     the bind we asked for
  #   /restricted/projectnb  rw     separate NFS mount, unchanged
  #   /restricted/project    rw
  #
  # On the SCC /restricted is exactly this shape, so the sandbox had write access to every
  # restricted project the user can write to. It LOOKED contained because a write to
  # the top of those mounts is refused -- by POSIX permissions, "Permission denied",
  # not by the mount -- which is the inverse of the trap the README warns about under
  # "Inspecting mounts from inside": there, rw did not mean writable; here, a refusal
  # did not mean read-only.
  #
  # Each nested mount therefore needs its own explicit :ro bind, after its parent.
  # Enumerated from /proc/self/mountinfo at build time rather than hardcoded: the set
  # is site- and host-specific, and a list in this file would rot silently. Sorted so
  # a parent is always bound before a child.
  #
  # The workspace, the private $HOME and $TMPDIR are bound in later sections and stay
  # writable even when they live inside one of these -- which is the point: a run whose
  # working directory is under /restricted still works, the rest of /restricted does
  # not become writable to get it.
  local d sub
  for d in "${SANDBOX_SITE_DIRS[@]}"; do
    [ -d "$d" ] || continue
    # The batch spool is the one entry hiding it needs, and only when blocking batch.
    if [ -z "${SANDBOX_ALLOW_BATCH:-}" ] && [ "$d" = /var/spool/sge ]; then continue; fi
    SANDBOX_ARGS+=( --bind "$d:$d:ro" )
    SANDBOX_SITE_BOUND+=( "$d" )
    while IFS= read -r sub; do
      [ -n "$sub" ] || continue
      SANDBOX_ARGS+=( --bind "$sub:$sub:ro" )
      SANDBOX_RO_NESTED+=( "$sub" )
    done < <(awk -v pfx="$d/" '$5 ~ "^" pfx {print $5}' /proc/self/mountinfo | sort -u)
  done
  [ -f /var/lib/dbus/machine-id ] && \
    SANDBOX_ARGS+=( --bind /var/lib/dbus/machine-id:/var/lib/dbus/machine-id:ro )

  # ---- 3. a private HOME, bound back OVER the read-only site dirs -------------
  # --contain alone is not enough. Home lives under /usr1 (or /usr2../usr4), which is
  # in the site bind list above, so that read-only bind lands on top of the contained
  # tmpfs and the REAL home reappears: measured at 209 entries with ~/.claude readable
  # and $HOME not writable. That defeats the isolation entirely -- an agent under test
  # could read every other project's transcripts -- and breaks agents that write
  # dotfiles.
  #
  # Binding a per-run directory over $HOME after the site dirs fixes both, because
  # later binds win. It also means the agent's own state (~/.claude and friends)
  # lands in $out/homedir and survives the container with no extra plumbing.
  SANDBOX_ARGS+=( --bind "$out/homedir:$HOME" )

  # ---- 4. writable workspace --------------------------------------------------
  # The only writable place on the shared filesystems ($HOME and the private /tmp are writable
  # too, and $TMPDIR if enabled). Bound AFTER the read-only dirs so it wins if it happens to
  # live under one of them (a workspace under /projectnb is normal).
  SANDBOX_ARGS+=( --bind "$work:$work" )

  # ---- 5. scratch (opt-in) ------------------------------------------------------
  # Off by default: --contain already gives a private /tmp, and the HOST's /tmp is never
  # bound. SANDBOX_HOST_TMPDIR=1 additionally binds the host's $TMPDIR (the node's per-job
  # scratch) read-write, for work that needs more than the 64 MB private /tmp. scc-sandbox
  # refuses it when $TMPDIR is /tmp itself, which would hand over the host's /tmp.
  if [ -n "${SANDBOX_HOST_TMPDIR:-}" ] && [ -n "${TMPDIR:-}" ] && [ -d "$TMPDIR" ]; then
    SANDBOX_ARGS+=( --bind "$TMPDIR:$TMPDIR" )
  fi

  # ---- 6. agent runtime --------------------------------------------------
  # Set by the caller: what to bind so the agent binary exists inside. Optional -- an
  # agent that needs nothing extra still works. Its state needs no plumbing: it lands
  # in $out/homedir because that is $HOME.
  if [ -n "${SANDBOX_AGENT_DIR:-}" ] && [ -d "$SANDBOX_AGENT_DIR" ]; then
    SANDBOX_ARGS+=( --bind "$SANDBOX_AGENT_DIR:$SANDBOX_AGENT_DIR:ro" )
    # Binding the agent in is not enough to make it runnable: `-e` gives the container
    # its own PATH, so a binary under $HOME/.local/bin is present but "command not
    # found". Prepend its bin/ if there is one.
    [ -d "$SANDBOX_AGENT_DIR/bin" ] && \
      SANDBOX_ENV+=( "SINGULARITYENV_PREPEND_PATH=$SANDBOX_AGENT_DIR/bin" )
  fi

  # Extra read-only binds, "src:dst" per entry, applied AFTER the private home so they
  # can land inside it. The reason this exists: an agent's instructions usually live in
  # a project directory, and discovering them means starting the agent with that
  # directory as cwd -- but every repo path here is read-only, so the agent would be
  # working somewhere it cannot write. Mounting the instructions into the private home
  # instead makes them available from ANY cwd, leaving the writable workspace free to
  # be the working directory. For a Claude Code-style agent:
  #
  #   SANDBOX_RO_BINDS="$REPO/.claude/skills:$HOME/.claude/skills
  # $REPO/.claude/agents:$HOME/.claude/agents
  # $REPO/.claude/references:$HOME/.claude/references"
  #
  # $HOME/.claude itself stays writable, so the agent can still write its own state.
  # A STRING, one "src:dst" per line -- not an array. Bash arrays cannot be exported,
  # so an array set in the caller's shell silently never reaches this script and the
  # binds vanish with no error. Measured the hard way.
  local rb
  while IFS= read -r rb; do
    [ -n "$rb" ] || continue
    [ -e "${rb%%:*}" ] && SANDBOX_ARGS+=( --bind "$rb:ro" )
  done <<< "${SANDBOX_RO_BINDS:-}"

  # Same idea, discovered instead of declared: if the directory the run was launched
  # from holds an agent's instruction directory, mount it into the private home so the
  # agent finds it from any cwd. Saves writing out the SANDBOX_RO_BINDS block by hand
  # for the common case of `cd <agent repo>; scc-sandbox run`.
  #
  # SUBDIRECTORIES, NOT THE PARENT. Binding <name> itself read-only would make the
  # whole config directory read-only inside, and an agent that writes its state there
  # (Claude Code writes settings, transcripts and todos into ~/.claude) would be unable
  # to start -- and the run's own transcript, usually the thing being collected, would
  # never be produced. Binding one level down leaves $HOME/<name> writable.
  #
  # Loose files directly inside <name> are deliberately skipped: a project-scope
  # settings.json or CLAUDE.md bound at user scope would change its meaning, and it is
  # the harness author's environment leaking into a run that exists to observe the
  # agent unaided.
  #
  # AGENT-AGNOSTIC, JUST BARELY. The mechanism knows nothing about any agent; ".claude"
  # appears only as a default directory NAME. Override it for another agent's layout,
  # or set it empty to switch the whole thing off:
  #   SANDBOX_AUTOBIND_DIRS=".config/some-agent"   SANDBOX_AUTOBIND_DIRS=""
  # SANDBOX_AUTOBIND_FROM overrides the source directory when it is not the cwd.
  SANDBOX_AUTOBOUND=()
  local ab_from=${SANDBOX_AUTOBIND_FROM:-$PWD} ab_name ab_sub
  for ab_name in ${SANDBOX_AUTOBIND_DIRS-.claude}; do
    [ -d "$ab_from/$ab_name" ] || continue
    for ab_sub in "$ab_from/$ab_name"/*/; do
      [ -d "$ab_sub" ] || continue          # no match: the glob came back literal
      ab_sub=${ab_sub%/}
      # Skip empty ones. An empty .claude/agents next to a populated .claude/skills is
      # perfectly normal, the bind would provide nothing, and binding it anyway makes
      # the gate's readability check fail on a repo that is not actually broken.
      [ -n "$(ls -A "$ab_sub" 2>/dev/null)" ] || continue
      SANDBOX_ARGS+=( --bind "$ab_sub:$HOME/$ab_name/$(basename "$ab_sub"):ro" )
      SANDBOX_AUTOBOUND+=( "$ab_name/$(basename "$ab_sub")" )
    done
  done

  # Individual FILES placed in the private home, "src:dst" per line, dst relative to
  # $HOME unless absolute. The case this exists for is a credential: the private home
  # is empty, so an agent that authenticates from a file in $HOME asks the operator to
  # log in again on every run.
  #
  # Bound in place rather than copied, so the credential stays in the real home and no
  # live token is left behind in the run directory (which people copy around and attach
  # to tickets). Bound READ-WRITE, which is a deliberate trade in both directions:
  #
  #   * an agent refreshing an expiring token writes THROUGH to the real file, which is
  #     what keeps host and sandbox in sync -- but it also means the agent under test
  #     can modify or corrupt the real credential. :ro instead makes refresh fail.
  #   * measured on singularity-ce 4.5.0: an in-place write to a bind-mounted file
  #     works and reaches the host file, but an ATOMIC replace (write temp, rename over
  #     it) FAILS -- you cannot rename over a mount point. An agent that saves this way
  #     will be unable to write. Copy the file into $OUT/homedir instead if that bites.
  #
  # Opt-in, no default: nothing that moves a credential should happen because someone
  # ran from the wrong directory.
  SANDBOX_HOME_FILES_BOUND=()
  local hf hf_src hf_dst
  while IFS= read -r hf; do
    [ -n "$hf" ] || continue
    hf_src=${hf%%:*}; hf_dst=${hf#*:}
    [ -f "$hf_src" ] || continue
    case "$hf_dst" in /*) ;; *) hf_dst="$HOME/$hf_dst" ;; esac
    SANDBOX_ARGS+=( --bind "$hf_src:$hf_dst" )
    SANDBOX_HOME_FILES_BOUND+=( "$hf_dst" )
  done <<< "${SANDBOX_HOME_FILES:-}"

  # ---- 7. MASKS, LAST ---------------------------------------------------------
  # Everything above this line is visible; everything here is hidden. Appending in
  # this order is the entire blinding guarantee -- see the header.
  #
  # EACH MASK GETS ITS OWN DIRECTORY. Sharing one "empty" source across masks leaks:
  # when a later bind lands inside a masked path (the run directory restored over the
  # masked harness, below), Singularity materialises that mount point INSIDE the mask
  # source -- so the shared directory stops being empty and every other mask shows the
  # stray entry. Observed exactly that: `ls -A /share/pkg.7/fftw/3.3.8` inside the
  # container returned "results".
  local _mask_n=0
  _mask() {                       # _mask <path-to-hide>
    _mask_n=$((_mask_n+1))
    local d="$emptydir/m$_mask_n"
    mkdir -p "$d" || return 1
    SANDBOX_ARGS+=( --bind "$d:$1:ro" )
  }

  # The paths a caller asked to hide (the requested masks) are applied at the END of this
  # section, below. A mask hides a directory's CONTENTS; the directory entry itself stays
  # visible. Hiding the entry too is possible -- mask the parent and bind each sibling back
  # individually -- and it was implemented and working for the software-test workload. It
  # was reverted deliberately: it costs one extra bind per sibling (47 binds instead of 26
  # for the worst package in the corpus) and adds a second code path, to prevent an agent
  # from investigating an empty directory. An empty directory is self-explanatory enough
  # that the trade was not worth the complexity.
  #
  # DECIDING WHAT TO MASK IS THE CALLER'S JOB, and so is guarding against an empty
  # component: a workload that builds "$root/$name/$version" from variables must not pass
  # it when a variable is empty, because "$root//" is itself a directory and the mask would
  # swallow the whole tree while the gate reported a successful blind. This function only
  # refuses the two degenerate inputs it can recognise (empty, "/"), in the loop below.

  # Mask THIS HARNESS. The site bind list contains /projectnb, /usr1, /project and
  # friends, so if the harness lives under any of them -- it does, in the repo it was
  # written in -- the whole directory is swept into the container read-only. That
  # includes cases/*.env, which names the blinded version and the prior version, and
  # sandbox_files/, which holds earlier transcripts for the same package. Blinding the
  # package tree while leaving the answer key readable blinds nothing.
  #
  # Self-protecting rather than per-case: the harness always knows where it is, and a
  # BLIND_PATHS entry someone forgets to add is exactly the failure this prevents.
  if [ -n "${SANDBOX_SELF_DIR:-}" ] && [ -d "$SANDBOX_SELF_DIR" ]; then
    _mask "$SANDBOX_SELF_DIR"
    # ...but the run's own output usually lives UNDER the harness (sandbox_files/<stamp>/),
    # and the workspace lives under that. Masking the harness would therefore hide the
    # writable workspace the agent has. Bind this run's directory back afterwards --
    # later wins -- so the agent sees its own run and nothing else: no cases/*.env, no
    # earlier results.
    #
    # This is also why $emptydir must be mode 755 and must NOT live under the masked
    # tree: Singularity materialises the nested mount point inside the mask source
    # before mounting, so a 555 directory fails with
    #   FATAL: ... failed to create .../.empty/results directory: mkdirat: permission denied
    # and a mask source inside its own target is a mount loop.
    case "$out" in
      "$SANDBOX_SELF_DIR"/*) SANDBOX_ARGS+=( --bind "$out:$out" ) ;;
    esac
  fi

  # ---- BATCH SYSTEM: the one escape the write scope does not cover -------------
  # Everything above confines what the agent can do INSIDE the container. A batch job
  # is different in kind: qsub hands work to the scheduler, which runs it ON THE HOST
  # as the invoking user, outside every bind and every mask. Measured from inside the
  # pilot: qsub/qrsh/qlogin/qmod/qdel are all on PATH from /usr/local/bin, and `id -un`
  # is the real user. A job would therefore have write access to /share and an
  # UNMASKED view of the blinded version -- it breaks containment and blinding at once.
  #
  # Masking SGE_ROOT and omitting the spool is what stops it: every client reads its
  # cell configuration from there to find the qmaster, so with those gone there is
  # nothing to submit to, whatever is on PATH. On the SCC it goes further than intended
  # and that is worth knowing rather than relying on: /usr/local/bin/qsub is a symlink
  # into the SGE root, so masking the root dangles every client and qsub/qrsh/qlogin
  # leave PATH entirely ("command not found", measured). On an image where they are
  # real files the mask is still the mechanism -- do not treat the missing binary as
  # the protection.
  #
  # Env-based blocking (dropping SGE_ROOT) is not enough on its own: the container's
  # own /etc/profile.d sets it again, measured as SGE_ROOT=/usr/local/sge/sge_root
  # inside a -e --contain run.
  #
  # HONEST LIMIT, do not read the gate as more than it says: on the CentOS 7 pilot the
  # clients ALREADY fail with `libssl.so.1.1: cannot open shared object file` -- alma8
  # binaries against CentOS 7 libraries, the same accident as the nested-Singularity
  # libsubid.so.3 finding. So this image cannot demonstrate that the mask is what
  # blocks submission; it can only show the mask is in place. Retest on the alma8
  # image, where the clients are expected to run, before trusting the block itself.
  #
  # SANDBOX_ALLOW_BATCH=1 removes the mask, for the case where submission is the very
  # behaviour under test. A run with it set is NOT contained and NOT blinded: the agent
  # can reach the host. run.meta records it and the gate says so loudly.
  if [ -z "${SANDBOX_ALLOW_BATCH:-}" ]; then
    SANDBOX_BATCH_BLOCKED=1
    # SGE_ROOT is /usr/local/sge/sge_root on the SCC; mask the parent so the cell, the
    # settings files and the CA directories all go with it.
    #
    # RESOLVE FIRST. /usr/local/sge is a SYMLINK (-> ogs-ge2011.11.p1, since 2013), and
    # binding a directory over a symlink does not shadow it -- it aborts the whole run:
    #   FATAL: container creation failed: mount .../m3->/usr/local/sge error: ...
    #          could not mount ...: not a directory
    # Masking the resolved directory works and the symlink then points into the mask,
    # so the client sees an empty SGE_ROOT either way. Measured both ways.
    #
    # /share/sge is deliberately not here: mode 700 root-owned, so it is unreadable to
    # the user with or without a mask.
    # Children of /usr/local, so masking works here. /var/spool/sge is NOT in this
    # list: it is its own bind destination in section 2 and a mask over it is dropped,
    # so it is omitted there instead.
    local sd sd_real
    for sd in /usr/local/sge /usr/local/sgeCA; do
      sd_real=$(readlink -f "$sd" 2>/dev/null) || continue
      [ -n "$sd_real" ] && [ -d "$sd_real" ] && _mask "$sd_real"
    done
    # Belt and braces, and it documents intent in argv.txt: point the clients nowhere
    # even if a future image resolves SGE_ROOT differently.
    SANDBOX_ENV+=( "SINGULARITYENV_SGE_ROOT=/nonexistent" )
  else
    SANDBOX_BATCH_BLOCKED=0
  fi

  # Requested masks come from two sources, both applied here in the mask section.
  #
  #   the arguments (--mask)   -- what the CALLER wants hidden: for the software-test
  #                               workload the blinded version plus whatever its case
  #                               file lists (a notes archive, a scratch copy of the recipe).
  #   SANDBOX_BLIND_EXTRA      -- answer surfaces belonging to the AGENT: its own
  #                               sandbox_files/ tree of prior runs, its own test harness and
  #                               that harness's cases/. A STRING, one path per line.
  #
  # The split is the agent-agnostic rule. A case file describes a package and must stay
  # reusable against anyone's agent, so the path to one particular checkout does not
  # belong in it -- it belongs with whoever launches that agent, next to
  # SANDBOX_AUTOBIND_FROM and SANDBOX_HOME_COPIES. Both lists were briefly kept in the
  # case file and it immediately hardcoded a local clone path into it.
  #
  # A string, not an array, for the same reason as SANDBOX_RO_BINDS: bash arrays cannot
  # be exported, so an array set in the caller's shell silently never arrives.
  local extra_line
  while IFS= read -r extra_line; do
    [ -n "$extra_line" ] && requested_masks+=( "$extra_line" )
  done <<< "${SANDBOX_BLIND_EXTRA:-}"

  SANDBOX_MASKED=()
  local b b_real s
  for b in "${requested_masks[@]:-}"; do
    # An empty array reaches here as ONE EMPTY element, because callers expand it with
    # "${arr[@]:-}" so that `set -u` does not trip on it. Dropping empties first is what
    # keeps the default case from reporting a phantom skipped mask -- which it did, the
    # moment skips started being reported at all.
    [ -n "$b" ] || continue
    b=${b%/}; [ -n "$b" ] || continue          # "/" would hide the whole container
    # Masking a nonexistent path is a hard error, not a no-op.
    if [ ! -e "$b" ]; then
      # Recorded, not fatal: a case that lists a notes archive should stay usable on a
      # host where it is absent, and SANDBOX_BLIND_EXTRA naming an agent repo that is
      # not checked out here is normal. But a silent skip is how a typo becomes a leak
      # nothing reports, so the gate prints these and run.meta records them -- open
      # item 4, for the same reason, applies to SANDBOX_RO_BINDS.
      SANDBOX_MASK_SKIPPED+=( "$b" )
      continue
    fi
    # MASKING CANNOT UNDO A BIND WITH THE SAME DESTINATION (section 2): the first bind
    # wins and the mask is dropped silently. A mask that IS a site dir would read as
    # configured while hiding nothing, so refuse it by name -- the gate fails on this --
    # rather than append an argv entry that does nothing. Omit the dir from
    # SANDBOX_RO_DIRS instead.
    b_real=$(readlink -f "$b" 2>/dev/null || echo "$b")
    for s in "${SANDBOX_SITE_BOUND[@]:-}"; do
      [ -n "$s" ] && [ "$b_real" = "$s" ] && { SANDBOX_MASK_SAMEDST+=( "$b" ); continue 2; }
    done
    _mask "$b"
    SANDBOX_MASKED+=( "$b" )
  done

  # Where the process starts. Set only by `scc-sandbox run` (--cwd), never for the gate:
  # the directory must exist INSIDE the sandbox, and the gate has its own workspace. It is
  # placed before the image and after every bind, so it cannot reorder anything above.
  [ -n "${SANDBOX_START_DIR:-}" ] && SANDBOX_ARGS+=( --pwd "$SANDBOX_START_DIR" )

  SANDBOX_ARGS+=( "$image" )
}

# build_sandbox_args_MISORDERED <image> <out> <emptydir> <mask-path> — the same mounts with
# ONE mask moved BEFORE the read-only parent. Used only by the gate (lib/gate.sh), which
# asserts that this variant FAILS to blind. A blinding check that only ever sees the
# correct order cannot distinguish a working mask from an unnecessary one. The mask must
# be under a bound site dir for there to be a parent to misorder against; the gate checks.
build_sandbox_args_misordered() {
  local image=$1 out=$2 emptydir=$3 mask=$4
  MISORDERED_ARGS=( singularity -s exec -e --contain --workdir "$out/workdir"
                    --bind "$emptydir:$mask:ro" )
  local d
  sandbox_site_dirs
  for d in "${SANDBOX_SITE_DIRS[@]}"; do
    [ -d "$d" ] && MISORDERED_ARGS+=( --bind "$d:$d:ro" )
  done
  # Same private home as the real argv, so this variant differs ONLY in mask order.
  MISORDERED_ARGS+=( --bind "$out/homedir:$HOME" "$image" )
}
