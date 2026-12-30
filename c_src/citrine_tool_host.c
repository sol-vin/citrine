// =============================================================================
// Citrine Macro Tool Execution Host (`MAIN_MODULE=1` Emscripten Runtime)
// =============================================================================
// Disposable sandbox host that executes compiled `SIDE_MODULE=2` Crystal
// compile-time tools (`{{ run("tools/*.cr") }}`) in-browser with full access to
// statically embedded FFmpeg 7.1.1 (`citrine_media_*`) and POSIX MEMFS / OPFS!
// =============================================================================

#include "../lib/libffmpeg/c_src/ffmpeg_crystal_bridge.h"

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

// Force-retain embedded FFmpeg C bridge symbols (`ffmpeg_crystal_*` & `citrine_media_*`)
// so `SIDE_MODULE=2` compile-time Crystal tools resolve them dynamically!
EMSCRIPTEN_KEEPALIVE
const void* citrine_tool_host_media_keepalive(int idx) {
  static const void* const syms[] = {
    (const void*)&ffmpeg_crystal_version,
    (const void*)&ffmpeg_crystal_free,
    (const void*)&ffmpeg_crystal_probe_json,
    (const void*)&ffmpeg_crystal_decode_image_rgba,
    (const void*)&ffmpeg_crystal_decode_image_memory_rgba,
    (const void*)&ffmpeg_crystal_scale_rgba,
    (const void*)&ffmpeg_crystal_encode_png_file,
    (const void*)&ffmpeg_crystal_encode_png_memory,
    (const void*)&ffmpeg_crystal_detect_opaque_crop,
    (const void*)&ffmpeg_crystal_audio_open,
    (const void*)&ffmpeg_crystal_audio_read_s16le,
    (const void*)&ffmpeg_crystal_audio_close,
    (const void*)&ffmpeg_crystal_video_open,
    (const void*)&ffmpeg_crystal_video_read_frame,
    (const void*)&ffmpeg_crystal_video_close,
    (const void*)&ffmpeg_crystal_extract_subtitles_srt,
    (const void*)&ffmpeg_crystal_transcode_mpeg2_m2v,
    (const void*)&citrine_media_version,
    (const void*)&citrine_media_free,
    (const void*)&citrine_media_probe_json,
    (const void*)&citrine_media_decode_image_rgba,
    (const void*)&citrine_media_decode_image_memory_rgba,
    (const void*)&citrine_media_encode_png_file,
    (const void*)&citrine_media_detect_opaque_crop,
    (const void*)&citrine_media_audio_open,
    (const void*)&citrine_media_audio_read_s16le,
    (const void*)&citrine_media_audio_close,
    (const void*)&citrine_media_video_open,
    (const void*)&citrine_media_video_read_frame,
    (const void*)&citrine_media_video_close,
    (const void*)&citrine_media_extract_subtitles_srt,
    (const void*)&citrine_media_transcode_mpeg2_m2v,
  };
  if (idx < 0 || (size_t)idx >= (sizeof(syms) / sizeof(syms[0]))) return NULL;
  return syms[idx];
}

EMSCRIPTEN_KEEPALIVE
void wavellite_flush_stdio(void) {
  fflush(stdout);
  fflush(stderr);
}

EMSCRIPTEN_KEEPALIVE
int citrine_tool_host_setenv(const char *key, const char *val) {
  if (!key || !key[0]) return -1;
  return setenv(key, val ? val : "", 1);
}

EMSCRIPTEN_KEEPALIVE
uintptr_t wavellite_stack_base(void) {
  return emscripten_stack_get_base();
}

EMSCRIPTEN_KEEPALIVE
uintptr_t wavellite_stack_end(void) {
  return emscripten_stack_get_end();
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_set_mode(int raw_mode, int echo_mode) {
  (void)raw_mode; (void)echo_mode;
  return 0;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_get_mode(int *out_raw, int *out_echo) {
  if (out_raw) *out_raw = 0;
  if (out_echo) *out_echo = 0;
  return 0;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_read(uint8_t *buf, int max_len, int nonblocking) {
  (void)buf; (void)max_len; (void)nonblocking;
  return 0;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_pty_has_ready(void) {
  return 0;
}

EMSCRIPTEN_KEEPALIVE
int wavellite_wait_ms(int ms) {
  (void)ms;
  return 0;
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

#ifdef __cplusplus
}
#endif
