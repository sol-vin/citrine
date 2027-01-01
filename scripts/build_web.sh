#!/usr/bin/env bash
# =============================================================================
# Citrine Web Studio — Dual-Engine WebAssembly Build Script (Linux / macOS CI)
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CRYSTAL_REPO="${CITRINE_CRYSTAL_REPO:-${REPO_ROOT}/../crystal}"
CRYSTAL_BIN="${CITRINE_CRYSTAL_BIN:-${CRYSTAL_WASM_BIN:-${CRYSTAL_REPO}/.build/crystal}}"
CRYSTAL_SRC="${CITRINE_CRYSTAL_SRC:-${CRYSTAL_WASM_PATH:-${CRYSTAL_REPO}/src}}"
LLVM_EMSCRIPTEN_BUILD="${CITRINE_LLVM_EMSCRIPTEN_BUILD:-/opt/llvm-24-emscripten}"
WASM_DEPS="${CITRINE_WASM_DEPS:-/opt/wasm-deps/nothreads}"

BUILD_DIR="${REPO_ROOT}/c_src/build/web"
WEB_DIR="${REPO_ROOT}/web"
WEB_WASM_DIR="${WEB_DIR}/wasm"
DIST_DIR="${REPO_ROOT}/dist/studio"
mkdir -p "${BUILD_DIR}" "${WEB_WASM_DIR}" "${DIST_DIR}"

if [ -d "${LLVM_EMSCRIPTEN_BUILD}/sdk_headers/llvm/include" ] && [ -d "${LLVM_EMSCRIPTEN_BUILD}/sdk_headers/clang/include" ]; then
  LLVM_INC_DIR="${LLVM_EMSCRIPTEN_BUILD}/sdk_headers/llvm/include"
  LLD_INC_DIR="${LLVM_EMSCRIPTEN_BUILD}/sdk_headers/lld/include"
  CLANG_INC_DIR="${LLVM_EMSCRIPTEN_BUILD}/sdk_headers/clang/include"
else
  LLVM_SRC="${CITRINE_LLVM_SRC:-${BUILD_DIR}/llvm-24-src}"
  if [ ! -d "${LLVM_SRC}/llvm/include" ] || [ ! -d "${LLVM_SRC}/lld/include" ] || [ ! -d "${LLVM_SRC}/clang/include" ]; then
    rm -rf "${LLVM_SRC}"
    git clone --depth 1 --filter=blob:none --sparse https://github.com/llvm/llvm-project.git "${LLVM_SRC}"
    git -C "${LLVM_SRC}" sparse-checkout set llvm/include lld/include clang/include
  fi
  LLVM_INC_DIR="${LLVM_SRC}/llvm/include"
  LLD_INC_DIR="${LLVM_SRC}/lld/include"
  CLANG_INC_DIR="${LLVM_SRC}/clang/include"
fi

MEDIA_WASM_A="${REPO_ROOT}/lib/libffmpeg/rsrc/wasm32-emscripten/libffmpeg_crystal.a"
if [ ! -f "${MEDIA_WASM_A}" ]; then
  HOST_CR="$(command -v crystal 2>/dev/null || echo "${CRYSTAL_BIN}")"
  LIBFFMPEG_WITH_WASM=1 "${HOST_CR}" run "${REPO_ROOT}/lib/libffmpeg/scripts/postinstall.cr"
fi

KIT_STAGE="${BUILD_DIR}/web_link_kit_stage"
mkdir -p "${KIT_STAGE}"
for lib in libgc.a libpcre2-8.a; do
  cp -f "${WASM_DEPS}/${lib}" "${KIT_STAGE}/${lib}"
done
if [ -f "${WASM_DEPS}/libyaml.a" ]; then
  cp -f "${WASM_DEPS}/libyaml.a" "${KIT_STAGE}/libyaml.a"
else
  YAML_SRC="${BUILD_DIR}/libyaml-src"
  YAML_BLD="${BUILD_DIR}/libyaml-build"
  if [ ! -d "${YAML_SRC}" ]; then
    git clone --depth 1 --branch 0.2.5 https://github.com/yaml/libyaml.git "${YAML_SRC}"
  fi
  emcmake cmake -S "${YAML_SRC}" -B "${YAML_BLD}" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    "-DCMAKE_C_FLAGS=-fPIC -fwasm-exceptions"
  cmake --build "${YAML_BLD}" --target yaml -j"$(nproc 2>/dev/null || echo 4)"
  FOUND_YAML="$(find "${YAML_BLD}" -name 'libyaml.a' | head -n 1)"
  cp -f "${FOUND_YAML}" "${KIT_STAGE}/libyaml.a"
