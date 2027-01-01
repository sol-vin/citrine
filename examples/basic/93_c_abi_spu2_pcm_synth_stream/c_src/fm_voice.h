#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FmVoice {
  uint32_t carrier_phase;
  uint32_t mod_phase;
  uint32_t carrier_inc;
  uint32_t mod_inc;
  float mod_index;
  float env;
  float env_decay;
  float pan_l;
  float pan_r;
} FmVoice;

void fm_voice_trigger(FmVoice *v, float freq_hz, float sample_rate, float mod_ratio, float mod_index, float pan);
int32_t fm_voice_render_stereo(FmVoice *v, int16_t *out_interleaved, int32_t frames);

#ifdef __cplusplus
}
#endif
