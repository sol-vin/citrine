// =============================================================================
// Citrine Web Studio Host Bridge (`citrine_studio.wasm` C Support)
// =============================================================================
// Provides:
//   1. `wavellite_*` POSIX PTY / stack / wait / virtual-net hooks required by
//      `sol-vin/crystal@wasm32-emscripten` stdlib & `sol-vin/opal` TUI.
//   2. `citrine_wasm_invoke_macro_tool` synchronous `Atomics.wait` Worker RPC
//      latch enabling `{{ run("tools/*.cr") }}` compile-time Crystal asset
//      scripts to compile & run on-demand via `citrine_tool_compiler.worker.js`.
// =============================================================================

#include <emscripten.h>
#include <emscripten/stack.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

EMSCRIPTEN_KEEPALIVE
void wavellite_flush_stdio(void) {
  fflush(stdout);
  fflush(stderr);
}

EMSCRIPTEN_KEEPALIVE
uintptr_t wavellite_stack_base(void) {
  return emscripten_stack_get_base();
}

EMSCRIPTEN_KEEPALIVE
uintptr_t wavellite_stack_end(void) {
  return emscripten_stack_get_end();
}

EM_JS(int, wavellite_js_pty_set_mode, (int raw_mode, int echo_mode), {
  if (globalThis.__citrineHost && globalThis.__citrineHost.ptySetMode) {
    return globalThis.__citrineHost.ptySetMode(raw_mode | 0, echo_mode | 0) | 0;
  }
  return 0;
});

EM_JS(int, wavellite_js_pty_get_mode, (int *out_raw, int *out_echo), {
  var r = 0, e = 1;
  if (globalThis.__citrineHost && globalThis.__citrineHost.ptyGetMode) {
    var m = globalThis.__citrineHost.ptyGetMode();
    if (m) {
      r = m.raw | 0;
      e = m.echo | 0;
    }
  }
  if (out_raw) HEAP32[out_raw >> 2] = r;
  if (out_echo) HEAP32[out_echo >> 2] = e;
  return 0;
});

EM_JS(int, wavellite_js_pty_read, (uint8_t *buf, int max_len, int nonblocking), {
  if (globalThis.__citrineHost && globalThis.__citrineHost.ptyRead) {
    return globalThis.__citrineHost.ptyRead(HEAPU8, buf >>> 0, max_len | 0, nonblocking | 0) | 0;
  }
  return 0;
});

EM_JS(int, wavellite_js_pty_has_ready, (void), {
  if (globalThis.__citrineHost && globalThis.__citrineHost.ptyHasReady) {
    return globalThis.__citrineHost.ptyHasReady() | 0;
  }
  return 0;
});

