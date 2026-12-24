# Security Policy

## Reporting a vulnerability

Do not open a public issue. Use GitHub private vulnerability reporting:
<https://github.com/D10Scot/sonarr-hardened/security/advisories/new>

## Supported tags

| Tag | Meaning |
| --- | --- |
| `latest` | Newest build of the newest packaged upstream version. |
| `<version>` | Rolling for that upstream version, rebuilt weekly. |
| `<version>-<shortsha>` | One per commit of this repository; immutable. |

No image has been published yet. No update pull request has been opened here yet (known-defects KD-017).

Pin by digest. Tags are conveniences. The image is rebuilt weekly (Mondays 03:00 UTC) and rescanned
weekly (Mondays 05:00 UTC); a fixable HIGH or CRITICAL finding opens an issue labelled `cve`.

How to verify an image: see [docs/VERIFY.md](docs/VERIFY.md).
