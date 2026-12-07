# Allium's test suite on Windows, the PowerShell twin of tools/test.sh. From the repository root:
#
#   powershell -ExecutionPolicy Bypass -File tools\test.ps1          everything below; prints failures and one summary line
#   powershell -ExecutionPolicy Bypass -File tools\test.ps1 cli      only the command-line tests
#
# The steps are tools/test.sh's: the pin, `ail fmt --check`, `ail check`, `ail test`, `ail build` to .build\allium.exe
# and the CLI tests. The shell step and the end-to-end tests (bash, curl and openssl scripts) run on Linux and macOS.
param([string]$Only = '')
# Native commands report through $LASTEXITCODE (under 'Stop', PowerShell 5.1 fails on any line they write to stderr).
$ErrorActionPreference = 'Continue'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root
$ail = & (Join-Path $PSScriptRoot 'ail.ps1') -Path
if ($LASTEXITCODE -ne 0 -or -not $ail) { [Console]::Error.WriteLine('tools\test.ps1: no AIL toolchain'); exit 2 }
$script:fail = $false
function Step([string]$m) { [Console]::Error.WriteLine("== $m") }
function Bad([string]$m) { [Console]::Error.WriteLine("FAIL: $m"); $script:fail = $true }

# The standalone AIL programs beside the package (each checked and tested on its own); the same list as tools/test.sh.
$programs = (Select-String -Path (Join-Path $PSScriptRoot 'test.sh') -Pattern '^PROGRAMS="(.*)"').Matches[0].Groups[1].Value -split ' '

if (-not $Only) {
    Step 'pin'
    $pin = (Get-Content .ail-version -TotalCount 1).Trim()
    if (-not (Select-String -Path version/version.ail -SimpleMatch "AIL_COMMIT := `"$pin`"" -Quiet)) {
        Bad "version/version.ail's AIL_COMMIT is not .ail-version ($pin)"
    }

    Step 'fmt'
    $files = @(& git ls-files '*.ail') + @(& git ls-files --others --exclude-standard '*.ail')
    foreach ($f in $files) {
        & $ail fmt --check $f *> $null
        if ($LASTEXITCODE -ne 0) { Bad "not formatted: $f (run: $ail fmt $f)" }
    }

    Step 'check'
    & $ail check --no-tests .
    if ($LASTEXITCODE -ne 0) { Bad 'ail check .' }
    foreach ($p in $programs) { & $ail check --no-tests $p; if ($LASTEXITCODE -ne 0) { Bad "ail check $p" } }

    Step 'unit tests'
    & $ail test .
    if ($LASTEXITCODE -ne 0) { Bad 'ail test .' }
    foreach ($p in $programs) { & $ail test $p; if ($LASTEXITCODE -ne 0) { Bad "ail test $p" } }
}

Step 'build'
New-Item -ItemType Directory -Force -Path .build | Out-Null
& $ail build . -o .build/allium.exe
if ($LASTEXITCODE -ne 0) { Bad 'ail build'; [Console]::Error.WriteLine('tools\test.ps1: FAILED'); exit 1 }

Step 'cli tests'
& $ail run tools/clitest/clitest.ail (($root -replace '\\', '/') + '/.build/allium.exe') tests/cli
if ($LASTEXITCODE -ne 0) { Bad 'cli tests' }

if (-not $Only) { [Console]::Error.WriteLine('skipped: the shell step and tests/e2e (bash, curl and openssl) run on Linux and macOS') }
if (-not $script:fail) { [Console]::Error.WriteLine('tools\test.ps1: all passed') } else { [Console]::Error.WriteLine('tools\test.ps1: FAILED'); exit 1 }
