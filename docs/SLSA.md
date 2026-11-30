# SLSA statement

- **Mode:** S (source build). Upstream [Sonarr/Sonarr](https://github.com/Sonarr/Sonarr) is public GPL-3.0 source. DHI has no
  Sonarr image (Mode W impossible). Mode R (repackaging upstream's release tarballs) is strictly weaker: the tarballs are
  unsigned, carry no GitHub attestation and are self-contained (they bundle their own .NET runtime, which only an upstream
  release can patch), and linuxserver's image downloads them over plain HTTP with no hash check.
- **SLSA claim:** Designed for L3, not observed: no image has been published and verified yet.
  Publishing runs only from `main`, so nothing is observable until the first pull request merges (and the central pipeline PR it depends on is merged).
- **Version line (not chosen by the user yet):** this repository packages **Sonarr v5 (`develop`, .NET 10)**, which upstream
  currently releases only as the `v5-nightly` channel (every v5 GitHub release is a prerelease). Sonarr v4 (`main`, stable) targets
  .NET 6, which is end of life and which DHI does not ship, so v4 cannot be built on DHI bases as published. See
  [known-defects.md](known-defects.md) UD-002 and KD-001.
- **Upstream assurance (observed 2026-11-30, `_notes/sonarr-research.md`):** the v5 release commits are unsigned; tags are
  lightweight; there is no SLSA provenance, no cosign signature and no SBOM upstream. Source integrity is therefore "pinned
  commit" (`APP_COMMIT`; the build fails if tag `APP_VERSION` stops resolving to it). Upstream makes no SLSA claim.
- **DHI bases:** `dhi.io/node:24.22.3-debian13-dev`, `dhi.io/dotnet:10.0.404-sdk-debian13` and `dhi.io/aspnetcore:10.0.15-debian13`
  are checked on every build against their SLSA Build L3 provenance and VSA (`verify-bases` job summary).
- **Build inputs beyond the pinned commit:**
  - NuGet: upstream has no lockfiles. `locks/` holds generated `packages.lock.json` files (contentHash per package) for every
    project in the build, restored from nuget.org only and consumed with `dotnet restore --locked-mode`.
  - Frontend: `yarn.lock` (frozen install, install scripts skipped), yarn 1.22.22 from the DHI node image.
  - Prebuilt native binaries inside NuGet packages are trusted at the lockfile contentHash: `ffprobe`
    (`Openur.FFprobeStatic`), SQLite (`SourceGear.sqlite3`) and `Openur.Mono.Unix`. See known-defects.md KD-003.
- **Deviations from upstream source:** one build-time edit (RID list), asserted by `scripts/apply-patches.sh` (KD-005). The ImageSharp advisories are not patched (KD-004).
- **Deviations from STANDARD.md:** none recorded as exceptions; open gaps are KD entries.

Signing and attestation happen only inside `D10Scot/hardened-images/.github/workflows/publish-image.yml`, on GitHub-hosted
runners, keyless via GitHub OIDC. This repository can influence the build only through the declared inputs of that workflow.
