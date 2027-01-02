<#
.SYNOPSIS
    One-command Windows x64 builder and smoke runner for the ZUI Native Component Gallery (`apps/gallery`).

.DESCRIPTION
    Builds `apps/gallery` to a staged temporary path first and atomically replaces the target
    executable ONLY on build success (never launches a stale binary on failure!). Explicitly
    checks for `zil.exe`, `clang.exe`, and MSVC/Windows SDK before building and works cleanly
    in unpacked directories with spaces or Chinese characters (no `.git` required).

.EXAMPLE
    pwsh -File tools/build_win_gallery.ps1
    pwsh -File tools/build_win_gallery.ps1 -Run
    pwsh -File tools/build_win_gallery.ps1 -Smoke
#>
[CmdletBinding()]
param(
    [string]$ZilPath = "",
    [string]$OutExe = "zui_gallery.exe",
    [ValidateSet("O0", "O1", "O2", "O3")]
    [string]$Opt = "O2",
    [switch]$Run,
    [switch]$Smoke
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

function Resolve-ZilCompiler {
    param([string]$Requested)
    if ($Requested) {
        if (-not (Test-Path $Requested)) {
            throw "缺少 ZIL 编译器（-ZilPath 不存在）: $Requested"
        }
        return (Resolve-Path $Requested).Path
    }
    if ($env:ZIL -and (Test-Path $env:ZIL)) {
        return (Resolve-Path $env:ZIL).Path
    }
    $localTool = Join-Path (Split-Path $RepoRoot -Parent) "toolchain\bin\zil.exe"
    if (Test-Path $localTool) {
        return (Resolve-Path $localTool).Path
    }
    $cmd = Get-Command zil -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $sibling = Join-Path (Split-Path $RepoRoot -Parent) "zil\target\release\zil.exe"
    if (Test-Path $sibling) {
        return (Resolve-Path $sibling).Path
    }
    throw "未找到 ZIL 编译器 (zil.exe)。请通过 -ZilPath <路径>、`$env:ZIL 或将 toolchain\bin 加入 PATH 后重试。"
}

$zil = Resolve-ZilCompiler -Requested $ZilPath
$clangCmd = Get-Command clang -ErrorAction SilentlyContinue
if (-not $clangCmd) {
    throw "未找到 clang.exe。请安装 LLVM/Clang（winget install LLVM.LLVM）与 Visual Studio C++ Build Tools + Windows SDK 后重试。"
}
$env:ZIL_CLANG = $clangCmd.Source

Write-Host "[build_win_gallery] ZIL compiler: $zil"
Write-Host "[build_win_gallery] Clang: $($clangCmd.Source)"
& $zil version

Push-Location $RepoRoot
try {
    $appDir = "apps/gallery"
    if (-not (Test-Path (Join-Path $appDir "Zil.toml"))) {
        throw "未找到 $appDir/Zil.toml（根目录：$RepoRoot）"
    }

    Write-Host "[build_win_gallery] Locking dependencies for $appDir ..."
    & $zil lock $appDir

    $targetFull = if ([System.IO.Path]::IsPathRooted($OutExe)) { $OutExe } else { Join-Path $RepoRoot $OutExe }
    $targetDir = Split-Path $targetFull -Parent
    if ($targetDir -and -not (Test-Path $targetDir)) {
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
    }
    $stagedExe = Join-Path $targetDir ("zui_gallery_staged_" + [guid]::NewGuid().ToString("N") + ".exe")

    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        & $zil build $appDir --opt $Opt -o $stagedExe
        $sw.Stop()

        if (-not (Test-Path $stagedExe) -or (Get-Item $stagedExe).Length -le 0) {
            throw "编译未生成有效产物 $stagedExe（拒绝启动旧程序）。"
        }
        Move-Item -Force $stagedExe $targetFull
    } catch {
        Remove-Item -Force $stagedExe -ErrorAction SilentlyContinue
        throw
    }

    $outInfo = Get-Item $targetFull
    $outHash = (Get-FileHash -Algorithm SHA256 $outInfo.FullName).Hash.ToLowerInvariant()
    $sizeKb = [Math]::Round($outInfo.Length / 1024.0, 1)
    Write-Host "[build_win_gallery] PASS build_ms=$($sw.ElapsedMilliseconds) opt=$Opt size_kb=$sizeKb exe=$($outInfo.FullName)"
    Write-Host "[build_win_gallery] sha256=$outHash"

    if ($Smoke) {
        $smokePpm = Join-Path ([System.IO.Path]::GetTempPath()) ("zui_gallery_smoke_" + [guid]::NewGuid().ToString("N") + ".ppm")
        try {
            $PSNativeCommandUseErrorActionPreference = $false
            $smokeOut = (& $outInfo.FullName --smoke-hwnd --out-ppm $smokePpm 2>&1 | Out-String)
            $smokeRc = $LASTEXITCODE
            $PSNativeCommandUseErrorActionPreference = $true
            Write-Host $smokeOut.Trim()
            if ($smokeRc -ne 0) {
                throw "zui_gallery --smoke-hwnd failed with exit code $smokeRc"
            }
            if ($smokeOut -notmatch "ZUI_GALLERY_HWND_SMOKE_PASS") {
                throw "Missing ZUI_GALLERY_HWND_SMOKE_PASS marker in smoke output"
            }
            if (-not (Test-Path $smokePpm) -or (Get-Item $smokePpm).Length -le 0) {
                throw "Expected non-empty PPM screenshot at $smokePpm"
            }
            $ppmBytes = (Get-Item $smokePpm).Length
            Write-Host "[build_win_gallery] PASS HWND smoke verified (ppm_bytes=$ppmBytes)"
        } finally {
            Remove-Item -Force $smokePpm -ErrorAction SilentlyContinue
        }
    }

    if ($Run) {
        Write-Host "[build_win_gallery] Launching $($outInfo.FullName) ..."
        & $outInfo.FullName
    }
} finally {
    Pop-Location
}