fi

if [ -f "${WASM_DEPS}/libz.a" ]; then
  cp -f "${WASM_DEPS}/libz.a" "${KIT_STAGE}/libz.a"
else
  EM_CACHE="$(em-config CACHE)"
  EM_ZLIB="${EM_CACHE}/sysroot/lib/wasm32-emscripten/pic/libz.a"
  if [ ! -f "${EM_ZLIB}" ]; then
    embuilder build zlib --pic
  fi
  cp -f "${EM_ZLIB}" "${KIT_STAGE}/libz.a"
fi
(cd "${KIT_STAGE}" && zip -q -r "${WEB_WASM_DIR}/web_link_kit.zip" .)

# 1. Engine 1: citrine_studio.wasm.gz
emcc -O2 -fPIC -fwasm-exceptions -c "${REPO_ROOT}/c_src/citrine_studio_host.c" -o "${BUILD_DIR}/citrine_studio_host.o"

SHARD_PATHS=""
for sh in opal carbon jasper cradare2 fluorite libffmpeg; do
  if [ -d "${REPO_ROOT}/lib/${sh}/src" ]; then
    SHARD_PATHS="${SHARD_PATHS}:${REPO_ROOT}/lib/${sh}/src"
  fi
done

CRYSTAL_HAS_WRAPPER=true \
CRYSTAL_PATH="${REPO_ROOT}/src/citrine/web/wasm_stdlib_shims:${REPO_ROOT}/src${SHARD_PATHS}:${CRYSTAL_SRC}" \
CRYSTAL_CONFIG_TARGET="wasm32-unknown-emscripten" \
CRYSTAL_CACHE_DIR="${BUILD_DIR}/crystal_cache_studio" \
"${CRYSTAL_BIN}" build \
  --cross-compile \
  --target=wasm32-unknown-emscripten \
  --mattr=+mutable-globals,+bulk-memory,+sign-ext,+nontrapping-fptoint \
  --single-module --release --no-debug \
  -Dweb -Dwithout_mt -Dwithout_main -Dno_crash_handler \
  -Dwithout_interpreter -Dwithout_libxml2 -Dwithout_openssl -Dwithout_iconv \
  "${REPO_ROOT}/src/citrine/web/citrine_studio_wasm.cr" -o "${BUILD_DIR}/citrine_studio_wasm"

emcc \
  -O2 -sASSERTIONS=0 -fwasm-exceptions -sWASM_LEGACY_EXCEPTIONS=1 -sUSE_ZLIB=1 \
  -sENVIRONMENT=worker,node -sMODULARIZE=1 -sEXPORT_NAME=CitrineStudioModule \
  -sINCOMING_MODULE_JS_API=wasmBinary,locateFile,print,printErr,preRun \
  -sINVOKE_RUN=0 -sNO_EXIT_RUNTIME=1 -sALLOW_MEMORY_GROWTH=1 \
  -sINITIAL_MEMORY=67108864 -sMAXIMUM_MEMORY=2147483648 -sSTACK_SIZE=8388608 \
  -sFILESYSTEM=1 -sFORCE_FILESYSTEM=1 -sERROR_ON_UNDEFINED_SYMBOLS=0 \
  -sEXPORTED_FUNCTIONS=_citrine_studio_wasm_init,_citrine_studio_wasm_version,_citrine_studio_wasm_format,_citrine_studio_wasm_compile,_citrine_studio_wasm_build_iso,_citrine_studio_wasm_convert_asset,_citrine_studio_wasm_inspect_asset,_citrine_studio_wasm_extract_docs,_citrine_studio_wasm_run_cli,_wavellite_flush_stdio,_malloc,_free \
  -sEXPORTED_RUNTIME_METHODS=ccall,cwrap,FS,UTF8ToString,stringToUTF8,lengthBytesUTF8,HEAPU8,HEAP32,HEAPU32 \
  -Wl,--gc-sections \
  "${BUILD_DIR}/citrine_studio_wasm.o" \
  "${BUILD_DIR}/citrine_studio_host.o" \
  "${MEDIA_WASM_A}" \
  "${KIT_STAGE}/libgc.a" "${KIT_STAGE}/libpcre2-8.a" "${KIT_STAGE}/libyaml.a" "${KIT_STAGE}/libz.a" \
  -o "${WEB_WASM_DIR}/citrine_studio.js"

