// =============================================================================
// Citrine In-Process Clang 24 + LLVM 24 MIPS R5900 C17/C++17 Compiler Bridge
// =============================================================================
// Zero-CLI, 100% in-memory C & freestanding C++17 -> PlayStation 2 Emotion
// Engine MIPS R5900 (`ELF32 EM_MIPS`, O32, Little-Endian, `+single-float`)
// object compiler used identically by:
//   1. Native Desktop `citrine.exe` (`c_src/lib/windows-x86_64/citrine_cc.lib`)
//   2. Browser WebAssembly `citrine_tool_compiler.wasm.gz` (`wasm32-emscripten`)
//
// Enforces PS2 R5900 hardware safety:
//   - `-target-cpu r5900 -target-abi o32 -ffinite-math-only` (true PS2 Emotion Engine
//     R5900 ISA: 32 single-precision FPRs, `cvt.w.s` float-to-int, zero `ll`/`sc`,
//     zero `c.un.s`/`c.ueq.s`/`c.ult.s`/`c.ule.s`, zero `trunc.w.s`/`ddiv`/`pref`,
//     and R5900 short-loop erratum mitigation; falls back to `mips1` on LLVM < 22)
//   - `-mfloat-abi hard -target-feature +single-float` (hardware COP1 `.s` for
//     `float`, software `compiler-rt` calls for 64-bit `double`, zero `*.d` RI traps)
//   - `-mrelocation-model static` + zero GP small-data (`-G0` default in `cc1`)
//   - `-ffreestanding -nostdsysteminc -nobuiltininc -isystem /__citrine_ps2_include`
// =============================================================================

#include "ps2_freestanding_vfs.h"

#include "clang/Basic/Diagnostic.h"
#include "clang/Basic/DiagnosticIDs.h"
#include "clang/Basic/DiagnosticOptions.h"
#include "clang/Basic/SourceLocation.h"
#include "clang/Basic/SourceManager.h"
#include "clang/Basic/TargetInfo.h"
#include "clang/Basic/TargetOptions.h"
#include "clang/CodeGen/CodeGenAction.h"
#include "clang/Frontend/CompilerInstance.h"
#include "clang/Frontend/CompilerInvocation.h"
#include "clang/Frontend/TextDiagnosticPrinter.h"
#include "llvm/ADT/IntrusiveRefCntPtr.h"
#include "llvm/ADT/SmallString.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Config/llvm-config.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/TargetSelect.h"
#include "llvm/Support/VirtualFileSystem.h"
#include "llvm/Support/raw_ostream.h"

#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#define CITRINE_CC_EXPORT extern "C" EMSCRIPTEN_KEEPALIVE
#elif defined(_WIN32)
#define CITRINE_CC_EXPORT extern "C"
#else
#define CITRINE_CC_EXPORT extern "C" __attribute__((visibility("default")))
#endif

extern "C" {
void LLVMInitializeMipsTargetInfo(void);
void LLVMInitializeMipsTarget(void);
void LLVMInitializeMipsTargetMC(void);
void LLVMInitializeMipsAsmPrinter(void);
void LLVMInitializeMipsAsmParser(void);
}

