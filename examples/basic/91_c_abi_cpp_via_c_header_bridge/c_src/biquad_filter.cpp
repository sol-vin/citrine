#include "biquad_filter.hpp"
#include "biquad_c_api.h"
#include <cmath>
#include <new>

namespace {

// Verifies `.init_array` C++17 static constructor execution on PS2 boot before `main.cr`
struct StaticDspBootTag {
  int32_t magic;
  StaticDspBootTag() : magic(0xC172C77) {}
};

StaticDspBootTag g_boot_tag;

} // namespace

namespace ps2dsp {

BiquadFilter::BiquadFilter(double cutoff_hz, double sample_rate_hz, double q_factor)
    : b0_(1.0f), b1_(0.0f), b2_(0.0f), a1_(0.0f), a2_(0.0f), z1_(0.0f), z2_(0.0f), peak_(0.0f) {
  const double pi = 3.14159265358979323846;
  const double w0 = (2.0 * pi * cutoff_hz) / sample_rate_hz;
  const double cos_w0 = std::cos(w0);
  const double sin_w0 = std::sin(w0);
  const double alpha = sin_w0 / (2.0 * q_factor);
  const double inv_a0 = 1.0 / (1.0 + alpha);

  const double raw_b1 = 1.0 - cos_w0;
  const double raw_b0 = raw_b1 * 0.5;
  b0_ = static_cast<float>(raw_b0 * inv_a0);
  b1_ = static_cast<float>(raw_b1 * inv_a0);
  b2_ = b0_;
  a1_ = static_cast<float>((-2.0 * cos_w0) * inv_a0);
  a2_ = static_cast<float>((1.0 - alpha) * inv_a0);
}

void BiquadFilter::reset() {
  z1_ = 0.0f;
  z2_ = 0.0f;
  peak_ = 0.0f;
}

float BiquadFilter::process_sample(float x) {
  const float y = (b0_ * x) + z1_;
  z1_ = (b1_ * x) - (a1_ * y) + z2_;
  z2_ = (b2_ * x) - (a2_ * y);
  const float ay = std::fabs(y);
  if (ay > peak_) peak_ = ay;
  return y;
}

void BiquadFilter::process_block(const float *in_pcm, float *out_pcm, int32_t count) {
  if (!in_pcm || !out_pcm || count <= 0) return;
  for (int32_t i = 0; i < count; ++i) {
    out_pcm[i] = process_sample(in_pcm[i]);
  }
}

} // namespace ps2dsp

extern "C" {

int32_t biquad_static_init_magic(void) {
  return g_boot_tag.magic;
}

BiquadHandle *biquad_create_lowpass(float cutoff_hz, float sample_rate_hz, float q_factor) {
  auto *flt = new ps2dsp::BiquadFilter(
      static_cast<double>(cutoff_hz),
      static_cast<double>(sample_rate_hz),
      static_cast<double>(q_factor));
  return reinterpret_cast<BiquadHandle *>(flt);
}

void biquad_process_block(BiquadHandle *handle, const float *in_pcm, float *out_pcm, int32_t count) {
  if (!handle) return;
  reinterpret_cast<ps2dsp::BiquadFilter *>(handle)->process_block(in_pcm, out_pcm, count);
}

float biquad_peak_level(const BiquadHandle *handle) {
  if (!handle) return 0.0f;
  return reinterpret_cast<const ps2dsp::BiquadFilter *>(handle)->peak_level();
}

void biquad_destroy(BiquadHandle *handle) {
  delete reinterpret_cast<ps2dsp::BiquadFilter *>(handle);
}

} // extern "C"
