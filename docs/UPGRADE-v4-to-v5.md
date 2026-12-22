# Upgrading from Sonarr v4 to this v5 image

For someone running Sonarr v4 in Docker. Tested from `linuxserver/sonarr` 4.0.20.3014 to v5.0.0.3190, on arm64, with a small
synthetic SQLite library. Read [Limits](#limits) first. v5 is a pre-release line.

- **The database change is one-way** (schema 217 to 241). v4 cannot use the upgraded database: see [Rollback](#rollback).
- **v5 takes no backup of its own** before it changes the database. Take both backups below.
- **None and Basic logins become a login form**: see [Login](#login-changes-on-upgrade).
- **If a proxy does your sign-in** (`External`), read [Forward-auth](#forward-auth) before you start v5, and **publish no
  port**: follow the `External` steps below wherever they differ.

## Set these first

Every command below uses these names. Change the first four (and `NET` if you use `External`) to match your system, and run everything from one empty directory,
where the backups are written. In a new terminal, set them again and go back to that directory first.

```sh
OLD=sonarr              # your v4 container
CONFIG=sonarr-config    # the volume mounted at its /config
TV=/path/to/tv          # your media, mounted at /tv as before
PORT=8989               # the port on this machine
V5=sonarr-v5            # name for the new container
NET=sonarr-proxy        # External only: the Docker network your proxy is on
TOOL=lscr.io/linuxserver/sonarr@sha256:cc6192b35a9e29b784f7ea5f5d0aed048efbecc31289283c502814c51cb56ec7
NEW=ghcr.io/d10scot/sonarr@sha256:DIGEST   # no image is published yet; take the digest from a verified release
```

## Is your sign-in `External`?

Check before you stop v4. Neither command prints a secret:

```sh
docker exec "${OLD}" grep -o '<AuthenticationMethod>[^<]*' /config/config.xml
# External users see: <AuthenticationMethod>External
docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${OLD}" | grep -i '__AUTH__METHOD'
# no output unless you set the method in the environment, which then overrides the saved one
```

If it is `External`, **never publish a port for Sonarr**, whatever another example here or elsewhere says: anyone who reaches
it gets the API key. Wherever these notes have an `External` variant of a command, use that one.

The variants call Sonarr from a short-lived container with this function. It reads the API key from the named container and
hands it to `curl` on standard input, so the key is on no command line, where `docker inspect` and the process list would show
it. Define it now, and again in a new terminal:

```sh
# usage: keyed_curl <container that has the key> <docker network> <curl arguments>
# the current directory is readable inside as /backup
keyed_curl() {
  local c="$1" n="$2"; shift 2
  docker cp "${c}:/config/config.xml" - | tar -xOf - |
    sed -n 's|.*<ApiKey>\(.*\)</ApiKey>.*|header = "X-Api-Key: \1"|p' |
    docker run --rm -i --network "${n}" -v "${PWD}:/backup:ro" --entrypoint curl "${TOOL}" --config - "$@"
}
```

## Back up

Note how many series you have, to compare afterwards:

```sh
curl -fsS -H "X-Api-Key: $(docker exec "${OLD}" sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' /config/config.xml)" \
  "http://127.0.0.1:${PORT}/api/v3/series" | grep -o '"titleSlug"' | wc -l
# expect: the number of series
```

`External` users, the same from inside v4's own network, whether or not it publishes a port:

```sh
keyed_curl "${OLD}" "container:${OLD}" -fsS http://127.0.0.1:8989/api/v3/series | grep -o '"titleSlug"' | wc -l
# expect: the number of series
```

**1. A v4 backup zip**, with v4 running:

```sh
curl -fsS -o /dev/null -H "X-Api-Key: $(docker exec "${OLD}" sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' /config/config.xml)" \
  -H 'Content-Type: application/json' -d '{"name":"Backup"}' "http://127.0.0.1:${PORT}/api/v3/command"
sleep 5
F=$(docker exec "${OLD}" sh -c 'ls -t /config/Backups/manual | head -1'); docker cp "${OLD}:/config/Backups/manual/${F}" .
unzip -l "${F}"
# expect: sonarr.db and config.xml in the list
```

`External` users, instead of the block above:

```sh
keyed_curl "${OLD}" "container:${OLD}" -fsS -o /dev/null -H 'Content-Type: application/json' -d '{"name":"Backup"}' \
  http://127.0.0.1:8989/api/v3/command
sleep 5
F=$(docker exec "${OLD}" sh -c 'ls -t /config/Backups/manual | head -1'); docker cp "${OLD}:/config/Backups/manual/${F}" .
unzip -l "${F}"
# expect: sonarr.db and config.xml in the list
```

**2. A cold copy of `/config`**, with v4 stopped:

```sh
docker update --restart=no "${OLD}"      # so nothing starts v4 against the upgraded database
docker stop -t 60 "${OLD}"
docker inspect -f '{{.State.ExitCode}}' "${OLD}"
# expect: 0
docker run --rm --network none --user 0:0 -v "${CONFIG}:/config:ro" -v "${PWD}:/backup" --entrypoint tar "${TOOL}" \
  -C /config -czf /backup/sonarr-v4-config.tar.gz .
shasum -a 256 sonarr-v4-config.tar.gz > sonarr-v4-config.tar.gz.sha256
ls sonarr-v4-config.tar.gz*
# expect: the archive and its .sha256 file
```

Both files hold your API key and other secrets. Keep them private.

## Upgrade

`/config` must belong to `99:100`. A linuxserver container run with `PUID=99` and `PGID=100` already does; anything else needs:

```sh
docker run --rm --network none --user 0:0 --entrypoint chown -v "${CONFIG}:/config" "${TOOL}" -R 99:100 /config
# expect: no output
```

With the wrong owner the container **stays running but never serves**: `/ping` does not answer, the log says
`AppFolder /config is not writable`, and a restart policy does not react. Run the `chown`, then `docker start "${V5}"`.

Start v5 with v4 still stopped. Keep every media path as it was. Add your downloads mount if you have one.

**`External` users: do not run the next command.** Use [the variant without a port](#external-start-without-a-port).

```sh
docker run -d --name "${V5}" --read-only --tmpfs /tmp:size=256m,mode=1777 -v "${CONFIG}:/config" -v "${TV}:/tv" \
  --cap-drop ALL --security-opt no-new-privileges=true --user 99:100 --pids-limit 512 --memory 1g \
  -p "127.0.0.1:${PORT}:8989" "${NEW}"
```

This publishes the port on this machine only. If your v4 port was reachable from your network, decide how you want to reach v5
(a proxy is the usual answer) before widening it.

### Check that it worked

```sh
curl -fsS "http://127.0.0.1:${PORT}/ping"; echo
# expect: JSON with "status": "OK". If nothing answers after a minute: docker logs "${V5}"

curl -fsS -H "X-Api-Key: $(docker cp "${V5}:/config/config.xml" - | tar -xOf - | sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p')" \
  "http://127.0.0.1:${PORT}/api/v3/system/status" | tr -d ' \n' | grep -oE '"(version|migrationVersion)":"?[0-9.]+'
# expect: "version":"5.0.0.3190  and  "migrationVersion":241

curl -fsS -H "X-Api-Key: $(docker cp "${V5}:/config/config.xml" - | tar -xOf - | sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p')" \
  "http://127.0.0.1:${PORT}/api/v3/series" | grep -o '"titleSlug"' | wc -l
# expect: the same number as before the upgrade
```

`/ping` alone is not proof of a healthy database: it stayed green with the database emptied underneath a running container.

### External: start without a port

The same container with the same hardening, on your proxy's Docker network and with no `-p`. It joins the network under the
name `sonarr`, so the proxy reaches `http://sonarr:8989`. Create the network only if it does not exist yet. If you set
`SONARR__AUTH__METHOD` on v4, add the same `-e` here.

```sh
docker network create "${NET}"
docker run -d --name "${V5}" --read-only --tmpfs /tmp:size=256m,mode=1777 -v "${CONFIG}:/config" -v "${TV}:/tv" \
  --cap-drop ALL --security-opt no-new-privileges=true --user 99:100 --pids-limit 512 --memory 1g \
  --network "${NET}" --network-alias sonarr "${NEW}"
```

This keeps your saved `External`. The compose file under [Forward-auth](#forward-auth) is different: it sets
`SONARR__AUTH__METHOD: Forms`, which **overrides a saved `External`** and adds a login form. Use that file if you want the
second sign-in, or change the value to `External` if the points in that section all hold. The checks below work either way.

The three checks, from a container on the same network:

```sh
sleep 20; keyed_curl "${V5}" "${NET}" -fsS http://sonarr:8989/ping; echo
# expect: JSON with "status": "OK". If nothing answers after a minute: docker logs "${V5}"

keyed_curl "${V5}" "${NET}" -fsS http://sonarr:8989/api/v3/system/status |
  tr -d ' \n' | grep -oE '"(version|migrationVersion)":"?[0-9.]+'
# expect: "version":"5.0.0.3190  and  "migrationVersion":241

keyed_curl "${V5}" "${NET}" -fsS http://sonarr:8989/api/v3/series | grep -o '"titleSlug"' | wc -l
# expect: the same number as before the upgrade
```

And check that this machine gets no answer on the old port:

```sh
curl -s -m 5 -o /dev/null -w '%{http_code}\n' "http://127.0.0.1:${PORT}/ping"
# expect: 000
```

## Login changes on upgrade

| v4 setting | After the upgrade |
|---|---|
| None, or Basic | A login form. An existing v4 username and password still work |
| Forms | Unchanged |
| External | Unchanged: Sonarr asks for no login at all. See [Forward-auth](#forward-auth) |

The API key does not change, and API clients keep using it.

If you had **no user at all** and the result is a login form, v5 creates the user `sonarr` with a random password. The password
is written **in clear text** to the container log and to `/config/logs`, and anyone with the API key can read it through the
API. Sign in and change it.

```sh
docker logs "${V5}" 2>&1 | grep "with the password"
# expect: one line naming 'sonarr' and its password. No line means no user was created.
```

No user is created if v4 once had one, even if login was set to None: you need that old password. If you have forgotten it, ask
for a reset on the login page and read the token from the container log.

The environment variable `SONARR__AUTH__METHOD` overrides the saved setting and is not saved. Its value is **case-sensitive**:
`External` works, `external` is silently ignored.

## Forward-auth

`External` means Sonarr trusts whoever reaches it. **Anyone who reaches port 8989 without going through your proxy gets the API
key from `/initialize.json`, and with it full control.** `AuthenticationRequired`, Trusted Networks and Allowed Hosts do not
stop this. v4 behaves the same way.

1. Publish **no port** for Sonarr.
2. Put Sonarr and the proxy on a network of their own. Any other container on that network can take over an `External`
   instance, so add API clients to it only if you trust them with the API key.
3. In the proxy, exempt **only `/api/`** from sign-in. Never exempt `/` or `/initialize.json`.
4. Set Allowed Hosts to your public name plus the container name your API clients use. It helps against DNS rebinding only.
5. For defence in depth use `Forms` instead of `External`, with `AuthenticationRequired` set to `Enabled`. Check in Settings > General that it is
   still `Enabled` after the upgrade (carrying over another v4 value was not tested). A direct request then gets only the login page; the cost is a second sign-in. Do not use "Disabled for Local Addresses" behind a proxy: a
   proxy that passes the client's `X-Forwarded-For` header through, or sends none, lets visitors past the login.

Compose file for this layout. Your proxy joins the `sonarr-proxy` network and reaches `http://sonarr:8989`. Replace `sonarr`
and `sonarr-proxy` only if you also change the check below.

```yaml
services:
  sonarr:
    image: ghcr.io/d10scot/sonarr:latest   # pin by digest
    container_name: sonarr-v5              # the V5 name the commands here use
    read_only: true
    user: "99:100"
    pids_limit: 512
    mem_limit: 1g
    cap_drop: [ALL]
    security_opt: ["no-new-privileges=true"]
    tmpfs:
      - /tmp:size=256m,mode=1777
    environment:
      SONARR__AUTH__METHOD: Forms          # External only if the points above all hold
      SONARR__SERVER__ALLOWEDHOSTS: "sonarr.example.org,sonarr"
    volumes:
      - sonarr-config:/config
      - /path/to/tv:/tv
    networks: [sonarr-proxy]
    # no "ports:" on purpose
volumes:
  sonarr-config:
    external: true   # the volume that already holds your v4 /config
networks:
  sonarr-proxy:
    name: sonarr-proxy
```

Check what a direct request gets, from inside that network:

```sh
docker run --rm --network sonarr-proxy --entrypoint curl "${TOOL}" -s -o /dev/null -w '%{http_code}\n' http://sonarr:8989/initialize.json
# expect with Forms: 302 (sent to the login page)
# with External: 200, which means this caller was just given the API key
```

## Known bugs in v5.0.0.3190

**Release profiles written through the v3 API stop working**
([Sonarr issue 9418](https://github.com/Sonarr/Sonarr/issues/9418)). A v3 write of a profile for "any indexer", even an
unchanged read and save, stores indexer `0`, and the profile then matches nothing. The upgrade itself is not affected. Find
broken profiles (`"indexerIds":[0]`):

```sh
curl -fsS -H "X-Api-Key: $(docker cp "${V5}:/config/config.xml" - | tar -xOf - | sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p')" \
  "http://127.0.0.1:${PORT}/api/v5/releaseprofile"; echo
# expect: each profile with its "id" and with "indexerIds":[] or a list of real indexer ids
```

Repair one, giving its `id`. This clears its indexer restriction, so use it only on a profile showing `[0]`:

```sh
ID=1
curl -fsS -H "X-Api-Key: $(docker cp "${V5}:/config/config.xml" - | tar -xOf - | sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p')" \
  "http://127.0.0.1:${PORT}/api/v5/releaseprofile/${ID}" | tr -d '\n' | sed 's/"indexerIds": *\[[^]]*\]/"indexerIds": []/' |
curl -s -o /dev/null -w '%{http_code}\n' -X PUT -H 'Content-Type: application/json' --data-binary @- \
  -H "X-Api-Key: $(docker cp "${V5}:/config/config.xml" - | tar -xOf - | sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p')" \
  "http://127.0.0.1:${PORT}/api/v5/releaseprofile/${ID}"
# expect: 202
```

`External` users find and repair them this way:

```sh
keyed_curl "${V5}" "${NET}" -fsS http://sonarr:8989/api/v5/releaseprofile; echo
# expect: each profile with its "id" and its "indexerIds"
```

```sh
ID=1
keyed_curl "${V5}" "${NET}" -fsS "http://sonarr:8989/api/v5/releaseprofile/${ID}" |
  tr -d '\n' | sed 's/"indexerIds": *\[[^]]*\]/"indexerIds": []/' > profile.json
keyed_curl "${V5}" "${NET}" -s -o /dev/null -w '%{http_code}\n' -X PUT -H 'Content-Type: application/json' \
  --data-binary @/backup/profile.json "http://sonarr:8989/api/v5/releaseprofile/${ID}"
# expect: 202
```

The next v3 write breaks it again. Saving the profile in the web UI without clearing the indexer field should be refused with
"Indexer does not exist: 0" (seen through the API the UI uses; the UI itself was not driven).

**Manual import of a multi-season folder maps every file to one episode**
([Sonarr issue 9354](https://github.com/Sonarr/Sonarr/issues/9354)), for names like `(S01-03)`. v4.0.20 does the same. Import
by **folder path** instead of from the queue, or name the folder `(S01-S03)`. Tested through the API, not the web UI.

**Other changes that can break a script or tool that uses the v3 API:**

- Quality size limits moved into quality profiles. v3 `qualitydefinition` no longer returns them, and a v3 update there is
  copied to **every** quality profile. Recyclarr before 8.8.0 writes this way (known from its code, not run).
- Removing a queue item with `blocklist=true` answers 400 when Sonarr has no grab history for it. With
  `removeFromClient=true` the download is removed before that error (from the code).
- Tag labels allow only `a-z`, `0-9` and `-`. Indexer priority must be 1 to 50.

The calls made by Seerr all worked. Seerr, Bazarr, Prowlarr, Recyclarr and Unpackerr were tested by replaying their calls, not
by running the programs.

## Rollback

**Never just switch the image back.** v4 on the upgraded database looks healthy (the UI, health page and rescans report
success), but it cannot list episode files or save release profiles, saving a quality profile drops its size limits, and it
writes to the database as it goes. Restore one of your backups.

Either route loses everything recorded after the backup: series added or removed, monitoring and settings changes, history and
blocklist. **File changes v5 made to your media (imports, renames, upgrades, deletes) are not undone.**

### A. Put the cold copy back (preferred)

**`External` users, first see what your old v4 container publishes.** `docker start` brings it back with the same ports:

```sh
docker inspect -f '{{json .HostConfig.PortBindings}}' "${OLD}"
# expect: {} for no published port. Anything else: do not run `docker start "${OLD}"`, see below
```

```sh
docker stop -t 60 "${V5}"
shasum -a 256 -c sonarr-v4-config.tar.gz.sha256
# expect: sonarr-v4-config.tar.gz: OK
```

**Stop here if it did not say OK**: the next commands empty `/config`.

```sh
docker run --rm --network none --user 0:0 -v "${CONFIG}:/config" --entrypoint find "${TOOL}" /config -mindepth 1 -delete
docker run --rm --network none --user 0:0 -v "${CONFIG}:/config" -v "${PWD}:/backup:ro" --entrypoint tar "${TOOL}" \
  -C /config -xzf /backup/sonarr-v4-config.tar.gz
docker start "${OLD}"
sleep 15; curl -fsS "http://127.0.0.1:${PORT}/ping"; echo
# expect: JSON with "status": "OK"
```

`External` users whose old container publishes nothing: run the block above, and in place of its `curl` line:

```sh
sleep 15; keyed_curl "${OLD}" "container:${OLD}" -fsS http://127.0.0.1:8989/ping; echo
# expect: JSON with "status": "OK"
```

`External` users whose old container publishes a port: run the block above **without its last two lines** (`docker start` and
`curl`), then start the same v4 version on the restored volume with no port. Give it any other mounts and settings your old
container had:

```sh
docker run -d --name sonarr-v4-noport -e PUID=99 -e PGID=100 -e TZ=Etc/UTC -v "${CONFIG}:/config" -v "${TV}:/tv" \
  --network "${NET}" --network-alias sonarr "${TOOL}"
sleep 20; keyed_curl sonarr-v4-noport "${NET}" -fsS http://sonarr:8989/ping; echo
# expect: JSON with "status": "OK"
```

Then set your old restart policy again with `docker update --restart=...`.

### B. A fresh v4 and the backup zip

For when the cold copy is gone. You lose artwork, logs and older backups as well: the zip holds the database and `config.xml`.
`F` is the zip name from [Back up](#back-up).
**`External` users: the zip brings `External` back, so do not run this block.** Use the one after it.

```sh
docker stop -t 60 "${V5}"
docker run -d --name sonarr-restore -e PUID=99 -e PGID=100 -e TZ=Etc/UTC -v sonarr-config-new:/config -v "${TV}:/tv" \
  -p "127.0.0.1:${PORT}:8989" "${TOOL}"
sleep 20
curl -fsS -H "X-Api-Key: $(docker exec sonarr-restore sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' /config/config.xml)" \
  -F "file=@${F}" "http://127.0.0.1:${PORT}/api/v3/system/backup/restore/upload"; echo
# expect: JSON with "restartRequired": true
docker restart -t 60 sonarr-restore
sleep 20; curl -fsS "http://127.0.0.1:${PORT}/ping"; echo
# expect: JSON with "status": "OK"
curl -fsS -H "X-Api-Key: $(docker exec sonarr-restore sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' /config/config.xml)" \
  "http://127.0.0.1:${PORT}/api/v3/series" | grep -o '"titleSlug"' | wc -l
# expect: the number of series at the time of the backup
```

`External` users, the same with no port:

```sh
docker stop -t 60 "${V5}"
docker run -d --name sonarr-restore -e PUID=99 -e PGID=100 -e TZ=Etc/UTC -v sonarr-config-new:/config -v "${TV}:/tv" \
  --network "${NET}" --network-alias sonarr "${TOOL}"
sleep 20
keyed_curl sonarr-restore "${NET}" -fsS -F "file=@/backup/${F}" http://sonarr:8989/api/v3/system/backup/restore/upload; echo
# expect: JSON with "restartRequired": true
docker restart -t 60 sonarr-restore
sleep 20; keyed_curl sonarr-restore "${NET}" -fsS http://sonarr:8989/ping; echo
# expect: JSON with "status": "OK"
keyed_curl sonarr-restore "${NET}" -fsS http://sonarr:8989/api/v3/series | grep -o '"titleSlug"' | wc -l
# expect: the number of series at the time of the backup
```

Your old API key and login come back. The restore button in the web UI was not tested.

## Limits

Tested: Docker named volumes only, arm64, SQLite, a synthetic library (6 series, 165 episodes, 18 generated files), Docker Desktop.

**Not tested:**

- **Upgrade and rollback on amd64.** The image is smoke-tested on native amd64 (CI run 51054223920, a throwaway branch), but the
  upgrade and rollback were run on arm64 only. Under QEMU emulation the amd64 image does not start.
- **A bind-mounted `/config`** (a host folder, for example an Unraid appdata path): only named volumes were tested. Untested
  advice: the folder and everything in it must be owned by user 99, group 100, before v5 starts.
- PostgreSQL, large libraries and how long their migration takes.
- Real indexers, download clients, notifications, grabs and imports of new downloads.
- The web UI in a browser, a real reverse proxy, a successful OIDC sign-in, the client programs themselves.
