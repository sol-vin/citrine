<#
.SYNOPSIS
  Citrine PlayStation 2 Developer Environment Setup Script (Windows)

.DESCRIPTION
  Sets up a complete, CI-parity local development and testing environment for Citrine:
  1. Verifies Crystal, Shards, 7-Zip, GitHub CLI, FFmpeg, and Radare2 toolchains.
  2. Installs Crystal shard dependencies (`shards install --ignore-crystal-version`).
  3. Downloads and configures PCSX2 v2.9.94 (Qt x64) matching `.github/workflows/ci.yml`.
  4. Configures deterministic `PCSX2.ini` (EE/IOP serial logging, fastboot, headless support).
  5. Provisions PlayStation 2 BIOS from `-BiosPath`, `D:\SolVinArchive\pcsx2-media`, or `-BiosUrl` / `$env:PCSX2_BIOS_URL`.
  6. Builds `bin/citrine.exe` cleanly (releasing Windows linker locks first).
#>

[CmdletBinding()]
param(
  [string]$BiosPath = "",
  [string]$BiosUrl = "",
  [string]$Pcsx2Version = "v2.9.94",
  [string]$Pcsx2InstallDir = "",
  [switch]$Release,
  [switch]$SkipSmokeTest,
  [switch]$Force
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $RepoRoot

Write-Host "======================================================================" -ForegroundColor Cyan
Write-Host " Citrine PS2 Toolkit - Developer Environment Setup ($Pcsx2Version)" -ForegroundColor Cyan
Write-Host " Repo Root: $RepoRoot" -ForegroundColor Cyan
Write-Host "======================================================================" -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# 1. Load optional .env file from repository root
# ---------------------------------------------------------------------------
$EnvFile = Join-Path $RepoRoot ".env"
if (Test-Path $EnvFile) {
  Write-Host "[1/6] Loading environment variables from .env..." -ForegroundColor Gray
  Get-Content $EnvFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -and -not $line.StartsWith("#") -and $line.Contains("=")) {
      $parts = $line.Split("=", 2)
      $key = $parts[0].Trim()
      $val = $parts[1].Trim().Trim('"').Trim("'")
      if (-not [Environment]::GetEnvironmentVariable($key)) {
        [Environment]::SetEnvironmentVariable($key, $val, "Process")
      }
    }
  }
}

# Add standard SolVinCache tool directories to PATH if present
$ExtraToolPaths = @(
  "C:\SolVinCache\tools\crystal",
  "C:\SolVinCache\tools\radare2\radare2-6.2.6-w64\bin",
  "C:\Program Files\7-Zip",
  "C:\Program Files\GitHub CLI"
)
foreach ($tp in $ExtraToolPaths) {
  if ((Test-Path $tp) -and ($env:PATH -notlike "*$tp*")) {
    $env:PATH = "$tp;$env:PATH"
  }
}

# ---------------------------------------------------------------------------
# 2. Verify Host Toolchain
# ---------------------------------------------------------------------------
Write-Host "`n[2/6] Verifying host toolchain..." -ForegroundColor Yellow

function Require-Tool([string]$Name, [string]$Hint) {
  $cmd = Get-Command $Name -ErrorAction SilentlyContinue
  if (-not $cmd) {
    throw "Required tool '$Name' not found in PATH. $Hint"
  }
  Write-Host "  [OK] $Name -> $($cmd.Source)" -ForegroundColor Green
}

Require-Tool "crystal" "Install Crystal 1.21+ (MSVC x64)."
Require-Tool "shards" "Ensure Crystal shards.exe is in PATH."
Require-Tool "7z" "Install 7-Zip (`winget install 7zip.7zip`)."
Require-Tool "gh" "Install GitHub CLI (`winget install GitHub.cli`)."

$ffmpegCmd = Get-Command "ffmpeg" -ErrorAction SilentlyContinue
if ($ffmpegCmd) {
  Write-Host "  [OK] ffmpeg -> $($ffmpegCmd.Source)" -ForegroundColor Green
} else {
  Write-Host "  [WARN] Optional tool 'ffmpeg' not found in PATH." -ForegroundColor DarkYellow
}

