# MediaDock
Docker Compose stack for a home media server, run on an Ubuntu host (`ohana.local`) from `/srv/share/repo/MediaDock`.

## Stack

| Service | Purpose | Port | Notes |
| --- | --- | --- | --- |
| delugevpn | Torrent client behind a PIA WireGuard tunnel | 8112 (LAN), 8118/58846/58946 (localhost) | needs the VPN secrets below |
| prowlarr | Indexer manager | 9696 | uses flaresolverr |
| flaresolverr | Cloudflare bypass for Prowlarr | none | internal only, no authentication |
| radarr | Movies | 7878 | |
| sonarr | TV | 8989 | |
| beets-flask | Music tagging and import UI | 5001 (LAN only via `LAN_BIND_ADDR`) | no authentication |
| bazarr | Subtitles for Radarr and Sonarr | 6767 (LAN only via `LAN_BIND_ADDR`) | starts after Radarr and Sonarr are healthy |
| lidarr | Deprecated | 8686 | `deprecated` profile, off by default |
| calibre-web-automated | Ebook library (Calibre) with OPDS, Kobo and KOReader sync | 8083 | starts last; see [Ebooks](#ebooks-calibre-web-automated) |
| lidarr, bazarr | Deprecated | 8686, 6767 | `deprecated` profile, off by default |

Radarr, Sonarr and Prowlarr start after the services they depend on report healthy (DelugeVPN only needs to have started).
Plex is not part of this stack; it runs on the host (see [Plex](#plex-host-service-not-in-compose)).
Calibre-Web-Automated starts last, once every other active service is healthy.

## Setup

1. Create `vpn_username.txt` and `vpn_password.txt` next to `docker-compose.yml` (git-ignored, see [.env.example](.env.example)).
2. Optionally copy `.env.example` to `.env`.
3. `docker compose up -d`

Config for each service lives in `/srv/share/container/<service>/config`, outside the repo.

### Storage layout (ohana)

Small, random-I/O data lives on the NVMe; bulk data stays on the HDD/RAID:

| Data | Location |
| --- | --- |
| Docker data root (`/etc/docker/daemon.json`) | `/var/lib/docker` (NVMe) |
| Service configs (`/srv/share/container` is a symlink) | `/var/lib/mediadock/container` (NVMe) |
| Plex Library (`/var/lib/plexmediaserver`) | NVMe |
| Media and downloads | `/mnt/lv2` (RAID5, `md1`) |
| Backups | `/mnt/lv4/backups/mediadock` (HDD) |

Keep the NVMe free space in mind: the configs and Plex Library are about 80 GB. The RAID5 `stripe_cache_size` is raised to 4096 via `/etc/udev/rules.d/60-md1-stripe-cache.rules`.

## Updating

Images are pinned to exact versions in [docker-compose.yml](docker-compose.yml); Dependabot opens weekly PRs for new tags.
To update: change the tag, then `docker compose pull <service> && docker compose up -d <service>`.

## Backups

[scripts/backup-config.sh](scripts/backup-config.sh) writes a dated `tar.gz` of the service configs plus a consistent
snapshot of the beets library to `/mnt/lv4/backups/mediadock` (mode `700`; the archives contain API keys and VPN settings, so keep them private) and keeps the newest 8 (`KEEP=<n>` to change). It skips
`MediaCover`, the apps' own `Backups`, logs, and `delugevpn/config/audiobooks`. A weekly cron entry runs it (Sunday 03:30,
log in `/mnt/lv4/backups/mediadock/backup.log`):

```
30 3 * * 0 /srv/share/repo/MediaDock/scripts/backup-config.sh >> /mnt/lv4/backups/mediadock/backup.log 2>&1
```

To restore, stop the service and extract the matching directory from the archive into `/srv/share/container/`.
The beets library snapshot is `beets-flask-library/musiclibrary.blb`; copy it to
`/srv/share/container/beets-flask/config/beets/` while beets-flask is stopped.
The Calibre catalogue snapshot is `calibre-library/metadata.db`; copy it to `/srv/share/media/books/` while calibre-web-automated is stopped.

[scripts/backup-irreplaceable.sh](scripts/backup-irreplaceable.sh) covers the data that cannot be re-downloaded: `music`,
`audiobooks`, `books` and `audio` under `/srv/share/media`, plus the newest dated Plex database backups (the live Plex files are
skipped because a copy of an open SQLite file can be torn). It writes hard-linked snapshots to `/mnt/lv4/backups/irreplaceable/<timestamp>`
(`latest` points at the newest), so unchanged files cost no extra space and files deleted from the source survive in older snapshots.
It keeps 8 (`KEEP=<n>`), refuses to run when a source is missing or empty, and resumes an interrupted first run. Weekly cron (Sunday 04:30):

```
30 4 * * 0 /srv/share/repo/MediaDock/scripts/backup-irreplaceable.sh >> /mnt/lv4/backups/irreplaceable.log 2>&1
```

To restore, copy from `/mnt/lv4/backups/irreplaceable/latest/<dir>/` (or an older snapshot) back to `/srv/share/media/<dir>/`; for Plex, stop the
service and copy the dated databases over `com.plexapp.plugins.library.db` and `com.plexapp.plugins.library.blobs.db`, removing their `-wal` and `-shm` files.
Photos under `/mnt/lv4/media/photos` and `/mnt/lv4/Media/Photos` are not part of this backup; their copies are in Google Photos and iCloud.

## Fake releases (executables)

Some public-indexer releases are named like real episodes (for example `Show S01E01 1080p WEB h264-CAKES`) but contain only a `.exe`.
Release-group blocking cannot stop them because the real and fake releases share group names, so two layers are used:

- **Custom format `SCAM`** (Sonarr and Radarr) holds one Release Title condition that matches group names that only ever ship fakes (`SuccessfulCrab`, `PortalGoods`) and `.exe`/`.scr` in the title, scored -10000 in the quality profiles. It deliberately leaves out groups that also publish real releases (such as `ETHEL`, `CAKES`); the watcher below handles those. Use a single condition: different condition types are ANDed, so adding a Release Group condition alongside it would only match titles that also parse a group.
- **[scripts/reject-exe-downloads.sh](scripts/reject-exe-downloads.sh)** checks every `tv` and `movies` torrent in Deluge for executable files. A match is removed from the Sonarr or Radarr queue with blocklist and data removal (so the app searches for another release), or removed from Deluge directly when neither app tracks it. It prints only when it acts; `--dry-run` shows what it would do. Cron entry (every 2 minutes, in the `admin` user's crontab):

```
*/2 * * * * /srv/share/repo/MediaDock/scripts/reject-exe-downloads.sh >> /mnt/lv4/backups/mediadock/reject-exe.log 2>&1
```

## Ebooks (Calibre-Web-Automated)

- **Library:** `/srv/share/media/books` is a Calibre library (`Author/Title (id)/`, with `metadata.db` at its root). Its `metadata.db` was rebuilt from the per-book `metadata.opf` files with `calibredb restore_database`, so rebuild it the same way if it is ever lost.
- **Ingest:** `/srv/share/downloads/completed/books` is a drop folder. Anything placed there is imported into the library and **removed** afterwards.
- **Config:** `/srv/share/container/calibre-web-automated/config` (backed up weekly).
- **Version:** pinned to `v5.0.0`. Back up `/config` and `metadata.db` before upgrading to a new major version.

## Plex (host service, not in Compose)

Plex runs from the Ubuntu package as the `plexmediaserver` systemd service (user `plex`), outside this stack. It stays on the host because its database is large, hardware transcoding needs `/dev/dri`, and it wants host networking, so a container would add risk for little gain.

- **Port:** TCP 32400 (router forward for family; see [Remote access](#remote-access-tailscale)).
- **Library:** `/var/lib/plexmediaserver/Library/Application Support/Plex Media Server` on the NVMe.
- **Host settings:** `/etc/default/plexmediaserver` (`PLEX_MEDIA_SERVER_MAX_PLUGIN_PROCS=6`, `PLEX_MEDIA_SERVER_TMPDIR=/tmp`).
- **DLNA:** disabled in Plex settings. Its `com.plexapp.dlna.db*` files had grown to about 28 GB. If it ever needs deleting again, stop Plex first and restart it afterwards.
- **Backups:** Plex writes dated database copies every 3 days. [backup-irreplaceable.sh](scripts/backup-irreplaceable.sh) snapshots the newest ones weekly; [backup-config.sh](scripts/backup-config.sh) does not cover Plex. See [Backups](#backups) for restoring.
- **Memory:** the service's memory in `systemctl status` or Webmin is mostly page cache (about 2 GB) that the kernel frees on demand, and it resets on restart. Real process memory (`anon` in `/sys/fs/cgroup/system.slice/plexmediaserver.service/memory.stat`) is tens of MB. Only a growing `anon` figure would indicate a leak.
- **Updates:** `apt` upgrades it with the rest of the host.

## Legacy

[legacy/](legacy) holds the old per-service `docker-run.sh` and Compose files, kept for reference only. They are not
maintained and some no longer validate. `docker-compose.yml` is the single source of truth.

## Beets (beets-flask)

Music is managed by [beets-flask](https://github.com/metasauce/beets-flask), a web UI around beets,
served on port 5001. The UI has no authentication, so the compose default is `127.0.0.1` (use an SSH tunnel); `LAN_BIND_ADDR=<server LAN IP>` in `.env` publishes it on the LAN only (not the tailnet).

- [beets/config.yaml](beets/config.yaml) is the beets config, mounted read-only at `/config/beets/config.yaml`.
- [beets/beets-flask.yaml](beets/beets-flask.yaml) is the UI and inbox config, mounted read-only at `/config/beets-flask/config.yaml`.
- The inbox is `/srv/share/downloads/completed/music` in `preview` mode: candidates are fetched, and imports wait for approval.
- beets-flask only **copies** on import, so imported files remain in the inbox until deleted from the UI.
- Music paths are mounted at the same location inside and outside the container, as beets-flask requires.
- The `chroma` plugin is not compatible with beets-flask, and `musicbrainz` must be listed explicitly in `plugins` since beets 2.4.
- Config changes are applied on container restart: `docker compose restart beets-flask`.
- **Never run `beet update` without `-M` (no move).** By default it moves files to match the `paths` templates, which differ
  from how the existing library is laid out and would reorganize thousands of files. Preview with `beet update -M -p`
  first, and run beets commands as uid 1000 (`docker exec -u 1000:1000 -e BEETSDIR=/config/beets beets-flask /venv/bin/beet ...`)
  so new files are not root-owned.

### Migrating from the linuxserver/beets container

The existing library is copied, so the old config directory stays untouched for rollback.

```sh
# Stop the old container first: its daily import used `move` and would fight the new inbox.
docker stop beets && docker rm beets

mkdir -p /srv/share/container/beets-flask/config/beets /srv/share/container/beets-flask/config/beets-flask /srv/share/container/beets-flask/logs
cp -p /srv/share/container/beets/config/musiclibrary.blb /srv/share/container/beets-flask/config/beets/

docker compose up -d beets-flask
docker compose logs -f beets-flask
```

Create the directories as the `admin` user before the first start; otherwise Docker creates them as root and beets cannot write its database.

The previous linuxserver/beets setup is kept for reference in `legacy/beets/`. It is not part of the root `docker-compose.yml`.

## Deprecated services (Lidarr)

Lidarr was too slow for the large music library, so it is behind the `deprecated` Compose
profile and does not start with `docker compose up`. It is still defined; start it on demand:

```sh
docker compose up -d lidarr   # start on demand
docker compose stop lidarr    # stop again
```

Lidarr is deliberately **not** included in the backups: its database is several GB and it is only used to find new music.
Its cover-art cache (`MediaCover`), app backups and logs were deleted to reclaim disk; Lidarr regenerates them when started.

## Remote access (Tailscale)

Tailscale runs on the Ubuntu host (not in compose) so the apps are reachable off the LAN without any router port forward:

```bash
sudo tailscale up --hostname=ohana --accept-dns=false --accept-routes=false
```

- Apps are plain HTTP over the tailnet: `http://ohana:8083` (Calibre-Web-Automated), `:7878` Radarr, `:8989` Sonarr,
  `:9696` Prowlarr, `:8112` Deluge, `:32400/web` Plex. SSH stays on normal OpenSSH (`ssh admin@ohana`).
- No subnet routes or exit node are advertised, so Samba and the rest of the LAN are not exposed to the tailnet. `ufw`
  allows only SSH (22) and Webmin (10000) on `tailscale0`, and the published container ports pass `DOCKER-USER`. Do not enable Funnel.
- `delugevpn` has `LAN_NETWORK: 10.0.0.0/24,100.64.0.0/10`. The second range is Tailscale's; without it replies to tailnet
  clients are routed into the PIA tunnel and the Deluge UI hangs.
- Plex for family stays on the router forward of TCP 32400 only (Plex Settings > Remote Access, Secure connections: Preferred, so plain HTTP still works on the LAN and tailnet).
- Restrict tailnet access in the Tailscale admin console ACLs to your own devices and ports 22, 8083, 7878, 8989, 9696,
  8112 and 32400, and disable key expiry for the server.

## Known limitation: hardlinks

Radarr and Sonarr mount `/srv/share/downloads` (as `/data`) and their library (`/movies`, `/tv`) as separate bind
mounts, so imports copy instead of hardlinking. Downloads and media are on the same filesystem, so a single shared
mount (for example `/srv/share/data`) would enable hardlinks, but it changes the paths stored in Radarr, Sonarr and
DelugeVPN and must be migrated inside those apps.

## Security notes

- Docker-published ports bypass `ufw`. On ohana, a `docker-user-fw` systemd unit inserts a `DOCKER-USER` rule that drops
  published-port traffic arriving on the LAN interface (`bond0`) from outside `10.0.0.0/24`. Traffic from the LAN and from
  `tailscale0` is allowed. The host's own services (Plex, Samba, SSH, Webmin) are covered by `ufw`.
- The Deluge, Radarr, Sonarr and Prowlarr web UIs listen on the LAN. To restrict them to one interface, set `BIND_ADDR=<server LAN IP>` in `.env`.
- beets-flask and Bazarr are published on `LAN_BIND_ADDR` only (the server's LAN IP, `10.0.0.50` on ohana), so they are not reachable over Tailscale. Unset, they fall back to `127.0.0.1`.
- Services run with `no-new-privileges`; the linuxserver apps and beets-flask also drop all capabilities except the six they need, and FlareSolverr drops all of them. FlareSolverr
  cannot run with a read-only root filesystem (it patches its own chromedriver at startup). Every service has a 1024-process limit (`deploy.resources.limits.pids`;
  Compose rejects `pids_limit` next to `deploy.resources.limits`). FlareSolverr v3.5.2 is the latest release and its bundled Chromium has known CVEs, so it has no published port and only Prowlarr can reach it.
- Keep the real directories behind `/srv/share` (`/mnt/lv2` and `/var/lib/mediadock/container`) at `2775` and `delugevpn/config/wireguard/wg0.conf*` at `600`: the Samba share exposes everything under `/srv/share`, including API keys and the VPN key. Samba is limited to the `team` group with mandatory signing.
- The Deluge, Radarr, Sonarr and Prowlarr web UIs listen on the LAN. In each app, set **Settings > General > Authentication**
  to *Forms* with *Authentication Required: Enabled* (not "Disabled for Local Addresses"), and change the Deluge default password.
- `delugevpn` runs `privileged` (needed for the WireGuard tunnel on kernel 5.19+). Radarr, Sonarr and Prowlarr do not route through the VPN.
- `legacy/portainer` mounts `/var/run/docker.sock`, which is root-equivalent on the host. Do not start it unless you need it.
- Never commit `.env`, `vpn_*.txt`, `delugevpn/` or `*.ovpn`; they are git-ignored.
