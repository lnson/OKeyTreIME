# Copyright (C) 2026 lnson
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds a Microsoft Store MSIX package (`build\OKeyTre-v<version>-windows-x64.msix`)
# with `OKT_STORE_BUILD` enabled (disables GitHub self-updater and uses MSIX StartupTask).
#
# Usage:
#   .\scripts\package-msix.ps1 [-PackageName <PartnerCenterIdentityName>] [-Publisher <CN=...>] [-PublisherDisplayName <Name>] [-FlexBisonDir <path>] [-SkipTests] [-SignCertThumbprint <sha1>]

[CmdletBinding()]
param(
    [string]$PackageName = "38358sle.OKeyTre",
    [string]$Publisher = "CN=0EE25DE4-552F-47F1-84C1-F5A471D031AC",
    [string]$PublisherDisplayName = "lnson",
    [string]$FlexBisonDir,
    [string]$SignCertThumbprint,
    [switch]$SkipTests
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir
Set-Location $RepoRoot

# Refresh and deduplicate PATH so Bazel, Flex/Bison, and Windows SDK tools are found.
$rawEntries = @()
if ($FlexBisonDir) { $rawEntries += $FlexBisonDir }
if ($env:PATH) { $rawEntries += ($env:PATH -split ";") }
$rawEntries += ([Environment]::GetEnvironmentVariable("PATH", "Machine") -split ";")
$rawEntries += ([Environment]::GetEnvironmentVariable("PATH", "User") -split ";")
$wingetLinks = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"
if (Test-Path $wingetLinks) { $rawEntries += $wingetLinks }
$bazeliskPkg = Get-ChildItem (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages\Bazel.Bazelisk*") -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
if ($bazeliskPkg) { $rawEntries += $bazeliskPkg.FullName }
$seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$dedup = New-Object System.Collections.Generic.List[string]
foreach ($entry in $rawEntries) {
    $t = if ($null -ne $entry) { $entry.Trim() } else { "" }
    if ($t -and $seen.Add($t)) { $dedup.Add($t) }
}
$env:PATH = ($dedup -join ";")

if (-not $env:BAZEL_SH -and (Test-Path "C:\Program Files\Git\bin\bash.exe")) {
    $env:BAZEL_SH = "C:\Program Files\Git\bin\bash.exe"
}

function Find-Tool([string[]]$Names) {
    foreach ($n in $Names) {
        $cmd = Get-Command $n -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    return $null
}

function Find-WindowsSdkTool([string]$ExeName) {
    $onPath = Find-Tool @($ExeName)
    if ($onPath) { return $onPath }
    $found = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\bin\10.*\x64\$ExeName" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

$bazel = Find-Tool @("bazel", "bazelisk")
if (-not $bazel) { throw "Bazel / Bazelisk not found on PATH." }
$makeappx = Find-WindowsSdkTool "makeappx.exe"
if (-not $makeappx) { throw "Windows SDK makeappx.exe not found." }

$resHeader = Get-Content (Join-Path $RepoRoot "windows\resources\resource.h") -Raw
if ($resHeader -notmatch 'OKT_VERSION_STRING\s+"([^"]+)"') {
    throw "Could not parse OKT_VERSION_STRING from windows\resources\resource.h"
}
$versionStr = $Matches[1]
if ($versionStr -notmatch '^(\d+)(?:\.(\d+))?(?:\.(\d+))?') {
    throw "Unsupported version string '$versionStr'"
}
$major = [int]$Matches[1]
$minor = if ($Matches[2]) { [int]$Matches[2] } else { 0 }
$patch = if ($Matches[3]) { [int]$Matches[3] } else { 0 }
$versionQuad = "$major.$minor.$patch.0"

Write-Host "==> Building OKeyTre Store binary v$versionStr ($versionQuad)..."
if (-not $SkipTests) {
    & $bazel test //OKeyTre/ime/core/... //imec/... //invc/... //l10nc/... //windows/...
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

& $bazel build --config=release --features=static_link_msvcrt --define=okeytre_store=true //:OKeyTreWindows
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$exePath = Join-Path $RepoRoot "bazel-bin\windows\OKeyTre.exe"
if (-not (Test-Path $exePath)) { throw "Built executable not found at $exePath" }

$stageDir = Join-Path $RepoRoot "build\msix-stage"
$assetsDir = Join-Path $stageDir "Assets"
if (Test-Path $stageDir) { Remove-Item -Recurse -Force $stageDir }
New-Item -ItemType Directory -Force -Path $assetsDir | Out-Null

Copy-Item -Force $exePath (Join-Path $stageDir "OKeyTre.exe")
Copy-Item -Force (Join-Path $RepoRoot "LICENSE") (Join-Path $stageDir "LICENSE.txt")

# Extract the 256x256 PNG frame from windows\resources\okeytre.ico and render
# crisp Microsoft Store tile PNGs (44x44, 50x50, 150x150, 310x150).
Add-Type -AssemblyName System.Drawing
$icoBytes = [System.IO.File]::ReadAllBytes((Join-Path $RepoRoot "windows\resources\okeytre.ico"))
$icoCount = [BitConverter]::ToUInt16($icoBytes, 4)
$bestOffset = 0
$bestSize = 0
for ($i = 0; $i -lt $icoCount; $i++) {
    $entryOff = 6 + $i * 16
    $w = $icoBytes[$entryOff]
    $h = $icoBytes[$entryOff + 1]
    $bytesInRes = [BitConverter]::ToUInt32($icoBytes, $entryOff + 8)
    $imgOff = [BitConverter]::ToUInt32($icoBytes, $entryOff + 12)
    if (($w -eq 0 -and $h -eq 0) -or $bytesInRes -gt $bestSize) {
        $bestSize = $bytesInRes
        $bestOffset = $imgOff
    }
}
$ms = New-Object System.IO.MemoryStream($icoBytes, $bestOffset, $bestSize)
$srcImg = [System.Drawing.Image]::FromStream($ms)

function Save-TilePng([int]$W, [int]$H, [string]$OutFile) {
    $bmp = New-Object System.Drawing.Bitmap($W, $H, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)
    $side = [Math]::Min($W, $H)
    $pad = [int]([Math]::Round($side * 0.08))
    $drawSide = $side - $pad * 2
    $x = [int](($W - $drawSide) / 2)
    $y = [int](($H - $drawSide) / 2)
    $g.DrawImage($srcImg, $x, $y, $drawSide, $drawSide)
    $g.Dispose()
    $bmp.Save($OutFile, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

Save-TilePng 44  44  (Join-Path $assetsDir "Square44x44Logo.png")
Save-TilePng 50  50  (Join-Path $assetsDir "StoreLogo.png")
Save-TilePng 150 150 (Join-Path $assetsDir "Square150x150Logo.png")
Save-TilePng 310 150 (Join-Path $assetsDir "Wide310x150Logo.png")
$srcImg.Dispose()
$ms.Dispose()

# Render AppxManifest.xml (UTF-8 without BOM)
$template = Get-Content (Join-Path $RepoRoot "windows\msix\AppxManifest.xml.in") -Raw -Encoding UTF8
$manifestXml = $template.
    Replace("@PACKAGE_NAME@", $PackageName).
    Replace("@PUBLISHER@", $Publisher).
    Replace("@PUBLISHER_DISPLAY_NAME@", $PublisherDisplayName).
    Replace("@VERSION_QUAD@", $versionQuad)
[System.IO.File]::WriteAllText((Join-Path $stageDir "AppxManifest.xml"), $manifestXml, [System.Text.UTF8Encoding]::new($false))

$msixPath = Join-Path $RepoRoot "build\OKeyTre-v$versionStr-windows-x64.msix"
if (Test-Path $msixPath) { Remove-Item -Force $msixPath }

Write-Host "==> Packing MSIX: $msixPath"
& $makeappx pack /d $stageDir /p $msixPath /o
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($SignCertThumbprint) {
    $signtool = Find-WindowsSdkTool "signtool.exe"
    if (-not $signtool) { throw "signtool.exe not found in Windows SDK." }
    Write-Host "==> Signing MSIX for sideloading..."
    & $signtool sign /fd SHA256 /sha1 $SignCertThumbprint /tr "http://timestamp.digicert.com" /td SHA256 $msixPath
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$info = Get-Item $msixPath
$sha = (Get-FileHash -Algorithm SHA256 $msixPath).Hash.ToLowerInvariant()
Write-Host ""
Write-Host "Built Microsoft Store MSIX package successfully!"
Write-Host ("  File   : {0} ({1:N1} KB)" -f $msixPath, ($info.Length / 1KB))
Write-Host "  Version: $versionQuad"
Write-Host "  SHA256 : $sha"
Write-Host ""
Write-Host "Note: Before uploading to Microsoft Partner Center, pass your reserved"
Write-Host "  -PackageName, -Publisher (CN=...), and -PublisherDisplayName from"
Write-Host "  Partner Center -> Product Identity."