gzip -9 -f "${WEB_WASM_DIR}/citrine_studio.wasm"

# 2. Engine 2 Host: citrine_tool_host.wasm (MAIN_MODULE=1)
EMCC_FORCE_STDLIBS=1 emcc "${REPO_ROOT}/c_src/citrine_tool_host.c" "${MEDIA_WASM_A}" \
  -I"${REPO_ROOT}/c_src" -I"${REPO_ROOT}/lib/libffmpeg/c_src" \
  -O2 -sASSERTIONS=0 -fwasm-exceptions -sWASM_LEGACY_EXCEPTIONS=1 -sUSE_ZLIB=1 \
  -sMAIN_MODULE=1 -sENVIRONMENT=worker,node -sMODULARIZE=1 -sEXPORT_NAME=CitrineToolHostModule \
  -sINCOMING_MODULE_JS_API=wasmBinary,locateFile,print,printErr,preRun \
  -sINVOKE_RUN=0 -sNO_EXIT_RUNTIME=1 -sALLOW_MEMORY_GROWTH=1 \
  -sINITIAL_MEMORY=67108864 -sMAXIMUM_MEMORY=1073741824 -sSTACK_SIZE=8388608 \
  -sFILESYSTEM=1 -sFORCE_FILESYSTEM=1 \
  -sEXPORTED_FUNCTIONS=_citrine_tool_host_media_keepalive,_citrine_tool_host_setenv,_ffmpeg_crystal_version,_ffmpeg_crystal_free,_ffmpeg_crystal_probe_json,_ffmpeg_crystal_decode_image_rgba,_ffmpeg_crystal_decode_image_memory_rgba,_ffmpeg_crystal_scale_rgba,_ffmpeg_crystal_encode_png_file,_ffmpeg_crystal_encode_png_memory,_ffmpeg_crystal_detect_opaque_crop,_ffmpeg_crystal_audio_open,_ffmpeg_crystal_audio_read_s16le,_ffmpeg_crystal_audio_close,_ffmpeg_crystal_video_open,_ffmpeg_crystal_video_read_frame,_ffmpeg_crystal_video_close,_ffmpeg_crystal_extract_subtitles_srt,_ffmpeg_crystal_transcode_mpeg2_m2v,_citrine_media_version,_citrine_media_free,_citrine_media_probe_json,_citrine_media_decode_image_rgba,_citrine_media_decode_image_memory_rgba,_citrine_media_encode_png_file,_citrine_media_detect_opaque_crop,_citrine_media_audio_open,_citrine_media_audio_read_s16le,_citrine_media_audio_close,_citrine_media_video_open,_citrine_media_video_read_frame,_citrine_media_video_close,_citrine_media_extract_subtitles_srt,_citrine_media_transcode_mpeg2_m2v,_wavellite_flush_stdio,_wavellite_stack_base,_wavellite_stack_end,_wavellite_pty_set_mode,_wavellite_pty_get_mode,_wavellite_pty_read,_wavellite_pty_has_ready,_wavellite_wait_ms,_wavellite_net_notify_port,_wavellite_net_poll_packet,_wavellite_net_ui_send,_wavellite_net_ui_close,_wavellite_http_fetch,_wavellite_ws_connect,_wavellite_ws_send,_wavellite_ws_close,_malloc,_free \
  -sEXPORTED_RUNTIME_METHODS=ENV,ccall,FS,LDSO,loadDynamicLibrary,UTF8ToString,stringToUTF8,lengthBytesUTF8,stackSave,stackRestore,stackAlloc,HEAP8,HEAPU8,HEAP32,HEAPU32,wasmMemory \
  -o "${WEB_WASM_DIR}/citrine_tool_host.js"

# 3. Engine 2 Compiler: citrine_tool_compiler.wasm.gz
CRYSTAL_PATH="${CRYSTAL_SRC}" "${CRYSTAL_BIN}" run "${REPO_ROOT}/scripts/pack_stdlib_vfs.cr" -- \
  "${CRYSTAL_SRC}" "${REPO_ROOT}" "${BUILD_DIR}/stdlib_vfs.zip" "${BUILD_DIR}/stdlib_vfs_blob.c"
emcc -Os -ffunction-sections -fdata-sections -c "${BUILD_DIR}/stdlib_vfs_blob.c" -o "${BUILD_DIR}/stdlib_vfs_blob.o"

