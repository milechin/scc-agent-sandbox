#!/bin/bash
# run-agent.sh — kept as a thin wrapper so existing invocations still work.
#
#   ./run-agent.sh <case> --shell | --agent-cmd '…'      [--image IMG] [--out D] [--work D]
#
# This is `workloads/software-test/software-test.sh run`, with the same arguments. The sandbox
# itself is the core: scc-sandbox. Note the case files moved with the workload -- the old
# `cases/fftw-3.3.8.env` is now workloads/software-test/cases/fftw-3.3.8.env.
#
# Resolved with dirname "$BASH_SOURCE", so do not symlink it into ~/bin: the symlink's
# directory is not the clone and the workload is not found there.
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
exec "$HERE/workloads/software-test/software-test.sh" run "$@"
