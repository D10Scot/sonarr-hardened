#!/bin/bash
# Regenerates locks/ (the committed NuGet lockfiles) for the Sonarr version pinned in the Dockerfile. Needs docker, git, jq.
# Restore only, no compile. Uses the same pinned DHI SDK image as the Dockerfile. Run after every APP_VERSION bump, commit locks/.
# DHI pulls need a login first: DOCKER_CONFIG=$(mktemp -d) docker login dhi.io
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
ver="$(sed -n 's/^ARG APP_VERSION=//p' "${here}/Dockerfile")"
commit="$(sed -n 's/^ARG APP_COMMIT=//p' "${here}/Dockerfile")"
sdk="$(sed -n 's/^FROM \(dhi.io\/dotnet:[^ ]*\) AS sdk$/\1/p' "${here}/Dockerfile")"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
git clone -q --depth 1 --branch "${ver}" https://github.com/Sonarr/Sonarr.git "${work}/src"
test "$(git -C "${work}/src" rev-parse HEAD)" = "${commit}"
docker run --rm -v "${work}/src:/src" -v "${here}/scripts:/scripts:ro" -w /src --entrypoint sh "${sdk}" \
  -c 'sh /scripts/apply-patches.sh && sh /scripts/restore.sh lock'
rm -rf "${here}/locks"
( cd "${work}/src" && find src -name packages.lock.json ) | while read -r f; do
  mkdir -p "${here}/locks/$(dirname "${f}")" && cp "${work}/src/${f}" "${here}/locks/${f}"
done
find "${here}/locks" -name packages.lock.json | sort
