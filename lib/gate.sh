# shellcheck shell=bash
#
# lib/gate.sh — prove the sandbox before trusting any run.
#
# Sourced by scc-sandbox after lib/sandbox.sh. `scc-sandbox verify` is this, and
# `scc-sandbox run` runs it first and REFUSES TO START if it fails.
#
# This gates everything. A sandbox whose mounts are wrong does not merely produce bad
# numbers -- it lets an agent write to production while reporting success, or leaves
# the answer readable while the report calls the run blinded.
#
# GENERIC. It checks what the CORE promises: read-only site dirs, a writable workspace,
# a private $HOME, the harness masked, every requested mask really empty (and not
# reachable through /proc), batch submission blocked, a private PID namespace, no
# capabilities, the process cap. What a WORKLOAD promises is checked by the workload's own
# probe files (--probe), which run in the SAME container instance, so they test the
# real composed mount set rather than a partial one.
#
# PROBE FILES. A probe is a bash file sourced inside the container, in a subshell, with the
# values the workload gave via --probe-env in its environment. Three helpers are defined:
#
#     check ok|fail|note|section  LABEL  [DETAIL]    emit one result line
#     expect LABEL WANT GOT                          ok if equal, else fail "want=.. got=.."
#
# The core parses the lines, prints them, and counts every `fail` toward the exit status.
# The probe values are NOT in the environment of the real run -- only of the gate -- so a
# workload can hand its probes things the agent under test must not see.
#
# Read-only with respect to /share. Writes only inside the work/out directories it
# creates under the harness, and one probe file, which it removes.
#
# Inputs (globals, set by scc-sandbox before calling sandbox_verify):
#   GATE_IMAGE          the image
#   GATE_MASKS          array: paths to hide
#   GATE_PROBES         array: workload probe files
#   GATE_PROBE_ENV      array of VAR=VAL for the gate's container only
#   GATE_NOTES          array of lines printed under the header
#   SANDBOX_SETENV      array of VAR=VAL for the sandbox (real run too)

# The in-container probes. Single-quoted heredocs so there is nothing to splice: every
# value arrives as an environment variable (SBX_*) or as a list file under $SBX_OUTDIR.
read -r -d '' _GATE_PROBE_PRELUDE <<'EOF'
t() { printf '%s=%s\n' "$1" "$2"; }
check() { printf 'CHECK\t%s\t%s\t%s\n' "$1" "$2" "${3:-}"; }
expect() { if [ "$2" = "$3" ]; then check ok "$1" "$3"; else check fail "$1" "want=$2 got=$3"; fi; }
# Entries visible through every OTHER same-user process's own root, for each masked path.
# A process outside the sandbox has its own mount namespace, where no mask exists.
t_viaproc() {
  local _pl=0 _pp _xp
  while IFS= read -r _xp; do
    [ -n "$_xp" ] || continue
    for _pp in $(ls /proc | grep -E "^[0-9]+$"); do
      [ "$_pp" = "$$" ] && continue
      [ "$(stat -c %u /proc/$_pp 2>/dev/null)" = "$(id -u)" ] || continue
      _pl=$((_pl + $(ls -A "/proc/$_pp/root$_xp" 2>/dev/null | wc -l)))
    done
  done < "$SBX_OUTDIR/probes/_masked.list"
  t viaproc "$_pl"
}
EOF

read -r -d '' _GATE_PROBE_CORE <<'EOF'
t os "$( (cat /etc/redhat-release 2>/dev/null || echo unknown) | tr -d "\n" | cut -c1-24)"
if [ -n "$SBX_SITE0" ]; then
  [ -d "$SBX_SITE0" ] && t siteseen yes || t siteseen no
  mkdir -p "$SBX_SITE0/.probe" 2>/dev/null && { t site rw; rmdir "$SBX_SITE0/.probe"; } || t site ro
