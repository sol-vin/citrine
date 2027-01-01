#include "fm_voice.h"
#include <math.h>

void fm_voice_trigger(FmVoice *v, float freq_hz, float sample_rate, float mod_ratio, float mod_index, float pan) {
  if (!v || sample_rate <= 0.0f) return;
  const double two32 = 4294967296.0;
  v->carrier_inc = (uint32_t)((double)freq_hz * two32 / (double)sample_rate);
  v->mod_inc = (uint32_t)((double)(freq_hz * mod_ratio) * two32 / (double)sample_rate);
  v->mod_index = mod_index;
  v->env = 0.92f;
  v->env_decay = 0.99945f;
  float p = pan;
  if (p < -1.0f) p = -1.0f;
  if (p > 1.0f) p = 1.0f;
  v->pan_l = 0.7071f * (1.0f - p * 0.45f);
  v->pan_r = 0.7071f * (1.0f + p * 0.45f);
}

int32_t fm_voice_render_stereo(FmVoice *v, int16_t *out_interleaved, int32_t frames) {
  if (!v || !out_interleaved || frames <= 0) return 0;
  const float phase_to_rad = 6.283185307f / 65536.0f;
  int32_t peak = 0;

  for (int32_t i = 0; i < frames; ++i) {
    const float m_angle = (float)(v->mod_phase >> 16) * phase_to_rad;
    const float mod = sinf(m_angle) * v->mod_index * v->env;
    const float c_angle = ((float)(v->carrier_phase >> 16) * phase_to_rad) + mod;
    const float sig = sinf(c_angle) * v->env;

    int32_t left = (int32_t)(sig * v->pan_l * 22000.0f);
    int32_t right = (int32_t)(sig * v->pan_r * 22000.0f);
    if (left < -32767) left = -32767;
    if (left > 32767) left = 32767;
    if (right < -32767) right = -32767;
    if (right > 32767) right = 32767;

    int32_t a = left < 0 ? -left : left;
    if (a > peak) peak = a;

    out_interleaved[i * 2] = (int16_t)left;
    out_interleaved[i * 2 + 1] = (int16_t)right;

    v->carrier_phase += v->carrier_inc;
    v->mod_phase += v->mod_inc;
    v->env *= v->env_decay;
  }
  return peak;
}
