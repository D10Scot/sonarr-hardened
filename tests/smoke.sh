#!/bin/sh
# Extra probes, run by the central smoke job against the already-running hardened container (no secrets, runner side).
# /ping only proves the host, database and migrations came up. These prove the pieces it does not exercise.
set -eu
port="${PORTS%%,*}"
# The web UI is served (a missing frontend build leaves /ping green but the UI blank). `/` redirects (302) to /login, which
# serves the SPA shell (sampled locally from the CI archive, 2026-11-30).
curl -fsSL "http://127.0.0.1:${port}/" | grep -qi '<html' || { echo "smoke: the web UI at / did not serve HTML (frontend build missing?)" >&2; exit 1; }
# The prebuilt ffprobe, a native binary, starts under --read-only --cap-drop ALL as 99:100.
docker exec "${CONTAINER}" /app/sonarr/bin/ffprobe -version | head -n 1 | grep -q '^ffprobe version' || { echo "smoke: ffprobe did not start as the app user" >&2; exit 1; }
# It is the LGPL build the notices describe (no --enable-gpl).
v="$(docker exec "${CONTAINER}" /app/sonarr/bin/ffprobe -version)"
echo "${v}" | grep -q -- "--enable-libdav1d" || { echo "smoke: ffprobe lacks libdav1d, not the build the notices describe" >&2; exit 1; }
if echo "${v}" | grep -q -e "--enable-gpl" -e "--enable-nonfree"; then echo "ffprobe is not the LGPL build" >&2; exit 1; fi
# /ping reports the database readable (500 otherwise).
curl -fsS "http://127.0.0.1:${port}/ping" | grep -q '"OK"' || { echo "smoke: /ping did not report OK" >&2; exit 1; }
