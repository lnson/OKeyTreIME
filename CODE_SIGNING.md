# Code Signing Policy

Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

## Scope

This policy applies to official Windows binaries of **ÔKêyTre (OKeyTre)** distributed via GitHub Releases (`windows-v*` tags) and Winget (`lnson.OKeyTre`).

Microsoft Store packages (`.msix`) are signed separately by Microsoft during Partner Center ingestion.

## Team Roles

| Role | GitHub Account |
|---|---|
| Author / Committer | [@lnson](https://github.com/lnson) |
| Reviewer / Approver | [@lnson](https://github.com/lnson) |

## Build & Signing Process

1. All signed binaries are built exclusively from source in this public repository using the GitHub Actions workflow [`.github/workflows/release-windows.yml`](.github/workflows/release-windows.yml).
2. The workflow runs the full unit test suite, builds a statically linked Release binary (`OKeyTre.exe`), and submits the CI-built artifact directly to SignPath.io for signing.
3. Locally built binaries are never submitted to SignPath.io.

## Privacy Policy

ÔKêyTre processes all keystrokes locally and offline, does not log or transmit user input, and collects zero telemetry. See the full Privacy Policy at https://lnson.github.io/OKeyTreIME/#privacy.