em++ -Os -std=c++17 -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections \
  -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS \
  -I"${LLVM_INC_DIR}" -I"${LLD_INC_DIR}" \
  -I"${LLVM_EMSCRIPTEN_BUILD}/include" -I"${LLVM_EMSCRIPTEN_BUILD}/tools/lld/include" \
  -c "${REPO_ROOT}/c_src/lld_bridge.cpp" -o "${BUILD_DIR}/lld_bridge.o"

em++ -Os -std=c++17 -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections \
  -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS \
  -I"${REPO_ROOT}/c_src" \
  -I"${LLVM_INC_DIR}" -I"${LLVM_EMSCRIPTEN_BUILD}/include" \
  -I"${CLANG_INC_DIR}" -I"${LLVM_EMSCRIPTEN_BUILD}/tools/clang/include" \
  -c "${REPO_ROOT}/c_src/citrine_cc_bridge.cpp" -o "${BUILD_DIR}/citrine_cc_bridge.o"

COMP_DEPS="${BUILD_DIR}/compiler_deps"
if [ ! -d "${COMP_DEPS}/lib/markd" ]; then
  mkdir -p "${COMP_DEPS}"
  cat > "${COMP_DEPS}/shard.yml" <<EOF
name: citrine_tool_compiler_deps
version: 0.1.0
dependencies:
  markd:
    github: icyleaf/markd
    version: ~> 0.6.0
  sanitize:
    github: straight-shoota/sanitize
    commit: 75c141b619c77956e88f557149566cd28876398b
EOF
  (cd "${COMP_DEPS}" && shards install --skip-postinstall)
fi

CRYSTAL_HAS_WRAPPER=true \
CRYSTAL_PATH="${COMP_DEPS}/lib:${CRYSTAL_SRC}" \
CRYSTAL_CONFIG_TARGET="wasm32-unknown-emscripten" \
CRYSTAL_CACHE_DIR="${BUILD_DIR}/crystal_cache_tool_compiler" \
LLVM_CONFIG=echo LLVM_VERSION=24.0.0git LLVM_TARGETS=WebAssembly LLVM_LDFLAGS=" " \
"${CRYSTAL_BIN}" build \
  --cross-compile \
  --target=wasm32-unknown-emscripten \
  --mattr=+mutable-globals,+bulk-memory,+sign-ext,+nontrapping-fptoint \
  --single-module --release --no-debug \
  -Dweb -Dwithout_mt -Dwithout_main -Dno_crash_handler \
  -Dstrict_multi_assign -Dpreview_overload_order -Di_know_what_im_doing \
  -Dwithout_interpreter -Dwithout_libxml2 -Dwithout_openssl -Dwithout_iconv \
  "${REPO_ROOT}/src/citrine/web/citrine_tool_compiler.cr" -o "${BUILD_DIR}/citrine_tool_compiler"

LLVM_LIBS=()
for ar in "${LLVM_EMSCRIPTEN_BUILD}"/lib/libLLVM*.a "${LLVM_EMSCRIPTEN_BUILD}"/lib/liblld*.a "${LLVM_EMSCRIPTEN_BUILD}"/lib/libclang*.a; do
  [ -f "${ar}" ] || continue
  base="$(basename "${ar}")"
  case "${base}" in
    *WindowsManifest*|*WindowsDriver*|*LibDriver*|*DlltoolDriver*|*lldCOFF*|*lldELF*|*lldMachO*|*lldMinGW*|*Exegesis*|*ExecutionEngine*|*Interpreter*|*MCJIT*|*Orc*|*JITLink*|*XRay*|*clangStaticAnalyzer*|*clangARCMigrate*|*clangCrossTU*|*clangExtractAPI*|*clangFormat*|*clangHandleCXX*|*clangHandleLLVM*|*clangIndex*|*clangInstallAPI*|*clangInterpreter*|*clangRewrite*|*clangTooling*|*clangTransformer*|*clangDynamicASTMatchers*) continue ;;
  esac
  LLVM_LIBS+=("${ar}")
done

