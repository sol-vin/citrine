# ==============================================================================
# Basic 88 — In-Process C17 Compilation & MIPS O32 C-ABI Function Bindings
# Section 13: Embedded C-ABI, C/C++ Interop & Systems Primitives
# ==============================================================================
# Compiles `c_src/dsp_math.c` 100% in-process via Citrine's embedded Clang 24
# MIPS R5900 frontend (`@[Link(sources: ...)]`) and binds C17 functions, COP1
# single-precision `Float32` registers (`$f12`/`$f14` -> `$f0`), 6-arg stack
# calls, freestanding `libc`/`libm` (`malloc`, `free`, `snprintf`, `sqrtf`,
# `cosf`), and external C globals (`$g_dsp_calls`) directly from Crystal.

@[Link(sources: ["c_src/dsp_math.c"], cflags: "-O2 -I c_src")]
lib LibDspMath
  $g_dsp_calls : Int32

  fun clamp_add = dsp_clamp_add(a : Int32, b : Int32, lo : Int32, hi : Int32) : Int32
  fun lerp_f32 = dsp_lerp_f32(a : Float32, b : Float32, t : Float32) : Float32
  fun hypot_cos_scale = dsp_hypot_cos_scale(x : Float32, y : Float32, phase_rad : Float32) : Float32
  fun weighted_sum6 = dsp_weighted_sum6(a : Int32, b : Int32, c : Int32, d : Int32, e : Int32, f : Int32) : Int32
  fun alloc_banner = dsp_alloc_banner(tag : LibC::Char*, mhz : Int32) : LibC::Char*
  fun free_banner = dsp_free_banner(ptr : Void*) : Void
end

LibDspMath.g_dsp_calls = 0

clamped = LibDspMath.clamp_add(30_000, 12_000, -32_768, 32_767)
lerped = LibDspMath.lerp_f32(10.0_f32, 30.0_f32, 0.25_f32)
hypot_val = LibDspMath.hypot_cos_scale(3.0_f32, 4.0_f32, 0.0_f32)
sum6 = LibDspMath.weighted_sum6(10, 20, 30, 40, 50, 60)

raw_banner = LibDspMath.alloc_banner("PS2-R5900", 294)
banner_str = String.new(raw_banner)
LibDspMath.free_banner(raw_banner.as(Void*))

calls_total = LibDspMath.g_dsp_calls

puts "[88_c_abi_inline_c_functions] clamped=#{clamped} lerp=#{lerped.to_i} hypot=#{hypot_val.to_i} sum6=#{sum6}"
puts "[88_c_abi_inline_c_functions] banner=#{banner_str} calls=#{calls_total}"
