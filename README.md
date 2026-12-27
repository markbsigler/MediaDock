# MediaDock
Docker files for media server

## Beets (beets-flask)

Music is managed by [beets-flask](https://github.com/metasauce/beets-flask), a web UI around beets,
served on `127.0.0.1:5001` (use an SSH tunnel or a reverse proxy; the UI has no authentication).

- [beets/config.yaml](beets/config.yaml) is the beets config, mounted read-only at `/config/beets/config.yaml`.
- [beets/beets-flask.yaml](beets/beets-flask.yaml) is the UI and inbox config, mounted read-only at `/config/beets-flask/config.yaml`.
- The inbox is `/srv/share/downloads/completed/music` in `preview` mode: candidates are fetched, and imports wait for approval.
- beets-flask only **copies** on import, so imported files remain in the inbox until deleted from the UI.
- Music paths are mounted at the same location inside and outside the container, as beets-flask requires.
- The `chroma` plugin is not compatible with beets-flask, and `musicbrainz` must be listed explicitly in `plugins` since beets 2.4.
- Config changes are applied on container restart: `docker compose restart beets-flask`.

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

The previous linuxserver/beets setup is kept for reference in `beets/docker-compose.yaml`, `beets/docker-run.sh` and
`beets/custom-services.d/`. It is not part of the root `docker-compose.yml`.

## Lidarr (deprecated)

Lidarr was too slow for the large music library, so it is behind the `deprecated` Compose profile and does not start
with `docker compose up`. It is still defined for finding new music:

```sh
docker compose up -d lidarr   # start on demand
docker compose stop lidarr    # stop again
```