em++ -O0 -sASSERTIONS=0 --profiling-funcs -fwasm-exceptions -sWASM_LEGACY_EXCEPTIONS=1 -sSUPPORT_LONGJMP=wasm \
  -sENVIRONMENT=worker,node -sMODULARIZE=1 -sEXPORT_NAME=WavelliteCompilerModule \
  -sINCOMING_MODULE_JS_API=wasmBinary,locateFile,print,printErr,preRun \
  -sINVOKE_RUN=0 -sNO_EXIT_RUNTIME=1 -sALLOW_MEMORY_GROWTH=1 \
  -sINITIAL_MEMORY=134217728 -sMAXIMUM_MEMORY=2147483648 -sSTACK_SIZE=16777216 \
  -sFILESYSTEM=1 -sFORCE_FILESYSTEM=1 -sERROR_ON_UNDEFINED_SYMBOLS=0 \
  -sBINARYEN_EXTRA_PASSES=--strip-debug,--strip-producers \
  -sEXPORTED_FUNCTIONS=_wavellite_compiler_wasm_init,_wavellite_compiler_wasm_build,_wavellite_compiler_wasm_format,_wavellite_compiler_version,_wavellite_lld_link,_citrine_cc_compile_mips_obj,_citrine_cc_free,_citrine_cc_version,_malloc,_free \
  -sEXPORTED_RUNTIME_METHODS=ccall,cwrap,FS,UTF8ToString,stringToUTF8,lengthBytesUTF8,HEAPU8,HEAP32,HEAPU32 \
  -Wl,--gc-sections \
  "${BUILD_DIR}/citrine_tool_compiler.o" "${BUILD_DIR}/lld_bridge.o" "${BUILD_DIR}/citrine_cc_bridge.o" "${BUILD_DIR}/stdlib_vfs_blob.o" \
  "${KIT_STAGE}/libgc.a" "${KIT_STAGE}/libpcre2-8.a" "${KIT_STAGE}/libz.a" \
  "${LLVM_LIBS[@]}" \
  -o "${WEB_WASM_DIR}/citrine_tool_compiler.js"

gzip -9 -f "${WEB_WASM_DIR}/citrine_tool_compiler.wasm"

STUDIO_SHA="$(sha256sum "${WEB_WASM_DIR}/citrine_studio.wasm.gz" | cut -c1-16)"
STUDIO_SZ="$(wc -c < "${WEB_WASM_DIR}/citrine_studio.wasm.gz" | tr -d ' ')"
TCOMP_SHA="$(sha256sum "${WEB_WASM_DIR}/citrine_tool_compiler.wasm.gz" | cut -c1-16)"
TCOMP_SZ="$(wc -c < "${WEB_WASM_DIR}/citrine_tool_compiler.wasm.gz" | tr -d ' ')"
THOST_SHA="$(sha256sum "${WEB_WASM_DIR}/citrine_tool_host.wasm" | cut -c1-16)"
THOST_SZ="$(wc -c < "${WEB_WASM_DIR}/citrine_tool_host.wasm" | tr -d ' ')"
KIT_SHA="$(sha256sum "${WEB_WASM_DIR}/web_link_kit.zip" | cut -c1-16)"

cat > "${WEB_WASM_DIR}/wasm_manifest.json" <<EOF
{
  "studioSha256": "${STUDIO_SHA}",
  "studioGzBytes": ${STUDIO_SZ},
  "toolCompilerSha256": "${TCOMP_SHA}",
  "toolCompilerGzBytes": ${TCOMP_SZ},
  "toolHostSha256": "${THOST_SHA}",
  "toolHostBytes": ${THOST_SZ},
  "kitSha256": "${KIT_SHA}",
  "hasGzip": true
}
EOF

for sf in "${REPO_ROOT}"/examples/*/*/shard.yml; do
  [ -f "${sf}" ] || continue
  ex_dir="$(dirname "${sf}")"
  if [ ! -d "${ex_dir}/lib" ]; then
    echo "[CitrineWebBuild] Hydrating external example shard in ${ex_dir}..."
    (cd "${ex_dir}" && shards install --skip-postinstall)
  fi
done

node "${REPO_ROOT}/scripts/generate_web_catalog.mjs" "${WEB_DIR}"
HOST_CRYSTAL="$(command -v crystal 2>/dev/null || echo "${CRYSTAL_BIN}")"
"${HOST_CRYSTAL}" run "${REPO_ROOT}/scripts/generate_citrine_docs.cr" -- "${WEB_DIR}"

