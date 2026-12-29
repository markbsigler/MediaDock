#!/usr/bin/env bash
# Snapshot the irreplaceable media and the Plex database to a dated, hard-linked
# directory. Unchanged files cost no extra space, and files deleted from the
# source stay in older snapshots until they are pruned.
# Usage: backup-irreplaceable.sh [destination-dir]
# Env:   KEEP=<n> number of snapshots to retain (default 8)
set -euo pipefail
umask 077

DEST=${1:-/mnt/lv4/backups/irreplaceable}
KEEP=${KEEP:-8}
MEDIA_ROOT=/srv/share/media
MEDIA_DIRS=(music audiobooks books audio)
PLEX_DB="/var/lib/plexmediaserver/Library/Application Support/Plex Media Server/Plug-in Support/Databases"
PLEX_DBS=(com.plexapp.plugins.library.db com.plexapp.plugins.library.blobs.db)

mkdir -p "$DEST"
chmod 700 "$DEST"
exec 9>"$DEST/.lock"
flock -n 9 || { echo "another backup is already running" >&2; exit 1; }

stamp=$(date +%Y%m%d-%H%M%S)
# A fixed in-progress directory lets an interrupted first run resume instead of restarting.
work=$DEST/in-progress
mkdir -p "$work"
latest=$(readlink -f "$DEST/latest" 2>/dev/null || true)

copy() { # copy <source-dir> <name>
  local link=()
  [ -n "$latest" ] && [ -d "$latest/$2" ] && link=(--link-dest="$latest/$2")
  nice -n 19 rsync -a "${link[@]}" --exclude='.DS_Store' --exclude='._*' "$1/" "$work/$2/"
}

# Refuse to snapshot a missing or empty source, so a failed mount cannot replace good data.
for d in "${MEDIA_DIRS[@]}"; do
  src=$MEDIA_ROOT/$d
  [ -d "$src" ] && [ -n "$(ls -A "$src")" ] || { echo "missing or empty: $src" >&2; exit 1; }
  echo "== $d"
  copy "$src" "$d"
done

# Plex writes a consistent dated copy of each database every few days; the live
# files are skipped because a copy of an open SQLite file can be torn.
echo "== plex-db"
plex_stage=$(mktemp -d "$DEST/.plex.XXXXXX")
trap 'rm -rf "$plex_stage"' EXIT
for db in "${PLEX_DBS[@]}"; do
  newest=$(printf '%s\n' "$PLEX_DB/$db"-20??-??-?? | sort | tail -n 1)
  [ -f "$newest" ] || { echo "no Plex backup of $db" >&2; exit 1; }
  cp -p "$newest" "$plex_stage/"
done
copy "$plex_stage" plex-db

mv "$work" "$DEST/$stamp"
ln -sfn "$stamp" "$DEST/latest"
echo "Wrote $DEST/$stamp ($(du -sh --apparent-size "$DEST/$stamp" | cut -f1) apparent)"

ls -1d "$DEST"/20??????-?????? | sort | head -n -"$KEEP" | xargs -r rm -rf --
