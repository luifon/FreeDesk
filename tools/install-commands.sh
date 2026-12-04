#!/usr/bin/env bash
# Installs the freedesk-off and freedesk-on commands to ~/.local/bin (or the
# folder given as the first argument). They are copies, not links, so they
# keep working while the repo or the app bundle is rebuilt.
set -euo pipefail
cd "$(dirname "$0")"
DEST="${1:-$HOME/.local/bin}"
mkdir -p "$DEST"
for name in freedesk-off freedesk-on; do
  install -m 0755 "$name" "$DEST/$name"
  echo "installed $DEST/$name"
done
case ":$PATH:" in
  *":$DEST:"*) ;;
  *) echo "note: $DEST is not in PATH; add it to run the commands by name" ;;
esac
