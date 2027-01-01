#!/usr/bin/env bash
# =============================================================================
# Citrine In-Process Clang + LLVM MIPS R5900 Shared Library Builder (Linux/macOS)
# =============================================================================
# Builds:
#   - Linux x86_64: `c_src/lib/linux-x86_64/libcitrine_cc.so` (+ `bin/libcitrine_cc.so`)
#   - macOS:        `c_src/lib/macos/libcitrine_cc.dylib`     (+ `bin/libcitrine_cc.dylib`)
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

OS_NAME="$(uname -s)"
case "${OS_NAME}" in
  Darwin)
    LIB_EXT="dylib"
    ARCH_DIR="macos"
    SHARED_FLAGS=(-dynamiclib -Wl,-install_name,@rpath/libcitrine_cc.dylib)
    ;;
  Linux)
    LIB_EXT="so"
    ARCH_DIR="linux-x86_64"
    SHARED_FLAGS=(-shared)
    ;;
  *)
    echo "[CitrineCC] Unsupported POSIX OS: ${OS_NAME}" >&2
    exit 1
    ;;
esac

# Locate llvm-config (preferring LLVM 24 -> 23 -> 22 -> 21 -> Homebrew -> system)
LLVM_CFG="${LLVM_CONFIG:-}"
if [ -z "${LLVM_CFG}" ] || ! command -v "${LLVM_CFG}" >/dev/null 2>&1; then
  LLVM_CFG=""
  CANDIDATES=(llvm-config-24 llvm-config-23 llvm-config-22 llvm-config-21)
  if [ "${OS_NAME}" = "Darwin" ] && command -v brew >/dev/null 2>&1; then
    for formula in llvm llvm@22 llvm@21; do
      BREW_PFX="$(brew --prefix "${formula}" 2>/dev/null || true)"
      if [ -n "${BREW_PFX}" ] && [ -x "${BREW_PFX}/bin/llvm-config" ]; then
        CANDIDATES+=("${BREW_PFX}/bin/llvm-config")
      fi
    done
  fi
  CANDIDATES+=(llvm-config)
  for cand in "${CANDIDATES[@]}"; do
    if command -v "${cand}" >/dev/null 2>&1; then
      LLVM_CFG="${cand}"
      break
    fi
  done
fi

if [ -z "${LLVM_CFG}" ]; then
  echo "[CitrineCC] Error: llvm-config (>= 21 with Clang headers/libraries) not found." >&2
  exit 1
fi

LLVM_VER="$(${LLVM_CFG} --version)"
LLVM_MAJOR="$(printf '%s' "${LLVM_VER}" | cut -d. -f1)"
LLVM_INCLUDEDIR="$(${LLVM_CFG} --includedir)"
LLVM_LIBDIR="$(${LLVM_CFG} --libdir)"

echo "[CitrineCC] Using ${LLVM_CFG} (LLVM ${LLVM_VER}, include=${LLVM_INCLUDEDIR}, lib=${LLVM_LIBDIR})"

if [ ! -f "${LLVM_INCLUDEDIR}/clang/Frontend/CompilerInstance.h" ]; then
  echo "[CitrineCC] Error: Clang C++ headers missing at ${LLVM_INCLUDEDIR}/clang/Frontend/CompilerInstance.h" >&2
  exit 1
fi

# Resolve libclang-cpp shared library link argument
if [ -f "${LLVM_LIBDIR}/libclang-cpp.${LIB_EXT}" ]; then
  CLANG_LINK=("-lclang-cpp")
else
  FOUND_CLANG_CPP="$(find "${LLVM_LIBDIR}" -maxdepth 1 -name "libclang-cpp.${LIB_EXT}*" -o -name "libclang-cpp*.${LIB_EXT}*" | sort | head -n 1 || true)"
  if [ -n "${FOUND_CLANG_CPP}" ]; then
    CLANG_LINK=("${FOUND_CLANG_CPP}")
  else
    CLANG_LINK=("-lclang-cpp")
  fi
fi

# Resolve libLLVM shared library link argument
if [ -f "${LLVM_LIBDIR}/libLLVM-${LLVM_MAJOR}.${LIB_EXT}" ]; then
  LLVM_LINK=("-lLLVM-${LLVM_MAJOR}")
elif [ -f "${LLVM_LIBDIR}/libLLVM.${LIB_EXT}" ]; then
  LLVM_LINK=("-lLLVM")