$r2Cmd = Get-Command "radare2" -ErrorAction SilentlyContinue
if (-not $r2Cmd) { $r2Cmd = Get-Command "r2" -ErrorAction SilentlyContinue }
if ($r2Cmd) {
  Write-Host "  [OK] radare2 -> $($r2Cmd.Source)" -ForegroundColor Green
} else {
  Write-Host "  [WARN] Optional tool 'radare2' not found in PATH." -ForegroundColor DarkYellow
}

$pyCmd = Get-Command "python3" -ErrorAction SilentlyContinue
if (-not $pyCmd) { $pyCmd = Get-Command "python" -ErrorAction SilentlyContinue }
if ($pyCmd) {
  if ($pyCmd.Source -like "*WindowsApps*") {
    Write-Host "  [WARN] Python resolves to Microsoft Store stub ($($pyCmd.Source)); optional Python scripts (r2ps2.py) will be skipped until real Python 3 is installed." -ForegroundColor DarkYellow
  } else {
    Write-Host "  [OK] python -> $($pyCmd.Source)" -ForegroundColor Green
  }
} else {
  Write-Host "  [WARN] Optional tool 'python' not found in PATH." -ForegroundColor DarkYellow
}

# Terminate lingering processes that can hold Windows file locks (LNK1104)
Stop-Process -Name @("pcsx2-qt", "pcsx2-qtx64", "citrine") -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------------------
# 3. Install Crystal Shards & Build Citrine CLI
# ---------------------------------------------------------------------------
Write-Host "`n[3/6] Installing Crystal shards and building Citrine CLI..." -ForegroundColor Yellow
& shards install --ignore-crystal-version
if ($LASTEXITCODE -ne 0) {
  throw "shards install failed with exit code $LASTEXITCODE"
}

Get-ChildItem -Path (Join-Path $RepoRoot "examples") -Recurse -Depth 2 -Filter "shard.yml" -ErrorAction SilentlyContinue | ForEach-Object {
  $ExDir = $_.Directory.FullName
  if (-not (Test-Path (Join-Path $ExDir "lib"))) {
    Write-Host "  Hydrating example shard in $ExDir..." -ForegroundColor Gray
    Push-Location $ExDir
    try {
      & shards install --skip-postinstall
      if ($LASTEXITCODE -ne 0) { throw "shards install failed in $ExDir" }
    } finally {
      Pop-Location
    }
  }
}

$BinDir = Join-Path $RepoRoot "bin"
New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
$CitrineBin = Join-Path $BinDir "citrine.exe"

$BuildArgs = @("build", "src/citrine.cr", "-o", $CitrineBin, "--no-debug")
if ($Release) {
  $BuildArgs += "--release"
}
& crystal @BuildArgs
if ($LASTEXITCODE -ne 0) {
  throw "crystal build failed with exit code $LASTEXITCODE"
}
$CitrineCcDllSrc = Join-Path $RepoRoot "c_src\lib\windows-x86_64\citrine_cc.dll"
if (Test-Path $CitrineCcDllSrc) {
  Copy-Item -Force $CitrineCcDllSrc (Join-Path $BinDir "citrine_cc.dll")
  Write-Host "  [OK] Staged citrine_cc.dll -> $BinDir" -ForegroundColor Green
}
Write-Host "  [OK] Built $CitrineBin" -ForegroundColor Green

# ---------------------------------------------------------------------------
# 4. Install PCSX2 Portable Emulator (v2.9.94 Qt x64)
# ---------------------------------------------------------------------------
Write-Host "`n[4/6] Setting up PCSX2 ($Pcsx2Version Qt x64)..." -ForegroundColor Yellow

if (-not $Pcsx2InstallDir) {
  if (Test-Path "C:\SolVinCache\tools") {
    $Pcsx2InstallDir = "C:\SolVinCache\tools\pcsx2"
  } else {
    $Pcsx2InstallDir = Join-Path $HOME "AppData\Local\Programs\PCSX2"
  }
}
New-Item -ItemType Directory -Force -Path $Pcsx2InstallDir | Out-Null
$Pcsx2Exe = Join-Path $Pcsx2InstallDir "pcsx2-qt.exe"

