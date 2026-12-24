# SLSA statement

- **Mode:** S (source build). Upstream [Sonarr/Sonarr](https://github.com/Sonarr/Sonarr) is public GPL-3.0 source. DHI has no
  Sonarr image (Mode W impossible). Mode R (repackaging upstream's release tarballs) is strictly weaker: the tarballs are
  unsigned, carry no GitHub attestation and are self-contained (they bundle their own .NET runtime, which only an upstream
  release can patch), and linuxserver's image downloads them over plain HTTP with no hash check.
- **SLSA claim:** Designed for L3, not observed: no image has been published and verified yet.
  Publishing runs only from `main`, and only after the scan and smoke jobs pass. The callers pin central v0.3.0; pull request
  1's own scan and smoke jobs passed with it on native amd64 and arm64 in run 51318364342 (at 4667f0a). Nothing has been published.
- **Version line (accepted by the owner):** this repository packages **Sonarr v5 (.NET 10)**, which upstream publishes
  only as pre-releases (`v5-nightly`). The owner accepted these starting at v5.0.0.3190, and a person reviews every v5 update. Sonarr v4 (stable) targets .NET 6, which is end of life and which DHI does not ship.
  See [known-defects.md](known-defects.md) UD-002 and KD-001.
- **Upstream assurance (observed 2026-11-30):** the v5 release commits are unsigned; tags are
  lightweight; there is no SLSA provenance, no cosign signature and no SBOM upstream. Source integrity is therefore "pinned
  commit" (`APP_COMMIT`; the build fails if tag `APP_VERSION` stops resolving to it). Upstream makes no SLSA claim.
- **DHI bases:** `dhi.io/node:24.22.3-debian13-dev`, `dhi.io/dotnet:10.0.405-sdk-debian13` and `dhi.io/aspnetcore:10.0.16-debian13`
  are checked on every build against their SLSA Build L3 provenance and VSA (`verify-bases` job summary).
- **Build inputs beyond the pinned commit:**
  - NuGet: upstream has no lockfiles. `locks/` holds generated `packages.lock.json` files (contentHash per package) for every
    project in the build, restored from nuget.org only and consumed with `dotnet restore --locked-mode`.
  - Frontend: `yarn.lock` (frozen install, install scripts skipped), yarn 1.22.22 from the DHI node image.
  - Prebuilt native binaries inside NuGet packages are trusted at the lockfile contentHash: `ffprobe`
    (`Openur.FFprobeStatic`), SQLite (`SourceGear.sqlite3`) and `Openur.Mono.Unix`. See known-defects.md KD-003.
- **Deviations from upstream source:** one build-time edit (RID list), asserted by `scripts/apply-patches.sh` (KD-005). Vulnerable dependencies are not patched (KD-004, KD-016).
- **Deviations from STANDARD.md:** none recorded as exceptions; open gaps are KD entries. Seven vulnerability exceptions, approved by the repository owner and expiring 2027-03-22, are in `.trivyignore.yaml` and `.grype.yaml` (KD-004, KD-016).

Signing and attestation happen only inside `D10Scot/hardened-images/.github/workflows/publish-image.yml`, on GitHub-hosted
runners, keyless via GitHub OIDC. This repository can influence the build only through the declared inputs of that workflow.
