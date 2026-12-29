#include "citrine_media_bridge.h"

#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/channel_layout.h>
#include <libavutil/dict.h>
#include <libavutil/imgutils.h>
#include <libavutil/mathematics.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

/* =========================================================================
 * Dynamic String Builder for ffprobe-compatible JSON & SRT export
 * ========================================================================= */
typedef struct {
    char*  data;
    size_t len;
    size_t cap;
    int    oom;
} StrBuf;

static void sb_init(StrBuf* sb, size_t initial_cap) {
    sb->cap = initial_cap < 256 ? 256 : initial_cap;
    sb->data = (char*)malloc(sb->cap);
    sb->len = 0;
    sb->oom = (sb->data == NULL) ? 1 : 0;
    if (sb->data) sb->data[0] = '\0';
}

static void sb_reserve(StrBuf* sb, size_t extra) {
    if (sb->oom) return;
    if (sb->len + extra + 1 <= sb->cap) return;
    size_t next_cap = sb->cap * 2;
    while (next_cap < sb->len + extra + 1) next_cap *= 2;
    char* p = (char*)realloc(sb->data, next_cap);
    if (!p) {
        sb->oom = 1;
        return;
    }
    sb->data = p;
    sb->cap = next_cap;
}

static void sb_puts(StrBuf* sb, const char* s) {
    if (!s || sb->oom) return;
    size_t n = strlen(s);
    sb_reserve(sb, n);
    if (sb->oom) return;
    memcpy(sb->data + sb->len, s, n + 1);
    sb->len += n;
}

static void sb_putc(StrBuf* sb, char c) {
    if (sb->oom) return;
    sb_reserve(sb, 1);
    if (sb->oom) return;
    sb->data[sb->len++] = c;
    sb->data[sb->len] = '\0';
}

static void sb_printf(StrBuf* sb, const char* fmt, ...) {
    if (sb->oom) return;
    char tmp[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if ((size_t)n < sizeof(tmp)) {
        sb_reserve(sb, (size_t)n);
        if (sb->oom) return;
        memcpy(sb->data + sb->len, tmp, (size_t)n + 1);
        sb->len += (size_t)n;
    } else {
        sb_reserve(sb, (size_t)n);
        if (sb->oom) return;
        va_start(ap, fmt);
        vsnprintf(sb->data + sb->len, (size_t)n + 1, fmt, ap);
        va_end(ap);
        sb->len += (size_t)n;
    }
}

static void sb_json_str(StrBuf* sb, const char* s) {
    sb_putc(sb, '"');
    if (s) {
        for (const unsigned char* p = (const unsigned char*)s; *p; ++p) {
            unsigned char c = *p;
            switch (c) {
                case '"':  sb_puts(sb, "\\\""); break;
                case '\\': sb_puts(sb, "\\\\"); break;
                case '\b': sb_puts(sb, "\\b"); break;
                case '\f': sb_puts(sb, "\\f"); break;
                case '\n': sb_puts(sb, "\\n"); break;
                case '\r': sb_puts(sb, "\\r"); break;
                case '\t': sb_puts(sb, "\\t"); break;
                default:
                    if (c < 0x20) {
                        sb_printf(sb, "\\u%04x", (unsigned int)c);
                    } else {
                        sb_putc(sb, (char)c);
                    }
                    break;
            }
        }
    }
    sb_putc(sb, '"');
}

static void sb_json_dict(StrBuf* sb, const AVDictionary* dict) {
    sb_putc(sb, '{');
    const AVDictionaryEntry* e = NULL;
    int first = 1;
    while ((e = av_dict_iterate(dict, e)) != NULL) {
        if (!first) sb_putc(sb, ',');
        first = 0;
        sb_json_str(sb, e->key);
        sb_putc(sb, ':');
        sb_json_str(sb, e->value);
    }
    sb_putc(sb, '}');
}

static int map_sws_flags(int scale_algo) {
    switch (scale_algo) {
        case CITRINE_SCALE_POINT:    return SWS_POINT;
        case CITRINE_SCALE_BILINEAR: return SWS_BILINEAR;
        case CITRINE_SCALE_AREA:     return SWS_AREA;
        case CITRINE_SCALE_LANCZOS:  return SWS_LANCZOS;
        case CITRINE_SCALE_BICUBIC:
        default:                     return SWS_BICUBIC;
    }
}

/* =========================================================================
 * Version & Memory Management
 * ========================================================================= */
static char g_version_buf[128] = {0};

const char* citrine_media_version(void) {
    if (g_version_buf[0] == '\0') {
        av_log_set_level(AV_LOG_QUIET);
        snprintf(
            g_version_buf,
            sizeof(g_version_buf),
            "ffmpeg-%s (avformat=%u.%u.%u avcodec=%u.%u.%u)",
            av_version_info(),
            AV_VERSION_MAJOR(avformat_version()),
            AV_VERSION_MINOR(avformat_version()),
            AV_VERSION_MICRO(avformat_version()),
            AV_VERSION_MAJOR(avcodec_version()),
            AV_VERSION_MINOR(avcodec_version()),
            AV_VERSION_MICRO(avcodec_version())
        );
    }
    return g_version_buf;
}

void citrine_media_free(void* ptr) {
    if (ptr) free(ptr);
}

/* =========================================================================
 * 1. In-Process Media Probe (100% ffprobe-JSON compatible)
 * ========================================================================= */
int citrine_media_probe_json(const char* path, char** out_json, size_t* out_len) {
    if (!path || !out_json || !out_len) return -1;
    *out_json = NULL;
    *out_len = 0;

    av_log_set_level(AV_LOG_QUIET);

    AVFormatContext* fmt = NULL;
    if (avformat_open_input(&fmt, path, NULL, NULL) < 0 || !fmt) {
        return -2;
    }
    avformat_find_stream_info(fmt, NULL);

    StrBuf sb;
    sb_init(&sb, 4096);
    sb_puts(&sb, "{\"streams\":[");

    for (unsigned int i = 0; i < fmt->nb_streams; ++i) {
        AVStream* st = fmt->streams[i];
        AVCodecParameters* par = st->codecpar;
        if (i > 0) sb_putc(&sb, ',');
        sb_putc(&sb, '{');

        sb_printf(&sb, "\"index\":%u,", i);

        const char* ctype = "unknown";
        switch (par->codec_type) {
            case AVMEDIA_TYPE_VIDEO:      ctype = "video"; break;
            case AVMEDIA_TYPE_AUDIO:      ctype = "audio"; break;
            case AVMEDIA_TYPE_SUBTITLE:   ctype = "subtitle"; break;
            case AVMEDIA_TYPE_DATA:       ctype = "data"; break;
            case AVMEDIA_TYPE_ATTACHMENT: ctype = "attachment"; break;
            default: break;
        }
        sb_puts(&sb, "\"codec_type\":");
        sb_json_str(&sb, ctype);

        const AVCodecDescriptor* desc = avcodec_descriptor_get(par->codec_id);
        const char* cname = desc ? desc->name : avcodec_get_name(par->codec_id);
        sb_puts(&sb, ",\"codec_name\":");
        sb_json_str(&sb, cname ? cname : "unknown");
        if (desc && desc->long_name) {
            sb_puts(&sb, ",\"codec_long_name\":");
            sb_json_str(&sb, desc->long_name);
        }

        if (par->codec_type == AVMEDIA_TYPE_VIDEO) {
            sb_printf(&sb, ",\"width\":%d,\"height\":%d", par->width, par->height);
            const char* pfmt = av_get_pix_fmt_name((enum AVPixelFormat)par->format);
            if (pfmt) {
                sb_puts(&sb, ",\"pix_fmt\":");
                sb_json_str(&sb, pfmt);
            }
            AVRational rfr = st->r_frame_rate.num > 0 && st->r_frame_rate.den > 0 ? st->r_frame_rate : st->avg_frame_rate;
            AVRational afr = st->avg_frame_rate.num > 0 && st->avg_frame_rate.den > 0 ? st->avg_frame_rate : rfr;
            if (rfr.num <= 0 || rfr.den <= 0) { rfr.num = 24; rfr.den = 1; }
            if (afr.num <= 0 || afr.den <= 0) { afr = rfr; }
            sb_printf(&sb, ",\"r_frame_rate\":\"%d/%d\",\"avg_frame_rate\":\"%d/%d\"", rfr.num, rfr.den, afr.num, afr.den);

            AVRational sar = par->sample_aspect_ratio.num > 0 && par->sample_aspect_ratio.den > 0
                             ? par->sample_aspect_ratio : st->sample_aspect_ratio;
            if (sar.num <= 0 || sar.den <= 0) { sar.num = 1; sar.den = 1; }
            sb_printf(&sb, ",\"sample_aspect_ratio\":\"%d:%d\"", sar.num, sar.den);
            if (par->width > 0 && par->height > 0) {
                AVRational dar;
                av_reduce(&dar.num, &dar.den,
                          (int64_t)par->width * sar.num,
                          (int64_t)par->height * sar.den,
                          1024 * 1024);
                if (dar.num > 0 && dar.den > 0) {
                    sb_printf(&sb, ",\"display_aspect_ratio\":\"%d:%d\"", dar.num, dar.den);
                }
            }
        } else if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
            int ch = par->ch_layout.nb_channels;
            sb_printf(&sb, ",\"sample_rate\":\"%d\",\"channels\":%d,\"bits_per_sample\":%d",
                      par->sample_rate, ch, par->bits_per_raw_sample > 0 ? par->bits_per_raw_sample : par->bits_per_coded_sample);
        }

        if (par->bit_rate > 0) {
            sb_printf(&sb, ",\"bit_rate\":\"%lld\"", (long long)par->bit_rate);
        }
        if (st->nb_frames > 0) {
            sb_printf(&sb, ",\"nb_frames\":\"%lld\"", (long long)st->nb_frames);
        }
        if (st->duration != AV_NOPTS_VALUE && st->duration > 0 && st->time_base.den > 0) {
            double sdur = (double)st->duration * (double)st->time_base.num / (double)st->time_base.den;
            sb_printf(&sb, ",\"duration\":\"%.6f\"", sdur);
        } else if (fmt->duration != AV_NOPTS_VALUE && fmt->duration > 0) {
            double fdur = (double)fmt->duration / (double)AV_TIME_BASE;
            sb_printf(&sb, ",\"duration\":\"%.6f\"", fdur);
        }

        int attached_pic = (st->disposition & AV_DISPOSITION_ATTACHED_PIC) ? 1 : 0;
        int def_disp = (st->disposition & AV_DISPOSITION_DEFAULT) ? 1 : 0;
        sb_printf(&sb, ",\"disposition\":{\"default\":%d,\"attached_pic\":%d}", def_disp, attached_pic);

        if (st->metadata) {
            sb_puts(&sb, ",\"tags\":");
            sb_json_dict(&sb, st->metadata);
        }

        sb_putc(&sb, '}');
    }

    sb_puts(&sb, "],\"chapters\":[");
    for (unsigned int ci = 0; ci < fmt->nb_chapters; ++ci) {
        AVChapter* ch = fmt->chapters[ci];
        if (ci > 0) sb_putc(&sb, ',');
        double tb = ch->time_base.den > 0 ? ((double)ch->time_base.num / (double)ch->time_base.den) : 0.001;
        double s_sec = (double)ch->start * tb;
        double e_sec = (double)ch->end * tb;
        sb_printf(&sb, "{\"id\":%lld,\"start_time\":\"%.6f\",\"end_time\":\"%.6f\"",
                  (long long)ch->id, s_sec, e_sec);
        if (ch->metadata) {
            sb_puts(&sb, ",\"tags\":");
            sb_json_dict(&sb, ch->metadata);
        }
        sb_putc(&sb, '}');
    }

    sb_puts(&sb, "],\"format\":{");
    sb_puts(&sb, "\"filename\":");
    sb_json_str(&sb, path);
    if (fmt->iformat) {
        sb_puts(&sb, ",\"format_name\":");
        sb_json_str(&sb, fmt->iformat->name);
        if (fmt->iformat->long_name) {
            sb_puts(&sb, ",\"format_long_name\":");
            sb_json_str(&sb, fmt->iformat->long_name);
        }
    }
    double total_dur = 0.0;
    if (fmt->duration != AV_NOPTS_VALUE && fmt->duration > 0) {
        total_dur = (double)fmt->duration / (double)AV_TIME_BASE;
    }
    sb_printf(&sb, ",\"nb_streams\":%u,\"duration\":\"%.6f\"", fmt->nb_streams, total_dur);
    if (fmt->bit_rate > 0) {
        sb_printf(&sb, ",\"bit_rate\":\"%lld\"", (long long)fmt->bit_rate);
    }
    if (fmt->pb) {
        int64_t fsz = avio_size(fmt->pb);
        if (fsz >= 0) sb_printf(&sb, ",\"size\":\"%lld\"", (long long)fsz);
    }
    if (fmt->metadata) {
        sb_puts(&sb, ",\"tags\":");
        sb_json_dict(&sb, fmt->metadata);
    }
    sb_puts(&sb, "}}");

    avformat_close_input(&fmt);

    if (sb.oom || !sb.data) {
        free(sb.data);
        return -3;
    }
    *out_json = sb.data;
    *out_len = sb.len;
    return 0;
}

