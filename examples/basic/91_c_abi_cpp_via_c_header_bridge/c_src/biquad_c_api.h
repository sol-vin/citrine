#pragma once
#include <stdint.h>

// Plain C bridge header (`extern "C"`): Crystal `lib` blocks bind strictly to C-ABI
// symbols and opaque pointers (`Void*`), while Clang 24 compiles the underlying C++17 class!
#ifdef __cplusplus
extern "C" {
#endif

typedef struct BiquadHandle BiquadHandle;

int32_t biquad_static_init_magic(void);
BiquadHandle *biquad_create_lowpass(float cutoff_hz, float sample_rate_hz, float q_factor);
void biquad_process_block(BiquadHandle *handle, const float *in_pcm, float *out_pcm, int32_t count);
float biquad_peak_level(const BiquadHandle *handle);
void biquad_destroy(BiquadHandle *handle);

#ifdef __cplusplus
}
#endif
