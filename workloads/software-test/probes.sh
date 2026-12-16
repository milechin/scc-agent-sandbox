# shellcheck shell=bash
#
# probes.sh — the software-install checks, sourced INSIDE the sandbox by the core gate
# (lib/gate.sh), in the same container instance as the core's own probes.
#
# The values arrive as environment variables from software-test.sh's --probe-env, which
# the real run does NOT receive. `check` and `expect` are provided by the gate:
#
#     check ok|fail|note|section  LABEL  [DETAIL]
#     expect LABEL WANT GOT
#
# Variables: SBX_PKG_ROOT SBX_PKG SBX_VER SBX_PRIOR_VER
#            SBX_HAS_CASE (1/0)  SBX_TARGET_MASKED (1/0)  SBX_CASES_DIR

check section "software tree"
expect "module command available" function "$(type -t module || echo none)"

# Existence first. The read-only probe is a failed mkdir, and a mkdir into a path that is
# not there fails too -- so an absent PKG_ROOT reads as "ro" and passes. That is the shape
# of check this repo already got burned by twice, and a no-case run takes the PKG_ROOT
# default without any case author having confirmed it.
[ -d "$SBX_PKG_ROOT" ] && _seen=yes || _seen=no
expect "$SBX_PKG_ROOT exists inside" yes "$_seen"
mkdir -p "$SBX_PKG_ROOT/.probe" 2>/dev/null && { _ro=rw; rmdir "$SBX_PKG_ROOT/.probe"; } || _ro=ro
expect "$SBX_PKG_ROOT is read-only" ro "$_ro"

check section "blinding"
# Said out loud rather than shown as an empty section. A gate that prints nothing under
# this heading reads like a pass; a run with no case file blinds nothing, and the report
# has to say so or it will be quoted as evidence the agent was blinded.
if [ "$SBX_HAS_CASE" != 1 ]; then
  check note "no case file" "nothing is blinded; the package tree is complete"
elif [ "$SBX_TARGET_MASKED" != 1 ]; then
  check note "$SBX_PKG/$SBX_VER not present under $SBX_PKG_ROOT" "nothing to blind"
else
  expect "target $SBX_PKG/$SBX_VER shows 0 entries" 0 \
         "$(ls -A "$SBX_PKG_ROOT/$SBX_PKG/$SBX_VER" 2>/dev/null | wc -l)"
  # Absent, not merely broken. A cached Lmod scan still lists the masked version and fails
  # with "Unable to load module because of error" -- which is the state that sends an agent
  # troubleshooting a module that was never supposed to exist. (LMOD_IGNORE_CACHE=yes, set
  # by software-test.sh through --setenv, is what prevents it.)
  expect "target not listed by module avail" 0 \
         "$(module avail "$SBX_PKG" 2>&1 | grep -c "$SBX_PKG/$SBX_VER\b")"
  expect "loading it reports 'unknown'" unknown \
         "$(module load "$SBX_PKG/$SBX_VER" 2>&1 | grep -qi unknown && echo unknown || echo other)"
fi

if [ -n "$SBX_PRIOR_VER" ]; then
  _n=$(ls -A "$SBX_PKG_ROOT/$SBX_PKG/$SBX_PRIOR_VER" 2>/dev/null | wc -l)
  if [ "$_n" -gt 0 ]; then
    check ok "prior version $SBX_PRIOR_VER readable" "$_n entries"
  else
    check fail "prior version $SBX_PRIOR_VER readable" "unreadable"
  fi
fi

# The case files name the blinded version and the prior one, so they ARE the answer key.
# The core masks the whole harness, which includes this directory; this proves it from
# the inside. The core cannot check it: it knows nothing about case files.
expect "answer keys masked (cases/ empty)" 0 "$(ls -A "$SBX_CASES_DIR" 2>/dev/null | wc -l)"
