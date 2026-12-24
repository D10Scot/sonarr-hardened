# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# Sonarr/Sonarr also carries Radarr's v5.x tags (Radarr builds are 7952 and up, Sonarr's are below 7000): the build group stops at 6999 (docs/known-defects.md KD-008).
# renovate: datasource=github-tags depName=Sonarr/Sonarr versioning=regex:^v(?<major>5)\.(?<minor>\d+)\.(?<patch>\d+)\.(?<build>\d{1,3}|[1-6]\d{3})$
ARG APP_VERSION=v5.0.0.3190
ARG APP_COMMIT=f8e9c8e6c363f4d8a225332f772afcff858f1109

# Stage 1 (DHI node -dev, which also ships git and yarn 1.22.22): fetch the pinned upstream source, fail unless the tag still
# resolves to APP_COMMIT, then build the frontend from yarn.lock in frozen mode. Dependency install scripts are skipped.
FROM dhi.io/node:24.22.3-debian13-dev@sha256:75d0a7b74a0b0a1c1d4ade58f26405c79120b3e2477f4f3c9e49e7ce830246ef AS source
ARG APP_VERSION
ARG APP_COMMIT
WORKDIR /src
RUN set -eux \
 && git clone --depth 1 --branch "${APP_VERSION}" https://github.com/Sonarr/Sonarr.git . \
 && { test "$(git rev-parse HEAD)" = "${APP_COMMIT}" || { echo "tag ${APP_VERSION} no longer resolves to APP_COMMIT ${APP_COMMIT}" >&2; exit 1; }; } \
 && want="$(node -p "require('./package.json').packageManager.split('@')[1].split('+')[0]")" \
 && { test "$(yarn --version)" = "${want}" || { echo "yarn $(yarn --version) differs from upstream packageManager ${want}" >&2; exit 1; }; }
RUN set -eux \
 && yarn install --frozen-lockfile --ignore-scripts --non-interactive \
 && yarn build \
 && test -f _output/UI/index.html \
 && mkdir -p /out/licenses-npm \
 && find node_modules -maxdepth 5 -type f \( -iname 'LICEN[CS]E*' -o -iname 'NOTICE*' -o -iname 'COPYING*' \) > /tmp/lics \
 && test -s /tmp/lics \
 && while read -r f; do cp --parents "${f}" /out/licenses-npm/; done < /tmp/lics

# Stage 2 (DHI .NET SDK, the exact version in upstream's global.json): restore from the committed lockfiles in locked mode,
# publish framework-dependent for the target architecture. No git or shell tooling beyond sh is needed here.
FROM dhi.io/dotnet:10.0.405-sdk-debian13@sha256:8ee47d2ec41772ac47a5c4d768ce4a69ce78baef0f0bd432f83a15c96f2defb0 AS sdk
ARG APP_VERSION
ARG APP_COMMIT
ARG TARGETARCH
ENV NUGET_PACKAGES=/nuget DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
WORKDIR /src
COPY --from=source /src /src
COPY scripts/apply-patches.sh scripts/restore.sh /scripts/
COPY locks/src/ /src/src/
# The SDK must be in the feature band upstream pins (global.json) and at or above its patch level.
RUN set -eux \
 && want="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' global.json)" \
 && have="$(dotnet --version)" \
 && { test "${want%??}" = "${have%??}" || { echo "SDK ${have} is not in the feature band of global.json ${want}" >&2; exit 1; }; } \
 && printf '%s\n%s\n' "${want}" "${have}" > /tmp/sdk-versions \
 && { sort -V -C /tmp/sdk-versions || { echo "SDK ${have} is older than global.json ${want}" >&2; exit 1; }; } \
 && sh /scripts/apply-patches.sh \
 && sh /scripts/restore.sh locked
