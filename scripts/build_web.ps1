# =============================================================================
# Citrine Web Studio — Dual-Engine WebAssembly Build Script (Windows)
# =============================================================================
# Builds:
#   1. `web/wasm/citrine_studio.js` + `citrine_studio.wasm.gz`
#      (Citrine PS2 compiler, R5900/GIF disassembler, ISO9660/UDF builder,
#       statically embedded FFmpeg 7.1.1, all PS2 asset converters, Opal TUI)
#   2. `web/wasm/citrine_tool_compiler.js` + `citrine_tool_compiler.wasm.gz`
#      (Lazy-loaded LLVM 24 + lldWasm compiler for custom `{{ run("tools/*.cr") }}`)
#   3. `web/wasm/citrine_tool_host.js` + `citrine_tool_host.wasm` (`MAIN_MODULE=1`
#      exporting `citrine_media_*` dynamically to compiled `SIDE_MODULE=2` tools)
#   4. `web/wasm/web_link_kit.zip` + `web/js/examples_catalog.generated.js`
#      + `web/media/*` + `dist/citrine-web.zip`
# =============================================================================
param(
  [switch]$Force
)

$ErrorActionPreference = "Stop"

function Invoke-NativeChecked {
  param(
    [Parameter(Mandatory = $true)][scriptblock]$Command,
    [Parameter(Mandatory = $true)][string]$ErrorMessage
  )
  $prev = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    & $Command
    if ($LASTEXITCODE -ne 0) {
      throw "$ErrorMessage (exit code $LASTEXITCODE)"
    }
  } finally {
    $ErrorActionPreference = $prev
  }
}

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$CrystalRepo = if ($env:CITRINE_CRYSTAL_REPO) { $env:CITRINE_CRYSTAL_REPO } else { "Z:\crystal" }
$EmsdkRoot = if ($env:EMSDK) { $env:EMSDK } else { "C:\SolVinCache\tools\emsdk" }
$LlvmSrc = if ($env:CITRINE_LLVM_SRC) { $env:CITRINE_LLVM_SRC } else { "C:\SolVinCache\tools\llvm-24-src" }
$LlvmEmscriptenBuild = if ($env:CITRINE_LLVM_EMSCRIPTEN_BUILD) { $env:CITRINE_LLVM_EMSCRIPTEN_BUILD } else { "C:\SolVinCache\tools\llvm-24-emscripten" }
$CachedWasmDeps = if ($env:CITRINE_WASM_DEPS) { $env:CITRINE_WASM_DEPS } else { "C:\SolVinCache\tools\wasm-deps\nothreads" }
$LlvmWasmDllDir = "C:\SolVinCache\tools\llvm-24-wasm\dlls"

$BuildDir = Join-Path $RepoRoot "c_src\build\web"
$WebDir = Join-Path $RepoRoot "web"
$WebWasmDir = Join-Path $WebDir "wasm"
$DistDir = Join-Path $RepoRoot "dist\studio"

New-Item -ItemType Directory -Force -Path $BuildDir, $WebWasmDir, $DistDir | Out-Null

if (-not (Test-Path $EmsdkRoot)) {
  throw "Emscripten SDK not found at $EmsdkRoot."
}

