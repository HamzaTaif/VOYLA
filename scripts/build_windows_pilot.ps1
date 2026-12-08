<#
.SYNOPSIS
  Builds the Viola Cafe Windows Cashier POS app in release mode and packages the full
  release directory into a distributable ZIP for Windows 10/11 pilot PCs.

.EXAMPLE
  .\scripts\build_windows_pilot.ps1 -ApiUrl "https://pos.yourcafe.pk"
#>
param(
  [string]$ApiUrl = "https://pos.yourcafe.pk",
  [string]$OutputDir = "dist"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $RepoRoot "app"
$ReleaseDir = Join-Path $AppDir "build\windows\x64\runner\Release"
$DistPath = Join-Path $RepoRoot $OutputDir
$ZipPath = Join-Path $DistPath "Viola_Cafe_Windows_Release.zip"

Write-Host "==> Checking Flutter Windows toolchain..."
flutter doctor

Push-Location $AppDir
try {
  Write-Host "==> Fetching Flutter dependencies..."
  flutter pub get

  Write-Host "==> Building Windows release pointing to $ApiUrl ..."
  flutter build windows --release --dart-define="VIOLA_API_URL=$ApiUrl"
} finally {
  Pop-Location
}

if (-not (Test-Path (Join-Path $ReleaseDir "viola_cafe_app.exe"))) {
  throw "Expected viola_cafe_app.exe not found in $ReleaseDir"
}

New-Item -ItemType Directory -Force -Path $DistPath | Out-Null
if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }

Write-Host "==> Packaging FULL release directory into $ZipPath ..."
Compress-Archive -Path (Join-Path $ReleaseDir "*") -DestinationPath $ZipPath -CompressionLevel Optimal

$Hash = (Get-FileHash -Algorithm SHA256 $ZipPath).Hash
Write-Host ""
Write-Host "SUCCESS! Windows pilot package ready:"
Write-Host "  Release Folder : $ReleaseDir"
Write-Host "  ZIP Package    : $ZipPath"
Write-Host "  SHA-256        : $Hash"
Write-Host ""
Write-Host "Next: Extract ZIP on the counter Windows PC (keep all DLLs + data\ folder next to viola_cafe_app.exe) and launch viola_cafe_app.exe."