namespace {

std::mutex g_citrine_cc_mutex;
std::once_flag g_mips_target_once;
bool g_has_r5900_cpu = false;

class NullDiagConsumer : public clang::DiagnosticConsumer {
public:
  void HandleDiagnostic(clang::DiagnosticsEngine::Level,
                        const clang::Diagnostic &) override {}
};

void ensureMipsTargetInitialized() {
  std::call_once(g_mips_target_once, []() {
    LLVMInitializeMipsTargetInfo();
    LLVMInitializeMipsTarget();
    LLVMInitializeMipsTargetMC();
    LLVMInitializeMipsAsmPrinter();
    LLVMInitializeMipsAsmParser();

    // Probe whether this Clang/LLVM build includes native `-target-cpu r5900` (LLVM 22+)
    auto topts = std::make_shared<clang::TargetOptions>();
    topts->Triple = "mipsel-unknown-none-elf";
    topts->CPU = "r5900";
    topts->ABI = "o32";
    NullDiagConsumer null_consumer;
#if LLVM_VERSION_MAJOR >= 21
    clang::DiagnosticOptions probe_dopts;
    llvm::IntrusiveRefCntPtr<clang::DiagnosticIDs> diag_ids(new clang::DiagnosticIDs());
    clang::DiagnosticsEngine probe_diags(diag_ids, probe_dopts, &null_consumer, false);
    llvm::IntrusiveRefCntPtr<clang::TargetInfo> ti(
        clang::TargetInfo::CreateTargetInfo(probe_diags, *topts));
#else
    llvm::IntrusiveRefCntPtr<clang::DiagnosticOptions> probe_dopts(new clang::DiagnosticOptions());
    llvm::IntrusiveRefCntPtr<clang::DiagnosticIDs> diag_ids(new clang::DiagnosticIDs());
    clang::DiagnosticsEngine probe_diags(diag_ids, &*probe_dopts, &null_consumer, false);
    llvm::IntrusiveRefCntPtr<clang::TargetInfo> ti(
        clang::TargetInfo::CreateTargetInfo(probe_diags, topts));
#endif
    g_has_r5900_cpu = (ti != nullptr && !probe_diags.hasErrorOccurred());
  });
}

void copySafeStr(char *dst, int cap, const std::string &src) {
  if (!dst || cap <= 0)
    return;
  size_t n = src.size();
  if (n >= static_cast<size_t>(cap))
    n = static_cast<size_t>(cap - 1);
  if (n > 0)
    std::memcpy(dst, src.data(), n);
  dst[n] = '\0';
}

bool endsWithIgnoreCase(const std::string &s, const char *suffix) {
  size_t slen = std::strlen(suffix);
  if (s.size() < slen)
    return false;
  size_t off = s.size() - slen;
  for (size_t i = 0; i < slen; ++i) {
    char a = static_cast<char>(std::tolower(static_cast<unsigned char>(s[off + i])));
    char b = static_cast<char>(std::tolower(static_cast<unsigned char>(suffix[i])));
    if (a != b)
      return false;
  }
  return true;
}

bool isCppPath(const std::string &path) {
  return endsWithIgnoreCase(path, ".cpp") || endsWithIgnoreCase(path, ".cc") ||
         endsWithIgnoreCase(path, ".cxx") || endsWithIgnoreCase(path, ".c++");
}

std::vector<std::string> splitShellFlags(const char *flags_str) {
  std::vector<std::string> tokens;
  if (!flags_str)
    return tokens;

  std::string cur;
  bool in_single = false;
  bool in_double = false;
  for (const char *p = flags_str; *p; ++p) {
    char c = *p;
    if (c == '\'' && !in_double) {
      in_single = !in_single;
      continue;
    }
    if (c == '"' && !in_single) {
      in_double = !in_double;
      continue;
    }
    if (c == '\\' && in_double && p[1] == '"') {
      cur.push_back('"');
      ++p;
      continue;
    }
    if (!in_single && !in_double && std::isspace(static_cast<unsigned char>(c))) {
      if (!cur.empty()) {
        tokens.push_back(std::move(cur));
        cur.clear();
      }
      continue;
    }
    cur.push_back(c);
  }
  if (!cur.empty())
    tokens.push_back(std::move(cur));
  return tokens;
}

std::string resolvePathIfRelative(const std::string &p, const std::string &work_dir) {
  if (p.empty() || work_dir.empty())
    return p;
  if (llvm::sys::path::is_absolute(p))
    return p;
  llvm::SmallString<256> joined(work_dir);
  llvm::sys::path::append(joined, p);
  llvm::sys::path::remove_dots(joined, /*remove_dot_dot=*/true);
  return std::string(joined.str());
}

// DiagnosticConsumer that captures both full formatted diagnostics and the
// first error/fatal location (`file`, `line`, `column`) for IDE squiggles.
class CitrineCapturingDiagConsumer : public clang::DiagnosticConsumer {
public:
  std::string formatted;
  llvm::raw_string_ostream os;
  std::unique_ptr<clang::TextDiagnosticPrinter> printer;

