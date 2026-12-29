param(
    [ValidateSet("all", "windows-x86_64", "wasm32-emscripten")]
    [string]$Target = "all"
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$CacheRoot = if ($env:CITRINE_FFMPEG_CACHE) { $env:CITRINE_FFMPEG_CACHE } else { "C:\SolVinCache\tools\ffmpeg-static-7.1.1" }
$EmsdkRoot = if ($env:EMSDK) { $env:EMSDK } else { "C:\SolVinCache\tools\emsdk" }
$MsysBash = if (Test-Path "C:\msys64\usr\bin\bash.exe") {
    "C:\msys64\usr\bin\bash.exe"
} elseif (Get-Command bash.exe -ErrorAction SilentlyContinue) {
    (Get-Command bash.exe).Source
} else {
    throw "MSYS2 / Git bash.exe not found"
}

New-Item -ItemType Directory -Force -Path $CacheRoot | Out-Null

function Convert-ToMsysPath([string]$WinPath) {
    $norm = $WinPath -replace '\\', '/'
    if ($norm -match '^([A-Za-z]):/(.*)$') {
        return "/" + $Matches[1].ToLower() + "/" + $Matches[2]
    }
    return $norm
}

$MsysRepo = Convert-ToMsysPath $RepoRoot
$MsysCache = Convert-ToMsysPath $CacheRoot

if ($Target -eq "all" -or $Target -eq "windows-x86_64") {
    Write-Host "==> [1/2] Building Embedded Static FFmpeg + citrine_media.lib (windows-x86_64 MSVC)..." -ForegroundColor Cyan

    # Stage zlib headers + Crystal's z.lib (aliased as zlib.lib for FFmpeg --enable-zlib)
    $WinZlibDir = Join-Path $CacheRoot "win-zlib"
    $WinZlibInc = Join-Path $WinZlibDir "include"
    $WinZlibLib = Join-Path $WinZlibDir "lib"
    New-Item -ItemType Directory -Force -Path $WinZlibInc, $WinZlibLib | Out-Null

    $ZlibHdrSrc = if (Test-Path "$EmsdkRoot\upstream\emscripten\cache") {
        Get-ChildItem "$EmsdkRoot\upstream\emscripten\cache" -Recurse -Filter "zlib.h" -ErrorAction SilentlyContinue | Select-Object -First 1
    } else { $null }

    if ($ZlibHdrSrc) {
        Copy-Item $ZlibHdrSrc.FullName "$WinZlibInc\zlib.h" -Force
        $Zconf = Join-Path $ZlibHdrSrc.DirectoryName "zconf.h"
        if (Test-Path $Zconf) {
            Copy-Item $Zconf "$WinZlibInc\zconf.h" -Force
        }
    } elseif (-not (Test-Path "$WinZlibInc\zlib.h")) {
        Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/madler/zlib/v1.3.1/zlib.h" -OutFile "$WinZlibInc\zlib.h"
        Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/madler/zlib/v1.3.1/zconf.h" -OutFile "$WinZlibInc\zconf.h"
    }

    if (Test-Path "$WinZlibInc\zconf.h") {
        $ztxt = Get-Content "$WinZlibInc\zconf.h" -Raw
        $ztxt = $ztxt -replace '#\s*ifdef\s+HAVE_UNISTD_H', '#if defined(HAVE_UNISTD_H) && HAVE_UNISTD_H && !defined(_MSC_VER)'
        $ztxt = $ztxt -replace '#\s*define\s+Z_HAVE_UNISTD_H', '/* MSVC: no unistd.h */'
        $ztxt = $ztxt -replace '#if 1\s+/\*\s*was set to #if 1 by configure', '#if !defined(_MSC_VER) /* configure'
        Set-Content -Path "$WinZlibInc\zconf.h" -Value $ztxt -Encoding ASCII
    }

    $CrystalZLib = "C:\SolVinCache\tools\crystal\lib\z.lib"
    if (-not (Test-Path $CrystalZLib)) {
        $CrCmd = Get-Command crystal.exe -ErrorAction SilentlyContinue
        if ($CrCmd) {
            $CrDir = Split-Path $CrCmd.Source
            foreach ($cand in @("$CrDir\lib\z.lib", "$CrDir\..\lib\z.lib")) {
                if (Test-Path $cand) { $CrystalZLib = (Resolve-Path $cand).Path; break }
            }
        }
    }
    if (Test-Path $CrystalZLib) {
        Copy-Item $CrystalZLib "$WinZlibLib\zlib.lib" -Force
        Copy-Item $CrystalZLib "$WinZlibLib\z.lib" -Force
    } else {
        throw "Could not locate Crystal bundled z.lib for MSVC static FFmpeg build"
    }

    $VcVars = Get-ChildItem "C:\Program Files*\Microsoft Visual Studio" -Recurse -Filter "vcvars64.bat" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $VcVars) {
        $VcVarsAll = Get-ChildItem "C:\Program Files*\Microsoft Visual Studio" -Recurse -Filter "vcvarsall.bat" -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $VcVarsAll) { throw "Visual Studio vcvars64.bat / vcvarsall.bat not found!" }
        $VcCmd = "`"$($VcVarsAll.FullName)`" x64"
    } else {
        $VcCmd = "`"$($VcVars.FullName)`""
    }

    $WinZlibIncFlag = "-I" + ($WinZlibInc -replace '\\', '/')
    $WinZlibLibFlag = "-LIBPATH:" + ($WinZlibLib -replace '\\', '/')

    # Capture MSVC environment variables and put MSVC Hostx64\x64 BEFORE /usr/bin so cl.exe & link.exe win over GNU link.exe
    $CmdBat = Join-Path $CacheRoot "run_msvc_ffmpeg.cmd"
    @"
