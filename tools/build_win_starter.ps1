<#
.SYNOPSIS
    One-command Windows x64 builder, smoke runner, and rebuild timer for `apps/win_starter_app`.

.DESCRIPTION
    Builds the independent ZUI Windows x64 2D desktop starter app (`apps/win_starter_app`)
    using the ZIL compiler, reports exact elapsed build time, binary size, and SHA-256 hash,
    and optionally runs the app interactively, executes `--smoke-hwnd`, or benchmarks a
    genuine 1-line UI edit rebuild without leaving dirty git state.

.EXAMPLE
    pwsh -File tools/build_win_starter.ps1
    pwsh -File tools/build_win_starter.ps1 -Run
    pwsh -File tools/build_win_starter.ps1 -Smoke
    pwsh -File tools/build_win_starter.ps1 -MeasureIncremental
#>
[CmdletBinding()]
param(
    [string]$ZilPath = "",
    [string]$OutExe = "win_starter_app.exe",
    [ValidateSet("O0", "O1", "O2", "O3")]
    [string]$Opt = "O2",
    [switch]$Run,
    [switch]$Smoke,
    [switch]$MeasureIncremental
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

function Resolve-ZilCompiler {
    param([string]$Requested)
    if ($Requested) {
        if (-not (Test-Path $Requested)) {
            throw "ZIL compiler not found at specified -ZilPath: $Requested"
        }
        return (Resolve-Path $Requested).Path
    }
    if ($env:ZIL -and (Test-Path $env:ZIL)) {
        return (Resolve-Path $env:ZIL).Path
    }
    $cmd = Get-Command zil -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $sibling = Join-Path (Split-Path $RepoRoot -Parent) "zil\target\release\zil.exe"
    if (Test-Path $sibling) {
        return (Resolve-Path $sibling).Path
    }
    throw "ZIL compiler (`zil.exe`) not found. Pass -ZilPath <path>, set `$env:ZIL, or add `zil.exe` to PATH."
}

$zil = Resolve-ZilCompiler -Requested $ZilPath
Write-Host "[build_win_starter] ZIL compiler: $zil"
& $zil version

$clangCmd = Get-Command clang -ErrorAction SilentlyContinue
if ($clangCmd) {
    $env:ZIL_CLANG = $clangCmd.Source
}

Push-Location $RepoRoot
try {
    $appDir = "apps/win_starter_app"
    if (-not (Test-Path (Join-Path $appDir "Zil.toml"))) {
        throw "Expected $appDir/Zil.toml in $RepoRoot"
    }

    Write-Host "[build_win_starter] Locking dependencies for $appDir ..."
    & $zil lock $appDir

    $swFirst = [System.Diagnostics.Stopwatch]::StartNew()
    & $zil build $appDir --opt $Opt -o $OutExe
    $swFirst.Stop()

    if (-not (Test-Path $OutExe)) {
        throw "Expected output binary $OutExe to be created"
    }
    $outInfo = Get-Item $OutExe
    $outHash = (Get-FileHash -Algorithm SHA256 $outInfo.FullName).Hash
    $sizeKb = [Math]::Round($outInfo.Length / 1024.0, 1)

    Write-Host "[build_win_starter] PASS first_build_ms=$($swFirst.ElapsedMilliseconds) opt=$Opt size_kb=$sizeKb exe=$($outInfo.FullName)"
    Write-Host "[build_win_starter] sha256=$outHash"

    if ($MeasureIncremental) {
        $pageFile = Join-Path $RepoRoot "apps\win_starter_app\app_page.zil"
        $origBytes = [System.IO.File]::ReadAllBytes($pageFile)
        $origSha256 = (Get-FileHash -Algorithm SHA256 $pageFile).Hash
        $origText = [System.Text.Encoding]::UTF8.GetString($origBytes)
        $needle = 'ZUI 任务工作台 · Starter'
        if (-not $origText.Contains($needle)) {
            throw "Expected UI title marker '$needle' in $pageFile for 1-line edit rebuild benchmark"
        }
        $editedTitle = 'ZUI 任务工作台 · Starter [1-line-edit]'
        $editedText = $origText.Replace($needle, $editedTitle)
        $tmpExe = Join-Path ([System.IO.Path]::GetTempPath()) ("win_starter_incr_" + [guid]::NewGuid().ToString("N") + ".exe")
        try {
            [System.IO.File]::WriteAllText($pageFile, $editedText, (New-Object System.Text.UTF8Encoding($false)))
            $swIncr = [System.Diagnostics.Stopwatch]::StartNew()
            & $zil build $appDir --opt $Opt -o $tmpExe
            $swIncr.Stop()
            if (-not (Test-Path $tmpExe)) {
                throw "Expected incremental rebuild output $tmpExe to be created"
            }
            $PSNativeCommandUseErrorActionPreference = $false
            $editOut = (& $tmpExe --smoke-hwnd 2>&1 | Out-String)
            $editRc = $LASTEXITCODE
            $PSNativeCommandUseErrorActionPreference = $true
            Write-Host $editOut.Trim()
            if ($editRc -ne 0) {
                throw "Edited binary $tmpExe --smoke-hwnd failed with exit code $editRc"
            }
            if ($editOut -notmatch "ZUI_WIN_STARTER_HWND_SMOKE_PASS") {
                throw "Missing ZUI_WIN_STARTER_HWND_SMOKE_PASS marker in edited binary smoke output"
            }
            if (-not $editOut.Contains("app_title=$editedTitle")) {
                throw "Expected edited binary stdout to report 'app_title=$editedTitle', got: $editOut"
            }
            Write-Host "[build_win_starter] PASS incremental_1line_rebuild_ms=$($swIncr.ElapsedMilliseconds) opt=$Opt observed_app_title=$editedTitle"
        } finally {
            [System.IO.File]::WriteAllBytes($pageFile, $origBytes)
            Remove-Item -Force $tmpExe -ErrorAction SilentlyContinue
        }
        $restoredBytes = [System.IO.File]::ReadAllBytes($pageFile)
        $restoredSha256 = (Get-FileHash -Algorithm SHA256 $pageFile).Hash
        if ($restoredBytes.Length -ne $origBytes.Length -or $restoredSha256 -ne $origSha256) {
            throw "Failed to restore $pageFile cleanly after incremental rebuild test (orig_sha256=$origSha256, restored_sha256=$restoredSha256)"
        }
        $gitCmd = Get-Command git -ErrorAction SilentlyContinue
        if ($gitCmd -and (Test-Path ".git")) {
            & $gitCmd.Source diff --quiet -- apps/win_starter_app/app_page.zil
        }
    }

    if ($Smoke) {
        $smokePpm = Join-Path ([System.IO.Path]::GetTempPath()) ("win_starter_smoke_" + [guid]::NewGuid().ToString("N") + ".ppm")
        try {
            $PSNativeCommandUseErrorActionPreference = $false
            $smokeOut = (& $outInfo.FullName --smoke-hwnd --out-ppm $smokePpm 2>&1 | Out-String)
            $smokeRc = $LASTEXITCODE
            $PSNativeCommandUseErrorActionPreference = $true
            Write-Host $smokeOut.Trim()
            if ($smokeRc -ne 0) {
                throw "win_starter_app --smoke-hwnd failed with exit code $smokeRc"
            }
            if ($smokeOut -notmatch "ZUI_WIN_STARTER_HWND_SMOKE_PASS") {
                throw "Missing ZUI_WIN_STARTER_HWND_SMOKE_PASS marker in smoke output"
            }
            if (-not (Test-Path $smokePpm) -or (Get-Item $smokePpm).Length -le 0) {
                throw "Expected non-empty PPM output at $smokePpm"
            }
            $ppmSize = (Get-Item $smokePpm).Length
            Write-Host "[build_win_starter] PASS HWND smoke verified (ppm_bytes=$ppmSize)"
        } finally {
            Remove-Item -Force $smokePpm -ErrorAction SilentlyContinue
        }
    }

    if ($Run) {
        Write-Host "[build_win_starter] Launching $($outInfo.FullName) ..."
        & $outInfo.FullName
    }
} finally {
    Pop-Location
}
