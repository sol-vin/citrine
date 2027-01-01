# ==============================================================================
# Basic 80 — PS2 Hardware Telemetry, Mechacon RTC Clock & COP2 VU0 SIMD Math
# Section 11: PS2 Memory, Overlays & Coprocessors (Console-Only)
# ==============================================================================
# Queries live Emotion Engine / SPU2 / GS VRAM hardware telemetry (`System.*`),
# reads the PS2 CDVD Mechacon Real-Time Clock (`Clock.*` + `Citrine.rtc_seed`),
# measures R5900 COP0 cycle counters, and runs COP2 VU0 128-bit vector math.

require "citrine/system"
require "citrine/clock"
require "citrine/hardware/vu0"

c0 = Citrine.cpu_cycles
Clock.update(1.0_f32 / 60.0_f32)
seed = Citrine.rtc_seed

# COP2 VU0 macro-mode vector dot product, magnitude squared & point translation
dot = VU0.dot_product(2.0_f32, 3.0_f32, 6.0_f32, 4.0_f32, -1.0_f32, 2.0_f32) # 8 - 3 + 12 = 17.0
mag_sq = VU0.vector_magnitude_sq(3.0_f32, 4.0_f32, 12.0_f32)                 # 9 + 16 + 144 = 169.0
tx, ty, tz = VU0.transform_point(10.0_f32, 20.0_f32, 30.0_f32, -2.5_f32, 5.0_f32, 1.5_f32)

# Deterministic fixed-timestep accumulator (`FrameTimer`)
ticks_fired = 0
ft = Citrine::FrameTimer.new(fixed_delta: 0.016_f32)
ft.update(0.050_f32) do |_dt|
  ticks_fired += 1
end
c1 = Citrine.cpu_cycles
elapsed_cycles = (c1 - c0).to_i32.abs

puts "[80_ps2_telemetry_rtc_and_vu0_simd] rtc_date=#{Clock.year}-#{Clock.month}-#{Clock.day} time=#{Clock.hour}:#{Clock.minute}:#{Clock.second} seed_nz=#{seed != 0_u32}"
puts "[80_ps2_telemetry_rtc_and_vu0_simd] vu0_dot=#{dot} vu0_mag_sq=#{mag_sq} vu0_xform=#{tx},#{ty},#{tz}"
puts "[80_ps2_telemetry_rtc_and_vu0_simd] fixed_ticks=#{ticks_fired} vram_free_kb=#{System.vram_free_kb} spu_free_kb=#{System.spu_free_kb} cycles_pos=#{elapsed_cycles >= 0}"
