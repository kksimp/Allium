# Windows twin of tools/ail.sh: puts the AIL toolchain that Allium pins (.ail-version) in
# %LOCALAPPDATA%\allium\ail and prints the path of its `ail.cmd`. It lives outside the repository because
# `ail test` copies the package directory.
#
#   tools\ail.ps1            set up (first run clones and builds; later runs only check the pin)
#   tools\ail.ps1 -Path      print the path of `ail.cmd` only
#
# $env:AIL_SRC = DIR uses an existing kksimp/ail checkout instead of that clone (it is moved to the pinned commit).
# AIL's own ail.ps1 fetches the seed (the mirror, then the GitHub release) and builds the native CLI from it.
param([switch]$Path)
# Native commands report through $LASTEXITCODE: under 'Stop', Windows PowerShell 5.1 turns any line they write to
# standard error (the seed download's progress) into a terminating error.
$ErrorActionPreference = 'Continue'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path $PSScriptRoot -Parent
$pin = (Get-Content (Join-Path $root '.ail-version') -TotalCount 1).Trim()
$cache = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'allium' } else { Join-Path $HOME '.cache/allium' }
$src = if ($env:AIL_SRC) { $env:AIL_SRC } else { Join-Path $cache 'ail' }
function Say([string]$m) { if (-not $Path) { [Console]::Error.WriteLine("ail.ps1: $m") } }
# git.exe, not git: PowerShell names are case-insensitive, so `git` inside `Git` would call itself.
function Git { & git.exe @args; if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine("ail.ps1: git $args failed"); exit 2 } }

if (-not (Test-Path (Join-Path $src '.git'))) {
    Say "cloning kksimp/ail into $src"
    New-Item -ItemType Directory -Force -Path (Split-Path $src -Parent) | Out-Null
    Git clone -q https://github.com/kksimp/ail $src
}
if ((& git.exe -C $src rev-parse HEAD) -ne $pin) {
    & git.exe -C $src cat-file -e "$pin^{commit}" 2>$null
    if ($LASTEXITCODE -ne 0) { Git -C $src fetch -q origin }
    Git -C $src -c advice.detachedHead=false checkout -q --detach $pin
    Say "AIL at $pin"
}

# The first command fetches the seed and builds the native CLI (stage 1 and stage 2) from it.
$cmd = Join-Path $src 'ail.cmd'
& $cmd help *> $null
if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine("ail.ps1: building AIL at $pin failed (run $cmd help)"); exit 2 }
$cmd
