#!/usr/bin/env bash
# Remove tv/movies torrents that contain executables instead of video (fake releases).
# Sonarr/Radarr queue items are removed and blocklisted so they search for another release;
# torrents unknown to either app are removed from Deluge with their data.
# Usage: reject-exe-downloads.sh [--dry-run]
# Env:   DOWNLOADS=<host path mounted as /data in delugevpn> (default /srv/share/downloads)
#        LABELS="<deluge labels to check>" (default "tv movies")
#        BAD_EXT=<regex matched against file names> (default: exe, scr, msi, bat, cmd, com, vbs, lnk)
# Prints one line per removal, so cron output stays empty when nothing is found.
set -euo pipefail

DOWNLOADS=${DOWNLOADS:-/srv/share/downloads}
LABELS=${LABELS:-"tv movies"}
BAD_EXT=${BAD_EXT:-'\.(exe|scr|msi|bat|cmd|com|vbs|lnk)$'}
APPS=(sonarr:8989:v3 radarr:7878:v3)
dry_run=0
[ "${1:-}" = "--dry-run" ] && dry_run=1

exec 9>/tmp/reject-exe-downloads.lock
flock -n 9 || exit 0

# The API key is read inside the container so it never appears on this host's command line.
api() { # container port version method path
  docker exec "$1" sh -c \
    'curl -s -X "$1" -H "X-Api-Key: $(sed -n "s:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p" /config/config.xml)" "http://localhost:$2/api/$3$4"' \
    sh "$4" "$2" "$3" "$5"
}

torrents() {
  docker exec delugevpn deluge-console -c /config "info -v" 2>/dev/null | awk '
    function flush() { if (name != "") print id "\t" (label == "" ? "-" : label) "\t" dir "\t" name }
    /^Name: / { flush(); name = substr($0, 7); id = ""; label = ""; dir = "" }
    /^ID: /{ id = $2 }
    /^Download Folder: / { dir = substr($0, 18) }
    /^Label: / { label = $2 }
    END { flush() }'
}

while IFS=$'\t' read -r id label dir name; do
  [[ " $LABELS " == *" $label "* ]] || continue
  path="$DOWNLOADS${dir#/data}/$name"
  [ -e "$path" ] || continue
  bad=$(find "$path" -type f 2>/dev/null | grep -Eim1 "$BAD_EXT" || true)
  [ -n "$bad" ] || continue

  action="removed from Deluge"
  qid=""
  for app in "${APPS[@]}"; do
    IFS=: read -r container port version <<<"$app"
    qid=$(api "$container" "$port" "$version" GET "/queue?pageSize=200" |
      jq -r --arg h "${id^^}" '.records[]? | select(.downloadId == $h) | .id' | head -1 || true)
    if [ -n "$qid" ]; then
      action="blocklisted in $container"
      break
    fi
  done

  echo "$(date -Is) $action: $name ($(basename "$bad"))"
  [ "$dry_run" = 1 ] && continue
  if [ -n "$qid" ]; then
    api "$container" "$port" "$version" DELETE \
      "/queue/$qid?removeFromClient=true&blocklist=true&skipRedownload=false" >/dev/null
  else
    docker exec delugevpn deluge-console -c /config "rm --remove_data $id" >/dev/null
  fi
done < <(torrents)