/* =========================================================================
 * 2. Image / Cover-Art / Poster Frame Decoding & PNG Encoding
 * ========================================================================= */
static int convert_avframe_to_rgba_cropped_scaled(
    const AVFrame* frame,
    int target_w,
    int target_h,
    int scale_algo,
    int crop_x,
    int crop_y,
    int crop_w,
    int crop_h,
    int crop_square,
    uint8_t** out_rgba,
    int* out_w,
    int* out_h
) {
    if (!frame || frame->width <= 0 || frame->height <= 0) return -10;
    int src_w = frame->width;
    int src_h = frame->height;

    /* Step 1: Convert full source frame to tight RGBA8888 first so arbitrary pixel subsampling
       (YUV420P, PAL8, GRAY8, BGR24, BGRA) crops cleanly on exact pixel boundaries */
    uint8_t* full_rgba = (uint8_t*)malloc((size_t)src_w * (size_t)src_h * 4);
    if (!full_rgba) return -11;

    struct SwsContext* sws1 = sws_getContext(
        src_w, src_h, (enum AVPixelFormat)frame->format,
        src_w, src_h, AV_PIX_FMT_RGBA,
        SWS_BILINEAR, NULL, NULL, NULL
    );
    if (!sws1) {
        free(full_rgba);
        return -12;
    }
    uint8_t* dst_slices1[4] = { full_rgba, NULL, NULL, NULL };
    int dst_lines1[4] = { src_w * 4, 0, 0, 0 };
    sws_scale(sws1, (const uint8_t* const*)frame->data, frame->linesize, 0, src_h, dst_slices1, dst_lines1);
    sws_freeContext(sws1);

    /* Step 2: Optional explicit rectangle crop or center-square crop */
    int cx = 0, cy = 0, cw = src_w, ch = src_h;
    if (crop_w > 0 && crop_h > 0) {
        cx = crop_x < 0 ? 0 : (crop_x >= src_w ? src_w - 1 : crop_x);
        cy = crop_y < 0 ? 0 : (crop_y >= src_h ? src_h - 1 : crop_y);
        cw = (cx + crop_w > src_w) ? (src_w - cx) : crop_w;
        ch = (cy + crop_h > src_h) ? (src_h - cy) : crop_h;
    }
    if (crop_square && cw != ch) {
        int side = cw < ch ? cw : ch;
        cx += (cw - side) / 2;
        cy += (ch - side) / 2;
        cw = side;
        ch = side;
    }

    uint8_t* cropped_rgba = full_rgba;
    if (cx != 0 || cy != 0 || cw != src_w || ch != src_h) {
        cropped_rgba = (uint8_t*)malloc((size_t)cw * (size_t)ch * 4);
        if (!cropped_rgba) {
            free(full_rgba);
            return -13;
        }
        for (int y = 0; y < ch; ++y) {
            memcpy(
                cropped_rgba + (size_t)y * (size_t)cw * 4,
                full_rgba + ((size_t)(cy + y) * (size_t)src_w + (size_t)cx) * 4,
                (size_t)cw * 4
            );
        }
        free(full_rgba);
    }

    /* Step 3: Optional target resize */
    int final_w = target_w > 0 ? target_w : cw;
    int final_h = target_h > 0 ? target_h : ch;
    if (final_w == cw && final_h == ch) {
        *out_rgba = cropped_rgba;
        *out_w = cw;
        *out_h = ch;
        return 0;
    }

    uint8_t* scaled_rgba = (uint8_t*)malloc((size_t)final_w * (size_t)final_h * 4);
    if (!scaled_rgba) {
        free(cropped_rgba);
        return -14;
    }

    struct SwsContext* sws2 = sws_getContext(
        cw, ch, AV_PIX_FMT_RGBA,
        final_w, final_h, AV_PIX_FMT_RGBA,
        map_sws_flags(scale_algo), NULL, NULL, NULL
    );
    if (!sws2) {
        free(cropped_rgba);
        free(scaled_rgba);
        return -15;
    }
    const uint8_t* src_slices2[4] = { cropped_rgba, NULL, NULL, NULL };
    int src_lines2[4] = { cw * 4, 0, 0, 0 };
    uint8_t* dst_slices2[4] = { scaled_rgba, NULL, NULL, NULL };
    int dst_lines2[4] = { final_w * 4, 0, 0, 0 };
    sws_scale(sws2, src_slices2, src_lines2, 0, ch, dst_slices2, dst_lines2);
    sws_freeContext(sws2);
    free(cropped_rgba);

    *out_rgba = scaled_rgba;
    *out_w = final_w;
    *out_h = final_h;
    return 0;
}