if ((-not (Test-Path $Pcsx2Exe)) -or $Force) {
  $ArchiveCacheDir = if (Test-Path "D:\SolVinArchive\installers") {
    "D:\SolVinArchive\installers"
  } else {
    Join-Path $env:TEMP "pcsx2_dl"
  }
  New-Item -ItemType Directory -Force -Path $ArchiveCacheDir | Out-Null

  $CachedArchive = Get-ChildItem -Path $ArchiveCacheDir -Filter "pcsx2-$Pcsx2Version*windows-x64-Qt.7z" -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $CachedArchive) {
    Write-Host "  Downloading PCSX2 $Pcsx2Version from GitHub Releases..." -ForegroundColor Gray
    & gh release download $Pcsx2Version -R PCSX2/pcsx2 -p "*windows-x64-Qt.7z" --dir $ArchiveCacheDir --clobber
    if ($LASTEXITCODE -ne 0) {
      throw "Failed to download PCSX2 $Pcsx2Version via gh CLI."
    }
    $CachedArchive = Get-ChildItem -Path $ArchiveCacheDir -Filter "pcsx2-$Pcsx2Version*windows-x64-Qt.7z" | Select-Object -First 1
  } else {
    Write-Host "  Using cached archive: $($CachedArchive.FullName)" -ForegroundColor Gray
  }

  Write-Host "  Extracting PCSX2 to $Pcsx2InstallDir..." -ForegroundColor Gray
  & 7z x $CachedArchive.FullName "-o$Pcsx2InstallDir" -y | Out-Null
  if ($LASTEXITCODE -ne 0) {
    throw "Failed to extract PCSX2 archive."
  }

  foreach ($altName in @("pcsx2-qtx64.exe", "pcsx2-qtx64-avx2.exe")) {
    $altPath = Join-Path $Pcsx2InstallDir $altName
    if ((Test-Path $altPath) -and -not (Test-Path $Pcsx2Exe)) {
      Copy-Item $altPath $Pcsx2Exe -Force
    }
  }
}

if (-not (Test-Path $Pcsx2Exe)) {
  throw "PCSX2 executable missing at $Pcsx2Exe after extraction."
}
Write-Host "  [OK] PCSX2 executable ready: $Pcsx2Exe" -ForegroundColor Green

# Persist PCSX2_PATH and PATH for current process and user session
$env:PCSX2_PATH = $Pcsx2Exe
[Environment]::SetEnvironmentVariable("PCSX2_PATH", $Pcsx2Exe, "User")
$UserPath = [Environment]::GetEnvironmentVariable("PATH", "User")
foreach ($dirToAdd in @($Pcsx2InstallDir, $BinDir)) {
  if ($UserPath -notlike "*$dirToAdd*") {
    $UserPath = "$dirToAdd;$UserPath"
  }
  if ($env:PATH -notlike "*$dirToAdd*") {
    $env:PATH = "$dirToAdd;$env:PATH"
  }
}
[Environment]::SetEnvironmentVariable("PATH", $UserPath, "User")

# ---------------------------------------------------------------------------
# 5. Configure PCSX2 Directories, Portable Mode & PCSX2.ini
# ---------------------------------------------------------------------------
Write-Host "`n[5/6] Configuring PCSX2.ini & PlayStation 2 BIOS..." -ForegroundColor Yellow

$DocsPcsx2 = Join-Path $HOME "Documents\PCSX2"
$PrimaryBiosDir = Join-Path $Pcsx2InstallDir "bios"
$PrimaryLogsDir = Join-Path $Pcsx2InstallDir "logs"
$PrimaryInisDir = Join-Path $Pcsx2InstallDir "inis"

$DocsBiosDir = Join-Path $DocsPcsx2 "bios"
$DocsLogsDir = Join-Path $DocsPcsx2 "logs"
$DocsInisDir = Join-Path $DocsPcsx2 "inis"

foreach ($d in @($PrimaryBiosDir, $PrimaryLogsDir, $PrimaryInisDir, $DocsBiosDir, $DocsLogsDir, $DocsInisDir)) {
  New-Item -ItemType Directory -Force -Path $d | Out-Null
}

# Enable portable mode inside Pcsx2InstallDir so config/bios/logs are deterministic
New-Item -ItemType File -Force -Path (Join-Path $Pcsx2InstallDir "portable.ini") | Out-Null
New-Item -ItemType File -Force -Path (Join-Path $Pcsx2InstallDir "portable.txt") | Out-Null

