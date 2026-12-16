#!/bin/bash
# install.sh [DIR] — put `scc-sandbox` and the agent launchers (scc-claude, ...) on your PATH by
# symlinking them into DIR (default ~/bin).
#
# A symlink is enough: every script resolves its real location with readlink -f, so the
# clone can live anywhere and be updated with `git pull`. The rest is found from the clone.
set -euo pipefail
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
DEST=${1:-$HOME/bin}
mkdir -p "$DEST"
ln -sfn "$HERE/scc-sandbox" "$DEST/scc-sandbox"
echo "linked $DEST/scc-sandbox -> $HERE/scc-sandbox"
for f in "$HERE"/agents/scc-*; do
  [ -x "$f" ] || continue
  ln -sfn "$f" "$DEST/$(basename "$f")"
  echo "linked $DEST/$(basename "$f") -> $f"
done
case ":$PATH:" in
  *":$DEST:"*) echo "$DEST is already on your PATH." ;;
  *) echo "$DEST is NOT on your PATH. Add to ~/.bashrc:   export PATH=\"$DEST:\$PATH\"" ;;
esac
