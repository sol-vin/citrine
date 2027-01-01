#pragma once
#include <cstdint>

namespace ps2dsp {

// Freestanding C++17 2nd-order RBJ Biquad audio filter compiled to PS2 MIPS R5900.
class BiquadFilter {
public:
  BiquadFilter(double cutoff_hz, double sample_rate_hz, double q_factor);
  ~BiquadFilter() = default;

  void reset();
  float process_sample(float x);
  void process_block(const float *in_pcm, float *out_pcm, int32_t count);
  float peak_level() const { return peak_; }

private:
  float b0_;
  float b1_;
  float b2_;
  float a1_;
  float a2_;
  float z1_;
  float z2_;
  float peak_;
};

} // namespace ps2dsp