RUN set -eux \
 && case "${TARGETARCH}" in amd64) rid=linux-x64 ;; arm64) rid=linux-arm64 ;; *) echo "unsupported arch ${TARGETARCH}" >&2; exit 1 ;; esac \
 && ver="${APP_VERSION#v}" \
 && for proj in src/NzbDrone.Console/Sonarr.Console.csproj src/NzbDrone.Mono/Sonarr.Mono.csproj; do \
      dotnet publish "${proj}" -c Release -f net10.0 -r "${rid}" --self-contained false --no-restore \
        -p:SolutionDir=/src/src/ -p:AssemblyVersion="${ver}" -p:AssemblyConfiguration=develop -p:NuGetAudit=false -o /out/app/bin; \
    done \
 && cp -R _output/UI /out/app/bin/UI \
 && find /out/app/bin -name '*.pdb' -type f -delete \
 && find /out/app -type d -exec chmod 0755 {} + \
 && find /out/app -type f -exec chmod 0644 {} + \
 && chmod 0755 /out/app/bin/ffprobe \
 && for f in Sonarr.dll Sonarr.runtimeconfig.json Sonarr.Mono.dll Openur.Mono.Unix.dll libMono.Unix.so libe_sqlite3.so ffprobe UI/index.html; do \
      test -f "/out/app/bin/${f}" || { echo "missing ${f} in the publish output" >&2; exit 1; }; \
    done \
 && { test "$(stat -c %a /out/app/bin/ffprobe)" = 755 || { echo "ffprobe is not mode 755" >&2; exit 1; }; } \
 && for f in Sonarr.Update Sonarr.Windows.dll ServiceInstall.exe; do \
      test ! -e "/out/app/bin/${f}" || { echo "unexpected ${f} in the publish output" >&2; exit 1; }; \
    done \
 && printf 'UpdateMethod=docker\nBranch=develop\nPackageVersion=%s\nPackageAuthor=D10Scot/sonarr-hardened\n' "${ver}" > /out/app/package_info \
 && printf 'Sonarr %s, commit %s\nUpstream source: https://github.com/Sonarr/Sonarr/tree/%s\nBuild recipe, patches and lockfiles: https://github.com/D10Scot/sonarr-hardened\n' \
      "${APP_VERSION}" "${APP_COMMIT}" "${APP_COMMIT}" > /out/SOURCE \
 && mkdir -p /out/licenses-nuget /out/config
# NuGet licence files, copied with paths relative to the package root so the notices' paths resolve.
WORKDIR /nuget
RUN set -eux \
 && find . -maxdepth 4 -type f \( -iname 'LICEN[CS]E*' -o -iname 'NOTICE*' -o -iname 'COPYING*' -o -iname 'THIRD-PARTY*' -o -iname '*.nuspec' \) -printf '%P\n' > /tmp/lics \
 && test -s /tmp/lics \
 && while read -r f; do cp --parents "${f}" /out/licenses-nuget/; done < /tmp/lics \
 && { set -- /out/licenses-nuget/openur.ffprobestatic/*/openur.ffprobestatic.nuspec; test -f "$1" || { echo "ffprobe nuspec is not where notices/ffprobe-NOTICE.txt says" >&2; exit 1; }; }

# Runtime: DHI ASP.NET Core 10 on Debian 13 (glibc, ICU, no shell, no package manager). The framework is patched by base digest bumps.
FROM dhi.io/aspnetcore:10.0.16-debian13@sha256:f013e6c84f7ce6bea09b09dd0fa4b56a2b9ecaa8b73ca04cebf1330a9be104fc
ARG APP_VERSION
ARG APP_COMMIT
LABEL org.opencontainers.image.source="https://github.com/D10Scot/sonarr-hardened" \
      org.opencontainers.image.title="sonarr" \
      org.opencontainers.image.licenses="GPL-3.0-only AND LGPL-3.0-or-later" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${APP_COMMIT}"
COPY --from=sdk /out/app/ /app/sonarr/
COPY --from=sdk --chown=99:100 /out/config/ /config/
COPY --from=sdk /out/SOURCE /usr/share/doc/sonarr/SOURCE
COPY --from=source /src/LICENSE.md /usr/share/doc/sonarr/LICENSE.md
COPY --from=source /src/COPYRIGHT.md /usr/share/doc/sonarr/COPYRIGHT.md
COPY --from=source /src/yarn.lock /usr/share/doc/sonarr/yarn.lock
COPY notices/ /usr/share/doc/sonarr/notices/
COPY locks/src/ /usr/share/doc/sonarr/nuget-locks/
COPY --from=source /out/licenses-npm/ /usr/share/doc/sonarr/third-party/npm/
COPY --from=sdk /out/licenses-nuget/ /usr/share/doc/sonarr/third-party/nuget/
USER 99:100
WORKDIR /config
ENV HOME=/tmp TZ=UTC DOTNET_EnableDiagnostics=0 DOTNET_gcServer=0 ASPNETCORE_HTTP_PORTS=
EXPOSE 8989
VOLUME ["/config"]
ENTRYPOINT ["dotnet", "/app/sonarr/bin/Sonarr.dll", "-nobrowser", "-data=/config"]
