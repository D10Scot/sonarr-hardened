#!/usr/bin/env bash
# Extra probes, run by the central smoke job against the already-running hardened container (no secrets, runner side).
# /ping only proves the host, database and migrations came up. These prove the pieces it does not exercise.
# Needs bash, curl, docker, tar, python3 and openssl. Never prints the API key or a password.
set -euo pipefail
port="${PORTS%%,*}"
base="http://127.0.0.1:${port}"
fail() { echo "smoke: $*" >&2; exit 1; }
status() { curl -s --max-time 10 -o /dev/null -w '%{http_code}' "$@" || true; }

# /ping answers 200 "OK" when its database query succeeds (upstream caches the result for a few seconds).
ping="$(curl -fsS --max-time 10 "${base}/ping")" || fail "/ping did not answer 200"
grep -q '"OK"' <<<"${ping}" || fail "/ping did not report OK"

# Login is required: the UI redirects to /login, and neither /initialize.json (which carries the API key) nor the API
# answers without it.
got="$(curl -s --max-time 10 -o /dev/null -w '%{http_code} %{redirect_url}' "${base}/")" || fail "/ did not answer"
[[ "${got}" == "302 ${base}/login"* ]] || fail "login not required: unauthenticated / answered '${got}', not a redirect to /login"
page="$(curl -fsS --max-time 10 "${base}/login" || true)"
grep -qi '<html' <<<"${page}" || fail "the login page did not serve HTML (frontend build missing?)"

# The key is read from the config volume (the image has no shell).
key="$(docker cp "${CONTAINER}:/config/config.xml" - | tar -xOf - | sed -n 's:.*<ApiKey>\([0-9a-f]*\)</ApiKey>.*:\1:p')" || fail "could not copy /config/config.xml out of the container"
[ -n "${key}" ] || fail "no ApiKey in /config/config.xml"

init="$(curl -s --max-time 10 -w '\n%{http_code}' "${base}/initialize.json")" || fail "/initialize.json did not answer"
case "${init}" in *"${key}"*) fail "/initialize.json handed out the API key without a login" ;; esac
case "${init##*$'\n'}" in 302 | 401) ;; *) fail "/initialize.json answered ${init##*$'\n'} without a login, not 302 or 401" ;; esac
got="$(status "${base}/api/v3/system/status")"
[ "${got}" = 401 ] || fail "API without a key answered ${got}, not 401"
# The header goes in on stdin so the key is not in any process's arguments.
got="$(printf 'X-Api-Key: %s\n' "${key}" | status -H @- "${base}/api/v3/system/status")"
[ "${got}" = 200 ] || fail "API with the configured key answered ${got}, not 200"

# The prebuilt ffprobe, a native binary, starts under --read-only --cap-drop ALL as 99:100.
v="$(docker exec "${CONTAINER}" /app/sonarr/bin/ffprobe -version)" || fail "ffprobe did not start as the app user"
[[ "${v}" == "ffprobe version"* ]] || fail "ffprobe did not start as the app user"
# It is the LGPL build the notices describe (no --enable-gpl).
grep -q -- "--enable-libdav1d" <<<"${v}" || fail "ffprobe lacks libdav1d, not the build the notices describe"
if grep -q -e "--enable-gpl" -e "--enable-nonfree" <<<"${v}"; then fail "ffprobe is not the LGPL build"; fi

# Signed-in UI bundle and artwork resizing (tests/ui_artwork.py).
API_KEY="${key}" BASE="${base}" CONTAINER="${CONTAINER}" python3 -I "$(dirname "$0")/ui_artwork.py"
