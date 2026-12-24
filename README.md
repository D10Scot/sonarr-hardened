# sonarr-hardened

- **Mode:** S (source build)
- **SLSA claim:** Designed for L3, not observed: no image has been published and verified yet.
- **Central pipeline:** v0.3.0. Five HIGH or CRITICAL findings in upstream's `yarn.lock` (cross-spawn three times, vite, probe-image-size) are development dependencies: the scan now reports them and does not block. They are **not fixed and not excepted** (known-defects KD-016). Pull request 1's own scan and smoke jobs passed on native amd64 and arm64 in run 51318364342 (at 4667f0a).
- **Smoke test:** passed on native amd64 and arm64 in CI run 51318364342 (pull request 1 at 4667f0a).
- **Vulnerability exceptions:** seven, approved by the repository owner and expiring 2027-03-22 (four ImageSharp, KD-004; two react-router and one ws, KD-016).
- **Image:** `ghcr.io/d10scot/sonarr`
- **Version line: v5 pre-releases, accepted by the owner.** This builds Sonarr **v5 (.NET 10), which upstream publishes only as
  pre-releases** (`v5-nightly` channel; the pinned v5.0.0.3190 is a pre-release). The owner accepted v5 pre-releases starting at
  v5.0.0.3190, and a person reviews every v5 update. Stable v4 targets end-of-life .NET 6 and cannot be built on Docker Hardened
  Images bases. See [docs/known-defects.md](docs/known-defects.md) KD-001 and UD-002.

Hardened, rebuilt-from-source packaging of [Sonarr/Sonarr](https://github.com/Sonarr/Sonarr), built by the central pipeline in
[D10Scot/hardened-images](https://github.com/D10Scot/hardened-images). Framework-dependent .NET 10 build on the Docker Hardened
Images ASP.NET Core runtime (Debian 13, no shell, no package manager), running as `99:100` on a read-only root filesystem with
all capabilities dropped.

## Run

```bash
docker run -d --name sonarr \
  --read-only \
  -v sonarr-config:/config \
  -v /path/to/tv:/tv \
  -v /path/to/downloads:/downloads \
  --tmpfs /tmp:size=256m,mode=1777 \
  --cap-drop ALL \
  --security-opt no-new-privileges=true \
  --user 99:100 \
  -p 127.0.0.1:8989:8989 \
  ghcr.io/d10scot/sonarr:latest
```

Compose equivalent, for a container you reach directly (not behind a sign-in proxy):

```yaml
services:
  sonarr:
    image: ghcr.io/d10scot/sonarr:latest   # pin by digest
    read_only: true
    user: "99:100"
    cap_drop: [ALL]
    security_opt: ["no-new-privileges=true"]
    tmpfs:
      - /tmp:size=256m,mode=1777
    volumes:
      - sonarr-config:/config
      - /path/to/tv:/tv
      - /path/to/downloads:/downloads
    ports: ["127.0.0.1:8989:8989"]
volumes:
  sonarr-config:
```

Verify before running: [docs/VERIFY.md](docs/VERIFY.md). No image is published yet.

**Coming from Sonarr v4?** Read [docs/UPGRADE-v4-to-v5.md](docs/UPGRADE-v4-to-v5.md) first: the database change is one-way,
and None and Basic logins change.

**Behind a proxy that does your sign-in (`External`)?** Publish no port: anyone who reaches Sonarr without the proxy gets the
API key. Do not use the examples above. Use this one, and read [Forward-auth](docs/UPGRADE-v4-to-v5.md#forward-auth):

```yaml
services:
  sonarr:
    image: ghcr.io/d10scot/sonarr:latest   # pin by digest
    read_only: true
    user: "99:100"
    cap_drop: [ALL]
    security_opt: ["no-new-privileges=true"]
    tmpfs:
      - /tmp:size=256m,mode=1777
    environment:
      SONARR__AUTH__METHOD: Forms   # External only as Forward-auth describes
      SONARR__SERVER__ALLOWEDHOSTS: "sonarr.example.org,sonarr"   # your public name, and the name API clients use
    volumes:
      - sonarr-config:/config
      - /path/to/tv:/tv
      - /path/to/downloads:/downloads
    networks: [sonarr-proxy]   # your proxy joins this network; no "ports:" on purpose
volumes:
  sonarr-config:
networks:
  sonarr-proxy:
    name: sonarr-proxy
```

## How patches arrive

**No update pull request has been opened here yet.** Central Renovate writes, but it takes this repository only once
`hardening.yaml` is on `main` (known-defects KD-017). The shared preset then proposes base digest, upstream version and Action
updates. Digest bumps of the `dhi.io` base images (no release-age wait) and of the `docker/dockerfile` build frontend (`Dockerfile`
line 1, a 7-day wait) may automerge once the required checks are green, with no person involved, and each publishes from
`main`. The Monday rebuild also publishes, with no merge at all. **Upstream version bumps never automerge here**: v5 is a pre-release line, a person reviews every v5 update, and every bump needs the NuGet lockfiles regenerated with `scripts/gen-nuget-lock.sh` (KD-007). The weekly rebuild and rescan
run from `main` once this is merged.

**Bumping the central version:** central's render rewrites `renovate.json` and drops the rule that stops Sonarr updates from
automerging. The central checker does not notice. After every central bump, check that the `matchDepTypes: ["app"]` rule with
`automerge: false` is still there, and restore it if not.

## Differences from other Sonarr images

- Built from source at a pinned commit with locked NuGet (`locks/`) and yarn inputs; upstream's prebuilt tarball is not used.
- Framework-dependent on the DHI ASP.NET Core runtime, not self-contained; Debian 13 (glibc), no shell, no s6, no root init.
- Runs as `99:100`, read-only root, `/config` volume and a `/tmp` tmpfs. No `PUID`/`PGID`, no `UMASK`.
- The built-in updater is disabled (`package_info` sets `UpdateMethod=docker`); update by pulling a new image.
- The RID list is narrowed to linux-x64/arm64 at build time (KD-005). Vulnerable dependencies pinned by upstream are **not** patched here (KD-004, KD-016).
- No `HEALTHCHECK` and no shell for Custom Script connections (KD-010).

## Licence and source offer

The packaging in this repository (Dockerfile, scripts, workflows, docs) is distributed under the GNU GPL v3 ([LICENSE](LICENSE)),
the same licence as upstream Sonarr, because the built image is a combined work of GPL-3.0 code.

- **GPL-3.0 (Sonarr).** The corresponding source of every image is upstream Sonarr at the commit in the image label
  `org.opencontainers.image.revision` (also `/usr/share/doc/sonarr/SOURCE`), plus this repository at the commit in the image tag
  `<version>-<shortsha>`, which holds the only modifications (`scripts/apply-patches.sh`), the build recipe and the NuGet
  lockfiles. Upstream's `LICENSE.md` and `COPYRIGHT.md` are shipped in `/usr/share/doc/sonarr/`.
- **LGPL-3.0-or-later (ffprobe).** The bundled `ffprobe` is a prebuilt LGPL build of FFmpeg with libdav1d (BSD-2-Clause); the
  licence text and a source pointer are in `/usr/share/doc/sonarr/notices/`. You may replace the binary with your own build.
- **Third-party notices.** Every NuGet package's licence, NOTICE and nuspec files and the frontend's npm licence files are under
  `/usr/share/doc/sonarr/third-party/`, with `yarn.lock` and the NuGet lockfiles beside them.
- **SixLabors.ImageSharp 3.1.12** is under the Six Labors Split License 1.0, not a plain open-source licence: which licence applies depends on how it is consumed. Its text is shipped with the other NuGet notices.