function Write-Pcsx2Ini([string]$IniPath, [string]$BiosFolder, [string]$LogsFolder) {
  $iniLines = @(
    "[UI]",
    "SettingsVersion = 1",
    "SetupWizardIncomplete = false",
    "ConfirmShutdown = false",
    "WarnAboutUnsafeSettings = false",
    "",
    "[Folders]",
    "Bios = $BiosFolder",
    "Logs = $LogsFolder",
    "",
    "[Filenames]",
    "BIOS = SCPH-39001_BIOS_V7_USA_160.BIN",
    "",
    "[Logging]",
    "EnableSystemConsole = true",
    "EnableFileLogging = true",
    "EnableTimestamps = true",
    "EnableEEConsole = true",
    "EnableIOPConsole = true",
    "EnableEESIOInput = true",
    "ShowEESIOInput = true",
    "",
    "[EmuCore]",
    "EnableFastBoot = true",
    "EnablePINE = true",
    "PINESlot = 28011",
    "",
    "[EmuCore/GS]",
    "Renderer = 14"
  )
  $iniLines | Set-Content -Path $IniPath -Encoding UTF8 -Force
}

Write-Pcsx2Ini (Join-Path $PrimaryInisDir "PCSX2.ini") $PrimaryBiosDir $PrimaryLogsDir
Write-Pcsx2Ini (Join-Path $DocsInisDir "PCSX2.ini") $DocsBiosDir $DocsLogsDir
Write-Host "  [OK] Configured PCSX2.ini (EE/IOP console & file logging enabled)" -ForegroundColor Green

# Resolve BIOS file
$ResolvedBios = $null
$CandidateBiosPaths = @()
if ($BiosPath) { $CandidateBiosPaths += $BiosPath }
if ($env:PCSX2_BIOS_PATH) { $CandidateBiosPaths += $env:PCSX2_BIOS_PATH }

foreach ($searchDir in @("D:\SolVinArchive\pcsx2-media", $PrimaryBiosDir, $DocsBiosDir, (Join-Path $RepoRoot "bios"))) {
  if (Test-Path $searchDir) {
    $allBins = Get-ChildItem -Path $searchDir -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Extension -match "^\.(bin|rom)$" -and $_.Length -ge 1048576 }
    $preferred = $allBins | Where-Object { $_.Name -match "39001" } | Select-Object -First 1
    $found = if ($preferred) { $preferred } else { $allBins | Select-Object -First 1 }
    if ($found) {
      $CandidateBiosPaths += $found.FullName
    }
  }
}

foreach ($cand in $CandidateBiosPaths) {
  if ($cand -and (Test-Path $cand) -and ((Get-Item $cand).Length -ge 1048576)) {
    $ResolvedBios = (Resolve-Path $cand).Path
    break
  }
}

$EffectiveBiosUrl = if ($BiosUrl) { $BiosUrl.Trim() } elseif ($env:PCSX2_BIOS_URL) { $env:PCSX2_BIOS_URL.Trim() } else { "" }

if ((-not $ResolvedBios) -and $EffectiveBiosUrl) {
  Write-Host "  Downloading PS2 BIOS from PCSX2_BIOS_URL..." -ForegroundColor Gray
  $BiosCacheDir = if (Test-Path "D:\SolVinArchive") { "D:\SolVinArchive\pcsx2-media" } else { $PrimaryBiosDir }
  New-Item -ItemType Directory -Force -Path $BiosCacheDir | Out-Null
  $DownloadedBios = Join-Path $BiosCacheDir "scph39001.bin"

  $proc = Start-Process -FilePath "curl.exe" -ArgumentList "-s", "-S", "-A", "Mozilla/5.0", "-L", "--connect-timeout", "15", "--max-time", "30", "-f", "-o", $DownloadedBios, $EffectiveBiosUrl -NoNewWindow -PassThru
  if (-not $proc.WaitForExit(35000)) {
    try { $proc.Kill($true) } catch {}
  }

  if ((Test-Path $DownloadedBios) -and ((Get-Item $DownloadedBios).Length -ge 1048576)) {
    # Handle archive-wrapped BIOS if needed
    $headerBytes = [System.IO.File]::ReadAllBytes($DownloadedBios)[0..5]
    $is7zOrZip = (($headerBytes[0] -eq 0x37 -and $headerBytes[1] -eq 0x7A) -or ($headerBytes[0] -eq 0x50 -and $headerBytes[1] -eq 0x4B))
    if ($is7zOrZip) {
      $extractTmp = Join-Path $env:TEMP "citrine_bios_extract"
      Remove-Item -Recurse -Force $extractTmp -ErrorAction SilentlyContinue
      New-Item -ItemType Directory -Force -Path $extractTmp | Out-Null
      & 7z x $DownloadedBios "-o$extractTmp" -y | Out-Null
      $innerBin = Get-ChildItem -Path $extractTmp -Recurse -File | Where-Object { $_.Length -ge 1048576 } | Select-Object -First 1
      if ($innerBin) {
        Copy-Item $innerBin.FullName $DownloadedBios -Force
      }
    }
    $ResolvedBios = $DownloadedBios
  } else {
    Write-Warning "Failed to download a valid (>= 1MB) PS2 BIOS from PCSX2_BIOS_URL."
  }
}

