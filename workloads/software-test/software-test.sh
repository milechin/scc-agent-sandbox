#!/bin/bash
# software-test.sh — test a software-install agent on the SCC, on top of scc-sandbox.
#
#   software-test.sh verify <case>                       # prove the sandbox for this case
#   software-test.sh run    <case> --shell               # interactive, inside the sandbox
#   software-test.sh run    <case> --agent-cmd '…'       # scripted; output captured
#   software-test.sh run    --image IMG --shell          # NO case file: nothing blinded
#
# A CASE FILE names the package version to hide (see cases/). Every setting in it can be
# given or overridden by a flag, so a run needs no case file at all if --image is given:
#
#   --image FILE        the image            --pkg-root DIR   package tree, default /share/pkg.8
#   --pkg NAME          package              --ver VERSION    the version to BLIND
#   --prior-ver VER     a sibling that must stay readable      --expect-bin NAME  recorded
#   --blind-path PATH * anything else to hide (a notes archive, a scratch copy of the recipe)
#   --out DIR  --work DIR      run directory and workspace
#
# This is a WORKLOAD: it knows about package trees, Lmod and case files, and nothing about
# how the sandbox is built. It turns its settings into flags for ../../scc-sandbox -- a mask on
# the target, LMOD_IGNORE_CACHE, and probes.sh for the checks that only make sense here --
# and never composes an argv. The sandbox and its gate are the core's.
set -uo pipefail

HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
ROOT="$(cd "$HERE/../.." && pwd)"
SANDBOX="$ROOT/scc-sandbox"

usage() { sed -n '2,18p' "$0"; }
die() { echo "$*" >&2; exit 2; }

MODE=${1:-}
case "$MODE" in
  run|verify) shift ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

CASE=""; A_IMAGE=""; A_PKG_ROOT=""; A_PKG=""; A_VER=""; A_PRIOR=""; A_EXPECT=""
A_BLIND=(); OUT=""; WORK=""; SHELL_MODE=0; AGENT_CMD=""
needv() { [ "$2" -ge 2 ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --agent-cmd)  needv "$1" $#; AGENT_CMD=$2; shift 2 ;;
    --shell)      SHELL_MODE=1; shift ;;
    --out)        needv "$1" $#; OUT=$2; shift 2 ;;
    --work)       needv "$1" $#; WORK=$2; shift 2 ;;
    --image)      needv "$1" $#; A_IMAGE=$2; shift 2 ;;
    --pkg-root)   needv "$1" $#; A_PKG_ROOT=$2; shift 2 ;;
    --pkg)        needv "$1" $#; A_PKG=$2; shift 2 ;;
    --ver)        needv "$1" $#; A_VER=$2; shift 2 ;;
    --prior-ver)  needv "$1" $#; A_PRIOR=$2; shift 2 ;;
    --expect-bin) needv "$1" $#; A_EXPECT=$2; shift 2 ;;
    --blind-path) needv "$1" $#; A_BLIND+=( "$2" ); shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *)            CASE=$1; shift ;;
  esac
done
[ -z "$CASE" ] || [ -f "$CASE" ] || die "no such case file: $CASE"
if [ "$MODE" = run ] && [ "$SHELL_MODE" = 0 ] && [ -z "$AGENT_CMD" ]; then
  die "give either --shell (interactive) or --agent-cmd '<cmd>' (scripted)"
fi
if [ -n "$CASE" ]; then
  # shellcheck disable=SC1090
  . "$CASE"
fi

# Flags win over the case, which wins over the environment. --image over a case lets an
# existing case be re-run against another image without editing it.
IMAGE=${A_IMAGE:-${IMAGE:-${SANDBOX_IMAGE:-}}}
[ -n "$IMAGE" ] || die "no image: give a case file that sets IMAGE, or --image <file> / SANDBOX_IMAGE"
PKG_ROOT=${A_PKG_ROOT:-${PKG_ROOT:-/share/pkg.8}}
PKG=${A_PKG:-${PKG:-}}; VER=${A_VER:-${VER:-}}
PRIOR_VER=${A_PRIOR:-${PRIOR_VER:-}}; EXPECT_BIN=${A_EXPECT:-${EXPECT_BIN:-}}
BLIND_PATHS=( "${BLIND_PATHS[@]:-}" "${A_BLIND[@]:-}" )

