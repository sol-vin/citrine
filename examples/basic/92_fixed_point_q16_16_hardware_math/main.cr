# ==============================================================================
# Basic 92 — Deterministic Q16.16 `FixedPoint` Hardware Integer Math
# Section 13: Embedded C-ABI, C/C++ Interop & Systems Primitives
# ==============================================================================
# Demonstrates PS2 Emotion Engine hardware-exact signed `Q16.16` `FixedPoint`
# arithmetic (`FixedPoint.mul16` via inline R5900 `mult` `HI:LO` and
# `FixedPoint.div16` via 64-by-32 GPR `Citrine_FixedDiv16`), preserving exact
# 1/65,536th sub-unit precision across large world coordinates where `Float32`
# loses fractional bits.

require "citrine/physics"

a = FixedPoint.from_float(3.5_f32)          # 0x0003_8000
b = FixedPoint.from_float(-2.25_f32)        # 0xFFFD_C000
prod = a * b                                # -7.875 == -516096 raw
quot = FixedPoint.from_float(15.75_f32) / a # 4.5 == 294912 raw

# Sub-texel accumulation at large world coordinates (18,500 + 1024 * (1/65536))
# At 18,500.0_f32, IEEE-754 Float32 ULP is 0.001953125 (> 1/65536), so `18500.0_f32 + (1.0_f32 / 65536.0_f32)`
# rounds back to `18500.0_f32`, whereas Q16.16 preserves every single `0x0001` sub-unit step!
world_x = FixedPoint.from_int(18_500)
sub_step = FixedPoint.from_raw(1)
i = 0
while i < 1024
  world_x = world_x + sub_step
  i += 1
end
expected_raw = (18_500 << 16) + 1024

# Direct raw intrinsics & zero-divisor saturation guard
raw_mul = FixedPoint.mul16(6 << 16, 7 << 16) # 42.0 in Q16.16
sat_pos = FixedPoint.div16(FixedPoint::ONE, 0)

puts "[92_fixed_point_q16_16_hardware_math] prod_raw=#{prod.raw} quot_raw=#{quot.raw} mul42=#{raw_mul >> 16}"
puts "[92_fixed_point_q16_16_hardware_math] exact_subtexel=#{world_x.raw == expected_raw} div0_sat=#{sat_pos == 2147483647}"
