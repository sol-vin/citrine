#ifndef CITRINE_MEDIA_BRIDGE_H
#define CITRINE_MEDIA_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CitrineAudioStream CitrineAudioStream;
typedef struct CitrineVideoStream CitrineVideoStream;

/* Scale algorithm constants */
#define CITRINE_SCALE_POINT    0
#define CITRINE_SCALE_BILINEAR 1
#define CITRINE_SCALE_BICUBIC  2
#define CITRINE_SCALE_AREA     3
#define CITRINE_SCALE_LANCZOS  4

/* Returns static embedded libavcodec/libavformat version string */
const char* citrine_media_version(void);

/* Frees any heap buffer returned by citrine_media_* functions */
void citrine_media_free(void* ptr);

/* Probes container, streams, tags, disposition, and chapters into ffprobe-compatible UTF-8 JSON.
   Returns 0 on success (caller frees *out_json via citrine_media_free), < 0 on error. */
int citrine_media_probe_json(const char* path, char** out_json, size_t* out_len);

/* Decodes an image file (PNG, JPEG, WebP, TGA, BMP, GIF, TIFF) or embedded audio/video cover art
   (when prefer_attached_pic != 0) or video frame at seek_sec (when seek_sec >= 0) to RGBA8888.
   - If crop_w > 0 && crop_h > 0, crops source rectangle (crop_x, crop_y, crop_w, crop_h) first.
   - If crop_square != 0, center-crops to min(w, h) square before scaling.
   - If target_w > 0 && target_h > 0, scales to (target_w, target_h) using scale_algo.
   Returns 0 on success (caller frees *out_rgba via citrine_media_free), < 0 on error. */
int citrine_media_decode_image_rgba(
    const char* path,
    int target_w,
    int target_h,
    int scale_algo,
    int crop_x,
    int crop_y,
    int crop_w,
    int crop_h,
    int crop_square,
    int prefer_attached_pic,
    double seek_sec,
    uint8_t** out_rgba,
    int* out_w,
    int* out_h
);

/* Decodes an image from an in-memory byte buffer (PNG, JPEG, WebP, TGA, BMP, GIF) to RGBA8888.
   Returns 0 on success (caller frees *out_rgba via citrine_media_free), < 0 on error. */
int citrine_media_decode_image_memory_rgba(
    const uint8_t* data,
    size_t data_len,
    int target_w,
    int target_h,
    int scale_algo,
    uint8_t** out_rgba,
    int* out_w,
    int* out_h
);

/* Encodes an RGBA8888 pixel buffer to a PNG file on disk. Returns 0 on success, < 0 on error. */
int citrine_media_encode_png_file(
    const char* output_path,
    const uint8_t* rgba,
    int width,
    int height
);

/* Computes tight non-transparent bounding box (alpha > alpha_threshold) of an image file.
   Returns 0 on success (sets *out_x, *out_y, *out_w, *out_h, *out_src_w, *out_src_h), < 0 on error. */
int citrine_media_detect_opaque_crop(
    const char* path,
    int alpha_threshold,
    int* out_x,
    int* out_y,
    int* out_w,
    int* out_h,
    int* out_src_w,
    int* out_src_h
);

/* Streaming S16LE Audio Resampler / Decoder */
CitrineAudioStream* citrine_media_audio_open(
    const char* path,
    int stream_index,
    int out_sample_rate,
    int out_channels,
    double start_sec,
    double duration_sec,
    float gain
);

/* Reads up to max_frames interleaved S16LE frames (each frame = out_channels * sizeof(int16_t)).
   Returns > 0 frames read, 0 on EOF, < 0 on error. */
int citrine_media_audio_read_s16le(
    CitrineAudioStream* st,
    int16_t* dst_samples,
    int max_frames
);

void citrine_media_audio_close(CitrineAudioStream* st);

/* Streaming Constant-Frame-Rate (CFR) Video Decoder
   - pix_mode: 0 = RGB24 (3 bytes/px), 1 = RGBA32 (4 bytes/px)
   - letterbox: 1 = preserve DAR/SAR & center-pad black bars to (out_w, out_h), 0 = stretch to (out_w, out_h) */
CitrineVideoStream* citrine_media_video_open(
    const char* path,
    int out_w,
    int out_h,
    int fps_num,
    int fps_den,
    int pix_mode,
    int letterbox,
    int scale_algo,
    double start_sec,
    double duration_sec
);

/* Writes the next CFR-paced frame into dst_pixels (must hold out_w * out_h * (pix_mode ? 4 : 3) bytes).
   Returns 1 when a frame was produced, 0 on EOF, < 0 on error. */
int citrine_media_video_read_frame(
    CitrineVideoStream* st,
    uint8_t* dst_pixels
);

void citrine_media_video_close(CitrineVideoStream* st);

/* Extracts embedded container subtitle stream (or first subtitle stream when stream_index < 0)
   into UTF-8 SubRip (.srt) text. Returns 0 on success (caller frees *out_srt), < 0 on error. */
int citrine_media_extract_subtitles_srt(
    const char* path,
    int stream_index,
    char** out_srt,
    size_t* out_len
);

/* Transcodes video track of input_path into an MPEG-2 elementary video stream (.m2v) for PS2 .pss muxing.
   Returns 0 on success, < 0 on error. */
int citrine_media_transcode_mpeg2_m2v(
    const char* input_path,
    const char* output_m2v_path,
    int width,
    int height,
    int fps_num,
    int fps_den,
    int bitrate_kbps,
    double duration_sec
);

#ifdef __cplusplus
}
#endif

#endif /* CITRINE_MEDIA_BRIDGE_H */
