# Refresh (or verify) the ESP32 firmware's embedded copy of the App.
#
# The App has no build step (plain ES5-compatible JS + CSS + one HTML file), but
# the firmware serves it from flash, so the bytes have to live in a C source.
# tools/gen_www_assets.py turns app/{index.html,c_comm.js,app.js,style.css} into
# src/cc_www_assets.{c,h}. platformio.ini runs the same generator before every
# build, so this script exists mainly for an explicit generation/verification
# step and for CI-style checks.
#
# Usage:  pwsh -File firmware/esp32c3/tools/sync_app_assets.ps1
#         pwsh -File firmware/esp32c3/tools/sync_app_assets.ps1 -Check   # verify only

[CmdletBinding()]
param(
    [switch]$Check
)

$ErrorActionPreference = 'Stop'

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$gen = Join-Path $repo 'firmware\esp32c3\tools\gen_www_assets.py'

if (-not (Test-Path $gen)) { throw "generator not found: $gen" }

$python = (Get-Command python -ErrorAction SilentlyContinue).Source
if (-not $python) { $python = (Get-Command py -ErrorAction SilentlyContinue).Source }
if (-not $python) { throw 'no Python interpreter found on PATH (needed by gen_www_assets.py)' }

$args = @($gen)
if ($Check) { $args += '--check' }

& $python @args
if ($LASTEXITCODE -ne 0) {
    Write-Host "SYNC_APP_ASSETS: FAIL (generator exit $LASTEXITCODE)"
    exit $LASTEXITCODE
}

if ($Check) {
    Write-Host 'SYNC_APP_ASSETS: UP TO DATE'
}
else {
    Write-Host 'SYNC_APP_ASSETS: PASS (src/cc_www_assets.{c,h} regenerated from app/)'
}