$PyExe = (Get-ChildItem -Path "$EmsdkRoot\python" -Recurse -Filter "python.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
$NodeExe = (Get-ChildItem -Path "$EmsdkRoot\node" -Recurse -Filter "node.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
if (-not $PyExe -or -not $NodeExe) {
  throw "Emscripten python/node not found under $EmsdkRoot"
}

$VsCmakeDir = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin"
$VsNinjaDir = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja"

$env:EMSDK = $EmsdkRoot
$env:EMSDK_PYTHON = $PyExe
$PathParts = @(
  "$EmsdkRoot\upstream\emscripten",
  "$EmsdkRoot\upstream\bin",
  (Split-Path $NodeExe),
  (Split-Path $PyExe),
  "$(Split-Path $PyExe)\Scripts"
)
if (Test-Path $VsCmakeDir) { $PathParts += $VsCmakeDir }
if (Test-Path $VsNinjaDir) { $PathParts += $VsNinjaDir }
if (Test-Path $LlvmWasmDllDir) { $PathParts += $LlvmWasmDllDir }
if (Test-Path "C:\SolVinCache\tools\crystal") {
  $PathParts += "C:\SolVinCache\tools\crystal"
  $PathParts += "C:\SolVinCache\tools\crystal\lib"
}
$env:PATH = ($PathParts -join ";") + ";$env:PATH"

$Emcc = if (Test-Path "$EmsdkRoot\upstream\emscripten\emcc.bat") { "$EmsdkRoot\upstream\emscripten\emcc.bat" } else { "emcc" }
$Empp = if (Test-Path "$EmsdkRoot\upstream\emscripten\em++.bat") { "$EmsdkRoot\upstream\emscripten\em++.bat" } else { "em++" }
$EmConfig = if (Test-Path "$EmsdkRoot\upstream\emscripten\em-config.bat") { "$EmsdkRoot\upstream\emscripten\em-config.bat" } else { "em-config" }
$Embuilder = if (Test-Path "$EmsdkRoot\upstream\emscripten\embuilder.bat") { "$EmsdkRoot\upstream\emscripten\embuilder.bat" } else { "embuilder" }

$CrystalBin = if ($env:CITRINE_CRYSTAL_BIN) {
  $env:CITRINE_CRYSTAL_BIN
} elseif (Test-Path "$CrystalRepo\.build\crystal.exe") {
  "$CrystalRepo\.build\crystal.exe"
} else {
  throw "Cross-capable crystal.exe not found at $CrystalRepo\.build\crystal.exe"
}

# 1. Ensure embedded static FFmpeg (`lib/libffmpeg/rsrc/wasm32-emscripten/libffmpeg_crystal.a`) is present
$MediaWasmA = Join-Path $RepoRoot "lib\libffmpeg\rsrc\wasm32-emscripten\libffmpeg_crystal.a"
if (-not (Test-Path $MediaWasmA)) {
  Write-Host "[CitrineWebBuild] Resolving libffmpeg static archive for wasm32-emscripten..." -ForegroundColor Cyan
  $prevWasmEnv = $env:LIBFFMPEG_WITH_WASM
  $env:LIBFFMPEG_WITH_WASM = "1"
  try {
    Invoke-NativeChecked { crystal run "$RepoRoot\lib\libffmpeg\scripts\postinstall.cr" } "libffmpeg postinstall wasm32-emscripten failed"
  } finally {
    $env:LIBFFMPEG_WITH_WASM = $prevWasmEnv
  }
}

# 2. Stage PIC WebAssembly runtime archives (`libgc.a`, `libpcre2-8.a`, `libyaml.a`, `libz.a`) & package `web_link_kit.zip`
$KitStage = Join-Path $BuildDir "web_link_kit_stage"
New-Item -ItemType Directory -Force -Path $KitStage | Out-Null

foreach ($libName in @("libgc.a", "libpcre2-8.a")) {
  $srcLib = Join-Path $CachedWasmDeps $libName
  if (-not (Test-Path $srcLib)) { throw "Required WASM static library missing: $srcLib" }
  Copy-Item -Force $srcLib "$KitStage\$libName"
}

if (Test-Path (Join-Path $CachedWasmDeps "libyaml.a")) {
  Copy-Item -Force (Join-Path $CachedWasmDeps "libyaml.a") "$KitStage\libyaml.a"
} elseif (Test-Path "Z:\wavellite\build\web_link_kit\libyaml.a") {
  Copy-Item -Force "Z:\wavellite\build\web_link_kit\libyaml.a" "$KitStage\libyaml.a"
} else {
  $Emcmake = if (Test-Path "$EmsdkRoot\upstream\emscripten\emcmake.bat") { "$EmsdkRoot\upstream\emscripten\emcmake.bat" } else { "emcmake" }
  $YamlWork = Join-Path $BuildDir "libyaml_src"
  $YamlBuild = Join-Path $BuildDir "libyaml_build"
  if (-not (Test-Path $YamlWork)) {
    Invoke-NativeChecked { git clone --depth 1 --branch 0.2.5 https://github.com/yaml/libyaml.git "$YamlWork" } "Clone libyaml failed"
  }
  Invoke-NativeChecked {
    & $Emcmake cmake -S "$YamlWork" -B "$YamlBuild" `
      "-DCMAKE_POLICY_VERSION_MINIMUM=3.5" `
      -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF `
      -DCMAKE_POSITION_INDEPENDENT_CODE=ON `
      "-DCMAKE_C_FLAGS=-fPIC -fwasm-exceptions"
    cmake --build "$YamlBuild" --target yaml -j 8
  } "Build libyaml failed"
  $BuiltYaml = (Get-ChildItem "$YamlBuild" -Recurse -Filter "libyaml.a" | Select-Object -First 1).FullName
  Copy-Item -Force $BuiltYaml "$KitStage\libyaml.a"
}

$EmCacheDir = (& $EmConfig CACHE | Out-String).Trim()
$EmPicZlib = Join-Path $EmCacheDir "sysroot\lib\wasm32-emscripten\pic\libz.a"
if (-not (Test-Path $EmPicZlib)) {
  Write-Host "[CitrineWebBuild] Building PIC zlib via embuilder..." -ForegroundColor Cyan
  Invoke-NativeChecked { & $Embuilder build zlib --pic } "embuilder zlib --pic failed"
}
Copy-Item -Force $EmPicZlib "$KitStage\libz.a"

$WebLinkKitZip = Join-Path $WebWasmDir "web_link_kit.zip"
if (Test-Path $WebLinkKitZip) { Remove-Item -Force $WebLinkKitZip }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($KitStage, $WebLinkKitZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)

function Compress-GzipFile([string]$SrcFile, [string]$DstGzFile) {
  if (Test-Path $DstGzFile) { Remove-Item -Force $DstGzFile }
  $InStream = [System.IO.File]::OpenRead($SrcFile)
  $OutStream = [System.IO.File]::Create($DstGzFile)
  $GzStream = New-Object System.IO.Compression.GZipStream($OutStream, [System.IO.Compression.CompressionLevel]::Optimal)
  try {
    $InStream.CopyTo($GzStream)
  } finally {
    $GzStream.Dispose()
    $OutStream.Dispose()
    $InStream.Dispose()
  }
}

# 3. Build Engine 1: `citrine_studio.js` + `citrine_studio.wasm.gz`
$StudioHostSrc = Join-Path $RepoRoot "c_src\citrine_studio_host.c"
$StudioHostObj = Join-Path $BuildDir "citrine_studio_host.o"
if ($Force -or (-not (Test-Path $StudioHostObj)) -or ((Get-Item $StudioHostSrc).LastWriteTimeUtc -gt (Get-Item $StudioHostObj).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Compiling c_src/citrine_studio_host.c..." -ForegroundColor Cyan
  Invoke-NativeChecked {
    & $Emcc -O2 -fPIC -fwasm-exceptions -c "$StudioHostSrc" -o "$StudioHostObj"
  } "Compiling citrine_studio_host.c failed"
}

$StudioCrSrc = Join-Path $RepoRoot "src\citrine\web\citrine_studio_wasm.cr"
$StudioObj = Join-Path $BuildDir "citrine_studio_wasm.o"
$NewestSrcCr = (Get-ChildItem -Path (Join-Path $RepoRoot "src") -Recurse -Filter "*.cr" | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
if ($Force -or (-not (Test-Path $StudioObj)) -or ($NewestSrcCr -gt (Get-Item $StudioObj).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Cross-compiling citrine_studio_wasm.cr -> citrine_studio_wasm.o..." -ForegroundColor Cyan

  $ShardPaths = @()
  foreach ($sh in @("opal", "carbon", "jasper", "cradare2", "fluorite", "libffmpeg")) {
    $sp = Join-Path $RepoRoot "lib\$sh\src"
    if (Test-Path $sp) { $ShardPaths += $sp }
  }
  $StudioCPath = (@(
    "$RepoRoot\src\citrine\web\wasm_stdlib_shims",
    "$RepoRoot\src"
  ) + $ShardPaths + @(
    "$CrystalRepo\src"
  )) -join ";"

  $env:CRYSTAL_HAS_WRAPPER = "true"
  $env:CRYSTAL_PATH = $StudioCPath
  $env:CRYSTAL_CONFIG_TARGET = "wasm32-unknown-emscripten"
  $env:CRYSTAL_CACHE_DIR = Join-Path $BuildDir "crystal_cache_studio"
  try {
    Invoke-NativeChecked {
      & $CrystalBin build `
        --cross-compile `
        "--target=wasm32-unknown-emscripten" `
        "--mattr=+mutable-globals,+bulk-memory,+sign-ext,+nontrapping-fptoint" `
        --single-module --release --no-debug `
        -Dweb -Dwithout_mt -Dwithout_main -Dno_crash_handler `
        -Dwithout_interpreter -Dwithout_libxml2 -Dwithout_openssl -Dwithout_iconv `
        "$StudioCrSrc" -o "$BuildDir\citrine_studio_wasm"
    } "Cross-compiling citrine_studio_wasm.cr failed"
  } finally {
    Remove-Item Env:CRYSTAL_CONFIG_TARGET -ErrorAction SilentlyContinue
  }
}

$StudioOutJs = Join-Path $WebWasmDir "citrine_studio.js"
$StudioRawWasm = Join-Path $WebWasmDir "citrine_studio.wasm"
$StudioGzWasm = Join-Path $WebWasmDir "citrine_studio.wasm.gz"

if ($Force -or (-not (Test-Path $StudioGzWasm)) -or ((Get-Item $StudioObj).LastWriteTimeUtc -gt (Get-Item $StudioGzWasm).LastWriteTimeUtc) -or ((Get-Item $MediaWasmA).LastWriteTimeUtc -gt (Get-Item $StudioGzWasm).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Linking citrine_studio.js + citrine_studio.wasm (with embedded FFmpeg 7.1.1)..." -ForegroundColor Cyan
  $StudioRsp = Join-Path $BuildDir "link_citrine_studio.rsp"
  @(
    "-O2",
    "-sASSERTIONS=0",
    "-fwasm-exceptions",
    "-sWASM_LEGACY_EXCEPTIONS=1",
    "-sUSE_ZLIB=1",
    "-sENVIRONMENT=worker,node",
    "-sMODULARIZE=1",
    "-sEXPORT_NAME=CitrineStudioModule",
    "-sINCOMING_MODULE_JS_API=wasmBinary,locateFile,print,printErr,preRun",
    "-sINVOKE_RUN=0",
    "-sNO_EXIT_RUNTIME=1",
    "-sALLOW_MEMORY_GROWTH=1",
    "-sINITIAL_MEMORY=67108864",
    "-sMAXIMUM_MEMORY=2147483648",
    "-sSTACK_SIZE=8388608",
    "-sFILESYSTEM=1",
    "-sFORCE_FILESYSTEM=1",
    "-sERROR_ON_UNDEFINED_SYMBOLS=0",
    "-sEXPORTED_FUNCTIONS=_citrine_studio_wasm_init,_citrine_studio_wasm_version,_citrine_studio_wasm_format,_citrine_studio_wasm_compile,_citrine_studio_wasm_build_iso,_citrine_studio_wasm_convert_asset,_citrine_studio_wasm_inspect_asset,_citrine_studio_wasm_extract_docs,_citrine_studio_wasm_run_cli,_wavellite_flush_stdio,_malloc,_free",
    "-sEXPORTED_RUNTIME_METHODS=ccall,cwrap,FS,UTF8ToString,stringToUTF8,lengthBytesUTF8,HEAPU8,HEAP32,HEAPU32",
    "-Wl,--gc-sections",
    "`"$($StudioObj.Replace('\', '/'))`"",
    "`"$($StudioHostObj.Replace('\', '/'))`"",
    "`"$($MediaWasmA.Replace('\', '/'))`"",
    "`"$("$KitStage\libgc.a".Replace('\', '/'))`"",
    "`"$("$KitStage\libpcre2-8.a".Replace('\', '/'))`"",
    "`"$("$KitStage\libyaml.a".Replace('\', '/'))`"",
    "`"$("$KitStage\libz.a".Replace('\', '/'))`"",
    "-o", "`"$($StudioOutJs.Replace('\', '/'))`""
  ) -join "`n" | Set-Content -Path $StudioRsp -Encoding ASCII

  Invoke-NativeChecked { & $Emcc "@$StudioRsp" } "Linking citrine_studio.wasm failed"
  $StudioRawLen = (Get-Item $StudioRawWasm).Length
  $StudioSha = (Get-FileHash -Algorithm SHA256 $StudioRawWasm).Hash.ToLowerInvariant().Substring(0, 16)
  Compress-GzipFile $StudioRawWasm $StudioGzWasm
  Move-Item -Force $StudioRawWasm (Join-Path $BuildDir "citrine_studio.wasm")
  $StudioGzLen = (Get-Item $StudioGzWasm).Length
  Write-Host "[CitrineWebBuild] Built citrine_studio.wasm.gz ($([Math]::Round($StudioGzLen / 1MB, 2)) MB gz from $([Math]::Round($StudioRawLen / 1MB, 2)) MB, sha=$StudioSha)" -ForegroundColor Green
}

# 4. Build Engine 2 Host: `citrine_tool_host.js` + `citrine_tool_host.wasm` (`MAIN_MODULE=1`)
$ToolHostSrc = Join-Path $RepoRoot "c_src\citrine_tool_host.c"
$ToolHostJs = Join-Path $WebWasmDir "citrine_tool_host.js"
$ToolHostWasm = Join-Path $WebWasmDir "citrine_tool_host.wasm"
if ($Force -or (-not (Test-Path $ToolHostWasm)) -or ((Get-Item $ToolHostSrc).LastWriteTimeUtc -gt (Get-Item $ToolHostWasm).LastWriteTimeUtc) -or ((Get-Item $MediaWasmA).LastWriteTimeUtc -gt (Get-Item $ToolHostWasm).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Building citrine_tool_host.wasm (MAIN_MODULE=1 + embedded libffmpeg exports)..." -ForegroundColor Cyan
  $env:EMCC_FORCE_STDLIBS = "1"
  try {
    Invoke-NativeChecked {
      & $Emcc "$ToolHostSrc" "$MediaWasmA" `
        "-I$RepoRoot\c_src" "-I$RepoRoot\lib\libffmpeg\c_src" `
        -O2 `
        -sASSERTIONS=0 `
        -fwasm-exceptions `
        -sWASM_LEGACY_EXCEPTIONS=1 `
        -sUSE_ZLIB=1 `
        -sMAIN_MODULE=1 `
        "-sENVIRONMENT=worker,node" `
        -sMODULARIZE=1 `
        -sEXPORT_NAME=CitrineToolHostModule `
        "-sINCOMING_MODULE_JS_API=wasmBinary,locateFile,print,printErr,preRun" `
        -sINVOKE_RUN=0 `
        -sNO_EXIT_RUNTIME=1 `
        -sALLOW_MEMORY_GROWTH=1 `
        -sINITIAL_MEMORY=67108864 `
        -sMAXIMUM_MEMORY=1073741824 `
        -sSTACK_SIZE=8388608 `
        -sFILESYSTEM=1 `
        -sFORCE_FILESYSTEM=1 `
        "-sEXPORTED_FUNCTIONS=_citrine_tool_host_media_keepalive,_citrine_tool_host_setenv,_ffmpeg_crystal_version,_ffmpeg_crystal_free,_ffmpeg_crystal_probe_json,_ffmpeg_crystal_decode_image_rgba,_ffmpeg_crystal_decode_image_memory_rgba,_ffmpeg_crystal_scale_rgba,_ffmpeg_crystal_encode_png_file,_ffmpeg_crystal_encode_png_memory,_ffmpeg_crystal_detect_opaque_crop,_ffmpeg_crystal_audio_open,_ffmpeg_crystal_audio_read_s16le,_ffmpeg_crystal_audio_close,_ffmpeg_crystal_video_open,_ffmpeg_crystal_video_read_frame,_ffmpeg_crystal_video_close,_ffmpeg_crystal_extract_subtitles_srt,_ffmpeg_crystal_transcode_mpeg2_m2v,_citrine_media_version,_citrine_media_free,_citrine_media_probe_json,_citrine_media_decode_image_rgba,_citrine_media_decode_image_memory_rgba,_citrine_media_encode_png_file,_citrine_media_detect_opaque_crop,_citrine_media_audio_open,_citrine_media_audio_read_s16le,_citrine_media_audio_close,_citrine_media_video_open,_citrine_media_video_read_frame,_citrine_media_video_close,_citrine_media_extract_subtitles_srt,_citrine_media_transcode_mpeg2_m2v,_wavellite_flush_stdio,_wavellite_stack_base,_wavellite_stack_end,_wavellite_pty_set_mode,_wavellite_pty_get_mode,_wavellite_pty_read,_wavellite_pty_has_ready,_wavellite_wait_ms,_wavellite_net_notify_port,_wavellite_net_poll_packet,_wavellite_net_ui_send,_wavellite_net_ui_close,_wavellite_http_fetch,_wavellite_ws_connect,_wavellite_ws_send,_wavellite_ws_close,_malloc,_free" `
        "-sEXPORTED_RUNTIME_METHODS=ENV,ccall,FS,LDSO,loadDynamicLibrary,UTF8ToString,stringToUTF8,lengthBytesUTF8,stackSave,stackRestore,stackAlloc,HEAP8,HEAPU8,HEAP32,HEAPU32,wasmMemory" `
        -o "$ToolHostJs"
    } "Building citrine_tool_host.wasm failed"
  } finally {
    Remove-Item Env:EMCC_FORCE_STDLIBS -ErrorAction SilentlyContinue
  }
}

# 5. Build Engine 2 Compiler: `citrine_tool_compiler.js` + `citrine_tool_compiler.wasm.gz`
$PackVfsCr = Join-Path $RepoRoot "scripts\pack_stdlib_vfs.cr"
$StdlibZip = Join-Path $BuildDir "stdlib_vfs.zip"
$StdlibBlobC = Join-Path $BuildDir "stdlib_vfs_blob.c"
$StdlibObj = Join-Path $BuildDir "stdlib_vfs_blob.o"
if ($Force -or (-not (Test-Path $StdlibObj)) -or ((Get-Item $PackVfsCr).LastWriteTimeUtc -gt (Get-Item $StdlibObj).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Packing Crystal stdlib + citrine/tools VFS -> stdlib_vfs_blob.o..." -ForegroundColor Cyan
  $env:CRYSTAL_PATH = "$CrystalRepo\src"
  Invoke-NativeChecked {
    & $CrystalBin run "$PackVfsCr" -- "$CrystalRepo\src" "$RepoRoot" "$StdlibZip" "$StdlibBlobC"
  } "pack_stdlib_vfs.cr failed"
  Invoke-NativeChecked {
    & $Emcc -Os -ffunction-sections -fdata-sections -c "$StdlibBlobC" -o "$StdlibObj"
  } "Compiling stdlib_vfs_blob.o failed"
}

$LldBridgeSrc = Join-Path $RepoRoot "c_src\lld_bridge.cpp"
$LldBridgeObj = Join-Path $BuildDir "lld_bridge.o"
if ($Force -or (-not (Test-Path $LldBridgeObj)) -or ((Get-Item $LldBridgeSrc).LastWriteTimeUtc -gt (Get-Item $LldBridgeObj).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Compiling c_src/lld_bridge.cpp..." -ForegroundColor Cyan
  Invoke-NativeChecked {
    & $Empp -Os -std=c++17 -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections `
      -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS `
      "-I$LlvmSrc\llvm\include" "-I$LlvmSrc\lld\include" `
      "-I$LlvmEmscriptenBuild\include" "-I$LlvmEmscriptenBuild\tools\lld\include" `
      -c "$LldBridgeSrc" -o "$LldBridgeObj"
  } "Compiling lld_bridge.o failed"
}

$CcBridgeSrc = Join-Path $RepoRoot "c_src\citrine_cc_bridge.cpp"
$CcVfsHdr = Join-Path $RepoRoot "c_src\ps2_freestanding_vfs.h"
$CcBridgeObj = Join-Path $BuildDir "citrine_cc_bridge.o"
if ($Force -or (-not (Test-Path $CcBridgeObj)) -or ((Get-Item $CcBridgeSrc).LastWriteTimeUtc -gt (Get-Item $CcBridgeObj).LastWriteTimeUtc) -or ((Get-Item $CcVfsHdr).LastWriteTimeUtc -gt (Get-Item $CcBridgeObj).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Compiling c_src/citrine_cc_bridge.cpp..." -ForegroundColor Cyan
  Invoke-NativeChecked {
    & $Empp -Os -std=c++17 -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections `
      -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS `
      "-I$RepoRoot\c_src" `
      "-I$LlvmSrc\llvm\include" "-I$LlvmEmscriptenBuild\include" `
      "-I$LlvmSrc\clang\include" "-I$LlvmEmscriptenBuild\tools\clang\include" `
      -c "$CcBridgeSrc" -o "$CcBridgeObj"
  } "Compiling citrine_cc_bridge.o failed"
}

$ToolCompSrc = Join-Path $RepoRoot "src\citrine\web\citrine_tool_compiler.cr"
$ToolCompObj = Join-Path $BuildDir "citrine_tool_compiler.o"
if ($Force -or (-not (Test-Path $ToolCompObj)) -or ((Get-Item $ToolCompSrc).LastWriteTimeUtc -gt (Get-Item $ToolCompObj).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Cross-compiling citrine_tool_compiler.cr -> citrine_tool_compiler.o..." -ForegroundColor Cyan
  $CompilerCPath = "$CrystalRepo\src"
  if ((Test-Path "$CrystalRepo\lib\markd") -and (Test-Path "$CrystalRepo\lib\sanitize")) {
    $CompilerCPath = "$CrystalRepo\lib;$CompilerCPath"
  } elseif (Test-Path "Z:\wavellite\build\compiler_deps\lib") {
    $CompilerCPath = "Z:\wavellite\build\compiler_deps\lib;$CompilerCPath"
  } else {
    $CompilerDepsDir = Join-Path $BuildDir "compiler_deps"
    if (-not (Test-Path "$CompilerDepsDir\lib\markd")) {
      New-Item -ItemType Directory -Force -Path $CompilerDepsDir | Out-Null
      @"
name: citrine_tool_compiler_deps
version: 0.1.0
dependencies:
  markd:
    github: icyleaf/markd
    version: ~> 0.6.0
  sanitize:
    github: straight-shoota/sanitize
    commit: 75c141b619c77956e88f557149566cd28876398b
"@ | Set-Content -Path "$CompilerDepsDir\shard.yml" -Encoding UTF8
      Push-Location $CompilerDepsDir
      try { shards install --skip-postinstall } finally { Pop-Location }
    }
    $CompilerCPath = "$CompilerDepsDir\lib;$CompilerCPath"
  }

  $env:CRYSTAL_HAS_WRAPPER = "true"
  $env:CRYSTAL_PATH = $CompilerCPath
  $env:CRYSTAL_CONFIG_TARGET = "wasm32-unknown-emscripten"
  $env:CRYSTAL_CACHE_DIR = Join-Path $BuildDir "crystal_cache_tool_compiler"
  $env:LLVM_CONFIG = "echo"
  $env:LLVM_VERSION = "24.0.0git"
  $env:LLVM_TARGETS = "WebAssembly"
  $env:LLVM_LDFLAGS = " "
  try {
    Invoke-NativeChecked {
      & $CrystalBin build `
        --cross-compile `
        "--target=wasm32-unknown-emscripten" `
        "--mattr=+mutable-globals,+bulk-memory,+sign-ext,+nontrapping-fptoint" `
        --single-module --release --no-debug `
        -Dweb -Dwithout_mt -Dwithout_main -Dno_crash_handler `
        -Dstrict_multi_assign -Dpreview_overload_order -Di_know_what_im_doing `
        -Dwithout_interpreter -Dwithout_libxml2 -Dwithout_openssl -Dwithout_iconv `
        "$ToolCompSrc" -o "$BuildDir\citrine_tool_compiler"
    } "Cross-compiling citrine_tool_compiler.cr failed"
  } finally {
    Remove-Item Env:CRYSTAL_CONFIG_TARGET -ErrorAction SilentlyContinue
    Remove-Item Env:LLVM_CONFIG -ErrorAction SilentlyContinue
    Remove-Item Env:LLVM_LDFLAGS -ErrorAction SilentlyContinue
  }
}

$ToolCompJs = Join-Path $WebWasmDir "citrine_tool_compiler.js"
$ToolCompRawWasm = Join-Path $WebWasmDir "citrine_tool_compiler.wasm"
$ToolCompGzWasm = Join-Path $WebWasmDir "citrine_tool_compiler.wasm.gz"

if ($Force -or (-not (Test-Path $ToolCompGzWasm)) -or ((Get-Item $ToolCompObj).LastWriteTimeUtc -gt (Get-Item $ToolCompGzWasm).LastWriteTimeUtc) -or ((Get-Item $StdlibObj).LastWriteTimeUtc -gt (Get-Item $ToolCompGzWasm).LastWriteTimeUtc) -or ((Get-Item $CcBridgeObj).LastWriteTimeUtc -gt (Get-Item $ToolCompGzWasm).LastWriteTimeUtc)) {
  Write-Host "[CitrineWebBuild] Linking citrine_tool_compiler.wasm.gz (LLVM 24 + Clang 24 MIPS + lldWasm)..." -ForegroundColor Cyan
  $LlvmArchives = Get-ChildItem "$LlvmEmscriptenBuild\lib\libLLVM*.a", "$LlvmEmscriptenBuild\lib\liblld*.a", "$LlvmEmscriptenBuild\lib\libclang*.a" |
    Where-Object {
      $_.Name -notmatch "WindowsManifest|WindowsDriver|LibDriver|DlltoolDriver|lldCOFF|lldELF|lldMachO|lldMinGW|Exegesis|ExecutionEngine|Interpreter|MCJIT|Orc|JITLink|XRay|clangStaticAnalyzer|clangARCMigrate|clangCrossTU|clangExtractAPI|clangFormat|clangHandleCXX|clangHandleLLVM|clangIndex|clangInstallAPI|clangInterpreter|clangRewrite|clangTooling|clangTransformer|clangDynamicASTMatchers"
    } |
    ForEach-Object { "`"$($_.FullName.Replace('\', '/'))`"" }

  $ToolRsp = Join-Path $BuildDir "link_tool_compiler.rsp"
  (@(
    "-O0",
    "-sASSERTIONS=0",
    "--profiling-funcs",
    "-fwasm-exceptions",
    "-sWASM_LEGACY_EXCEPTIONS=1",
    "-sSUPPORT_LONGJMP=wasm",
    "-sENVIRONMENT=worker,node",
    "-sMODULARIZE=1",
    "-sEXPORT_NAME=WavelliteCompilerModule",
    "-sINCOMING_MODULE_JS_API=wasmBinary,locateFile,print,printErr,preRun",
    "-sINVOKE_RUN=0",
    "-sNO_EXIT_RUNTIME=1",
    "-sALLOW_MEMORY_GROWTH=1",
    "-sINITIAL_MEMORY=134217728",
    "-sMAXIMUM_MEMORY=2147483648",
    "-sSTACK_SIZE=16777216",
    "-sFILESYSTEM=1",
    "-sFORCE_FILESYSTEM=1",
    "-sERROR_ON_UNDEFINED_SYMBOLS=0",
    "-sBINARYEN_EXTRA_PASSES=--strip-debug,--strip-producers",
    "-sEXPORTED_FUNCTIONS=_wavellite_compiler_wasm_init,_wavellite_compiler_wasm_build,_wavellite_compiler_wasm_format,_wavellite_compiler_version,_wavellite_lld_link,_citrine_cc_compile_mips_obj,_citrine_cc_free,_citrine_cc_version,_malloc,_free",
    "-sEXPORTED_RUNTIME_METHODS=ccall,cwrap,FS,UTF8ToString,stringToUTF8,lengthBytesUTF8,HEAPU8,HEAP32,HEAPU32",
    "-Wl,--gc-sections",
    "`"$($ToolCompObj.Replace('\', '/'))`"",
    "`"$($LldBridgeObj.Replace('\', '/'))`"",
    "`"$($CcBridgeObj.Replace('\', '/'))`"",
    "`"$($StdlibObj.Replace('\', '/'))`"",
    "`"$("$KitStage\libgc.a".Replace('\', '/'))`"",
    "`"$("$KitStage\libpcre2-8.a".Replace('\', '/'))`"",
    "`"$("$KitStage\libz.a".Replace('\', '/'))`""
  ) + $LlvmArchives + @(
    "-o", "`"$($ToolCompJs.Replace('\', '/'))`""
  )) -join "`n" | Set-Content -Path $ToolRsp -Encoding ASCII

  Invoke-NativeChecked { & $Empp "@$ToolRsp" } "Linking citrine_tool_compiler.wasm failed"
  Compress-GzipFile $ToolCompRawWasm $ToolCompGzWasm
  Move-Item -Force $ToolCompRawWasm (Join-Path $BuildDir "citrine_tool_compiler.wasm")
}

# 6. Write `web/wasm/wasm_manifest.json`
$StudioSha16 = (Get-FileHash -Algorithm SHA256 $StudioGzWasm).Hash.ToLowerInvariant().Substring(0, 16)
$ToolCompSha16 = (Get-FileHash -Algorithm SHA256 $ToolCompGzWasm).Hash.ToLowerInvariant().Substring(0, 16)
$ToolHostSha16 = (Get-FileHash -Algorithm SHA256 $ToolHostWasm).Hash.ToLowerInvariant().Substring(0, 16)
$KitSha16 = (Get-FileHash -Algorithm SHA256 $WebLinkKitZip).Hash.ToLowerInvariant().Substring(0, 16)

$Manifest = @{
  studioSha256 = $StudioSha16
  studioGzBytes = (Get-Item $StudioGzWasm).Length
  toolCompilerSha256 = $ToolCompSha16
  toolCompilerGzBytes = (Get-Item $ToolCompGzWasm).Length
  toolHostSha256 = $ToolHostSha16
  toolHostBytes = (Get-Item $ToolHostWasm).Length
  kitSha256 = $KitSha16
  hasGzip = $true
  builtAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
}
($Manifest | ConvertTo-Json -Depth 4) | Set-Content -Path (Join-Path $WebWasmDir "wasm_manifest.json") -Encoding UTF8

# 7. Hydrate External Example Shards (`examples/*/*/shard.yml`) & Generate 124-Example + CC0 Starter Asset Catalog
Get-ChildItem -Path (Join-Path $RepoRoot "examples") -Recurse -Depth 2 -Filter "shard.yml" -ErrorAction SilentlyContinue | ForEach-Object {
  $ExDir = $_.Directory.FullName
  if (-not (Test-Path (Join-Path $ExDir "lib"))) {
    Write-Host "[CitrineWebBuild] Hydrating external example shard in $ExDir..." -ForegroundColor Cyan
    Push-Location $ExDir
    try {
      Invoke-NativeChecked { shards install --skip-postinstall } "shards install failed in $ExDir"
    } finally {
      Pop-Location
    }
  }
}

Invoke-NativeChecked {
  & $NodeExe "$RepoRoot\scripts\generate_web_catalog.mjs" "$WebDir"
} "generate_web_catalog.mjs failed"

$HostCrystal = if (Get-Command crystal.exe -ErrorAction SilentlyContinue) { (Get-Command crystal.exe).Source } else { $CrystalBin }
Invoke-NativeChecked {
  & $HostCrystal run "$RepoRoot\scripts\generate_citrine_docs.cr" -- "$WebDir"
} "generate_citrine_docs.cr failed"

# 7b. Stage Standalone GPL-3.0 TabStationToo (`pcsx2-wasm`) Bundle into `web/emulator/`
$Pcsx2CacheDir = if ($env:CITRINE_PCSX2_WASM_DIR) { $env:CITRINE_PCSX2_WASM_DIR } else { "C:\SolVinCache\tools\pcsx2-wasm" }
$LocalTabStationDist = "Z:\tabstationtoo\dist\citrine-emulator"
$WebEmulatorDir = Join-Path $WebDir "emulator"

if ((Test-Path (Join-Path $LocalTabStationDist "pcsx2-wasm.wasm")) -and (Test-Path (Join-Path $LocalTabStationDist "host.html"))) {
  $Pcsx2SourceDir = $LocalTabStationDist
} elseif ((Test-Path (Join-Path $Pcsx2CacheDir "pcsx2-wasm.wasm")) -and (Test-Path (Join-Path $Pcsx2CacheDir "host.html"))) {
  $Pcsx2SourceDir = $Pcsx2CacheDir
} elseif (Test-Path "Z:\tabstationtoo\scripts\build_pcsx2_wasm.ps1") {
  Write-Host "[CitrineWebBuild] Building TabStationToo pcsx2-wasm bundle from Z:\tabstationtoo..." -ForegroundColor Cyan
  Invoke-NativeChecked {
    powershell -ExecutionPolicy Bypass -File "Z:\tabstationtoo\scripts\build_pcsx2_wasm.ps1"
  } "build_pcsx2_wasm.ps1 failed"
  $Pcsx2SourceDir = $LocalTabStationDist
} else {
  throw "TabStationToo pcsx2-wasm bundle not found at $Pcsx2CacheDir or $LocalTabStationDist"
}

if (Test-Path $WebEmulatorDir) { Remove-Item -Recurse -Force $WebEmulatorDir }
New-Item -ItemType Directory -Force -Path $WebEmulatorDir | Out-Null
Copy-Item -Force -Recurse "$Pcsx2SourceDir\*" "$WebEmulatorDir\"

# Ensure Slot 1 8 MB PS2 Memory Card (`8,650,752` bytes with ECC = 0xFF) and Browser Local Timezone NVRAM are pre-allocated in MEMFS
$HostJsPath = Join-Path $WebEmulatorDir "host.js"
if (Test-Path $HostJsPath) {
  $HostJsTxt = [System.IO.File]::ReadAllText($HostJsPath).Replace("`r`n", "`n")
  if (-not $HostJsTxt.Contains("PS2_RAW_CARD_BYTES")) {
    $OldMcBlock = "      if (existing && existing.byteLength >= 8 * 1024 * 1024) {`n        M.FS.writeFile(``/memcards/`${MEMCARD_FILE}``, new Uint8Array(existing));`n      }`n    } catch (_) {}"
    $NewMcBlock = "      if (existing && existing.byteLength === 8650752) {`n        M.FS.writeFile(``/memcards/`${MEMCARD_FILE}``, new Uint8Array(existing));`n      } else {`n        const PS2_RAW_CARD_BYTES = 8650752;`n        M.FS.writeFile(``/memcards/`${MEMCARD_FILE}``, new Uint8Array(PS2_RAW_CARD_BYTES).fill(0xff));`n      }`n    } catch (_) {`n      M.FS.writeFile(``/memcards/`${MEMCARD_FILE}``, new Uint8Array(8650752).fill(0xff));`n    }"
    if ($HostJsTxt.Contains($OldMcBlock)) {
      $HostJsTxt = $HostJsTxt.Replace($OldMcBlock, $NewMcBlock)
      $HostJsTxt = $HostJsTxt.Replace(
        "          clearTimeout(memcardSyncTimer);`n          memcardSyncTimer = setTimeout(() => flushSlot1MemoryCard(), 1500);",
        "          if (!memcardSyncTimer) { memcardSyncTimer = setTimeout(() => { memcardSyncTimer = 0; flushSlot1MemoryCard(); }, 1500); }"
      )
    }
  }
  if (-not $HostJsTxt.Contains("writeHostTimezoneNvm")) {
    $NvmHelper = "  function writeHostTimezoneNvm(fs, biosFilename) {`n    try {`n      const stem = String(biosFilename).replace(/\.[^.]+`$/, '');`n      const nvm = new Uint8Array(1024);`n      const ilink = [0x00, 0xac, 0xff, 0xff, 0xff, 0xff, 0xb9, 0x86, 0x00, 0x18];`n      nvm.set(ilink, 0x1c0);`n      nvm.set(ilink, 0x1e0);`n      const tzMin = (-new Date().getTimezoneOffset()) & 0x7ff;`n      for (const cfg1 of [0x300, 0x2b0]) {`n        nvm[cfg1 + 0x10] = 0x30;`n        nvm[cfg1 + 0x11] = 0x21;`n        nvm[cfg1 + 0x12] = (tzMin >> 8) & 0x07;`n        nvm[cfg1 + 0x13] = tzMin & 0xff;`n        nvm[cfg1 + 0x15] = 0x70;`n        nvm[cfg1 + 0x1f] = 0x41;`n      }`n      fs.writeFile(``/bios/`${stem}.nvm``, nvm);`n    } catch (_) {}`n  }`n`n  function installBiosBytes(bytes, rawName) {"
    $HostJsTxt = $HostJsTxt.Replace("  function installBiosBytes(bytes, rawName) {", $NvmHelper)
    $HostJsTxt = $HostJsTxt.Replace(
      "      window.Module.FS.writeFile(``/bios/`${meta.filename}``, bytes);",
      "      window.Module.FS.writeFile(``/bios/`${meta.filename}``, bytes);`n      writeHostTimezoneNvm(window.Module.FS, meta.filename);"
    )
    $HostJsTxt = $HostJsTxt.Replace(
      "          M.FS.writeFile(``/bios/`${pendingBiosInstall.meta.filename}``, pendingBiosInstall.bytes);",
      "          M.FS.writeFile(``/bios/`${pendingBiosInstall.meta.filename}``, pendingBiosInstall.bytes);`n          writeHostTimezoneNvm(M.FS, pendingBiosInstall.meta.filename);"
    )
  }
  [System.IO.File]::WriteAllText($HostJsPath, $HostJsTxt)
}

# 8. Stage `dist/studio/` and package `dist/citrine-web.zip`
if (Test-Path $DistDir) { Remove-Item -Recurse -Force $DistDir }
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
Copy-Item -Force -Recurse "$WebDir\*" "$DistDir\"
New-Item -ItemType File -Force -Path "$DistDir\.nojekyll" | Out-Null

$ZipOut = Join-Path $RepoRoot "dist\citrine-web.zip"
if (Test-Path $ZipOut) { Remove-Item -Force $ZipOut }
[System.IO.Compression.ZipFile]::CreateFromDirectory($DistDir, $ZipOut, [System.IO.Compression.CompressionLevel]::Optimal, $false)

Write-Host "`n=== Citrine Web Studio Built Successfully ===" -ForegroundColor Green
Write-Host ("  Studio WASM:        {0:N2} MB (.wasm.gz)" -f ((Get-Item $StudioGzWasm).Length / 1MB))
Write-Host ("  Tool Compiler WASM: {0:N2} MB (.wasm.gz)" -f ((Get-Item $ToolCompGzWasm).Length / 1MB))
Write-Host ("  Tool Host WASM:     {0:N2} MB (.wasm)" -f ((Get-Item $ToolHostWasm).Length / 1MB))
Write-Host ("  Release Bundle:     {0:N2} MB ({1})" -f ((Get-Item $ZipOut).Length / 1MB), $ZipOut)