else
  # shellcheck disable=SC2207
  LLVM_LINK=($(${LLVM_CFG} --link-shared --libs 2>/dev/null || ${LLVM_CFG} --libs mips core support mc binaryformat target option bitreader profiledata remarks))
fi

RPATH_FLAGS=("-Wl,-rpath,${LLVM_LIBDIR}")
if [ -d "${LLVM_LIBDIR}/c++" ]; then
  RPATH_FLAGS+=("-Wl,-rpath,${LLVM_LIBDIR}/c++")
fi

OUT_DIR="${REPO_ROOT}/c_src/lib/${ARCH_DIR}"
BIN_DIR="${REPO_ROOT}/bin"
mkdir -p "${OUT_DIR}" "${BIN_DIR}"
OUT_LIB="${OUT_DIR}/libcitrine_cc.${LIB_EXT}"

CXX_BIN="${CXX:-c++}"
echo "[CitrineCC] Compiling c_src/citrine_cc_bridge.cpp -> ${OUT_LIB}..."
"${CXX_BIN}" \
  "${SHARED_FLAGS[@]}" \
  -fPIC -fvisibility=hidden -O2 -std=c++17 -fno-exceptions -fno-rtti \
  -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS \
  -I"${REPO_ROOT}/c_src" \
  -I"${LLVM_INCLUDEDIR}" \
  -L"${LLVM_LIBDIR}" \
  "${RPATH_FLAGS[@]}" \
  "${REPO_ROOT}/c_src/citrine_cc_bridge.cpp" \
  "${CLANG_LINK[@]}" \
  "${LLVM_LINK[@]}" \
  -o "${OUT_LIB}"

cp -f "${OUT_LIB}" "${BIN_DIR}/libcitrine_cc.${LIB_EXT}"

# Smoke-verify dlopen(RTLD_NOW) + in-memory C17 -> MIPS R5900 ELF32 object emission
if command -v python3 >/dev/null 2>&1; then
  python3 - "${OUT_LIB}" <<'PY'
import ctypes, sys

lib_path = sys.argv[1]
rtld_now = getattr(ctypes, "RTLD_NOW", 2)
lib = ctypes.CDLL(lib_path, mode=rtld_now)

lib.citrine_cc_version.restype = ctypes.c_char_p
ver = lib.citrine_cc_version().decode("utf-8", errors="replace")

lib.citrine_cc_compile_mips_obj.argtypes = [
    ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p,
    ctypes.POINTER(ctypes.POINTER(ctypes.c_uint8)), ctypes.POINTER(ctypes.c_int),
    ctypes.c_char_p, ctypes.c_int,
    ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int),
    ctypes.c_char_p, ctypes.c_int,
]
lib.citrine_cc_compile_mips_obj.restype = ctypes.c_int
lib.citrine_cc_free.argtypes = [ctypes.c_void_p]

obj_ptr = ctypes.POINTER(ctypes.c_uint8)()
obj_len = ctypes.c_int(0)
err_file = ctypes.create_string_buffer(256)
err_line = ctypes.c_int(0)
err_col = ctypes.c_int(0)
diag_buf = ctypes.create_string_buffer(4096)

rc = lib.citrine_cc_compile_mips_obj(
    b"/tmp/citrine_smoke.c",
    b"#include <math.h>\nfloat fma_smoke(float a, float b) { return sqrtf(a * a + b * b); }\n",
    b"/tmp",
    b"-O2",
    ctypes.byref(obj_ptr),
    ctypes.byref(obj_len),
    err_file, 256,
    ctypes.byref(err_line), ctypes.byref(err_col),
    diag_buf, 4096,
)
if rc != 0 or obj_len.value < 52:
    print(f"[CitrineCC] Smoke compile failed (rc={rc}, len={obj_len.value}): {diag_buf.value.decode()}", file=sys.stderr)
    sys.exit(1)

hdr = bytes(ctypes.cast(obj_ptr, ctypes.POINTER(ctypes.c_ubyte * 20)).contents)
lib.citrine_cc_free(ctypes.cast(obj_ptr, ctypes.c_void_p))
assert hdr[:4] == b"\x7fELF" and hdr[18] == 8, f"Unexpected ELF header: {hdr!r}"
print(f"[CitrineCC] Verified {lib_path} ({ver}, smoke ELF32 EM_MIPS={obj_len.value} B)")
PY
fi
