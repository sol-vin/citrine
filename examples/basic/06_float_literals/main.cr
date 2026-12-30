# ==============================================================================
# Basic 06 — Float Literals
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Floats
# ==============================================================================
# Floating-point literals represent real numbers. On PlayStation 2's single-
# precision COP1 FPU and VU0/VU1 vector units, `_f32` (`Float32`) executes
# directly in hardware registers, including scientific `e` exponent notation.

# === FEATURE: `Float32` (`_f32`) & Scientific Exponent Literals ===
NTSC_FRAME_MS     =   16.683_f32 # Standard decimal Float32 literal
GRAVITY_METERS_S2 = 9.806_65_f32 # Underscore grouping inside fractional digits
AUDIO_RATE_HZ_SCI =    4.8e4_f32 # Scientific notation: 4.8 * 10^4 = 48000.0
MICROSECOND_SCALE =   1.0e-3_f32 # Negative exponent: 1.0 * 10^-3 = 0.001

puts "[06_float_literals] NTSC_FRAME_MS: #{NTSC_FRAME_MS}"
puts "[06_float_literals] GRAVITY_METERS_S2: #{GRAVITY_METERS_S2}"
puts "[06_float_literals] AUDIO_RATE_HZ_SCI (4.8e4_f32): #{AUDIO_RATE_HZ_SCI}"
puts "[06_float_literals] MICROSECOND_SCALE (1.0e-3_f32): #{MICROSECOND_SCALE}"
