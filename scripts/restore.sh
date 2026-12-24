#!/bin/sh
# One restore invocation shared by lock generation (mode "lock") and the Dockerfile (mode "locked"), so the restore
# properties cannot drift between them. Run from the root of the patched Sonarr source tree (scripts/apply-patches.sh narrows
# the RuntimeIdentifiers list to linux-x64 and linux-arm64, so one restore covers both architectures).
# NuGetAudit is off because the central Trivy and Grype gate scans the image and TreatWarningsAsErrors would turn an audit
# warning into a build failure. Publish then uses --no-restore -r <rid>.
set -eu
mode="${1:?usage: restore.sh lock|locked}"
case "${mode}" in
  lock) flag="--use-lock-file" ;;
  locked) flag="--locked-mode" ;;
  *) echo "unknown mode ${mode}" >&2; exit 2 ;;
esac
for proj in src/NzbDrone.Console/Sonarr.Console.csproj src/NzbDrone.Mono/Sonarr.Mono.csproj; do
  dotnet restore "${proj}" "${flag}" -p:NuGetAudit=false
done
