# =============================================================================
# Citrine In-Process Clang 24 + LLVM 24 MIPS R5900 Builder (Windows & WASM)
# =============================================================================
# Builds:
#   1. Native Windows x86_64:
#      `c_src/lib/windows-x86_64/citrine_cc.dll` (+ `bin/citrine_cc.dll` & `.lib`)
#   2. WebAssembly (`wasm32-emscripten`):
#      `C:\SolVinCache\tools\llvm-24-emscripten\lib\libLLVMMips*.a` + `libclang*.a`
#      and `c_src/build/web/citrine_cc_bridge.o`
# =============================================================================
param(
  [switch]$NativeOnly,
  [switch]$WasmOnly
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$LlvmSrc = if ($env:CITRINE_LLVM_SRC) { $env:CITRINE_LLVM_SRC } else { "C:\SolVinCache\tools\llvm-24-src" }
$LlvmNativeBuild = Join-Path $LlvmSrc "build"
$LlvmWasmBuild = if ($env:CITRINE_LLVM_EMSCRIPTEN_BUILD) { $env:CITRINE_LLVM_EMSCRIPTEN_BUILD } else { "C:\SolVinCache\tools\llvm-24-emscripten" }
$EmsdkRoot = if ($env:EMSDK) { $env:EMSDK } else { "C:\SolVinCache\tools\emsdk" }

$VsRoot = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools"
$VcVars = Join-Path $VsRoot "VC\Auxiliary\Build\vcvars64.bat"
$CmakeExe = Join-Path $VsRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
$NinjaExe = Join-Path $VsRoot "Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
$PyExe = (Get-ChildItem -Path "$EmsdkRoot\python" -Recurse -Filter "python.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName

if (-not (Test-Path (Join-Path $LlvmSrc "clang\CMakeLists.txt"))) {
  Write-Host "[CitrineCC] Enabling clang in $LlvmSrc sparse-checkout..." -ForegroundColor Cyan
  git -C $LlvmSrc sparse-checkout add clang
  if ($LASTEXITCODE -ne 0) { throw "git sparse-checkout add clang failed" }
}

$ClangTargets = @(
  "LLVMMipsCodeGen",
  "LLVMMipsAsmParser",
  "LLVMMipsDesc",
  "LLVMMipsInfo",
  "clangBasic",
  "clangLex",
  "clangParse",
  "clangAST",
  "clangASTMatchers",
  "clangSema",
  "clangEdit",
  "clangAnalysis",
  "clangSupport",
  "clangAPINotes",
  "clangSerialization",
  "clangDriver",
  "clangCodeGen",
  "clangFrontend"
)

if (-not $WasmOnly) {
  Write-Host "[CitrineCC] Configuring & building native Windows x86_64 Clang + LLVM Mips targets..." -ForegroundColor Cyan
  $WinOutDir = Join-Path $RepoRoot "c_src\lib\windows-x86_64"
  $BinOutDir = Join-Path $RepoRoot "bin"
  $ObjWorkDir = Join-Path $RepoRoot "c_src\build\win64"
  New-Item -ItemType Directory -Force -Path $WinOutDir, $BinOutDir, $ObjWorkDir | Out-Null

  $BridgeSrc = Join-Path $RepoRoot "c_src\citrine_cc_bridge.cpp"
  $BridgeObj = Join-Path $ObjWorkDir "citrine_cc_bridge.obj"
  $OutDll = Join-Path $WinOutDir "citrine_cc.dll"
  $OutImpLib = Join-Path $WinOutDir "citrine_cc.lib"

  $TargetStr = ($ClangTargets + @("clang-tblgen")) -join " "
  $BatPath = Join-Path $ObjWorkDir "build_native_cc.bat"

  @"
@echo off
call "$VcVars"
if errorlevel 1 exit /b 1
"$CmakeExe" -G Ninja -S "$LlvmSrc\llvm" -B "$LlvmNativeBuild" ^
  -DCMAKE_MAKE_PROGRAM="$NinjaExe" ^
  -DPython3_EXECUTABLE="$PyExe" ^
  -DCMAKE_BUILD_TYPE=Release ^
  -DLLVM_TARGETS_TO_BUILD="X86;AArch64;WebAssembly;Mips" ^
  -DLLVM_ENABLE_PROJECTS="lld;clang" ^
  -DCLANG_ENABLE_CIR=OFF ^
  -DCLANG_ENABLE_STATIC_ANALYZER=OFF ^
  -DCLANG_ENABLE_ARCMT=OFF ^
  -DCLANG_BUILD_TOOLS=OFF ^
  -DLLVM_INCLUDE_BENCHMARKS=OFF ^
  -DLLVM_INCLUDE_DOCS=OFF ^
  -DLLVM_INCLUDE_TESTS=OFF ^
  -DLLVM_INCLUDE_EXAMPLES=OFF ^
  -DLLVM_ENABLE_ZSTD=OFF ^
  -DLLVM_ENABLE_ZLIB=OFF ^
  -DLLVM_ENABLE_LIBXML2=OFF
if errorlevel 1 exit /b 1
"$NinjaExe" -C "$LlvmNativeBuild" -j 12 $TargetStr
if errorlevel 1 exit /b 1
cl.exe /nologo /O2 /MD /EHsc /std:c++17 /GR- ^
  /D_CRT_SECURE_NO_WARNINGS /D__STDC_CONSTANT_MACROS /D__STDC_FORMAT_MACROS /D__STDC_LIMIT_MACROS ^
  /I"$RepoRoot\c_src" ^
  /I"$LlvmSrc\llvm\include" /I"$LlvmNativeBuild\include" ^
  /I"$LlvmSrc\clang\include" /I"$LlvmNativeBuild\tools\clang\include" ^
  /c "$BridgeSrc" /Fo"$BridgeObj"
if errorlevel 1 exit /b 1
link.exe /nologo /DLL /OPT:REF /OPT:ICF ^
  /EXPORT:citrine_cc_compile_mips_obj /EXPORT:citrine_cc_free /EXPORT:citrine_cc_version ^
  /OUT:"$OutDll" /IMPLIB:"$OutImpLib" ^
  "$BridgeObj" "$LlvmNativeBuild\lib\clang*.lib" "$LlvmNativeBuild\lib\LLVM*.lib" ^
  advapi32.lib shell32.lib ole32.lib uuid.lib bcrypt.lib ws2_32.lib ntdll.lib version.lib
if errorlevel 1 exit /b 1
"@ | Set-Content -Path $BatPath -Encoding ASCII

  cmd.exe /c "`"$BatPath`""
  if ($LASTEXITCODE -ne 0) { throw "Native citrine_cc.dll build failed (exit $LASTEXITCODE)" }

  Stop-Process -Name @("citrine") -Force -ErrorAction SilentlyContinue
  Copy-Item -Force $OutDll (Join-Path $BinOutDir "citrine_cc.dll")
  Write-Host "[CitrineCC] Built $OutDll ($([Math]::Round((Get-Item $OutDll).Length / 1MB, 2)) MB)" -ForegroundColor Green
}

if (-not $NativeOnly) {
  Write-Host "[CitrineCC] Configuring & building WebAssembly (Emscripten) Clang + LLVM Mips static archives..." -ForegroundColor Cyan
  $ClangTblgen = (Join-Path $LlvmNativeBuild "bin\clang-tblgen.exe").Replace('\', '/')
  $LlvmTblgen = (Join-Path $LlvmNativeBuild "bin\llvm-tblgen.exe").Replace('\', '/')
  if (-not (Test-Path $ClangTblgen)) {
    throw "Native clang-tblgen.exe missing at $ClangTblgen; run without -WasmOnly first."
  }

  $NodeExe = (Get-ChildItem -Path "$EmsdkRoot\node" -Recurse -Filter "node.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
  $Emcmake = if (Test-Path "$EmsdkRoot\upstream\emscripten\emcmake.exe") { "$EmsdkRoot\upstream\emscripten\emcmake.exe" } else { "$EmsdkRoot\upstream\emscripten\emcmake.bat" }
  $Empp = if (Test-Path "$EmsdkRoot\upstream\emscripten\em++.exe") { "$EmsdkRoot\upstream\emscripten\em++.exe" } else { "$EmsdkRoot\upstream\emscripten\em++.bat" }
  $env:EMSDK = $EmsdkRoot
  $env:EMSDK_PYTHON = $PyExe
  $env:PATH = "$EmsdkRoot\upstream\emscripten;$EmsdkRoot\upstream\bin;$(Split-Path $NodeExe);$(Split-Path $PyExe);$(Split-Path $CmakeExe);$(Split-Path $NinjaExe);$env:PATH"

  & $Emcmake $CmakeExe -G Ninja -S "$LlvmSrc\llvm" -B "$LlvmWasmBuild" `
    "-DCMAKE_MAKE_PROGRAM=$NinjaExe" `
    "-DPython3_EXECUTABLE=$PyExe" `
    "-DCMAKE_CROSSCOMPILING_EMULATOR=$NodeExe" `
    "-DLLVM_TABLEGEN=$LlvmTblgen" `
    "-DCLANG_TABLEGEN=$ClangTblgen" `
    -DCMAKE_BUILD_TYPE=Release `
    "-DLLVM_TARGETS_TO_BUILD=WebAssembly;Mips" `
    "-DLLVM_ENABLE_PROJECTS=lld;clang" `
    -DCLANG_ENABLE_CIR=OFF `
    -DCLANG_ENABLE_STATIC_ANALYZER=OFF `
    -DCLANG_ENABLE_ARCMT=OFF `
    -DCLANG_BUILD_TOOLS=OFF `
    -DLLVM_INCLUDE_BENCHMARKS=OFF `
    -DLLVM_INCLUDE_DOCS=OFF `
    -DLLVM_INCLUDE_TESTS=OFF `
    -DLLVM_INCLUDE_EXAMPLES=OFF `
    -DLLVM_ENABLE_ZSTD=OFF `
    -DLLVM_ENABLE_ZLIB=OFF `
    -DLLVM_ENABLE_LIBXML2=OFF `
    -DLLVM_ENABLE_THREADS=OFF
  if ($LASTEXITCODE -ne 0) { throw "Emscripten CMake configure failed" }

  & $NinjaExe -C $LlvmWasmBuild -j 12 @ClangTargets
  if ($LASTEXITCODE -ne 0) { throw "Emscripten Ninja build of Clang + Mips archives failed" }

  # Ensure CrashRecoveryContext.cpp.o inside libLLVMSupport.a uses Wasm EH longjmp (-fwasm-exceptions -sSUPPORT_LONGJMP=wasm)
  # rather than JS invoke_* wrappers, matching citrine_tool_compiler.wasm's link configuration.
  $Emar = Join-Path $EmsdkRoot "upstream\bin\llvm-ar.exe"
  $CrcSrc = Join-Path $LlvmSrc "llvm\lib\Support\CrashRecoveryContext.cpp"
  $CrcObj = Join-Path $LlvmWasmBuild "lib\Support\CMakeFiles\LLVMSupport.dir\CrashRecoveryContext.cpp.o"
  $SupportLib = Join-Path $LlvmWasmBuild "lib\libLLVMSupport.a"
  & $Empp -Os -std=c++17 -fno-rtti -ffunction-sections -fdata-sections `
    -fwasm-exceptions -sWASM_LEGACY_EXCEPTIONS=1 -sSUPPORT_LONGJMP=wasm `
    -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS `
    "-I$LlvmSrc\llvm\include" "-I$LlvmWasmBuild\include" `
    -c "$CrcSrc" -o "$CrcObj"
  if ($LASTEXITCODE -ne 0) { throw "Emscripten Wasm-EH compile of CrashRecoveryContext.cpp.o failed" }
  & $Emar r "$SupportLib" "$CrcObj"
  if ($LASTEXITCODE -ne 0) { throw "emar update of libLLVMSupport.a failed" }

  $WebBuildDir = Join-Path $RepoRoot "c_src\build\web"
  New-Item -ItemType Directory -Force -Path $WebBuildDir | Out-Null
  $BridgeSrc = Join-Path $RepoRoot "c_src\citrine_cc_bridge.cpp"
  $BridgeWasmObj = Join-Path $WebBuildDir "citrine_cc_bridge.o"

  & $Empp -Os -std=c++17 -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections `
    -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS `
    "-I$RepoRoot\c_src" `
    "-I$LlvmSrc\llvm\include" "-I$LlvmWasmBuild\include" `
    "-I$LlvmSrc\clang\include" "-I$LlvmWasmBuild\tools\clang\include" `
    -c "$BridgeSrc" -o "$BridgeWasmObj"
  if ($LASTEXITCODE -ne 0) { throw "Emscripten compile of citrine_cc_bridge.o failed" }

  Write-Host "[CitrineCC] Built Emscripten libclang*.a + libLLVMMips*.a + citrine_cc_bridge.o!" -ForegroundColor Green
}