PCSX2_WASM_SRC="${CITRINE_PCSX2_WASM_DIR:-${HOME}/.cache/citrine/pcsx2-wasm}"
if [ -f "${PCSX2_WASM_SRC}/pcsx2-wasm.wasm" ] && [ -f "${PCSX2_WASM_SRC}/host.html" ]; then
  rm -rf "${WEB_DIR}/emulator"
  mkdir -p "${WEB_DIR}/emulator"
  cp -R "${PCSX2_WASM_SRC}/"* "${WEB_DIR}/emulator/"
  if [ -f "${WEB_DIR}/emulator/host.js" ]; then
    node -e '
      const fs = require("fs");
      const p = process.argv[1];
      let txt = fs.readFileSync(p, "utf8").replace(/\r\n/g, "\n");
      if (!txt.includes("PS2_RAW_CARD_BYTES")) {
        const oldMc = "      if (existing && existing.byteLength >= 8 * 1024 * 1024) {\n        M.FS.writeFile(`/memcards/${MEMCARD_FILE}`, new Uint8Array(existing));\n      }\n    } catch (_) {}";
        const newMc = "      if (existing && existing.byteLength === 8650752) {\n        M.FS.writeFile(`/memcards/${MEMCARD_FILE}`, new Uint8Array(existing));\n      } else {\n        const PS2_RAW_CARD_BYTES = 8650752;\n        M.FS.writeFile(`/memcards/${MEMCARD_FILE}`, new Uint8Array(PS2_RAW_CARD_BYTES).fill(0xff));\n      }\n    } catch (_) {\n      M.FS.writeFile(`/memcards/${MEMCARD_FILE}`, new Uint8Array(8650752).fill(0xff));\n    }";
        if (txt.includes(oldMc)) {
          txt = txt.replace(oldMc, newMc);
          txt = txt.replace(
            "          clearTimeout(memcardSyncTimer);\n          memcardSyncTimer = setTimeout(() => flushSlot1MemoryCard(), 1500);",
            "          if (!memcardSyncTimer) { memcardSyncTimer = setTimeout(() => { memcardSyncTimer = 0; flushSlot1MemoryCard(); }, 1500); }"
          );
        }
      }
      if (!txt.includes("writeHostTimezoneNvm")) {
        const nvmHelper = "  function writeHostTimezoneNvm(fs, biosFilename) {\n    try {\n      const stem = String(biosFilename).replace(/\\.[^.]+$/, \"\");\n      const nvm = new Uint8Array(1024);\n      const ilink = [0x00, 0xac, 0xff, 0xff, 0xff, 0xff, 0xb9, 0x86, 0x00, 0x18];\n      nvm.set(ilink, 0x1c0);\n      nvm.set(ilink, 0x1e0);\n      const tzMin = (-new Date().getTimezoneOffset()) & 0x7ff;\n      for (const cfg1 of [0x300, 0x2b0]) {\n        nvm[cfg1 + 0x10] = 0x30;\n        nvm[cfg1 + 0x11] = 0x21;\n        nvm[cfg1 + 0x12] = (tzMin >> 8) & 0x07;\n        nvm[cfg1 + 0x13] = tzMin & 0xff;\n        nvm[cfg1 + 0x15] = 0x70;\n        nvm[cfg1 + 0x1f] = 0x41;\n      }\n      fs.writeFile(`/bios/${stem}.nvm`, nvm);\n    } catch (_) {}\n  }\n\n  function installBiosBytes(bytes, rawName) {";
        txt = txt.replace("  function installBiosBytes(bytes, rawName) {", nvmHelper);
        txt = txt.replace(
          "      window.Module.FS.writeFile(`/bios/${meta.filename}`, bytes);",
          "      window.Module.FS.writeFile(`/bios/${meta.filename}`, bytes);\n      writeHostTimezoneNvm(window.Module.FS, meta.filename);"
        );
        txt = txt.replace(
          "          M.FS.writeFile(`/bios/${pendingBiosInstall.meta.filename}`, pendingBiosInstall.bytes);",
          "          M.FS.writeFile(`/bios/${pendingBiosInstall.meta.filename}`, pendingBiosInstall.bytes);\n          writeHostTimezoneNvm(M.FS, pendingBiosInstall.meta.filename);"
        );
      }
      fs.writeFileSync(p, txt);
    ' "${WEB_DIR}/emulator/host.js"
  fi
else
  echo "Warning: TabStationToo pcsx2-wasm bundle not found at ${PCSX2_WASM_SRC}; skipping web/emulator staging." >&2
fi

rm -rf "${DIST_DIR}"
mkdir -p "${DIST_DIR}"
cp -R "${WEB_DIR}/"* "${DIST_DIR}/"
touch "${DIST_DIR}/.nojekyll"
(cd "${DIST_DIR}" && zip -q -r "${REPO_ROOT}/dist/citrine-web.zip" .)
echo "=== Citrine Web Studio Built Successfully (${REPO_ROOT}/dist/citrine-web.zip) ==="