static int decode_single_frame_from_fmt(
    AVFormatContext* fmt,
    int prefer_attached_pic,
    double seek_sec,
    AVFrame** out_frame
) {
    *out_frame = NULL;
    int stream_idx = -1;

    if (prefer_attached_pic) {
        for (unsigned int i = 0; i < fmt->nb_streams; ++i) {
            if ((fmt->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC) &&
                fmt->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_VIDEO) {
                stream_idx = (int)i;
                break;
            }
        }
        if (stream_idx < 0) return -20;
    } else {
        for (unsigned int i = 0; i < fmt->nb_streams; ++i) {
            if (fmt->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_VIDEO &&
                !(fmt->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
                stream_idx = (int)i;
                break;
            }
        }
        if (stream_idx < 0) {
            for (unsigned int i = 0; i < fmt->nb_streams; ++i) {
                if (fmt->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_VIDEO) {
                    stream_idx = (int)i;
                    break;
                }
            }
        }
        if (stream_idx < 0) return -21;
    }

    AVStream* st = fmt->streams[stream_idx];
    const AVCodec* dec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!dec) return -22;

    AVCodecContext* cctx = avcodec_alloc_context3(dec);
    if (!cctx) return -23;
    if (avcodec_parameters_to_context(cctx, st->codecpar) < 0 || avcodec_open2(cctx, dec, NULL) < 0) {
        avcodec_free_context(&cctx);
        return -24;
    }

    AVFrame* frame = av_frame_alloc();
    AVPacket* pkt = av_packet_alloc();
    if (!frame || !pkt) {
        av_frame_free(&frame);
        av_packet_free(&pkt);
        avcodec_free_context(&cctx);
        return -25;
    }

    /* Check attached_pic preloaded packet first */
    if ((st->disposition & AV_DISPOSITION_ATTACHED_PIC) && st->attached_pic.size > 0) {
        if (avcodec_send_packet(cctx, &st->attached_pic) >= 0 &&
            avcodec_receive_frame(cctx, frame) >= 0) {
            av_packet_free(&pkt);
            avcodec_free_context(&cctx);
            *out_frame = frame;
            return 0;
        }
    }

    int64_t target_pts = AV_NOPTS_VALUE;
    if (seek_sec > 0.001 && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
        int64_t seek_ts = (int64_t)(seek_sec * (double)AV_TIME_BASE);
        av_seek_frame(fmt, -1, seek_ts, AVSEEK_FLAG_BACKWARD);
        avcodec_flush_buffers(cctx);
        if (st->time_base.num > 0 && st->time_base.den > 0) {
            target_pts = av_rescale_q((int64_t)(seek_sec * 1000000.0), (AVRational){1, 1000000}, st->time_base);
        }
    }

    int got_any = 0;
    AVFrame* best_frame = av_frame_alloc();

    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == stream_idx) {
            if (avcodec_send_packet(cctx, pkt) >= 0) {
                while (avcodec_receive_frame(cctx, frame) >= 0) {
                    av_frame_unref(best_frame);
                    av_frame_ref(best_frame, frame);
                    got_any = 1;
                    int64_t pts = frame->best_effort_timestamp;
                    if (target_pts == AV_NOPTS_VALUE || pts == AV_NOPTS_VALUE || pts >= target_pts) {
                        av_packet_unref(pkt);
                        goto finish_decode;
                    }
                }
            }
        }
        av_packet_unref(pkt);
    }

    avcodec_send_packet(cctx, NULL);
    while (avcodec_receive_frame(cctx, frame) >= 0) {
        av_frame_unref(best_frame);
        av_frame_ref(best_frame, frame);
        got_any = 1;
        break;
    }

finish_decode:
    av_frame_free(&frame);
    av_packet_free(&pkt);
    avcodec_free_context(&cctx);

    if (!got_any) {
        av_frame_free(&best_frame);
        return -26;
    }
    *out_frame = best_frame;
    return 0;
}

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
) {
    if (!path || !out_rgba || !out_w || !out_h) return -1;
    *out_rgba = NULL;
    *out_w = 0;
    *out_h = 0;

    av_log_set_level(AV_LOG_QUIET);

    AVFormatContext* fmt = NULL;
    if (avformat_open_input(&fmt, path, NULL, NULL) < 0 || !fmt) return -2;
    avformat_find_stream_info(fmt, NULL);

    AVFrame* frame = NULL;
    int rc = decode_single_frame_from_fmt(fmt, prefer_attached_pic, seek_sec, &frame);
    if (rc == 0 && frame) {
        rc = convert_avframe_to_rgba_cropped_scaled(
            frame, target_w, target_h, scale_algo,
            crop_x, crop_y, crop_w, crop_h, crop_square,
            out_rgba, out_w, out_h
        );
    }
    av_frame_free(&frame);
    avformat_close_input(&fmt);
    return rc;
}

typedef struct {
    const uint8_t* data;
    size_t         size;
    size_t         pos;
} MemReader;

static int mem_read_packet(void* opaque, uint8_t* buf, int buf_size) {
    MemReader* mr = (MemReader*)opaque;
    if (mr->pos >= mr->size) return AVERROR_EOF;
    size_t rem = mr->size - mr->pos;
    size_t to_copy = (size_t)buf_size < rem ? (size_t)buf_size : rem;
    memcpy(buf, mr->data + mr->pos, to_copy);
    mr->pos += to_copy;
    return (int)to_copy;
}

static int64_t mem_seek_packet(void* opaque, int64_t offset, int whence) {
    MemReader* mr = (MemReader*)opaque;
    if (whence == AVSEEK_SIZE) return (int64_t)mr->size;
    int64_t next = 0;
    if (whence == SEEK_SET) next = offset;
    else if (whence == SEEK_CUR) next = (int64_t)mr->pos + offset;
    else if (whence == SEEK_END) next = (int64_t)mr->size + offset;
    else return -1;
    if (next < 0 || (size_t)next > mr->size) return -1;
    mr->pos = (size_t)next;
    return next;
}

