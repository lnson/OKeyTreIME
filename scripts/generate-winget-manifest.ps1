# Copyright (C) 2026 lnson
# SPDX-License-Identifier: GPL-3.0-only
#
# Generates microsoft/winget-pkgs manifests under
# `winget\manifests\l\lnson\OKeyTre\<version>\` for a published Windows release.
#
# Usage:
#   .\scripts\generate-winget-manifest.ps1 [-Version 0.3.5] [-Sha256 <hex>]

[CmdletBinding()]
param(
    [string]$Version,
    [string]$Sha256
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir

if (-not $Version) {
    $res = Get-Content (Join-Path $RepoRoot "windows\resources\resource.h") -Raw
    if ($res -match 'OKT_VERSION_STRING\s+"([^"]+)"') {
        $Version = $Matches[1]
    } else {
        throw "Could not parse OKT_VERSION_STRING from windows\resources\resource.h"
    }
}

$zipPath = Join-Path $RepoRoot "build\OKeyTre-v$Version-windows-x64.zip"
if (-not $Sha256) {
    if (-not (Test-Path $zipPath)) {
        throw "Zip not found at $zipPath. Pass -Sha256 explicitly or run scripts\release-windows.ps1 first."
    }
    $Sha256 = (Get-FileHash -Algorithm SHA256 $zipPath).Hash.ToUpperInvariant()
} else {
    $Sha256 = $Sha256.ToUpperInvariant()
}

$outDir = Join-Path $RepoRoot "winget\manifests\l\lnson\OKeyTre\$Version"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$versionYaml = @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.version.1.6.0.schema.json

PackageIdentifier: lnson.OKeyTre
PackageVersion: $Version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: 1.6.0
"@

$installerYaml = @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.installer.1.6.0.schema.json

PackageIdentifier: lnson.OKeyTre
PackageVersion: $Version
InstallerLocale: en-US
Platform:
- Windows.Desktop
MinimumOSVersion: 10.0.19041.0
InstallerType: zip
NestedInstallerType: portable
NestedInstallerFiles:
- RelativeFilePath: OKeyTre.exe
  PortableCommandAlias: OKeyTre
Installers:
- Architecture: x64
  InstallerUrl: https://github.com/lnson/OKeyTreIME/releases/download/windows-v$Version/OKeyTre-v$Version-windows-x64.zip
  InstallerSha256: $Sha256
ManifestType: installer
ManifestVersion: 1.6.0
"@

$localeYaml = @"
# yaml-language-server: `$schema=https://aka.ms/winget-manifest.defaultLocale.1.6.0.schema.json

PackageIdentifier: lnson.OKeyTre
PackageVersion: $Version
PackageLocale: en-US
Publisher: lnson
PublisherUrl: https://github.com/lnson
PublisherSupportUrl: https://github.com/lnson/OKeyTreIME/issues
PrivacyUrl: https://lnson.github.io/OKeyTreIME/#privacy
Author: lnson
PackageName: ÔKêyTre
PackageUrl: https://lnson.github.io/OKeyTreIME/
License: GPL-3.0-only
LicenseUrl: https://github.com/lnson/OKeyTreIME/blob/main/LICENSE
Copyright: Copyright (C) 2026 lnson
ShortDescription: Fast, lightweight, open-source Vietnamese input method (IME) supporting Telex, VNI, and VIQR.
Description: >-
  ÔKêyTre (OKeyTre) is a fast, lightweight, open-source Vietnamese input method (IME)
  for Windows 10/11 supporting Telex, VNI, and VIQR with free-order diacritics,
  automatic restoration of non-Vietnamese words, smart cursor word editing,
  and instant dual-Shift raw restore.
Moniker: okeytre
Tags:
- vietnamese
- ime
- input-method
- telex
- vni
- viqr
- keyboard
ReleaseNotesUrl: https://github.com/lnson/OKeyTreIME/releases/tag/windows-v$Version
ManifestType: defaultLocale
ManifestVersion: 1.6.0
"@

[System.IO.File]::WriteAllText((Join-Path $outDir "lnson.OKeyTre.yaml"), $versionYaml, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $outDir "lnson.OKeyTre.installer.yaml"), $installerYaml, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $outDir "lnson.OKeyTre.locale.en-US.yaml"), $localeYaml, $utf8NoBom)

Write-Host "Generated Winget manifests in: $outDir"
Write-Host "Validate with: winget validate --manifest `"$outDir`""
