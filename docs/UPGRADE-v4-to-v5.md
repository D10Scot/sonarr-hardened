# Upgrading from Sonarr v4 to this v5 image

For someone running Sonarr v4 in Docker. Tested from `linuxserver/sonarr` 4.0.20.3014 to v5.0.0.3190, on arm64, with a small
synthetic SQLite library. Read [Limits](#limits) first. v5 is a pre-release line.

- **On macOS use zsh, the default shell. Do not paste these commands into macOS's `/bin/bash` (3.2)**: it can silently damage a
  long function as you paste it.
- **These notes cover `/config` in a named Docker volume only, not a host folder** (a bind mount, for example an Unraid appdata
  path). The backup and rollback commands refuse one. Do not go on without backups.
- **The database change is one-way** (schema 217 to 241). v4 cannot use the upgraded database: see [Rollback](#rollback).
- **v5 takes no backup of its own** before it changes the database. Take both backups below.
- **None and Basic logins become a login form**: see [Login](#login-changes-on-upgrade).
- **If a proxy does your sign-in** (`External`), read [Forward-auth](#forward-auth) before you start v5, and **publish no
  port for Sonarr**, whatever another example here or elsewhere says.

## Set these first

Run everything from one empty directory, where the backups are written. Paste the three blocks in this section first (variables, shell check, helpers), and **again in
every new terminal**, after going back to that directory. Use zsh, or bash 4 or newer.

Change these to match your system:

| Name | Meaning |
|---|---|
| `OLD` | your v4 container |
| `CONFIG` | the volume mounted at its `/config` |
| `TV` | your media, mounted at `/tv` as before |
| `PORT` | the port on this machine |
| `V5` | name for the new container |
| `NET` | only for `External`: the Docker network your proxy is on |
| `NEW` | the image; no image is published yet, so take the digest from a verified release |

```sh
OLD=sonarr
CONFIG=sonarr-config
TV=/path/to/tv
PORT=8989
V5=sonarr-v5
NET=sonarr-proxy
NEW=ghcr.io/d10scot/sonarr@sha256:DIGEST
TOOL=lscr.io/linuxserver/sonarr@sha256:cc6192b35a9e29b784f7ea5f5d0aed048efbecc31289283c502814c51cb56ec7
```

Check your shell first. If this prints `STOP`, type `zsh` and begin again in it:

```sh
[ "${BASH_VERSINFO:-9}" -ge 4 ] && echo "shell OK" || echo "STOP: bash older than 4 can damage pasted functions. Use zsh."
```

Then these helpers. They change nothing by themselves.

- `check_config` refuses bash older than 4, and refuses unless `CONFIG` is an existing volume and is the one your v4 container
  has at `/config`.
- `sonarr_api CONTAINER PATH` calls Sonarr from a short-lived container that shares `CONTAINER`'s network, so it needs no
  published port. The API key is read from that container and handed to `curl` on standard input, so it is on no command line.
  The current directory is readable inside as `/backup`.
- `url_base CONTAINER` prints your URL Base (such as `/sonarr`), or nothing. `sonarr_api` uses it.
- `series_count` and `sonarr_versions` use `sonarr_api`.
- `start_sonarr` runs `docker run -d` with a port on this machine only, or, if `EXTERNAL=yes`, on `NET` with no port.

```sh
check_config() {
  [ "${BASH_VERSINFO:-9}" -ge 4 ] ||
    { echo "REFUSED: bash older than 4 can damage pasted functions. Type zsh and begin again. Nothing was changed."; return 1; }
  docker volume inspect "${CONFIG}" >/dev/null 2>&1 ||
    { echo "REFUSED: there is no volume named '${CONFIG}'. A host folder is not covered. Nothing was changed."; return 1; }
  [ "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/config"}}{{.Name}}{{end}}{{end}}' "${OLD}")" = "${CONFIG}" ] ||
    { echo "REFUSED: '${CONFIG}' is not the volume that '${OLD}' has at /config (if '${OLD}' is gone, use rollback B)." \
        "Nothing was changed."; return 1; }
}
url_base() {
  local b
  b="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${1}" | grep -i '^SONARR__SERVER__URLBASE=' | cut -d= -f2-)"
  [ -n "${b}" ] || b="$(docker cp "${1}:/config/config.xml" - | tar -xOf - | sed -n 's|.*<UrlBase>\(.*\)</UrlBase>.*|\1|p')"
  b="${b#/}"; b="${b%/}"
  printf '%s' "${b:+/${b}}"
}
sonarr_api() {
  [ "${BASH_VERSINFO:-9}" -ge 4 ] ||
    { echo "REFUSED: bash older than 4 can damage pasted functions. Type zsh and begin again." >&2; return 1; }
  local c="$1" p="$2"; shift 2
  docker cp "${c}:/config/config.xml" - | tar -xOf - |
    sed -n 's|.*<ApiKey>\(.*\)</ApiKey>.*|header = "X-Api-Key: \1"|p' |
    docker run --rm -i --network "container:${c}" -v "${PWD}:/backup:ro" --entrypoint curl "${TOOL}" \
      --config - -fsS "$@" "http://127.0.0.1:8989$(url_base "${c}")${p}"
}
series_count() { sonarr_api "$1" /api/v3/series | grep -o '"titleSlug"' | wc -l; }
sonarr_versions() {
  sonarr_api "$1" /api/v3/system/status | tr -d ' \n' | grep -oE '"(version|migrationVersion)":"?[0-9.]+'
}
start_sonarr() {
  case "${EXTERNAL}" in
    yes)
      docker network inspect "${NET}" >/dev/null 2>&1 || docker network create "${NET}"
      docker run -d --network "${NET}" --network-alias sonarr "$@" ;;
    no) docker run -d -p "127.0.0.1:${PORT}:8989" "$@" ;;
    *) echo "REFUSED: set EXTERNAL=yes or EXTERNAL=no first (see the next section)"; return 1 ;;
  esac
}
```

## Is your sign-in `External`?

Check before you stop v4. Neither command prints a secret:

```sh
docker exec "${OLD}" grep -o '<AuthenticationMethod>[^<]*' /config/config.xml
docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${OLD}" | grep -i '__AUTH__METHOD'
```

You are an `External` user if the first prints `<AuthenticationMethod>External`, or the second prints `External` (a method set
in the environment overrides the saved one, and prints nothing if you set none). Then paste:

```sh
EXTERNAL=yes
```

Otherwise:

```sh
EXTERNAL=no
```

**`External` users: never publish a port for Sonarr.** Anyone who reaches it gets the API key.

## Back up

Note how many series you have, to compare afterwards. It must not be 0 unless your library is empty:

```sh
series_count "${OLD}"
```

**1. A v4 backup zip**, with v4 running. This asks for a backup, waits up to two minutes for a **new** zip, checks that it is
complete and holds the database and `config.xml`, and saves it here, readable only by you:

```sh
backup_zip() {
  [ "${BASH_VERSINFO:-9}" -ge 4 ] ||
    { echo "REFUSED: bash older than 4 can damage pasted functions. Type zsh and begin again. Nothing was changed."; return 1; }
  local before new i
  before="$(docker exec "${OLD}" ls /config/Backups/manual 2>/dev/null)"
  sonarr_api "${OLD}" /api/v3/command -o /dev/null -H 'Content-Type: application/json' -d '{"name":"Backup"}' ||
    { echo "REFUSED: the backup request failed. No new zip."; return 1; }
  for i in $(seq 60); do
    sleep 2
    new="$(docker exec "${OLD}" ls -t /config/Backups/manual 2>/dev/null | head -1)"
    [ -n "${new}" ] || continue
    printf '%s\n' "${before}" | grep -qxF -- "${new}" && continue
    (umask 077; docker cp "${OLD}:/config/Backups/manual/${new}" - | tar -xOf - > "${new}.partial")
    docker run --rm --network none -v "${PWD}:/backup:ro" --entrypoint sh "${TOOL}" -c \
      'unzip -tqq "$1" >/dev/null && l="$(unzip -lq "$1")" && echo "$l" | grep -q " sonarr.db$" && echo "$l" | grep -q " config.xml$"' \
      sh "/backup/${new}.partial" 2>/dev/null || continue
    mv "${new}.partial" "${new}" && F="${new}" && echo "OK: saved ${F}" && return 0
  done
  [ -n "${new}" ] && rm -f "${new}.partial"
  echo "REFUSED: no new, complete backup zip appeared. Do not go on."; return 1
}
backup_zip
```

**2. A cold copy of `/config`**, with v4 stopped cleanly:

```sh
docker update --restart=no "${OLD}"
docker stop -t 60 "${OLD}"
```

The first line stops anything from starting v4 against the upgraded database. Then make the copy. This refuses to overwrite an
existing archive (it may be your only v4 copy), requires `sonarr.db` and `config.xml` inside the new one, reads it to the end,
and writes the checksum only if all of that worked. Both files are readable only by you:

```sh
backup_config() {
  local a=sonarr-v4-config.tar.gz
  check_config || return 1
  [ -e "${a}" ] && { echo "REFUSED: ${a} already exists here. It was not touched."; return 1; }
  [ -z "$(docker ps -a --filter "volume=${CONFIG}" --format '{{.Names}}' | grep -vxF -- "${OLD}")" ] ||
    { echo "REFUSED: containers other than ${OLD} use ${CONFIG} (see docker ps -a), so /config may already be upgraded." \
        "No archive written."; return 1; }
  [ "$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "${OLD}")" = "exited 0" ] ||
    { echo "REFUSED: ${OLD} is not stopped cleanly (exit code 0). No archive written."; return 1; }
  (umask 077; docker run --rm --network none --user 0:0 -v "${CONFIG}:/config:ro" --entrypoint tar "${TOOL}" \
    -C /config -czf - . > "${a}.partial") &&
  docker run --rm --network none -v "${PWD}:/backup:ro" --entrypoint sh "${TOOL}" -c \
    'l="$(tar -tzf "$1")" && echo "$l" | grep -qx ./sonarr.db && echo "$l" | grep -qx ./config.xml' \
    sh "/backup/${a}.partial" &&
  mv "${a}.partial" "${a}" &&
  (umask 077; docker run --rm --network none -v "${PWD}:/backup:ro" -w /backup --entrypoint sha256sum "${TOOL}" \
    "${a}" > "${a}.sha256") &&
  echo "OK: saved ${a} and its checksum" ||
    { echo "REFUSED: the copy is incomplete or lacks sonarr.db and config.xml. Do not go on." \
        "Delete any ${a}.partial: it holds secrets."; return 1; }
}
backup_config
```

Both backups hold your API key and other secrets. Keep them private.

## Upgrade

Go on only if both backups printed `OK`.

`/config` must belong to `99:100`. A linuxserver container run with `PUID=99` and `PGID=100` already does; anything else needs
this, which prints nothing when it works:

```sh
check_config && docker run --rm --network none --user 0:0 --entrypoint chown -v "${CONFIG}:/config" "${TOOL}" -R 99:100 /config
```

With the wrong owner the container **stays running but never serves**: `/ping` does not answer, the log says
`AppFolder /config is not writable`, and a restart policy does not react. Run the `chown`, then `docker restart "${V5}"`.

Start v5 with v4 still stopped. Keep every media path as it was, and add your downloads mount if you have one. If you set
`SONARR__AUTH__METHOD` or `SONARR__SERVER__URLBASE` on v4, add the same `-e` here.

```sh
check_config && start_sonarr --name "${V5}" --read-only --tmpfs /tmp:size=256m,mode=1777 \
  -v "${CONFIG}:/config" -v "${TV}:/tv" --cap-drop ALL --security-opt no-new-privileges=true --user 99:100 \
  --pids-limit 512 --memory 1g "${NEW}"
```

- With `EXTERNAL=no` this publishes the port on this machine only. If your v4 port was reachable from your network, decide how
  you want to reach v5 (a proxy is the usual answer) before widening it.
- With `EXTERNAL=yes` there is no port. Sonarr is on `NET` under the name `sonarr`, so your proxy reaches `http://sonarr:8989`,
  and your saved `External` stays in force.
- The compose file under [Forward-auth](#forward-auth) can be used instead. It sets `SONARR__AUTH__METHOD: Forms`, which
  **overrides a saved `External`** and adds a login form; change it to `External` only if the points in that section all hold.

### Check that it worked

The same for both. If nothing answers after a minute, see `docker logs "${V5}"`:

```sh
sleep 20; sonarr_api "${V5}" /ping; echo
sonarr_versions "${V5}"
series_count "${V5}"
```

Expect JSON with `"status": "OK"`; then `"version":"5.0.0.3190` and `"migrationVersion":241`; then the same number of series as
before the upgrade, and not 0 unless your library is empty. `/ping` alone is not proof of a healthy database: it stayed green
with the database emptied underneath a running container.

Then ask from this machine, on the port. Expect `200` with `EXTERNAL=no`. With `EXTERNAL=yes` expect `000`: nothing may answer.

```sh
curl -s -m 5 -o /dev/null -w '%{http_code}\n' "http://127.0.0.1:${PORT}$(url_base "${V5}")/ping"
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
```

Expect one line naming `sonarr` and its password. No line means no user was created.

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
```

With a URL Base, put it before `/initialize.json`. Expect `302` with Forms (sent to the login page). With External it is `200`, which means this caller was just given the API key.

## Known bugs in v5.0.0.3190

**Release profiles written through the v3 API stop working**
([Sonarr issue 9418](https://github.com/Sonarr/Sonarr/issues/9418)). A v3 write of a profile for "any indexer", even an
unchanged read and save, stores indexer `0`, and the profile then matches nothing. The upgrade itself is not affected. Find
broken profiles (`"indexerIds":[0]`):

```sh
sonarr_api "${V5}" /api/v5/releaseprofile; echo
```

Repair one, giving its `id`. This clears its indexer restriction, so use it only on a profile showing `[0]`. Expect `202`:

```sh
ID=1
sonarr_api "${V5}" "/api/v5/releaseprofile/${ID}" > profile.raw &&
  tr -d '\n' < profile.raw | sed 's/"indexerIds": *\[[^]]*\]/"indexerIds": []/' > profile.json &&
  sonarr_api "${V5}" "/api/v5/releaseprofile/${ID}" -X PUT -H 'Content-Type: application/json' \
    --data-binary @/backup/profile.json -o /dev/null -w '%{http_code}\n'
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

Paste the three blocks under [Set these first](#set-these-first) again if this is a new terminal, set `EXTERNAL`, and go to the
directory that holds the backups.

### A. Put the cold copy back (preferred)

This **empties `/config`** and unpacks the archive into it. It does so only after all of these pass: `CONFIG` is your v4
container's volume, the archive and checksum are in this directory, nothing but v5 is running on the volume (it stops v5), the
checksum matches, and the archive reads to the end and holds `sonarr.db` and `config.xml`.

```sh
restore_config() {
  local a=sonarr-v4-config.tar.gz
  check_config || return 1
  [ -f "${a}" ] && [ -f "${a}.sha256" ] ||
    { echo "REFUSED: ${a} and ${a}.sha256 are not in this directory. /config was not changed."; return 1; }
  docker stop -t 60 "${V5}" >/dev/null 2>&1
  [ -z "$(docker ps -q --filter "volume=${CONFIG}")" ] ||
    { echo "REFUSED: a container is still running on ${CONFIG} (already restored?). /config was not changed."; return 1; }
  docker run --rm --network none --user 0:0 -v "${CONFIG}:/config" -v "${PWD}:/backup:ro" --entrypoint sh "${TOOL}" -c '
    cd /backup &&
    sha256sum -c sonarr-v4-config.tar.gz.sha256 &&
    l="$(tar -tzf sonarr-v4-config.tar.gz)" &&
    echo "$l" | grep -qx ./sonarr.db && echo "$l" | grep -qx ./config.xml ||
      { echo "REFUSED: the archive failed its checks. /config was not changed."; exit 1; }
    find /config -mindepth 1 -delete && tar -C /config -xzf sonarr-v4-config.tar.gz && echo RESTORED ||
      { echo "FAILED while restoring: /config is incomplete. Fix the cause and run restore_config again."; exit 1; }'
}
```

**If you do not see `RESTORED`, run `restore_config` again before starting anything.** An interrupted restore (for example
Ctrl-C) can leave `/config` empty without a message, and v4 would then start a new, empty library. If it says a container is
still running, wait for the interrupted one to stop (`docker ps`).

Then start v4 again, **only if the restore succeeded**. Which line depends on what your old container publishes, because
**`docker start` brings it back with the same ports**:

```sh
docker inspect -f '{{json .HostConfig.PortBindings}}' "${OLD}"
```

If you are not an `External` user, or this printed `{}` (no port):

```sh
restore_config && docker start "${OLD}" && sleep 20 && sonarr_versions "${OLD}" && series_count "${OLD}"
```

**`External` users whose old container publishes a port: do not `docker start` it.** Start the same v4 version on the restored
volume with no port instead, giving it any other mounts and settings your old container had:

```sh
restore_config &&
  start_sonarr --name sonarr-v4-noport -e PUID=99 -e PGID=100 -e TZ=Etc/UTC -v "${CONFIG}:/config" -v "${TV}:/tv" "${TOOL}" &&
  sleep 20 && sonarr_versions sonarr-v4-noport && series_count sonarr-v4-noport
```

Expect `RESTORED`, then **`"migrationVersion":217`** (241 means v4 is still on the upgraded database) and the number of series
you had at the time of the backup. Then set your old restart policy again with `docker update --restart=...`.

### B. A fresh v4 and the backup zip

For when the cold copy is gone. You lose artwork, logs and older backups as well: the zip holds the database and `config.xml`.
`F` is the zip name that [Back up](#back-up) printed; in a new terminal set it again, as in `F=sonarr_backup_....zip`. This
stops v5 and your old v4 (they would hold the port or name), leaves your old volume alone and restores into a new one,
`sonarr-config-new`. The zip brings your old sign-in back, so
`EXTERNAL` must be set correctly.

```sh
restore_zip() {
  [ "${BASH_VERSINFO:-9}" -ge 4 ] ||
    { echo "REFUSED: bash older than 4 can damage pasted functions. Type zsh and begin again. Nothing was changed."; return 1; }
  [ -f "${F}" ] || { echo "REFUSED: no backup zip '${F}' in this directory. Nothing was changed."; return 1; }
  docker volume inspect sonarr-config-new >/dev/null 2>&1 &&
    { echo "REFUSED: the volume sonarr-config-new already exists. Nothing was changed."; return 1; }
  docker stop -t 60 "${V5}" "${OLD}" sonarr-v4-noport >/dev/null 2>&1
  start_sonarr --name sonarr-restore -e PUID=99 -e PGID=100 -e TZ=Etc/UTC -v sonarr-config-new:/config -v "${TV}:/tv" \
    "${TOOL}" &&
  sleep 20 &&
  sonarr_api sonarr-restore /api/v3/system/backup/restore/upload -F "file=@/backup/${F}" && echo &&
  docker restart -t 60 sonarr-restore && sleep 20 &&
  sonarr_versions sonarr-restore && series_count sonarr-restore ||
    { echo "FAILED. To try again, first: docker rm -f sonarr-restore; docker volume rm sonarr-config-new"; return 1; }
}
restore_zip
```

Expect JSON with `"restartRequired": true`, then `"migrationVersion":217` and the number of series at the time of the backup.
Your old API key and login come back. The restore button in the web UI was not tested.

## Limits

Tested: Docker named volumes only, arm64, SQLite, a synthetic library (6 series, 165 episodes, 18 generated files), Docker Desktop. The rewritten backup, upgrade
and rollback commands were pasted into zsh on macOS and into bash 5 with 1 series; the 6-series library was used with an earlier
version of them.

**Not tested:**

- **Upgrade and rollback on amd64.** The image is smoke-tested on native amd64 (CI run 51054223920, a throwaway branch), but the
  upgrade and rollback were run on arm64 only. Under QEMU emulation the amd64 image does not start.
- **A bind-mounted `/config`** (a host folder, for example an Unraid appdata path): only named volumes were tested. Untested
  advice: the folder and everything in it must be owned by user 99, group 100, before v5 starts.
  The commands above do not work with a host folder: `check_config` refuses anything but a named volume.
- A Sonarr port inside the container other than 8989, or an SSL-only setup: the helpers call plain HTTP on 8989.
- PostgreSQL, large libraries and how long their migration takes.
- Real indexers, download clients, notifications, grabs and imports of new downloads.
- The web UI in a browser, a real reverse proxy, a successful OIDC sign-in, the client programs themselves.