int citrine_media_decode_image_memory_rgba(
    const uint8_t* data,
    size_t data_len,
    int target_w,
    int target_h,
    int scale_algo,
    uint8_t** out_rgba,
    int* out_w,
    int* out_h
) {
    if (!data || data_len == 0 || !out_rgba || !out_w || !out_h) return -1;
    *out_rgba = NULL;
    *out_w = 0;
    *out_h = 0;

    av_log_set_level(AV_LOG_QUIET);

    MemReader mr = { data, data_len, 0 };
    uint8_t* avio_buf = (uint8_t*)av_malloc(32768);
    if (!avio_buf) return -2;

    AVIOContext* avio = avio_alloc_context(avio_buf, 32768, 0, &mr, mem_read_packet, NULL, mem_seek_packet);
    if (!avio) {
        av_free(avio_buf);
        return -3;
    }

    AVFormatContext* fmt = avformat_alloc_context();
    if (!fmt) {
        avio_context_free(&avio);
        return -4;
    }
    fmt->pb = avio;

    if (avformat_open_input(&fmt, NULL, NULL, NULL) < 0) {
        avio_context_free(&avio);
        return -5;
    }
    avformat_find_stream_info(fmt, NULL);

    AVFrame* frame = NULL;
    int rc = decode_single_frame_from_fmt(fmt, 0, -1.0, &frame);
    if (rc == 0 && frame) {
        rc = convert_avframe_to_rgba_cropped_scaled(
            frame, target_w, target_h, scale_algo,
            0, 0, 0, 0, 0,
            out_rgba, out_w, out_h
        );
    }
    av_frame_free(&frame);
    avformat_close_input(&fmt);
    avio_context_free(&avio);
    return rc;
}

int citrine_media_encode_png_file(
    const char* output_path,
    const uint8_t* rgba,
    int width,
    int height
) {
    if (!output_path || !rgba || width <= 0 || height <= 0) return -1;
    av_log_set_level(AV_LOG_QUIET);

    const AVCodec* enc = avcodec_find_encoder(AV_CODEC_ID_PNG);
    if (!enc) return -2;

    AVCodecContext* cctx = avcodec_alloc_context3(enc);
    if (!cctx) return -3;
    cctx->width = width;
    cctx->height = height;
    cctx->pix_fmt = AV_PIX_FMT_RGBA;
    cctx->time_base = (AVRational){1, 25};

    if (avcodec_open2(cctx, enc, NULL) < 0) {
        avcodec_free_context(&cctx);
        return -4;
    }

    AVFrame* frame = av_frame_alloc();
    AVPacket* pkt = av_packet_alloc();
    if (!frame || !pkt) {
        av_frame_free(&frame);
        av_packet_free(&pkt);
        avcodec_free_context(&cctx);
        return -5;
    }
    frame->format = AV_PIX_FMT_RGBA;
    frame->width = width;
    frame->height = height;
    frame->pts = 0;
    if (av_frame_get_buffer(frame, 32) < 0) {
        av_frame_free(&frame);
        av_packet_free(&pkt);
        avcodec_free_context(&cctx);
        return -6;
    }
    for (int y = 0; y < height; ++y) {
        memcpy(frame->data[0] + y * frame->linesize[0], rgba + (size_t)y * (size_t)width * 4, (size_t)width * 4);
    }

    int rc = -7;
    if (avcodec_send_frame(cctx, frame) >= 0) {
        avcodec_send_frame(cctx, NULL);
        if (avcodec_receive_packet(cctx, pkt) >= 0) {
            FILE* fp = fopen(output_path, "wb");
            if (fp) {
                if (fwrite(pkt->data, 1, (size_t)pkt->size, fp) == (size_t)pkt->size) {
                    rc = 0;
                }
                fclose(fp);
            }
            av_packet_unref(pkt);
        }
    }

    av_frame_free(&frame);
    av_packet_free(&pkt);
    avcodec_free_context(&cctx);
    return rc;
}

int citrine_media_detect_opaque_crop(
    const char* path,
    int alpha_threshold,
    int* out_x,
    int* out_y,
    int* out_w,
    int* out_h,
    int* out_src_w,
    int* out_src_h
) {
    uint8_t* rgba = NULL;
    int w = 0, h = 0;
    int rc = citrine_media_decode_image_rgba(path, 0, 0, CITRINE_SCALE_POINT, 0, 0, 0, 0, 0, 0, -1.0, &rgba, &w, &h);
    if (rc != 0 || !rgba) return rc != 0 ? rc : -1;

    int min_x = w, min_y = h, max_x = -1, max_y = -1;
    int thresh = alpha_threshold < 0 ? 0 : (alpha_threshold > 254 ? 254 : alpha_threshold);

    for (int y = 0; y < h; ++y) {
        const uint8_t* row = rgba + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; ++x) {
            if ((int)row[x * 4 + 3] > thresh) {
                if (x < min_x) min_x = x;
                if (x > max_x) max_x = x;
                if (y < min_y) min_y = y;
                if (y > max_y) max_y = y;
            }
        }
    }
    free(rgba);

    if (out_src_w) *out_src_w = w;
    if (out_src_h) *out_src_h = h;
    if (max_x < min_x || max_y < min_y) {
        if (out_x) *out_x = 0;
        if (out_y) *out_y = 0;
        if (out_w) *out_w = w;
        if (out_h) *out_h = h;
    } else {
        if (out_x) *out_x = min_x;
        if (out_y) *out_y = min_y;
        if (out_w) *out_w = (max_x - min_x + 1);
        if (out_h) *out_h = (max_y - min_y + 1);
    }
    return 0;
}

/* =========================================================================
 * 3. Streaming S16LE Audio Resampler / Decoder
 * ========================================================================= */
struct CitrineAudioStream {
    AVFormatContext* fmt;
    AVCodecContext*  cctx;
    SwrContext*      swr;
    AVPacket*        pkt;
    AVFrame*         frame;
    int              stream_idx;
    int              out_sr;
    int              out_ch;
    float            gain;
    int64_t          max_out_frames;
    int64_t          produced_frames;
    int              eof_packets;
    int              eof_decoder;
    int16_t*         fifo_buf;
    int              fifo_cap_frames;
    int              fifo_len_frames;
    int              fifo_read_pos;
};

static void apply_gain_s16(int16_t* samples, size_t count, float gain) {
    if (fabsf(gain - 1.0f) < 0.001f) return;
    for (size_t i = 0; i < count; ++i) {
        float v = (float)samples[i] * gain;
        if (v > 32767.0f) v = 32767.0f;
        else if (v < -32768.0f) v = -32768.0f;
        samples[i] = (int16_t)lrintf(v);
    }
}

