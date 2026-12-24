#!/bin/sh
# The only source deviation from upstream Sonarr (docs/known-defects.md KD-005). Run from the root of the source tree, by the
# Dockerfile build stage and by scripts/gen-nuget-lock.sh, so the committed lockfiles always describe the patched tree.
# The edit asserts its own before and after state, so an upstream change makes the build fail instead of skipping silently.
set -eu
# Linux-only RID list. Upstream lists nine RIDs (windows, macOS, musl, arm32); the lockfiles and the one shared restore cover only the
# two architectures this image ships, and `dotnet restore -p:RuntimeIdentifiers=a;b` cannot be passed reliably on the command line.
grep -q '<RuntimeIdentifiers>win-x64;win-x86;osx-x64;osx-arm64;linux-x64;linux-musl-x64;linux-arm;linux-arm64;linux-musl-arm64</RuntimeIdentifiers>' src/Directory.Build.props \
  || { echo 'apply-patches: upstream RuntimeIdentifiers changed, review KD-005' >&2; exit 1; }
sed -i 's|<RuntimeIdentifiers>win-x64;[^<]*</RuntimeIdentifiers>|<RuntimeIdentifiers>linux-x64;linux-arm64</RuntimeIdentifiers>|' src/Directory.Build.props
grep -q '<RuntimeIdentifiers>linux-x64;linux-arm64</RuntimeIdentifiers>' src/Directory.Build.props \
  || { echo 'apply-patches: RuntimeIdentifiers edit did not apply' >&2; exit 1; }