@echo off
call $VcCmd >nul
if errorlevel 1 exit /b 1
set MSYS2_PATH_TYPE=inherit
set CITRINE_FFMPEG_CACHE=$MsysCache
set CITRINE_WIN_ZLIB_INC=$WinZlibIncFlag
set CITRINE_WIN_ZLIB_LIB=$WinZlibLibFlag
set CITRINE_JOBS=$([Environment]::ProcessorCount)
"$MsysBash" -lc "export PATH=\"`$(dirname \"`$(which cl.exe)\"):/usr/bin:`$PATH\"; if [ ! -x /usr/bin/make ]; then pacman -Sy --noconfirm --needed make diffutils; fi; cd '$MsysRepo' && bash scripts/build_ffmpeg_static.sh windows-x86_64"
"@ | Set-Content -Path $CmdBat -Encoding ASCII

    & cmd.exe /c "`"$CmdBat`""
    if ($LASTEXITCODE -ne 0) {
        throw "Windows MSVC static FFmpeg build failed with exit code $LASTEXITCODE"
    }
}

if ($Target -eq "all" -or $Target -eq "wasm32-emscripten") {
    Write-Host "==> [2/2] Building Embedded Static FFmpeg + libcitrine_media.a (wasm32-emscripten)..." -ForegroundColor Cyan

    $EmEnvBat = Join-Path $EmsdkRoot "emsdk_env.bat"
    if (-not (Test-Path $EmEnvBat)) {
        throw "Emscripten emsdk_env.bat not found at $EmEnvBat"
    }

    $WasmCmdBat = Join-Path $CacheRoot "run_wasm_ffmpeg.cmd"
    @"
@echo off
call "$EmEnvBat" >nul
if errorlevel 1 exit /b 1
set MSYS2_PATH_TYPE=inherit
set CITRINE_FFMPEG_CACHE=$MsysCache
set CITRINE_JOBS=$([Environment]::ProcessorCount)
"$MsysBash" -lc "cd '$MsysRepo' && bash scripts/build_ffmpeg_static.sh wasm32-emscripten"
"@ | Set-Content -Path $WasmCmdBat -Encoding ASCII

    & cmd.exe /c "`"$WasmCmdBat`""
    if ($LASTEXITCODE -ne 0) {
        throw "WebAssembly static FFmpeg build failed with exit code $LASTEXITCODE"
    }
}

Write-Host "==> Static FFmpeg & citrine_media build complete!" -ForegroundColor Green
