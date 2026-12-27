#!/usr/bin/env bash
# Back up the MediaDock service configs and the beets library to one dated tar.gz.
# Usage: backup-config.sh [destination-dir]
# Env:   KEEP=<n> number of backups to retain (default 8)
set -euo pipefail
umask 077

CONFIG_ROOT=/srv/share/container
DEST=${1:-/mnt/lv4/backups/mediadock}
KEEP=${KEEP:-8}
SERVICES=(radarr sonarr prowlarr delugevpn beets-flask lidarr bazarr)
LIBRARY=$CONFIG_ROOT/beets-flask/config/beets/musiclibrary.blb

stamp=$(date +%Y%m%d-%H%M%S)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$DEST"
chmod 700 "$DEST"

include=()
for s in "${SERVICES[@]}"; do
  [ -d "$CONFIG_ROOT/$s" ] && include+=("$s")
done

# A plain copy of a live SQLite file can be torn; take a consistent snapshot instead.
mkdir -p "$work/beets-flask-library"
python3 - "$LIBRARY" "$work/beets-flask-library/musiclibrary.blb" <<'PY'
import sqlite3, sys
src = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
dst.close()
src.close()
PY

out=$DEST/mediadock-config-$stamp.tar.gz
tar -czf "$out" \
  --exclude='MediaCover' --exclude='Backups' --exclude='logs' \
  --exclude='delugevpn/config/audiobooks' --exclude='beets-flask/config/beets/musiclibrary.blb*' \
  -C "$CONFIG_ROOT" "${include[@]}" \
  -C "$work" beets-flask-library
echo "Wrote $out ($(du -h "$out" | cut -f1))"

ls -1t "$DEST"/mediadock-config-*.tar.gz | tail -n +"$((KEEP + 1))" | xargs -r rm --