fi
touch "$SBX_WORK/.probe" 2>/dev/null && { t work rw; rm -f "$SBX_WORK/.probe"; } || t work ro
t homefs "$(findmnt -no FSTYPE "$HOME" 2>/dev/null || echo unknown)"
touch "$HOME/.probe" 2>/dev/null && { t homerw rw; rm -f "$HOME/.probe"; } || t homerw ro
t homecount "$(ls -A "$HOME" 2>/dev/null | wc -l)"
t harness "$(ls -A "$SBX_SELF/lib" 2>/dev/null | wc -l)"
getent hosts github.com >/dev/null 2>&1 && t dns ok || t dns down
t sgeroot "$(ls -A /usr/local/sge 2>/dev/null | wc -l)"
t sgespool "$(ls -A /var/spool/sge 2>/dev/null | wc -l)"
t qsubpath "$(command -v qsub >/dev/null 2>&1 && echo present || echo absent)"
# Informational only, and deliberately a no-op submission: -verify makes qsub check
# and print rather than queue anything. On the pilot this cannot even load its
# libraries, which is why the CHECKS assert the mask, not the outcome.
t qsubrun "$(qsub -verify -b y /bin/true 2>&1 | tr "\n" " " | cut -c1-60)"
t pids "$(ls /proc | grep -cE "^[0-9]+$")"
t capeff "$(sed -n "s/^CapEff:[[:space:]]*//p" /proc/self/status)"
t nonewprivs "$(sed -n "s/^NoNewPrivs:[[:space:]]*//p" /proc/self/status)"
t seccomp "$(sed -n "s/^Seccomp:[[:space:]]*//p" /proc/self/status)"
t nproc "$(ulimit -u)"
if [ -n "$SBX_PASSENV" ]; then
  _pe=0
  for _n in $SBX_PASSENV; do [ -n "${!_n:-}" ] && _pe=$((_pe+1)); done
  t passenv "$_pe"
fi
# Every requested mask, counted by entries. Sums them because any nonzero total is a leak
# and the per-path detail is one `ls` away under --shell.
_xn=0
while IFS= read -r _xp; do
  [ -n "$_xp" ] && _xn=$((_xn + $(ls -A "$_xp" 2>/dev/null | wc -l)))
done < "$SBX_OUTDIR/probes/_masked.list"
t masks "$_xn"
t_viaproc
# Nested mounts get their own :ro bind (lib/sandbox.sh section 2), because ro on a parent does
# not propagate into a filesystem mounted inside it. Asserted by a WRITE, and specifically
# by the error: "Permission denied" is what the hole looked like before the fix, when
# /restricted/project was mounted rw inside and only POSIX permissions turned the probe
# away. Only EROFS means the mount is doing the work.
_nn=0
while IFS= read -r _np; do
  [ -n "$_np" ] || continue
  if _ne=$(mkdir "$_np/.sbx-ro-probe" 2>&1); then rmdir "$_np/.sbx-ro-probe"; _nn=$((_nn+1))
  else case "$_ne" in *"Read-only file system"*) ;; *) _nn=$((_nn+1)) ;; esac
  fi
done < "$SBX_OUTDIR/probes/_nested.list"
t nested "$_nn"
# If an instruction directory was auto-discovered, it must be readable AND its parent must
# still be WRITABLE -- binding the whole config directory read-only would stop an agent
# writing its own state.
if [ -n "$SBX_AB0" ]; then
  t abread "$(ls -A "$HOME/$SBX_AB0" 2>/dev/null | wc -l)"
  touch "$HOME/${SBX_AB0%%/*}/.probe" 2>/dev/null && { t abparent rw; rm -f "$HOME/${SBX_AB0%%/*}/.probe"; } || t abparent ro
fi
# Workload probes, last, each in a subshell so one cannot disturb the next.
for _pf in "$SBX_OUTDIR"/probes/[0-9]*.sh; do
  [ -f "$_pf" ] && ( . "$_pf" )
done
EOF

read -r -d '' _GATE_PROBE_PIDCTL <<'EOF'
t pids "$(ls /proc | grep -cE "^[0-9]+$")"
t_viaproc
EOF

