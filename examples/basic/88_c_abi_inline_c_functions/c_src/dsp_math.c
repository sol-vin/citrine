#include "dsp_math.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

int32_t g_dsp_calls = 0;

int32_t dsp_clamp_add(int32_t a, int32_t b, int32_t lo, int32_t hi) {
  g_dsp_calls += 1;
  int32_t sum = a + b;
  if (sum < lo) return lo;
  if (sum > hi) return hi;
  return sum;
}

float dsp_lerp_f32(float a, float b, float t) {
  g_dsp_calls += 1;
  return a + (b - a) * t;
}

float dsp_hypot_cos_scale(float x, float y, float phase_rad) {
  g_dsp_calls += 1;
  float mag = sqrtf(x * x + y * y);
  return mag * cosf(phase_rad);
}

int32_t dsp_weighted_sum6(int32_t a, int32_t b, int32_t c, int32_t d, int32_t e, int32_t f) {
  g_dsp_calls += 1;
  return (a * 1) + (b * 2) + (c * 3) + (d * 4) + (e * 5) + (f * 6);
}

char *dsp_alloc_banner(const char *tag, int32_t mhz) {
  g_dsp_calls += 1;
  char *buf = (char *)malloc(64);
  if (!buf) return NULL;
  snprintf(buf, 64, "EE[%s@%dMHz]", tag ? tag : "PS2", (int)mhz);
  return buf;
}

void dsp_free_banner(void *ptr) {
  free(ptr);
}