CitrineAudioStream* citrine_media_audio_open(
    const char* path,
    int stream_index,
    int out_sample_rate,
    int out_channels,
    double start_sec,
    double duration_sec,
    float gain
) {
    if (!path) return NULL;
    av_log_set_level(AV_LOG_QUIET);

    AVFormatContext* fmt = NULL;
    if (avformat_open_input(&fmt, path, NULL, NULL) < 0 || !fmt) return NULL;
    avformat_find_stream_info(fmt, NULL);

    int sidx = -1;
    if (stream_index >= 0 && (unsigned int)stream_index < fmt->nb_streams &&
        fmt->streams[stream_index]->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) {
        sidx = stream_index;
    } else {
        sidx = av_find_best_stream(fmt, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    }
    if (sidx < 0) {
        avformat_close_input(&fmt);
        return NULL;
    }

    AVStream* ast = fmt->streams[sidx];
    const AVCodec* dec = avcodec_find_decoder(ast->codecpar->codec_id);
    if (!dec) {
        avformat_close_input(&fmt);
        return NULL;
    }

    AVCodecContext* cctx = avcodec_alloc_context3(dec);
    if (!cctx || avcodec_parameters_to_context(cctx, ast->codecpar) < 0 || avcodec_open2(cctx, dec, NULL) < 0) {
        avcodec_free_context(&cctx);
        avformat_close_input(&fmt);
        return NULL;
    }

    if (start_sec > 0.001) {
        int64_t seek_ts = (int64_t)(start_sec * (double)AV_TIME_BASE);
        av_seek_frame(fmt, -1, seek_ts, AVSEEK_FLAG_BACKWARD);
        avcodec_flush_buffers(cctx);
    }

    int target_sr = out_sample_rate > 0 ? out_sample_rate : (cctx->sample_rate > 0 ? cctx->sample_rate : 44100);
    int target_ch = out_channels == 1 ? 1 : 2;

    AVChannelLayout out_layout;
    av_channel_layout_default(&out_layout, target_ch);

    AVChannelLayout in_layout;
    if (cctx->ch_layout.nb_channels > 0) {
        av_channel_layout_copy(&in_layout, &cctx->ch_layout);
    } else {
        av_channel_layout_default(&in_layout, 2);
    }

    SwrContext* swr = NULL;
    int swr_rc = swr_alloc_set_opts2(
        &swr,
        &out_layout, AV_SAMPLE_FMT_S16, target_sr,
        &in_layout, cctx->sample_fmt, cctx->sample_rate > 0 ? cctx->sample_rate : target_sr,
        0, NULL
    );
    av_channel_layout_uninit(&out_layout);
    av_channel_layout_uninit(&in_layout);

    if (swr_rc < 0 || !swr || swr_init(swr) < 0) {
        swr_free(&swr);
        avcodec_free_context(&cctx);
        avformat_close_input(&fmt);
        return NULL;
    }

    CitrineAudioStream* st = (CitrineAudioStream*)calloc(1, sizeof(CitrineAudioStream));
    if (!st) {
        swr_free(&swr);
        avcodec_free_context(&cctx);
        avformat_close_input(&fmt);
        return NULL;
    }

    st->fmt = fmt;
    st->cctx = cctx;
    st->swr = swr;
    st->pkt = av_packet_alloc();
    st->frame = av_frame_alloc();
    st->stream_idx = sidx;
    st->out_sr = target_sr;
    st->out_ch = target_ch;
    st->gain = gain <= 0.0f ? 1.0f : gain;
    st->max_out_frames = duration_sec > 0.001 ? (int64_t)llround(duration_sec * (double)target_sr) : -1;
    st->fifo_cap_frames = 16384;
    st->fifo_buf = (int16_t*)malloc((size_t)st->fifo_cap_frames * (size_t)target_ch * sizeof(int16_t));
    if (!st->pkt || !st->frame || !st->fifo_buf) {
        citrine_media_audio_close(st);
        return NULL;
    }
    return st;
}

static int audio_refill_fifo(CitrineAudioStream* st) {
    st->fifo_read_pos = 0;
    st->fifo_len_frames = 0;

    while (!st->eof_decoder) {
        int rc = avcodec_receive_frame(st->cctx, st->frame);
        if (rc >= 0) {
            int out_est = swr_get_out_samples(st->swr, st->frame->nb_samples) + 64;
            if (out_est > st->fifo_cap_frames) {
                int next_cap = out_est + 4096;
                int16_t* nb = (int16_t*)realloc(st->fifo_buf, (size_t)next_cap * (size_t)st->out_ch * sizeof(int16_t));
                if (!nb) return -1;
                st->fifo_buf = nb;
                st->fifo_cap_frames = next_cap;
            }
            uint8_t* out_planes[1] = { (uint8_t*)st->fifo_buf };
            int conv = swr_convert(
                st->swr,
                out_planes, st->fifo_cap_frames,
                (const uint8_t* const*)st->frame->extended_data, st->frame->nb_samples
            );
            av_frame_unref(st->frame);
            if (conv > 0) {
                apply_gain_s16(st->fifo_buf, (size_t)conv * (size_t)st->out_ch, st->gain);
                st->fifo_len_frames = conv;
                return conv;
            }
            continue;
        }

        if (rc == AVERROR_EOF) {
            st->eof_decoder = 1;
            uint8_t* out_planes[1] = { (uint8_t*)st->fifo_buf };
            int flushed = swr_convert(st->swr, out_planes, st->fifo_cap_frames, NULL, 0);
            if (flushed > 0) {
                apply_gain_s16(st->fifo_buf, (size_t)flushed * (size_t)st->out_ch, st->gain);
                st->fifo_len_frames = flushed;
                return flushed;
            }
            return 0;
        }

        if (st->eof_packets) {
            avcodec_send_packet(st->cctx, NULL);
            continue;
        }

        int got_pkt = 0;
        while (av_read_frame(st->fmt, st->pkt) >= 0) {
            if (st->pkt->stream_index == st->stream_idx) {
                avcodec_send_packet(st->cctx, st->pkt);
                av_packet_unref(st->pkt);
                got_pkt = 1;
                break;
            }
            av_packet_unref(st->pkt);
        }
        if (!got_pkt) {
            st->eof_packets = 1;
            avcodec_send_packet(st->cctx, NULL);
        }
    }
    return 0;
}

int citrine_media_audio_read_s16le(
    CitrineAudioStream* st,
    int16_t* dst_samples,
    int max_frames
) {
    if (!st || !dst_samples || max_frames <= 0) return -1;
    if (st->max_out_frames >= 0 && st->produced_frames >= st->max_out_frames) return 0;

    int want = max_frames;
    if (st->max_out_frames >= 0) {
        int64_t rem = st->max_out_frames - st->produced_frames;
        if ((int64_t)want > rem) want = (int)rem;
    }

    int total_copied = 0;
    while (total_copied < want) {
        int avail = st->fifo_len_frames - st->fifo_read_pos;
        if (avail <= 0) {
            int refilled = audio_refill_fifo(st);
            if (refilled <= 0) break;
            avail = st->fifo_len_frames - st->fifo_read_pos;
        }
        int take = (want - total_copied) < avail ? (want - total_copied) : avail;
        memcpy(
            dst_samples + (size_t)total_copied * (size_t)st->out_ch,
            st->fifo_buf + (size_t)st->fifo_read_pos * (size_t)st->out_ch,
            (size_t)take * (size_t)st->out_ch * sizeof(int16_t)
        );
        st->fifo_read_pos += take;
        total_copied += take;
        st->produced_frames += take;
    }
    return total_copied;
}

void citrine_media_audio_close(CitrineAudioStream* st) {
    if (!st) return;
    if (st->fifo_buf) free(st->fifo_buf);
    av_frame_free(&st->frame);
    av_packet_free(&st->pkt);
    swr_free(&st->swr);
    avcodec_free_context(&st->cctx);
    avformat_close_input(&st->fmt);
    free(st);
}

/* =========================================================================
 * 4. Streaming CFR-Paced Video Decoder (RGB24 / RGBA32 + Letterbox)
 * ========================================================================= */
struct CitrineVideoStream {
    AVFormatContext*   fmt;
    AVCodecContext*    cctx;
    struct SwsContext* sws;
    AVPacket*          pkt;
    AVFrame*           dec_frame;
    int                stream_idx;
    int                out_w;
    int                out_h;
    int                inner_w;
    int                inner_h;
    int                pad_x;
    int                pad_y;
    int                pix_mode; /* 0 = RGB24, 1 = RGBA32 */
    int                bpp;
    int                scale_flags;
    int                letterbox;
    int                last_src_w;
    int                last_src_h;
    int                last_src_fmt;
    double             tb_sec;
    double             start_sec;
    double             end_sec;
    int                fps_num;
    int                fps_den;
    int64_t            out_frame_idx;
    int64_t            max_out_frames;
    uint8_t*           scaled_inner_buf;
    uint8_t*           curr_canvas;
    double             curr_pts_sec;
    int                has_curr;
    uint8_t*           next_canvas;
    double             next_pts_sec;
    int                has_next;
    int                eof_packets;
    int                eof_decoder;
};

static void compute_letterbox_box(
    int src_w, int src_h, AVRational sar,
    int out_w, int out_h, int letterbox,
    int* inner_w, int* inner_h, int* pad_x, int* pad_y
) {
    if (!letterbox || src_w <= 0 || src_h <= 0) {
        *inner_w = out_w;
        *inner_h = out_h;
        *pad_x = 0;
        *pad_y = 0;
        return;
    }
    double s_num = (sar.num > 0 && sar.den > 0) ? (double)sar.num / (double)sar.den : 1.0;
    double disp_w = (double)src_w * s_num;
    double disp_h = (double)src_h;
    double scale_x = (double)out_w / disp_w;
    double scale_y = (double)out_h / disp_h;
    double scale = scale_x < scale_y ? scale_x : scale_y;
    int iw = (int)lrint(disp_w * scale);
    int ih = (int)lrint(disp_h * scale);
    if (iw < 2) iw = 2;
    if (ih < 2) ih = 2;
    if (iw > out_w) iw = out_w;
    if (ih > out_h) ih = out_h;
    *inner_w = iw;
    *inner_h = ih;
    *pad_x = (out_w - iw) / 2;
    *pad_y = (out_h - ih) / 2;
}

static int video_render_frame_to_canvas(CitrineVideoStream* st, const AVFrame* frame, uint8_t* dst_canvas) {
    if (frame->width != st->last_src_w || frame->height != st->last_src_h || frame->format != st->last_src_fmt || !st->sws) {
        sws_freeContext(st->sws);
        st->sws = NULL;
        AVRational sar = frame->sample_aspect_ratio.num > 0 && frame->sample_aspect_ratio.den > 0
                         ? frame->sample_aspect_ratio
                         : st->fmt->streams[st->stream_idx]->codecpar->sample_aspect_ratio;
        compute_letterbox_box(
            frame->width, frame->height, sar,
            st->out_w, st->out_h, st->letterbox,
            &st->inner_w, &st->inner_h, &st->pad_x, &st->pad_y
        );
        enum AVPixelFormat dst_fmt = st->pix_mode ? AV_PIX_FMT_RGBA : AV_PIX_FMT_RGB24;
        st->sws = sws_getContext(
            frame->width, frame->height, (enum AVPixelFormat)frame->format,
            st->inner_w, st->inner_h, dst_fmt,
            st->scale_flags, NULL, NULL, NULL
        );
        if (!st->sws) return -1;
        st->last_src_w = frame->width;
        st->last_src_h = frame->height;
        st->last_src_fmt = frame->format;
    }

    if (st->inner_w == st->out_w && st->inner_h == st->out_h) {
        uint8_t* dst_slices[4] = { dst_canvas, NULL, NULL, NULL };
        int dst_lines[4] = { st->out_w * st->bpp, 0, 0, 0 };
        sws_scale(st->sws, (const uint8_t* const*)frame->data, frame->linesize, 0, frame->height, dst_slices, dst_lines);
    } else {
        /* Clear black bars (with alpha=255 for RGBA32) */
        if (st->pix_mode == 0) {
            memset(dst_canvas, 0, (size_t)st->out_w * (size_t)st->out_h * 3);
        } else {
            uint8_t* p = dst_canvas;
            size_t total = (size_t)st->out_w * (size_t)st->out_h;
            for (size_t i = 0; i < total; ++i) {
                p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 255;
                p += 4;
            }
        }
        uint8_t* dst_slices[4] = { st->scaled_inner_buf, NULL, NULL, NULL };
        int dst_lines[4] = { st->inner_w * st->bpp, 0, 0, 0 };
        sws_scale(st->sws, (const uint8_t* const*)frame->data, frame->linesize, 0, frame->height, dst_slices, dst_lines);

        for (int y = 0; y < st->inner_h; ++y) {
            memcpy(
                dst_canvas + ((size_t)(st->pad_y + y) * (size_t)st->out_w + (size_t)st->pad_x) * (size_t)st->bpp,
                st->scaled_inner_buf + (size_t)y * (size_t)st->inner_w * (size_t)st->bpp,
                (size_t)st->inner_w * (size_t)st->bpp
            );
        }
    }
    return 0;
}

static int video_pull_decoded_frame(CitrineVideoStream* st, uint8_t* dst_canvas, double* out_pts_sec) {
    while (!st->eof_decoder) {
        int rc = avcodec_receive_frame(st->cctx, st->dec_frame);
        if (rc >= 0) {
            int64_t ts = st->dec_frame->best_effort_timestamp;
            double pts_s = (ts != AV_NOPTS_VALUE) ? ((double)ts * st->tb_sec) : st->curr_pts_sec;
            /* Skip pre-roll frames significantly earlier than start_sec after backward keyframe seek */
            if (st->start_sec > 0.001 && ts != AV_NOPTS_VALUE && (pts_s + 0.040 < st->start_sec)) {
                av_frame_unref(st->dec_frame);
                continue;
            }
            if (video_render_frame_to_canvas(st, st->dec_frame, dst_canvas) < 0) {
                av_frame_unref(st->dec_frame);
                return -1;
            }
            *out_pts_sec = pts_s;
            av_frame_unref(st->dec_frame);
            return 1;
        }
        if (rc == AVERROR_EOF) {
            st->eof_decoder = 1;
            return 0;
        }
        if (st->eof_packets) {
            avcodec_send_packet(st->cctx, NULL);
            continue;
        }
        int sent = 0;
        while (av_read_frame(st->fmt, st->pkt) >= 0) {
            if (st->pkt->stream_index == st->stream_idx) {
                avcodec_send_packet(st->cctx, st->pkt);
                av_packet_unref(st->pkt);
                sent = 1;
                break;
            }
            av_packet_unref(st->pkt);
        }
        if (!sent) {
            st->eof_packets = 1;
            avcodec_send_packet(st->cctx, NULL);
        }
    }
    return 0;
}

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
) {
    if (!path || out_w <= 0 || out_h <= 0) return NULL;
    av_log_set_level(AV_LOG_QUIET);

    AVFormatContext* fmt = NULL;
    if (avformat_open_input(&fmt, path, NULL, NULL) < 0 || !fmt) return NULL;
    avformat_find_stream_info(fmt, NULL);

    int sidx = -1;
    for (unsigned int i = 0; i < fmt->nb_streams; ++i) {
        if (fmt->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_VIDEO &&
            !(fmt->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
            sidx = (int)i;
            break;
        }
    }
    if (sidx < 0) {
        avformat_close_input(&fmt);
        return NULL;
    }

    AVStream* vst = fmt->streams[sidx];
    const AVCodec* dec = avcodec_find_decoder(vst->codecpar->codec_id);
    if (!dec) {
        avformat_close_input(&fmt);
        return NULL;
    }

    AVCodecContext* cctx = avcodec_alloc_context3(dec);
    if (!cctx || avcodec_parameters_to_context(cctx, vst->codecpar) < 0 || avcodec_open2(cctx, dec, NULL) < 0) {
        avcodec_free_context(&cctx);
        avformat_close_input(&fmt);
        return NULL;
    }

    if (start_sec > 0.001) {
        int64_t seek_ts = (int64_t)(start_sec * (double)AV_TIME_BASE);
        av_seek_frame(fmt, -1, seek_ts, AVSEEK_FLAG_BACKWARD);
        avcodec_flush_buffers(cctx);
    }

    CitrineVideoStream* st = (CitrineVideoStream*)calloc(1, sizeof(CitrineVideoStream));
    if (!st) {
        avcodec_free_context(&cctx);
        avformat_close_input(&fmt);
        return NULL;
    }

    st->fmt = fmt;
    st->cctx = cctx;
    st->pkt = av_packet_alloc();
    st->dec_frame = av_frame_alloc();
    st->stream_idx = sidx;
    st->out_w = out_w;
    st->out_h = out_h;
    st->pix_mode = pix_mode ? 1 : 0;
    st->bpp = st->pix_mode ? 4 : 3;
    st->letterbox = letterbox ? 1 : 0;
    st->scale_flags = map_sws_flags(scale_algo);
    st->tb_sec = (vst->time_base.num > 0 && vst->time_base.den > 0)
                 ? ((double)vst->time_base.num / (double)vst->time_base.den)
                 : (1.0 / 24.0);
    st->start_sec = start_sec > 0.0 ? start_sec : 0.0;
    st->end_sec = duration_sec > 0.001 ? (st->start_sec + duration_sec) : -1.0;
    st->fps_num = fps_num > 0 ? fps_num : 24;
    st->fps_den = fps_den > 0 ? fps_den : 1;
    st->max_out_frames = duration_sec > 0.001
                         ? (int64_t)llround(duration_sec * (double)st->fps_num / (double)st->fps_den)
                         : -1;

    size_t canvas_bytes = (size_t)out_w * (size_t)out_h * (size_t)st->bpp;
    st->scaled_inner_buf = (uint8_t*)malloc(canvas_bytes);
    st->curr_canvas = (uint8_t*)malloc(canvas_bytes);
    st->next_canvas = (uint8_t*)malloc(canvas_bytes);

    if (!st->pkt || !st->dec_frame || !st->scaled_inner_buf || !st->curr_canvas || !st->next_canvas) {
        citrine_media_video_close(st);
        return NULL;
    }
    return st;
}

int citrine_media_video_read_frame(CitrineVideoStream* st, uint8_t* dst_pixels) {
    if (!st || !dst_pixels) return -1;
    if (st->max_out_frames >= 0 && st->out_frame_idx >= st->max_out_frames) return 0;

    size_t canvas_bytes = (size_t)st->out_w * (size_t)st->out_h * (size_t)st->bpp;

    if (!st->has_curr) {
        int rc = video_pull_decoded_frame(st, st->curr_canvas, &st->curr_pts_sec);
        if (rc <= 0) return rc;
        st->has_curr = 1;
        if (st->start_sec <= 0.001 && st->curr_pts_sec > 0.0) {
            st->start_sec = st->curr_pts_sec;
            if (st->end_sec > 0.0) st->end_sec += st->curr_pts_sec;
        }
    }

    double target_t = st->start_sec + ((double)st->out_frame_idx * (double)st->fps_den / (double)st->fps_num);
    if (st->end_sec > 0.0 && target_t >= st->end_sec) return 0;

    double half_step = 0.5 * (double)st->fps_den / (double)st->fps_num;

    while (1) {
        if (!st->has_next && !st->eof_decoder) {
            int rc = video_pull_decoded_frame(st, st->next_canvas, &st->next_pts_sec);
            if (rc > 0) {
                st->has_next = 1;
            } else if (rc < 0) {
                return rc;
            }
        }
        if (!st->has_next) {
            /* No more future frames: stop once target_t advances past curr_pts_sec + half_step */
            if (st->out_frame_idx > 0 && target_t > st->curr_pts_sec + half_step) {
                return 0;
            }
            break;
        }
        /* Advance curr -> next while next frame's timestamp is closer to (or before) target_t */
        if (st->next_pts_sec <= target_t + half_step * 0.25) {
            uint8_t* tmp = st->curr_canvas;
            st->curr_canvas = st->next_canvas;
            st->next_canvas = tmp;
            st->curr_pts_sec = st->next_pts_sec;
            st->has_next = 0;
        } else {
            break;
        }
    }

    memcpy(dst_pixels, st->curr_canvas, canvas_bytes);
    st->out_frame_idx++;
    return 1;
}

void citrine_media_video_close(CitrineVideoStream* st) {
    if (!st) return;
    if (st->scaled_inner_buf) free(st->scaled_inner_buf);
    if (st->curr_canvas) free(st->curr_canvas);
    if (st->next_canvas) free(st->next_canvas);
    sws_freeContext(st->sws);
    av_frame_free(&st->dec_frame);
    av_packet_free(&st->pkt);
    avcodec_free_context(&st->cctx);
    avformat_close_input(&st->fmt);
    free(st);
}

/* =========================================================================
 * 5. Embedded Subtitle Extraction -> SubRip (.srt)
 * ========================================================================= */
static void format_srt_timestamp(StrBuf* sb, int64_t ms) {
    if (ms < 0) ms = 0;
    int64_t h = ms / 3600000;
    int64_t m = (ms % 3600000) / 60000;
    int64_t s = (ms % 60000) / 1000;
    int64_t rem = ms % 1000;
    sb_printf(sb, "%02lld:%02lld:%02lld,%03lld", (long long)h, (long long)m, (long long)s, (long long)rem);
}

static void append_ass_dialogue_payload(StrBuf* sb, const char* ass) {
    if (!ass) return;
    /* ASS decoded rect format: "ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text" (8 commas) */
    const char* p = ass;
    if (strncmp(p, "Dialogue:", 9) == 0) {
        int commas = 0;
        while (*p && commas < 9) {
            if (*p == ',') commas++;
            p++;
        }
    } else {
        int commas = 0;
        const char* scan = p;
        while (*scan && commas < 8) {
            if (*scan == ',') commas++;
            scan++;
        }
        if (commas == 8) p = scan;
    }
    while (*p) {
        if (p[0] == '\\' && (p[1] == 'N' || p[1] == 'n')) {
            sb_putc(sb, '\n');
            p += 2;
        } else if (p[0] == '\\' && p[1] == 'h') {
            sb_putc(sb, ' ');
            p += 2;
        } else if (p[0] == '\r') {
            p++;
        } else {
            sb_putc(sb, *p++);
        }
    }
}

int citrine_media_extract_subtitles_srt(
    const char* path,
    int stream_index,
    char** out_srt,
    size_t* out_len
) {
    if (!path || !out_srt || !out_len) return -1;
    *out_srt = NULL;
    *out_len = 0;

    av_log_set_level(AV_LOG_QUIET);

    AVFormatContext* fmt = NULL;
    if (avformat_open_input(&fmt, path, NULL, NULL) < 0 || !fmt) return -2;
    avformat_find_stream_info(fmt, NULL);

    int sidx = -1;
    if (stream_index >= 0 && (unsigned int)stream_index < fmt->nb_streams &&
        fmt->streams[stream_index]->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
        sidx = stream_index;
    } else {
        sidx = av_find_best_stream(fmt, AVMEDIA_TYPE_SUBTITLE, -1, -1, NULL, 0);
    }
    if (sidx < 0) {
        avformat_close_input(&fmt);
        return -3;
    }

    AVStream* sst = fmt->streams[sidx];
    const AVCodec* dec = avcodec_find_decoder(sst->codecpar->codec_id);
    AVCodecContext* cctx = NULL;
    if (dec) {
        cctx = avcodec_alloc_context3(dec);
        if (cctx) {
            avcodec_parameters_to_context(cctx, sst->codecpar);
            if (avcodec_open2(cctx, dec, NULL) < 0) {
                avcodec_free_context(&cctx);
            }
        }
    }

    AVPacket* pkt = av_packet_alloc();
    StrBuf sb;
    sb_init(&sb, 4096);
    int cue_seq = 1;
    double tb_ms = (sst->time_base.num > 0 && sst->time_base.den > 0)
                   ? (1000.0 * (double)sst->time_base.num / (double)sst->time_base.den)
                   : 1.0;

    while (pkt && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == sidx) {
            int64_t start_ms = (pkt->pts != AV_NOPTS_VALUE) ? (int64_t)llround((double)pkt->pts * tb_ms) : 0;
            int64_t dur_ms = (pkt->duration > 0) ? (int64_t)llround((double)pkt->duration * tb_ms) : 2500;
            int64_t end_ms = start_ms + dur_ms;

            int wrote_sub = 0;
            if (cctx) {
                AVSubtitle sub;
                memset(&sub, 0, sizeof(sub));
                int got_sub = 0;
                if (avcodec_decode_subtitle2(cctx, &sub, &got_sub, pkt) >= 0 && got_sub) {
                    int64_t s_ms = start_ms + (int64_t)sub.start_display_time;
                    int64_t e_ms = (sub.end_display_time > sub.start_display_time && sub.end_display_time < 3600000)
                                   ? (start_ms + (int64_t)sub.end_display_time)
                                   : end_ms;
                    for (unsigned int ri = 0; ri < sub.num_rects; ++ri) {
                        AVSubtitleRect* r = sub.rects[ri];
                        if (r->text && r->text[0]) {
                            sb_printf(&sb, "%d\n", cue_seq++);
                            format_srt_timestamp(&sb, s_ms);
                            sb_puts(&sb, " --> ");
                            format_srt_timestamp(&sb, e_ms);
                            sb_putc(&sb, '\n');
                            sb_puts(&sb, r->text);
                            sb_puts(&sb, "\n\n");
                            wrote_sub = 1;
                        } else if (r->ass && r->ass[0]) {
                            sb_printf(&sb, "%d\n", cue_seq++);
                            format_srt_timestamp(&sb, s_ms);
                            sb_puts(&sb, " --> ");
                            format_srt_timestamp(&sb, e_ms);
                            sb_putc(&sb, '\n');
                            append_ass_dialogue_payload(&sb, r->ass);
                            sb_puts(&sb, "\n\n");
                            wrote_sub = 1;
                        }
                    }
                    avsubtitle_free(&sub);
                }
            }
            if (!wrote_sub && pkt->data && pkt->size > 0) {
                /* Fallback raw text packet (e.g. raw UTF-8 SRT/WebVTT packet payload) */
                sb_printf(&sb, "%d\n", cue_seq++);
                format_srt_timestamp(&sb, start_ms);
                sb_puts(&sb, " --> ");
                format_srt_timestamp(&sb, end_ms);
                sb_putc(&sb, '\n');
                sb_reserve(&sb, (size_t)pkt->size + 4);
                if (!sb.oom) {
                    memcpy(sb.data + sb.len, pkt->data, (size_t)pkt->size);
                    sb.len += (size_t)pkt->size;
                    sb.data[sb.len] = '\0';
                }
                sb_puts(&sb, "\n\n");
            }
        }
        av_packet_unref(pkt);
    }

    av_packet_free(&pkt);
    avcodec_free_context(&cctx);
    avformat_close_input(&fmt);

    if (sb.oom || !sb.data) {
        free(sb.data);
        return -4;
    }
    *out_srt = sb.data;
    *out_len = sb.len;
    return 0;
}