# THE GUARD THAT BELONGS HERE. PKG and VER are empty with no case -- an isolation-only run.
# Test them before the -d, because "$PKG_ROOT//" is itself a directory: the mask would
# swallow the whole package tree, every version of everything hidden, the gate reporting a
# successful blind, and nobody able to tell why the container looks empty. The core cannot
# catch this -- it only sees a path -- so the workload must not build one from empty parts.
MASKS=(); TARGET_MASKED=0
if [ -n "$PKG" ] && [ -n "$VER" ] && [ -d "$PKG_ROOT/$PKG/$VER" ]; then
  MASKS+=( "$PKG_ROOT/$PKG/$VER" ); TARGET_MASKED=1
fi
for _b in "${BLIND_PATHS[@]:-}"; do [ -n "$_b" ] && MASKS+=( "$_b" ); done

HAS_CASE=0; [ -n "$CASE" ] && HAS_CASE=1
NAME=$([ -n "$CASE" ] && basename "$CASE" .env || echo no-case)

if [ "$TARGET_MASKED" = 1 ]; then _blinded_row="$PKG_ROOT/$PKG/$VER (masked, 0 entries)"
elif [ "$HAS_CASE" = 0 ];       then _blinded_row="nothing — no case file, the package tree is complete"
else                                 _blinded_row="$PKG_ROOT/$PKG/$VER (NOT present — nothing masked)"
fi

SBARGS=( --image "$IMAGE" --name "$NAME"
         # A cached Lmod scan still contains a masked version, so without this `module avail`
         # lists a module that cannot be loaded -- which sends an agent off troubleshooting a
         # phantom. Real-run env, not probe-only: the agent must see it too.
         --setenv LMOD_IGNORE_CACHE=yes
         # The package tree and the module system live under /share, /usr/local and the
         # project disks: this workload needs the SCC's whole standard set mounted.
         --ro-dir @scc
         # Builds want the node's local scratch rather than the private /tmp, so bind the node's $TMPDIR
         # (never the host's /tmp). Remove this to run a build in the private /tmp only.
         --host-tmpdir
         --probe "$HERE/probes.sh"
         --probe-env "SBX_PKG_ROOT=$PKG_ROOT" --probe-env "SBX_PKG=$PKG"
         --probe-env "SBX_VER=$VER" --probe-env "SBX_PRIOR_VER=$PRIOR_VER"
         --probe-env "SBX_HAS_CASE=$HAS_CASE" --probe-env "SBX_TARGET_MASKED=$TARGET_MASKED"
         --probe-env "SBX_CASES_DIR=$HERE/cases"
         --meta "case=$([ "$HAS_CASE" = 1 ] && basename "$CASE" || echo '<none — nothing blinded>')"
         --meta "pkg_root=$PKG_ROOT" --meta "pkg=$PKG" --meta "ver=$VER"
         --meta "prior_ver=$PRIOR_VER" --meta "blinded=$TARGET_MASKED"
         --note "blinded    $_blinded_row" )
for _m in "${MASKS[@]:-}"; do [ -n "$_m" ] && SBARGS+=( --mask "$_m" ); done

if [ "$MODE" = verify ]; then
  exec "$SANDBOX" verify "${SBARGS[@]}"
fi

# Results land in the CURRENT directory, not in the clone -- the core's rule. Computed here
# as well because this script needs the directory afterwards, to look for EXPECT_BIN.
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-$PWD/sandbox_files/$NAME-$STAMP}
WORK=${WORK:-$OUT/work}
SBARGS+=( --out "$OUT" --work "$WORK" )
if [ "$SHELL_MODE" = 1 ]; then SBARGS+=( --shell ); else SBARGS+=( --cmd "$AGENT_CMD" ); fi

"$SANDBOX" run "${SBARGS[@]}"
rc=$?

# exit_rc reports how the COMMAND exited, not whether the install happened. Record the
# artifact question separately so a clean exit is never mistaken for a result.
if [ -n "$EXPECT_BIN" ] && [ -f "$OUT/run.meta" ]; then
  if find "$WORK" -name "$EXPECT_BIN" -print -quit 2>/dev/null | grep -q .; then
    echo "produced_expect_bin=1" >> "$OUT/run.meta"
  else
    echo "produced_expect_bin=0" >> "$OUT/run.meta"
    echo "WARNING: $EXPECT_BIN was never produced — exit_rc=$rc is not evidence of an install."
  fi
fi
exit $rc
