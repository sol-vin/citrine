#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

extern int32_t g_dsp_calls;

int32_t dsp_clamp_add(int32_t a, int32_t b, int32_t lo, int32_t hi);
float dsp_lerp_f32(float a, float b, float t);
float dsp_hypot_cos_scale(float x, float y, float phase_rad);
int32_t dsp_weighted_sum6(int32_t a, int32_t b, int32_t c, int32_t d, int32_t e, int32_t f);
char *dsp_alloc_banner(const char *tag, int32_t mhz);
void dsp_free_banner(void *ptr);

#ifdef __cplusplus
}
#endif