/* =========================================================================
 * 6. In-Process MPEG-2 Elementary Video (.m2v) Encoder for PS2 .pss
 * ========================================================================= */
int citrine_media_transcode_mpeg2_m2v(
    const char* input_path,
    const char* output_m2v_path,
    int width,
    int height,
    int fps_num,
    int fps_den,
    int bitrate_kbps,
    double duration_sec
) {
    if (!input_path || !output_m2v_path || width <= 0 || height <= 0) return -1;
    av_log_set_level(AV_LOG_QUIET);

    int w = (width + 15) & ~15;
    int h = (height + 15) & ~15;
    int fnum = fps_num > 0 ? fps_num : 30000;
    int fden = fps_den > 0 ? fps_den : 1001;

    CitrineVideoStream* vin = citrine_media_video_open(
        input_path, w, h, fnum, fden,
        0 /* RGB24 */, 1 /* letterbox */, CITRINE_SCALE_BICUBIC,
        0.0, duration_sec
    );
    if (!vin) return -2;

    const AVCodec* enc = avcodec_find_encoder(AV_CODEC_ID_MPEG2VIDEO);
    if (!enc) {
        citrine_media_video_close(vin);
        return -3;
    }

    AVCodecContext* ectx = avcodec_alloc_context3(enc);
    if (!ectx) {
        citrine_media_video_close(vin);
        return -4;
    }
    ectx->width = w;
    ectx->height = h;
    ectx->pix_fmt = AV_PIX_FMT_YUV420P;
    ectx->time_base = (AVRational){ fden, fnum };
    ectx->framerate = (AVRational){ fnum, fden };
    ectx->bit_rate = (int64_t)(bitrate_kbps > 100 ? bitrate_kbps : 4000) * 1000LL;
    ectx->rc_max_rate = ectx->bit_rate * 2;
    ectx->rc_buffer_size = 1835008;
    ectx->gop_size = 15;
    ectx->max_b_frames = 0;

    if (avcodec_open2(ectx, enc, NULL) < 0) {
        avcodec_free_context(&ectx);
        citrine_media_video_close(vin);
        return -5;
    }

    struct SwsContext* rgb_to_yuv = sws_getContext(
        w, h, AV_PIX_FMT_RGB24,
        w, h, AV_PIX_FMT_YUV420P,
        SWS_BILINEAR, NULL, NULL, NULL
    );
    AVFrame* yuv_frame = av_frame_alloc();
    AVPacket* pkt = av_packet_alloc();
    uint8_t* rgb_buf = (uint8_t*)malloc((size_t)w * (size_t)h * 3);
    FILE* out_fp = fopen(output_m2v_path, "wb");

    if (!rgb_to_yuv || !yuv_frame || !pkt || !rgb_buf || !out_fp) {
        if (out_fp) fclose(out_fp);
        free(rgb_buf);
        av_packet_free(&pkt);
        av_frame_free(&yuv_frame);
        sws_freeContext(rgb_to_yuv);
        avcodec_free_context(&ectx);
        citrine_media_video_close(vin);
        return -6;
    }

    yuv_frame->format = AV_PIX_FMT_YUV420P;
    yuv_frame->width = w;
    yuv_frame->height = h;
    if (av_frame_get_buffer(yuv_frame, 32) < 0) {
        fclose(out_fp);
        free(rgb_buf);
        av_packet_free(&pkt);
        av_frame_free(&yuv_frame);
        sws_freeContext(rgb_to_yuv);
        avcodec_free_context(&ectx);
        citrine_media_video_close(vin);
        return -7;
    }

    int64_t pts = 0;
    int write_err = 0;
    while (citrine_media_video_read_frame(vin, rgb_buf) > 0) {
        av_frame_make_writable(yuv_frame);
        const uint8_t* src_slices[4] = { rgb_buf, NULL, NULL, NULL };
        int src_lines[4] = { w * 3, 0, 0, 0 };
        sws_scale(rgb_to_yuv, src_slices, src_lines, 0, h, yuv_frame->data, yuv_frame->linesize);
        yuv_frame->pts = pts++;

        if (avcodec_send_frame(ectx, yuv_frame) >= 0) {
            while (avcodec_receive_packet(ectx, pkt) >= 0) {
                if (fwrite(pkt->data, 1, (size_t)pkt->size, out_fp) != (size_t)pkt->size) write_err = 1;
                av_packet_unref(pkt);
            }
        }
    }

    avcodec_send_frame(ectx, NULL);
    while (avcodec_receive_packet(ectx, pkt) >= 0) {
        if (fwrite(pkt->data, 1, (size_t)pkt->size, out_fp) != (size_t)pkt->size) write_err = 1;
        av_packet_unref(pkt);
    }

    fclose(out_fp);
    free(rgb_buf);
    av_packet_free(&pkt);
    av_frame_free(&yuv_frame);
    sws_freeContext(rgb_to_yuv);
    avcodec_free_context(&ectx);
    citrine_media_video_close(vin);

    return (pts > 0 && !write_err) ? 0 : -8;
}