EM_JS(int, wavellite_js_wait_ms, (int ms), {
  if (globalThis.__citrineHost && globalThis.__citrineHost.waitMs) {
    return globalThis.__citrineHost.waitMs(ms | 0) | 0;
  }
  return 0;
});

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_set_mode(int raw_mode, int echo_mode) {
  return wavellite_js_pty_set_mode(raw_mode, echo_mode);
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_get_mode(int *out_raw, int *out_echo) {
  return wavellite_js_pty_get_mode(out_raw, out_echo);
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_read(uint8_t *buf, int max_len, int nonblocking) {
  return wavellite_js_pty_read(buf, max_len, nonblocking);
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_has_ready(void) {
  return wavellite_js_pty_has_ready();
}

EMSCRIPTEN_KEEPALIVE
int wavellite_wait_ms(int ms) {
  return wavellite_js_wait_ms(ms);
}

EMSCRIPTEN_KEEPALIVE
void wavellite_net_notify_port(int port, int proto, int is_open) {
  (void)port; (void)proto; (void)is_open;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_net_poll_packet(int *out_type, int *out_id, uint8_t *buf, int buf_cap) {
  (void)out_type; (void)out_id; (void)buf; (void)buf_cap;
  return -1;
}

EMSCRIPTEN_KEEPALIVE
void wavellite_net_ui_send(int conn_id, int proto, int port, const uint8_t *buf, int len) {
  (void)conn_id; (void)proto; (void)port; (void)buf; (void)len;
}

EMSCRIPTEN_KEEPALIVE
void wavellite_net_ui_close(int conn_id) {
  (void)conn_id;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_http_fetch(
  const uint8_t *method_ptr, int method_len,
  const uint8_t *url_ptr, int url_len,
  const uint8_t *hdr_ptr, int hdr_len,
  const uint8_t *body_ptr, int body_len,
  int *out_status,
  uint8_t **out_hdr_ptr, int *out_hdr_len,
  uint8_t **out_body_ptr, int *out_body_len
) {
  (void)method_ptr; (void)method_len; (void)url_ptr; (void)url_len;
  (void)hdr_ptr; (void)hdr_len; (void)body_ptr; (void)body_len;
  if (out_status) *out_status = 0;
  if (out_hdr_ptr) *out_hdr_ptr = NULL;
  if (out_hdr_len) *out_hdr_len = 0;
  if (out_body_ptr) *out_body_ptr = NULL;
  if (out_body_len) *out_body_len = 0;
  return -1;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_ws_connect(const uint8_t *url_ptr, int url_len, const uint8_t *proto_ptr, int proto_len) {
  (void)url_ptr; (void)url_len; (void)proto_ptr; (void)proto_len;
  return -1;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_ws_send(int ws_id, int opcode, const uint8_t *buf, int len) {
  (void)ws_id; (void)opcode; (void)buf; (void)len;
  return -1;
}

EMSCRIPTEN_KEEPALIVE
void wavellite_ws_close(int ws_id) {
  (void)ws_id;
}

// -----------------------------------------------------------------------------
// Compile-Time Macro Tool Hook (`{{ run("tools/*.cr") }}`)
// -----------------------------------------------------------------------------
EM_JS(int, citrine_js_invoke_macro_tool, (
  const char *request_json_ptr,
  char **out_stdout,
  size_t *out_stdout_len,
  char **out_stderr,
  size_t *out_stderr_len
), {
  var reqStr = request_json_ptr ? UTF8ToString(request_json_ptr) : "{}";
  if (!globalThis.__citrineHost || !globalThis.__citrineHost.invokeMacroTool) {
    var msg = "Macro tool compiler host is not initialized in this worker.";
    var enc = new TextEncoder();
    var eb = enc.encode(msg);
    var ep = _malloc(eb.length + 1);
    HEAPU8.set(eb, ep >>> 0);
    HEAPU8[(ep + eb.length) >>> 0] = 0;
    if (out_stderr) HEAPU32[out_stderr >> 2] = ep >>> 0;
    if (out_stderr_len) HEAPU32[out_stderr_len >> 2] = eb.length >>> 0;
    if (out_stdout) HEAPU32[out_stdout >> 2] = 0;
    if (out_stdout_len) HEAPU32[out_stdout_len >> 2] = 0;
    return 127;
  }

  var res = globalThis.__citrineHost.invokeMacroTool(reqStr);
  var enc2 = new TextEncoder();

  var outBytes = enc2.encode((res && res.stdout) ? String(res.stdout) : "");
  if (outBytes.length > 0) {
    var op = _malloc(outBytes.length + 1);
    HEAPU8.set(outBytes, op >>> 0);
    HEAPU8[(op + outBytes.length) >>> 0] = 0;
    if (out_stdout) HEAPU32[out_stdout >> 2] = op >>> 0;
    if (out_stdout_len) HEAPU32[out_stdout_len >> 2] = outBytes.length >>> 0;
  } else {
    if (out_stdout) HEAPU32[out_stdout >> 2] = 0;
    if (out_stdout_len) HEAPU32[out_stdout_len >> 2] = 0;
  }

  var errBytes = enc2.encode((res && res.stderr) ? String(res.stderr) : "");
  if (errBytes.length > 0) {
    var erp = _malloc(errBytes.length + 1);
    HEAPU8.set(errBytes, erp >>> 0);
    HEAPU8[(erp + errBytes.length) >>> 0] = 0;
    if (out_stderr) HEAPU32[out_stderr >> 2] = erp >>> 0;
    if (out_stderr_len) HEAPU32[out_stderr_len >> 2] = errBytes.length >>> 0;
  } else {
    if (out_stderr) HEAPU32[out_stderr >> 2] = 0;
    if (out_stderr_len) HEAPU32[out_stderr_len >> 2] = 0;
  }

  return (res && typeof res.exitCode === "number") ? (res.exitCode | 0) : 1;
});

EMSCRIPTEN_KEEPALIVE
int citrine_wasm_invoke_macro_tool(
  const char *request_json,
  char **out_stdout,
  size_t *out_stdout_len,
  char **out_stderr,
  size_t *out_stderr_len
) {
  return citrine_js_invoke_macro_tool(
    request_json,
    out_stdout,
    out_stdout_len,
    out_stderr,
    out_stderr_len
  );
}

// -----------------------------------------------------------------------------
// In-Process Clang 24 C17/C++17 -> MIPS R5900 Object Compiler Hook (`@[Link]`)
// -----------------------------------------------------------------------------
EM_JS(int, citrine_js_invoke_c_compiler, (
  const char *request_json_ptr,
  uint8_t **out_obj_ptr,
  size_t *out_obj_len,
  char **out_err_file,
  int *out_err_line,
  int *out_err_col,
  char **out_diag
), {
  if (out_obj_ptr) HEAPU32[out_obj_ptr >> 2] = 0;
  if (out_obj_len) HEAPU32[out_obj_len >> 2] = 0;
  if (out_err_file) HEAPU32[out_err_file >> 2] = 0;
  if (out_err_line) HEAP32[out_err_line >> 2] = 0;
  if (out_err_col) HEAP32[out_err_col >> 2] = 0;
  if (out_diag) HEAPU32[out_diag >> 2] = 0;

  var reqStr = request_json_ptr ? UTF8ToString(request_json_ptr) : "{}";
  var enc = new TextEncoder();
  function allocStr(s) {
    if (!s) return 0;
    var b = enc.encode(String(s));
    var p = _malloc(b.length + 1);
    HEAPU8.set(b, p >>> 0);
    HEAPU8[(p + b.length) >>> 0] = 0;
    return p >>> 0;
  }

  if (!globalThis.__citrineHost || !globalThis.__citrineHost.invokeCCompiler) {
    if (out_diag) {
      HEAPU32[out_diag >> 2] = allocStr("Embedded Clang MIPS compiler host is not initialized in this worker.");
    }
    return 127;
  }

  var res = globalThis.__citrineHost.invokeCCompiler(reqStr);
  if (!res) {
    if (out_diag) {
      HEAPU32[out_diag >> 2] = allocStr("Embedded Clang MIPS compiler returned empty response.");
    }
    return 1;
  }

  if (res.objBytes && res.objBytes.byteLength > 0) {
    var u8 = res.objBytes instanceof Uint8Array ? res.objBytes : new Uint8Array(res.objBytes);
    var op = _malloc(u8.byteLength);
    HEAPU8.set(u8, op >>> 0);
    if (out_obj_ptr) HEAPU32[out_obj_ptr >> 2] = op >>> 0;
    if (out_obj_len) HEAPU32[out_obj_len >> 2] = u8.byteLength >>> 0;
  }

  if (out_err_file && res.errFile) {
    HEAPU32[out_err_file >> 2] = allocStr(res.errFile);
  }
  if (out_err_line && typeof res.errLine === "number") {
    HEAP32[out_err_line >> 2] = res.errLine | 0;
  }
  if (out_err_col && typeof res.errCol === "number") {
    HEAP32[out_err_col >> 2] = res.errCol | 0;
  }
  if (out_diag && res.diagnostics) {
    HEAPU32[out_diag >> 2] = allocStr(res.diagnostics);
  }

  return (typeof res.exitCode === "number") ? (res.exitCode | 0) : 1;
});

EMSCRIPTEN_KEEPALIVE
int citrine_wasm_invoke_c_compiler(
  const char *request_json,
  uint8_t **out_obj_ptr,
  size_t *out_obj_len,
  char **out_err_file,
  int *out_err_line,
  int *out_err_col,
  char **out_diag
) {
  return citrine_js_invoke_c_compiler(
    request_json,
    out_obj_ptr,
    out_obj_len,
    out_err_file,
    out_err_line,
    out_err_col,
    out_diag
  );
}

#ifdef __cplusplus
}
#endif
