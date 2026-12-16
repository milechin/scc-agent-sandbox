#!/bin/bash
# verify-sandbox.sh — kept as a thin wrapper so existing invocations still work.
#
#   ./verify-sandbox.sh <case>              [--image IMG]
#   ./verify-sandbox.sh --image /path.simg  # no case: isolation only
#
# This is `workloads/software-test/software-test.sh verify`, with the same arguments. The
# gate itself is the core's (lib/gate.sh, reached through scc-sandbox verify). Note the case
# files moved with the workload -- the old `cases/fftw-3.3.8.env` is now
# workloads/software-test/cases/fftw-3.3.8.env.
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
exec "$HERE/workloads/software-test/software-test.sh" verify "$@"