if ($ResolvedBios) {
  # Cache into D:\SolVinArchive\pcsx2-media if available
  if (Test-Path "D:\SolVinArchive\pcsx2-media") {
    $archiveCopy = "D:\SolVinArchive\pcsx2-media\scph39001.bin"
    if ($ResolvedBios -ne $archiveCopy) {
      Copy-Item $ResolvedBios $archiveCopy -Force
    }
  }

  foreach ($targetBiosDir in @($PrimaryBiosDir, $DocsBiosDir)) {
    foreach ($biosName in @("SCPH-39001_BIOS_V7_USA_160.BIN", "scph39001.bin")) {
      $dest = Join-Path $targetBiosDir $biosName
      if ($ResolvedBios -ne $dest) {
        Copy-Item $ResolvedBios $dest -Force
      }
    }
  }
  $biosLen = (Get-Item (Join-Path $PrimaryBiosDir "SCPH-39001_BIOS_V7_USA_160.BIN")).Length
  Write-Host "  [OK] PS2 BIOS installed ($biosLen bytes) -> $PrimaryBiosDir" -ForegroundColor Green
} else {
  Write-Host ""
  Write-Warning "PS2 BIOS (.bin) was NOT found locally and PCSX2_BIOS_URL is not set!"
  Write-Host "  To finish provisioning BIOS, do ANY of the following and re-run setup-dev.ps1:" -ForegroundColor Yellow
  Write-Host "    1. Copy your BIOS .bin into D:\SolVinArchive\pcsx2-media\scph39001.bin" -ForegroundColor Yellow
  Write-Host "    2. Run: pwsh scripts/setup-dev.ps1 -BiosPath <path-to-bios.bin>" -ForegroundColor Yellow
  Write-Host "    3. Run: pwsh scripts/setup-dev.ps1 -BiosUrl <https://...>" -ForegroundColor Yellow
  Write-Host "    4. Add PCSX2_BIOS_URL=<https://...> to $RepoRoot\.env" -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# 6. Compiler & Live PCSX2 Smoke Verification
# ---------------------------------------------------------------------------
Write-Host "`n[6/6] Running verification..." -ForegroundColor Yellow
$verOut = & $CitrineBin version
Write-Host "  [OK] CLI check: $verOut" -ForegroundColor Green

if ((-not $SkipSmokeTest) -and $ResolvedBios) {
  Write-Host "  Running live PCSX2 hardware bridge smoke check..." -ForegroundColor Gray
  $env:REQUIRE_PCSX2 = "1"
  & crystal spec spec/ps2/hardware_bridge_spec.cr
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Hardware bridge smoke spec reported issues (exit code $LASTEXITCODE)."
  } else {
    Write-Host "  [OK] PCSX2 live boot & EE serial capture verified!" -ForegroundColor Green
  }
}

Write-Host "`n======================================================================" -ForegroundColor Cyan
Write-Host " Setup Summary" -ForegroundColor Cyan
Write-Host "   Citrine CLI : $CitrineBin" -ForegroundColor White
Write-Host "   PCSX2 Exe   : $Pcsx2Exe" -ForegroundColor White
Write-Host "   PCSX2 BIOS  : $(if ($ResolvedBios) { 'READY' } else { 'MISSING (provide -BiosPath or -BiosUrl)' })" -ForegroundColor $(if ($ResolvedBios) { "Green" } else { "Yellow" })
Write-Host "======================================================================" -ForegroundColor Cyan