  bool has_error = false;
  std::string first_err_file;
  int first_err_line = 0;
  int first_err_col = 0;

#if LLVM_VERSION_MAJOR >= 21
  explicit CitrineCapturingDiagConsumer(clang::DiagnosticOptions &opts)
      : os(formatted),
        printer(std::make_unique<clang::TextDiagnosticPrinter>(os, opts)) {}
#else
  explicit CitrineCapturingDiagConsumer(clang::DiagnosticOptions *opts)
      : os(formatted),
        printer(std::make_unique<clang::TextDiagnosticPrinter>(os, opts)) {}
#endif

  void BeginSourceFile(const clang::LangOptions &LangOpts,
                       const clang::Preprocessor *PP = nullptr) override {
    DiagnosticConsumer::BeginSourceFile(LangOpts, PP);
    printer->BeginSourceFile(LangOpts, PP);
  }

  void EndSourceFile() override {
    printer->EndSourceFile();
    DiagnosticConsumer::EndSourceFile();
  }

  void HandleDiagnostic(clang::DiagnosticsEngine::Level DiagLevel,
                        const clang::Diagnostic &Info) override {
    DiagnosticConsumer::HandleDiagnostic(DiagLevel, Info);
    printer->HandleDiagnostic(DiagLevel, Info);

    if ((DiagLevel == clang::DiagnosticsEngine::Error ||
         DiagLevel == clang::DiagnosticsEngine::Fatal) &&
        !has_error) {
      has_error = true;
      if (Info.hasSourceManager() && Info.getLocation().isValid()) {
        const clang::SourceManager &SM = Info.getSourceManager();
        clang::PresumedLoc PLoc = SM.getPresumedLoc(SM.getExpansionLoc(Info.getLocation()));
        if (PLoc.isValid()) {
          first_err_file = PLoc.getFilename() ? PLoc.getFilename() : "";
          first_err_line = static_cast<int>(PLoc.getLine());
          first_err_col = static_cast<int>(PLoc.getColumn());
        }
      }
      llvm::SmallString<256> msg;
      Info.FormatDiagnostic(msg);
      if (formatted.empty()) {
        os << msg << "\n";
      }
    }
  }
};

} // namespace

CITRINE_CC_EXPORT const char *citrine_cc_version(void) {
  return "citrine-clang-24-mips-r5900";
}

CITRINE_CC_EXPORT void citrine_cc_free(void *ptr) {
  if (ptr)
    std::free(ptr);
}

