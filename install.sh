#!/bin/bash
# install.sh [DIR] — put `scc-agent` on your PATH by symlinking it into DIR (default ~/bin).
#
# A symlink is enough: every script resolves its real location with readlink -f, so the
# clone can live anywhere and be updated with `git pull`. Only scc-agent is linked; the
# rest is found from the clone.
set -euo pipefail
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
DEST=${1:-$HOME/bin}
mkdir -p "$DEST"
ln -sfn "$HERE/scc-agent" "$DEST/scc-agent"
echo "linked $DEST/scc-agent -> $HERE/scc-agent"
case ":$PATH:" in
  *":$DEST:"*) echo "$DEST is already on your PATH." ;;
  *) echo "$DEST is NOT on your PATH. Add to ~/.bashrc:   export PATH=\"$DEST:\$PATH\"" ;;
esac