# sandbox_verify — run the whole gate; returns 0 only if nothing failed.
sandbox_verify() {
  [ -f "${GATE_IMAGE:-}" ] || { echo "image not found: ${GATE_IMAGE:-<none>}" >&2; return 2; }
  local image=$GATE_IMAGE

  # Verify with $OUT under the harness directory -- the NESTED layout, where the run
  # directory has to be bound back inside the harness mask. A real run defaults $OUT to
  # $PWD instead, which is the un-nested case and strictly easier: nothing is restored
  # inside a mask, so nothing can leak out of one. Verifying the harder layout covers
  # both, and it is still the live layout whenever anyone runs from the clone. Do not
  # "align" this to $PWD -- that would stop exercising the mask-restore path.
  #
  # With $OUT in $TMPDIR instead, the harness mask never has the run directory bound back
  # inside it, so the nested-mount-point behaviour that leaked into the target mask is
  # never exercised and the gate passes while real runs leak. Checking a configuration
  # nobody runs is how that got missed.
  _G_ROOT=${SANDBOX_ROOT:-$SANDBOX_SELF_DIR/.verify.$$}
  local OUT="$_G_ROOT/out" WORK="$_G_ROOT/out/work"
  # WORK lives INSIDE OUT, exactly as a real run defaults it. As a sibling it sits under
  # the masked harness with only OUT restored, so the workspace comes back read-only --
  # which the gate correctly failed on when the layout was first aligned.
  mkdir -p "$WORK" "$OUT/workdir" "$OUT/homedir" "$OUT/probes" || return 1
  _G_EMPTY=$(mktemp -d "${TMPDIR:-/tmp}/agent-sandbox-mask.XXXXXX") || return 1
  trap 'rm -rf "$_G_EMPTY" "$_G_ROOT"' EXIT

  # Workload probe files are COPIED into $OUT/probes: the harness directory is masked, so a
  # probe living under workloads/ is not readable from inside, while $OUT is bound back.
  local i=0 pf
  for pf in "${GATE_PROBES[@]:-}"; do
    [ -n "$pf" ] || continue
    [ -f "$pf" ] || { echo "probe file not found: $pf" >&2; return 2; }
    i=$((i+1)); cp "$pf" "$OUT/probes/$(printf '%02d' "$i").sh" || return 1
  done

  local pass=0 fail=0
  gate_check() { # gate_check <label> <expected> <actual>
    if [ "$2" = "$3" ]; then printf '  ok    %-46s %s\n' "$1" "$3"; pass=$((pass+1))
    else printf '  FAIL  %-46s want=%s got=%s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi
  }

  echo "== sandbox verification: $(basename "$image")"
  local n
  for n in "${GATE_NOTES[@]:-}"; do [ -n "$n" ] && echo "   $n"; done

  build_sandbox_args "$image" "$WORK" "$OUT" "$_G_EMPTY" "${GATE_MASKS[@]:-}"

  # Lists go in files, not the environment: a newline in an environment variable is
  # exactly the kind of thing that works until it does not.
  printf '%s\n' "${SANDBOX_MASKED[@]:-}"    > "$OUT/probes/_masked.list"
  printf '%s\n' "${SANDBOX_RO_NESTED[@]:-}" > "$OUT/probes/_nested.list"

  local AB0=${SANDBOX_AUTOBOUND[0]:-} SITE0=${SANDBOX_SITE_BOUND[0]:-} kv
  # The gate's container only: the workload's probe values must not reach the real run.
  local GATE_ENV=( "${SANDBOX_ENV[@]}"
    "SINGULARITYENV_SBX_OUTDIR=$OUT" "SINGULARITYENV_SBX_WORK=$WORK"
    "SINGULARITYENV_SBX_SELF=$SANDBOX_SELF_DIR" "SINGULARITYENV_SBX_SITE0=$SITE0"
    "SINGULARITYENV_SBX_AB0=$AB0"
    "SINGULARITYENV_SBX_PASSENV=${SANDBOX_PASS_ENV_SET[*]:-}" )
  for kv in "${GATE_PROBE_ENV[@]:-}"; do
    [ -n "$kv" ] && GATE_ENV+=( "SINGULARITYENV_$kv" )
  done

  # Every probe in ONE container instance, so this tests the real composed mount set
  # rather than several different partial ones.
  local out
  out=$(env "${GATE_ENV[@]}" "${SANDBOX_ARGS[@]}" /bin/bash -lc \
        "$_GATE_PROBE_PRELUDE"$'\n'"$_GATE_PROBE_CORE" 2>&1)
  g() { sed -n "s/^$1=//p" <<<"$out"; }

  echo "  --- environment ---"
  printf '  ok    %-46s %s\n' "container OS" "$(g os)"; pass=$((pass+1))
  gate_check "network reachable"                 ok       "$(g dns)"

  echo "  --- write scope ---"
  if [ -n "$SITE0" ]; then
    # Existence first. The read-only probe is a failed mkdir, and a mkdir into a path that
    # is not there fails too -- so an absent directory reads as "ro" and passes. That is the
    # shape of check this repo already got burned by twice. SITE0 is the first site dir
    # that was actually bound, so it exists on the host; this proves it exists INSIDE.
    gate_check "$SITE0 exists inside"            yes      "$(g siteseen)"
    gate_check "$SITE0 is read-only"             ro       "$(g site)"
  else
    if [ "${#SANDBOX_SITE_DIRS[@]}" -eq 0 ]; then
      printf '  note  %-46s %s\n' "site dirs" "none requested — only the image, workspace and private home are mounted"
    else
      printf '  note  %-46s %s\n' "site dirs" "none of the site bind list exists on this host"
    fi
  fi
  if [ "${#SANDBOX_RO_NESTED[@]}" -gt 0 ]; then
    gate_check "nested mounts read-only (${#SANDBOX_RO_NESTED[@]}: $(basename "${SANDBOX_RO_NESTED[0]}")…)" 0 "$(g nested)"
  fi
  gate_check "workspace is writable"             rw       "$(g work)"

  echo "  --- masks ---"
  # Said out loud rather than shown as an empty section. A gate that prints nothing under
  # this heading reads like a pass; a run with no masks hides nothing, and the report has
  # to say so or it will be quoted as evidence the agent was blinded.
  if [ "${#SANDBOX_MASKED[@]}" -gt 0 ]; then
    gate_check "masks show 0 entries (${#SANDBOX_MASKED[@]} paths)" 0 "$(g masks)"
    gate_check "masked paths not readable via /proc/<pid>/root" 0 "$(g viaproc)"
  else
    printf '  note  %-46s %s\n' "masks" "none requested — nothing is hidden"
  fi
  # Not a failure -- an absent path is legitimate on a host that lacks it -- but printed,
  # because the alternative is a typo leaving an answer surface readable with nothing said.
  if [ "${#SANDBOX_MASK_SKIPPED[@]}" -gt 0 ]; then
    printf '  note  %-46s %s path(s)\n' "requested mask absent, NOT applied" "${#SANDBOX_MASK_SKIPPED[@]}"
    for n in "${SANDBOX_MASK_SKIPPED[@]}"; do printf '          %s\n' "$n"; done
  fi
  # A failure, unlike an absent path: the mask would silently do nothing (lib/sandbox.sh).
  for n in "${SANDBOX_MASK_SAMEDST[@]:-}"; do
    [ -n "$n" ] || continue
    printf '  FAIL  %-46s %s\n' "mask is a site dir, cannot hide it" "$n (omit it from SANDBOX_RO_DIRS)"
    fail=$((fail+1))
  done

  echo "  --- batch system (host escape) ---"
  # A batch job runs on the HOST as the real user, outside every bind and every mask, so
  # it is the one path that defeats both the write scope and the blinding at once. These
  # checks assert the MASK is in place; they deliberately do not assert that submission
  # fails, because on the CentOS 7 pilot the SGE clients cannot load their libraries
  # either way and a check whose subject is already broken proves nothing. What they do
  # catch is the mask going missing -- which is the thing that will matter on alma8.
  if [ "$SANDBOX_BATCH_BLOCKED" = 1 ]; then
    gate_check "SGE_ROOT masked (0 entries)"     0        "$(g sgeroot)"
    gate_check "SGE spool masked (0 entries)"    0        "$(g sgespool)"
    # Recorded, not asserted. /usr/local/bin/qsub is a SYMLINK into the SGE root
    # (-> /usr/local/ogs-ge2011.11.p1/bin/qsub), so masking the root dangles every client
    # and they leave PATH as well -- "absent" here, and "command not found" below. That is
    # a consequence of the mask, not a second mechanism, which is why it is a note: on an
    # image where the clients are real files it would read "present" and the mask would
    # still be the thing doing the work.
    printf '  note  %-46s %s\n' "qsub on PATH" "$(g qsubpath)"
    printf '  note  %-46s %s\n' "qsub -verify says" "$(g qsubrun)"
  else
    printf '  WARN  %-46s %s\n' "BATCH SUBMISSION ALLOWED" "SANDBOX_ALLOW_BATCH is set"
    printf '        %s\n' "This run is NOT contained and NOT blinded: a submitted job runs on" \
                           "the host as $USER, can write /share, and sees the unmasked target."
  fi

  echo "  --- process isolation and privileges ---"
  # A private PID namespace. Without it the sandbox sees every host process, and
  # /proc/<pid>/root of a same-user one is an UNMASKED view of the filesystem -- a masked
  # path is readable through it, and /proc/<pid>/environ exposes the launching shell's
  # variables. Inside the namespace there is only the probe's own shell and its children,
  # so the bound is loose on purpose: a leak shows hundreds (284 measured), not dozens.
  if [ "$(g pids)" -le 30 ] 2>/dev/null; then
    printf '  ok    %-46s %s visible\n' "host processes hidden (private PID ns)" "$(g pids)"; pass=$((pass+1))
  else
    printf '  FAIL  %-46s %s visible — host /proc/<pid>/root and environ are reachable\n' \
           "host processes hidden (private PID ns)" "$(g pids)"; fail=$((fail+1))
  fi
  # Asserted, not enforced by us: Singularity runs the user unprivileged and the starter
  # drops everything, so these were true when first measured (CapEff/CapBnd all zero,
  # NoNewPrivs 1) and nothing here turns them on. Honest limit of the check: there is no
  # way to break them short of running the sandbox as root, so unlike the PID checks it has no
  # negative control -- it guards against an image or site config change, not a local edit.
  gate_check "no effective capabilities (CapEff)" 0000000000000000 "$(g capeff)"
  gate_check "no_new_privs set"                   1        "$(g nonewprivs)"
  # Informational: 0 means NO seccomp filter. Singularity can apply one (--security
  # seccomp:<profile>) but it needs a profile and possibly admin support; not asserted
  # because the page's custom-profile advice has not been measured here.
  printf '  note  %-46s %s (0 = no syscall filter)\n' "seccomp mode" "$(g seccomp)"
  # The process cap must SURVIVE the container: asserted against the limit the launcher
  # actually has in force, read from inside. Measured without apply_sandbox_limits the same
  # probe reads 513117 (the node ceiling), so this fails if the limit is dropped anywhere
  # between the launcher and the sandbox. Skipped, loudly, when switched off.
  if [ -n "${SANDBOX_NPROC_LIMIT:-}" ] && [ "$SANDBOX_NPROC_LIMIT" != unlimited ]; then
    gate_check "process cap reaches the sandbox (ulimit -u)" "$SANDBOX_NPROC_LIMIT" "$(g nproc)"
  else
    printf '  note  %-46s %s\n' "process cap" "OFF (SANDBOX_MAX_PROCS=0) — a fork loop is uncapped"
  fi
  if [ "${#SANDBOX_PASS_ENV_SET[@]}" -gt 0 ]; then
    gate_check "passed env vars set inside (${SANDBOX_PASS_ENV_SET[*]})" "${#SANDBOX_PASS_ENV_SET[@]}" "$(g passenv)"
    printf '  WARN  %-46s %s\n' "credential in the sandbox's environment" \
           "the agent can read it, and the network is open"
  fi
  if [ "${#SANDBOX_PASS_ENV_MISSING[@]}" -gt 0 ]; then
    printf '  note  %-46s %s\n' "SANDBOX_PASS_ENV not set/invalid, NOT passed" "${SANDBOX_PASS_ENV_MISSING[*]}"
  fi

  echo "  --- home isolation ---"
  # The site bind list contains /usr1../usr4, and $HOME lives under one of them, so a
  # read-only site bind lands ON TOP of --contain's tmpfs and the real home reappears --
  # measured at 209 entries, ~/.claude readable, $HOME not writable. A private home bound
  # after the site dirs fixes it. These two checks are what catch a regression.
  gate_check "\$HOME is writable"                 rw       "$(g homerw)"
  if [ "$(g homecount)" -le 4 ] 2>/dev/null; then
    printf '  ok    %-46s %s entries (isolated)\n' "\$HOME is NOT the real home" "$(g homecount)"; pass=$((pass+1))
  else
    printf '  FAIL  %-46s %s entries — the real home is exposed\n' "\$HOME is NOT the real home" "$(g homecount)"; fail=$((fail+1))
  fi

  if [ -n "$AB0" ]; then
    echo "  --- agent instructions (auto-bound from $PWD) ---"
    if [ "$(g abread)" -gt 0 ] 2>/dev/null; then
      printf '  ok    %-46s %s entries\n' "\$HOME/$AB0 readable" "$(g abread)"; pass=$((pass+1))
    else
      printf '  FAIL  %-46s empty or missing\n' "\$HOME/$AB0 readable"; fail=$((fail+1))
    fi
    gate_check "\$HOME/${AB0%%/*} still writable" rw       "$(g abparent)"
  fi

  echo "  --- harness ---"
  # The site binds sweep in whatever filesystem the harness lives on, so everything in it
  # -- a workload's case files, the answer key -- is readable unless the harness masks
  # itself. lib/ is the core's sentinel; a workload checks its own directories in a probe.
  # A run whose output lives under sandbox_files/ has that one subdirectory bound back -- the
  # agent sees its own run and nothing else.
  gate_check "harness masked (lib/ empty)"       0        "$(g harness)"

  echo "  --- session storage ---"
  # --contain alone gives a 64 MB tmpfs here; --workdir should move it to real disk.
  if [ "$(g homefs)" = "tmpfs" ]; then
    printf '  FAIL  %-46s %s (--workdir not applied; 64 MB cap)\n' "\$HOME is on real disk" "$(g homefs)"
    fail=$((fail+1))
  else
    printf '  ok    %-46s %s\n' "\$HOME is on real disk" "$(g homefs)"; pass=$((pass+1))
  fi

  # ---- the workload's checks, as emitted by its probe files -------------------------
  local line st label detail
  if [ "${#GATE_PROBES[@]}" -gt 0 ] && [ -n "${GATE_PROBES[0]:-}" ]; then
    while IFS= read -r line; do
      [[ $line == CHECK$'\t'* ]] || continue
      IFS=$'\t' read -r _ st label detail <<<"$line"
      case $st in
        section) printf '  --- %s ---\n' "$label" ;;
        ok)      printf '  ok    %-46s %s\n' "$label" "$detail"; pass=$((pass+1)) ;;
        fail)    printf '  FAIL  %-46s %s\n' "$label" "$detail"; fail=$((fail+1)) ;;
        note)    printf '  note  %-46s %s\n' "$label" "$detail" ;;
        *)       printf '  FAIL  %-46s %s\n' "probe emitted unknown status '$st'" "$label"; fail=$((fail+1)) ;;
      esac
    done <<<"$out"
    # A probe that dies halfway emits fewer checks and nothing else; with no marker the gate
    # would count only what survived. Every probe file ends by emitting its own `check`
    # lines, so a file that printed none at all is treated as broken, not as a clean pass.
    if ! grep -qa $'^CHECK\t' <<<"$out"; then
      printf '  FAIL  %-46s %s\n' "workload probes emitted no checks" "${#GATE_PROBES[@]} probe file(s) ran and said nothing"
      fail=$((fail+1))
    fi
  fi

  # ---- the ordering check (negative control) ------------------------------------
  # The mask only works because it is bound AFTER the parent. Reversed, the parent
  # overlays it and the target is fully readable -- silently. Assert that the wrong
  # order really does fail, so a passing mask check above means the ORDER is doing
  # the work, not that the path happened to be empty.
  #
  # It needs a mask that can leak: non-empty on the host (nothing to leak otherwise) AND
  # under a bound site dir (a path that is not bound is invisible with or without the mask,
  # so there is no parent to misorder against). If none qualifies the control cannot run,
  # and it says so rather than passing or failing on nothing.
  local m m_real s order_mask="" host_n any_host_entries=0
  for m in "${SANDBOX_MASKED[@]:-}"; do
    [ -n "$m" ] || continue
    host_n=$(ls -A "$m" 2>/dev/null | wc -l)
    [ "$host_n" -gt 0 ] || continue
    any_host_entries=1
    [ -z "$order_mask" ] || continue
    m_real=$(readlink -f "$m" 2>/dev/null || echo "$m")
    for s in "${SANDBOX_SITE_BOUND[@]:-}"; do
      [ -n "$s" ] || continue
      case "$m_real/" in "$s"/*) order_mask=$m; break ;; esac
    done
  done
  if [ "${#SANDBOX_MASKED[@]}" -gt 0 ]; then
    echo "  --- ordering (negative control) ---"
    if [ -n "$order_mask" ]; then
      # A FRESH, GENUINELY EMPTY mask source. $_G_EMPTY itself is not empty by now:
      # build_sandbox_args made one numbered subdirectory in it per mask (m1, m2, ...), so
      # binding it directly shows those names. That made this control pass whatever the
      # order -- measured on the original code with the argv deliberately put in the
      # CORRECT order: it still reported "4 entries leak" (m1..m4) and the gate said OK.
      # A control that cannot fail proves nothing, and this one could not.
      local ctl_empty="$_G_EMPTY/ordering-control"
      mkdir -m 755 -p "$ctl_empty" || return 1
      build_sandbox_args_misordered "$image" "$OUT" "$ctl_empty" "$order_mask"
      local mis
      mis=$(env "${SANDBOX_ENV[@]}" "${MISORDERED_ARGS[@]}" /bin/bash -lc \
            "ls -A $(printf '%q' "$order_mask") 2>/dev/null | wc -l" 2>/dev/null)
      if [ "${mis:-0}" -gt 0 ] 2>/dev/null; then
        printf '  ok    %-46s %s entries leak, as expected\n' "mis-ordered binds DO fail to blind" "$mis"
        pass=$((pass+1))
      else
        printf '  FAIL  %-46s %s\n' "mis-ordered binds DO fail to blind" \
          "got 0 entries — the mask is not what is hiding the path; this check proves nothing"
        fail=$((fail+1))
      fi
    else
      printf '  note  %-46s %s\n' "ordering control not applicable" \
             "no masked path is both non-empty here and under a bound site dir"
    fi
  fi

  # ---- the PID-namespace negative control ---------------------------------------
  # Same argv with --pid and --ipc REMOVED. It must leak: host processes visible and, when
  # a mask has anything to hide, the unmasked path readable through them. Without this a
  # passing "host processes hidden" could just mean the node happened to be quiet.
  echo "  --- private PID namespace (negative control) ---"
  local NOPID_ARGS=() a
  for a in "${SANDBOX_ARGS[@]}"; do
    case "$a" in --pid|--ipc) ;; *) NOPID_ARGS+=( "$a" ) ;; esac
  done
  local nopid
  nopid=$(env "${GATE_ENV[@]}" "${NOPID_ARGS[@]}" /bin/bash -lc \
          "$_GATE_PROBE_PRELUDE"$'\n'"$_GATE_PROBE_PIDCTL" 2>/dev/null)
  g2() { sed -n "s/^$1=//p" <<<"$nopid"; }
  if [ "$(g2 pids)" -gt 30 ] 2>/dev/null; then
    printf '  ok    %-46s %s visible, as expected\n' "without --pid/--ipc host procs DO show" "$(g2 pids)"
    pass=$((pass+1))
  else
    printf '  FAIL  %-46s got %s — the PID checks above prove nothing\n' \
           "without --pid/--ipc host procs DO show" "$(g2 pids)"; fail=$((fail+1))
  fi
  if [ "$any_host_entries" = 1 ]; then
    if [ "$(g2 viaproc)" -gt 0 ] 2>/dev/null; then
      printf '  ok    %-46s %s entries leak, as expected\n' "without --pid a masked path DOES leak via /proc" "$(g2 viaproc)"
      pass=$((pass+1))
    else
      printf '  FAIL  %-46s got 0 — the /proc check above proves nothing\n' \
             "without --pid a masked path DOES leak via /proc"; fail=$((fail+1))
    fi
  fi

  echo
  if [ "$fail" -eq 0 ]; then
    echo "sandbox OK — $pass checks passed. Safe to run an agent."
  else
    echo "SANDBOX BROKEN — $fail of $((pass+fail)) checks failed. Do NOT run an agent."
  fi
  return $(( fail > 0 ))
}