CITRINE_CC_EXPORT int citrine_cc_compile_mips_obj(
    const char *source_path,
    const char *source_code,
    const char *working_dir,
    const char *cflags_str,
    uint8_t **out_obj_ptr,
    int *out_obj_len,
    char *out_err_file,
    int err_file_cap,
    int *out_err_line,
    int *out_err_col,
    char *out_diag_buf,
    int diag_buf_cap) {
  if (out_obj_ptr)
    *out_obj_ptr = nullptr;
  if (out_obj_len)
    *out_obj_len = 0;
  if (out_err_file && err_file_cap > 0)
    out_err_file[0] = '\0';
  if (out_err_line)
    *out_err_line = 0;
  if (out_err_col)
    *out_err_col = 0;
  if (out_diag_buf && diag_buf_cap > 0)
    out_diag_buf[0] = '\0';

  if (!source_path || !source_path[0]) {
    copySafeStr(out_diag_buf, diag_buf_cap, "citrine_cc: empty source_path");
    return 1;
  }

  std::lock_guard<std::mutex> lock(g_citrine_cc_mutex);
  ensureMipsTargetInitialized();

  std::string work_dir = working_dir ? working_dir : "";
  std::string src_path_str = source_path;
  bool is_cpp = isCppPath(src_path_str);

  // 1. Build OverlayFileSystem = RealFileSystem/MEMFS + Freestanding PS2 Headers VFS
  llvm::IntrusiveRefCntPtr<llvm::vfs::FileSystem> real_fs(
      llvm::vfs::createPhysicalFileSystem().release());
  if (!work_dir.empty()) {
    real_fs->setCurrentWorkingDirectory(work_dir);
  } else if (auto cwd = real_fs->getCurrentWorkingDirectory()) {
    work_dir = *cwd;
  }
  std::string eff_src_path = resolvePathIfRelative(src_path_str, work_dir);
  auto overlay_fs = llvm::makeIntrusiveRefCnt<llvm::vfs::OverlayFileSystem>(real_fs);
  auto mem_fs = llvm::makeIntrusiveRefCnt<llvm::vfs::InMemoryFileSystem>();
  if (!work_dir.empty()) {
    mem_fs->setCurrentWorkingDirectory(work_dir);
  }

  for (size_t i = 0; i < kCitrinePs2VfsHeaderCount; ++i) {
    const auto &entry = kCitrinePs2VfsHeaders[i];
    mem_fs->addFile(
        entry.virtual_path, 0,
        llvm::MemoryBuffer::getMemBuffer(entry.contents, entry.virtual_path,
                                         /*RequiresNullTerminator=*/false));
  }

  if (source_code != nullptr) {
    mem_fs->addFile(
        eff_src_path, 0,
        llvm::MemoryBuffer::getMemBufferCopy(source_code, eff_src_path));
  }
  overlay_fs->pushOverlay(mem_fs);

  // Pre-scan user `cflags` for explicit `-x <lang>` override so C++-only cc1 flags match
  std::vector<std::string> user_tokens = splitShellFlags(cflags_str);
  bool effective_cpp = is_cpp;
  for (size_t i = 0; i + 1 < user_tokens.size(); ++i) {
    if (user_tokens[i] == "-x") {
      const std::string &lang = user_tokens[i + 1];
      effective_cpp = (lang == "c++" || lang == "c++-header" || lang == "gnu++");
    }
  }

  // 2. Construct Clang `cc1` argument vector for PS2 Emotion Engine R5900
  // Note: In Clang `-cc1`, exceptions are disabled by default (`DefaultFalse`),
  // and `-fno-rtti` has `ShouldParseIf<cplusplus.KeyPath>`, so C++-only flags
  // are emitted strictly when `effective_cpp` is true.
  std::vector<std::string> arg_storage;
  auto pushArg = [&](const std::string &a) { arg_storage.push_back(a); };

  pushArg("-triple");
  pushArg("mipsel-unknown-none-elf");
  pushArg("-emit-obj");
  pushArg("-target-cpu");
  pushArg(g_has_r5900_cpu ? "r5900" : "mips1");
  pushArg("-target-abi");
  pushArg("o32");
  pushArg("-mfloat-abi");
  pushArg("hard");
  pushArg("-target-feature");
  pushArg("+single-float");
  pushArg("-mrelocation-model");
  pushArg("static");
  pushArg("-ffreestanding");
  pushArg("-nostdsysteminc");
  pushArg("-nobuiltininc");
  pushArg("-isystem");
  pushArg("/__citrine_ps2_include");
  if (effective_cpp) {
    pushArg("-fno-rtti");
    pushArg("-fno-use-cxa-atexit");
    pushArg("-fno-threadsafe-statics");
  }
  pushArg("-ffunction-sections");
  pushArg("-fdata-sections");
  pushArg("-D__PS2__=1");
  pushArg("-D__CITRINE_PS2__=1");
  pushArg("-D_EE=1");

  // Auto-add directory of source file as an include search path
  llvm::SmallString<256> src_dir(eff_src_path);
  llvm::sys::path::remove_filename(src_dir);
  if (!src_dir.empty()) {
    pushArg("-I");
    pushArg(std::string(src_dir.str()));
  }
  if (!work_dir.empty()) {
    pushArg("-I");
    pushArg(work_dir);
  }

  // Parse user `cflags`, normalizing/filtering driver-only options into `cc1`
  bool saw_opt = false;
  bool saw_std = false;
  bool saw_lang = false;
  bool saw_finite_math_opt = false;
  for (size_t i = 0; i < user_tokens.size(); ++i) {
    const std::string &tok = user_tokens[i];
    if (tok.empty())
      continue;

    // Filter driver-only MIPS/GCC/Clang flags already configured above
    if (tok == "-c" || tok == "-EL" || tok == "-G0" || tok == "-mhard-float" ||
        tok == "-msingle-float" || tok == "-fPIC" || tok == "-fno-PIC" ||
        tok == "-fpic" || tok == "-fno-pic" || tok == "-pipe" ||
        tok == "-pthread" || tok == "-fno-exceptions" ||
        tok == "-fno-cxx-exceptions" || tok == "-fno-rtti" ||
        tok == "-fno-use-cxa-atexit" || tok == "-fno-threadsafe-statics" ||
        tok == "-ffunction-sections" || tok == "-fdata-sections" ||
        tok == "-fno-single-precision-constant" ||
        tok.rfind("-mabi=", 0) == 0 || tok.rfind("-mcpu=", 0) == 0 ||
        tok.rfind("-march=", 0) == 0 || tok.rfind("--target=", 0) == 0) {
      continue;
    }
    if (tok == "-ffinite-math-only" || tok == "-fno-finite-math-only") {
      saw_finite_math_opt = true;
      pushArg(tok);
      continue;
    }
    if (tok == "-fsingle-precision-constant") {
      pushArg("-cl-single-precision-constant");
      continue;
    }
    if ((tok == "-G" || tok == "-target") && (i + 1) < user_tokens.size()) {
      ++i;
      continue;
    }

    if (tok == "-I" || tok == "-isystem" || tok == "-include") {
      if ((i + 1) < user_tokens.size()) {
        pushArg(tok);
        pushArg(resolvePathIfRelative(user_tokens[++i], work_dir));
      }
      continue;
    }
    if (tok.size() > 2 && tok[0] == '-' && tok[1] == 'I') {
      pushArg("-I");
      pushArg(resolvePathIfRelative(tok.substr(2), work_dir));
      continue;
    }

    if (tok == "-O0" || tok == "-O1" || tok == "-O2" || tok == "-O3" ||
        tok == "-Os" || tok == "-Oz") {
      saw_opt = true;
      pushArg(tok);
      continue;
    }
    if (tok == "-O") {
      saw_opt = true;
      pushArg("-O2");
      continue;
    }
    if (tok.rfind("-std=", 0) == 0) {
      saw_std = true;
      pushArg(tok);
      continue;
    }
    if (tok == "-x" && (i + 1) < user_tokens.size()) {
      saw_lang = true;
      pushArg("-x");
      pushArg(user_tokens[++i]);
      continue;
    }

    // Forward `-D...`, `-U...`, `-W...`, `-w`, `-f...` flags directly
    if (tok[0] == '-') {
      pushArg(tok);
    }
  }

  // PS2 R5900 COP1 FPU has no IEEE NaN/Inf traps; enabling `-ffinite-math-only`
  // instructs LLVM's R5900 target (`lowerR5900FPOp`) to emit direct hardware COP1
  // `add.s` / `sub.s` / `mul.s` / `div.s` / `sqrt.s` instructions instead of soft-FP calls.
  if (g_has_r5900_cpu && !saw_finite_math_opt) {
    pushArg("-ffinite-math-only");
  }
  if (!saw_opt) {
    pushArg("-O2");
  }
  if (!saw_lang) {
    pushArg("-x");
    pushArg(is_cpp ? "c++" : "c");
  }
  if (!saw_std) {
    pushArg(is_cpp ? "-std=gnu++17" : "-std=gnu17");
  }

  pushArg(eff_src_path);

  std::vector<const char *> argv;
  argv.reserve(arg_storage.size());
  for (const auto &s : arg_storage)
    argv.push_back(s.c_str());

  // 3. Setup Diagnostics & CompilerInvocation
#if LLVM_VERSION_MAJOR >= 21
  clang::DiagnosticOptions diag_opts;
  CitrineCapturingDiagConsumer diag_consumer(diag_opts);
  auto diags = clang::CompilerInstance::createDiagnostics(
      *overlay_fs, diag_opts, &diag_consumer, /*ShouldOwnClient=*/false);
#else
  llvm::IntrusiveRefCntPtr<clang::DiagnosticOptions> diag_opts(new clang::DiagnosticOptions());
  CitrineCapturingDiagConsumer diag_consumer(&*diag_opts);
  auto diags = clang::CompilerInstance::createDiagnostics(
      *overlay_fs, &*diag_opts, &diag_consumer, /*ShouldOwnClient=*/false);
#endif

  auto invocation = std::make_shared<clang::CompilerInvocation>();
  bool ok_args = clang::CompilerInvocation::CreateFromArgs(
      *invocation, argv, *diags, "citrine-cc");

  if (!ok_args || diags->hasErrorOccurred()) {
    diag_consumer.os.flush();
    copySafeStr(out_err_file, err_file_cap,
                diag_consumer.first_err_file.empty() ? src_path_str
                                                     : diag_consumer.first_err_file);
    if (out_err_line)
      *out_err_line = diag_consumer.first_err_line > 0 ? diag_consumer.first_err_line : 1;
    if (out_err_col)
      *out_err_col = diag_consumer.first_err_col > 0 ? diag_consumer.first_err_col : 1;
    copySafeStr(out_diag_buf, diag_buf_cap,
                diag_consumer.formatted.empty() ? "Invalid C/C++ compiler flags"
                                                : diag_consumer.formatted);
    return 2;
  }

  // 4. Execute Clang `EmitObjAction` directly into an in-memory buffer
  llvm::SmallVector<char, 0> obj_vec;
#if LLVM_VERSION_MAJOR >= 21
  clang::CompilerInstance CI(invocation);
  CI.setVirtualFileSystem(overlay_fs);
  CI.createDiagnostics(&diag_consumer, /*ShouldOwnClient=*/false);
#else
  clang::CompilerInstance CI;
  CI.setInvocation(invocation);
  CI.setVirtualFileSystem(overlay_fs);
  CI.createDiagnostics(*overlay_fs, &diag_consumer, /*ShouldOwnClient=*/false);
#endif
  CI.setOutputStream(std::make_unique<llvm::raw_svector_ostream>(obj_vec));

  clang::EmitObjAction emit_obj_action;
  bool exec_ok = CI.ExecuteAction(emit_obj_action);
  diag_consumer.os.flush();

  if (!exec_ok || CI.getDiagnostics().hasErrorOccurred() || obj_vec.empty()) {
    copySafeStr(out_err_file, err_file_cap,
                diag_consumer.first_err_file.empty() ? src_path_str
                                                     : diag_consumer.first_err_file);
    if (out_err_line)
      *out_err_line = diag_consumer.first_err_line > 0 ? diag_consumer.first_err_line : 1;
    if (out_err_col)
      *out_err_col = diag_consumer.first_err_col > 0 ? diag_consumer.first_err_col : 1;
    copySafeStr(out_diag_buf, diag_buf_cap,
                diag_consumer.formatted.empty() ? "C/C++ compilation failed"
                                                : diag_consumer.formatted);
    return 1;
  }

  // Copy warning diagnostics if any were emitted
  if (!diag_consumer.formatted.empty()) {
    copySafeStr(out_diag_buf, diag_buf_cap, diag_consumer.formatted);
  }

  uint8_t *buf = static_cast<uint8_t *>(std::malloc(obj_vec.size()));
  if (!buf) {
    copySafeStr(out_diag_buf, diag_buf_cap, "citrine_cc: out of memory allocating .o buffer");
    return 3;
  }
  std::memcpy(buf, obj_vec.data(), obj_vec.size());
  if (out_obj_ptr)
    *out_obj_ptr = buf;
  if (out_obj_len)
    *out_obj_len = static_cast<int>(obj_vec.size());
  return 0;
}
