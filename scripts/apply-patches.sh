#!/bin/sh
# The only source deviation from upstream Sonarr (docs/known-defects.md KD-005). Run from the root of the source tree, by the
# Dockerfile build stage and by scripts/gen-nuget-lock.sh, so the committed lockfiles always describe the patched tree.
# Each edit asserts its own before and after state, so an upstream change makes the build fail instead of skipping silently.
set -eu
f=src/NzbDrone.Core/Sonarr.Core.csproj
grep -q 'Include="SixLabors.ImageSharp" Version="3.1.12"' "${f}"
sed -i 's|\(Include="SixLabors.ImageSharp" Version="\)3.1.12"|\13.2.0"|' "${f}"
grep -q 'Include="SixLabors.ImageSharp" Version="3.2.0"' "${f}"
if grep -q 'Version="3.1.12"' "${f}"; then echo "ImageSharp 3.1.12 still referenced" >&2; exit 1; fi
# Linux-only RID list. Upstream lists nine RIDs (windows, macOS, musl, arm32); the lockfiles and the one shared restore cover only the
# two architectures this image ships, and `dotnet restore -p:RuntimeIdentifiers=a;b` cannot be passed reliably on the command line.
grep -q '<RuntimeIdentifiers>win-x64;win-x86;osx-x64;osx-arm64;linux-x64;linux-musl-x64;linux-arm;linux-arm64;linux-musl-arm64</RuntimeIdentifiers>' src/Directory.Build.props
sed -i 's|<RuntimeIdentifiers>win-x64;[^<]*</RuntimeIdentifiers>|<RuntimeIdentifiers>linux-x64;linux-arm64</RuntimeIdentifiers>|' src/Directory.Build.props
grep -q '<RuntimeIdentifiers>linux-x64;linux-arm64</RuntimeIdentifiers>' src/Directory.Build.props
