// =============================================================================
// Wavellite In-Process LLVM 24 LLD (`wasm-ld`) & WebWorker Telemetry C++ Bridge
// =============================================================================
// Links directly into `wavellite_compiler.wasm` alongside `wavellite_compiler.cr`
// and LLVM 24 WebAssembly static archives so Crystal source code compiles and
// links into executable WebAssembly modules 100% inside the browser with zero
// external executables or server calls.
// =============================================================================

#include "lld/Common/Driver.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/Support/raw_ostream.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <emscripten.h>
#include <mutex>
#include <string>

LLD_HAS_DRIVER(wasm)

namespace lld {
int unsafeLldMain(llvm::ArrayRef<const char *> args,
                  llvm::raw_ostream &stdoutOS, llvm::raw_ostream &stderrOS,
                  llvm::ArrayRef<DriverDef> drivers, bool exitEarly);
} // namespace lld

#define WAVELLITE_EXPORT extern "C" __attribute__((visibility("default")))

extern "C" void GC_init();
extern "C" int GC_is_init_called();
extern "C" void GC_gcollect_and_unmap();

extern "C" int wavellite_compiler_wasm_init_impl(const char *cache_dir);
extern "C" int wavellite_compiler_wasm_build_impl(const char *request_json);
extern "C" char *wavellite_compiler_wasm_format_impl(const char *source_code);
extern "C" const char *wavellite_compiler_version_impl();

// Crystal's LLVM bindings reference LLVMLinkInMCJIT even with -Dwithout_interpreter,
// and LLVM's CrashRecoveryContext references emscripten_longjmp when static archives
// are compiled with -fno-exceptions.
extern "C" void LLVMLinkInMCJIT(void) {}
extern "C" void emscripten_longjmp(uintptr_t, int) { abort(); }

EM_JS(void, js_wasm_push_progress,
      (int stage_idx, int total_stages, const char *stage_name,
       double elapsed_ms, double heap_mb),
      {
        if (typeof self !== 'undefined' &&
            typeof self.__wavelliteWorkerOnProgress === 'function') {
          self.__wavelliteWorkerOnProgress(
              stage_idx, total_stages,
              stage_name ? UTF8ToString(stage_name) : "", elapsed_ms, heap_mb);
        }
      });

EM_JS(void, js_wasm_push_diag, (const char *diag_json), {
  if (typeof self !== 'undefined' &&
      typeof self.__wavelliteWorkerOnDiag === 'function') {
    self.__wavelliteWorkerOnDiag(diag_json ? UTF8ToString(diag_json) : '{}');
  }
});

EM_JS(int, js_wasm_is_cancelled, (), {
  if (typeof self !== 'undefined' &&
      typeof self.__wavelliteWorkerCheckCancel === 'function') {
    return self.__wavelliteWorkerCheckCancel() | 0;
  }
  return 0;
});

namespace {
std::mutex g_lld_mutex;
}

extern "C" void wavellite_ipc_push_progress(int stage_idx, int total_stages,
                                            const char *stage_name,
                                            double elapsed_ms, double heap_mb) {
  js_wasm_push_progress(stage_idx, total_stages, stage_name, elapsed_ms,
                        heap_mb);
}

extern "C" void wavellite_ipc_push_diag(const char *diag_json) {
  js_wasm_push_diag(diag_json);
}

extern "C" int wavellite_ipc_is_cancelled() {
  return js_wasm_is_cancelled() != 0 ? 1 : 0;
}

WAVELLITE_EXPORT int wavellite_lld_link(int argc, const char **argv,
                                        char *diag_buf, int diag_buf_cap) {
  if (argc <= 0 || !argv) {
    if (diag_buf && diag_buf_cap > 0) {
      diag_buf[0] = '\0';
    }
    return 1;
  }

  std::lock_guard<std::mutex> lock(g_lld_mutex);

  std::string out_str;
  std::string err_str;
  llvm::raw_string_ostream out_os(out_str);
  llvm::raw_string_ostream err_os(err_str);

  llvm::ArrayRef<const char *> args(argv, argv + argc);
  const lld::DriverDef drivers[] = {
      {lld::Wasm, &lld::wasm::link},
  };

  int ret_code =
      lld::unsafeLldMain(args, out_os, err_os, drivers, /*exitEarly=*/false);

  out_os.flush();
  err_os.flush();

  if (diag_buf && diag_buf_cap > 0) {
    std::string combined = err_str;
    if (!out_str.empty()) {
      if (!combined.empty() && combined.back() != '\n') {
        combined.push_back('\n');
      }
      combined += out_str;
    }
    size_t copy_len = combined.size();
    if (copy_len >= static_cast<size_t>(diag_buf_cap)) {
      copy_len = static_cast<size_t>(diag_buf_cap - 1);
    }
    if (copy_len > 0) {
      std::memcpy(diag_buf, combined.data(), copy_len);
    }
    diag_buf[copy_len] = '\0';
  }

  return ret_code;
}

WAVELLITE_EXPORT int wavellite_compiler_wasm_init(const char *cache_dir) {
  if (!GC_is_init_called()) {
    GC_init();
  }
  return wavellite_compiler_wasm_init_impl(cache_dir ? cache_dir : "/cache");
}

WAVELLITE_EXPORT int wavellite_compiler_wasm_build(const char *request_json) {
  if (!request_json) {
    return 1;
  }
  if (!GC_is_init_called()) {
    GC_init();
  }
  int rc = wavellite_compiler_wasm_build_impl(request_json);
  GC_gcollect_and_unmap();
  return rc;
}

WAVELLITE_EXPORT char *wavellite_compiler_wasm_format(const char *source_code) {
  if (!GC_is_init_called()) {
    GC_init();
  }
  return wavellite_compiler_wasm_format_impl(source_code ? source_code : "");
}

WAVELLITE_EXPORT const char *wavellite_compiler_version() {
  if (!GC_is_init_called()) {
    GC_init();
  }
  return wavellite_compiler_version_impl();
}
