# ==============================================================================
# Basic 91 — Freestanding C++17 via `extern "C"` Bridge Header -> Crystal `lib`
# Section 13: Embedded C-ABI, C/C++ Interop & Systems Primitives
# ==============================================================================
# Crystal `lib` blocks bind strictly to C-ABI symbols. To use a C++17 library,
# wrap C++ classes behind an `#ifdef __cplusplus extern "C"` C bridge header
# (`c_src/biquad_c_api.h`) using opaque `Void*` handles, and pass the `.cpp`
# source to `@[Link(sources: ["c_src/biquad_filter.cpp"])]`!
# Verifies `.init_array` C++ static constructors, `new`/`delete`, 64-bit
# `double` filter design math, and R5900 COP1 `float` block processing.

@[Link(sources: ["c_src/biquad_filter.cpp"], cflags: "-O2 -I c_src")]
lib LibBiquad
  type Handle = Void*

  fun static_init_magic = biquad_static_init_magic : Int32
  fun create_lowpass = biquad_create_lowpass(cutoff_hz : Float32, sample_rate_hz : Float32, q_factor : Float32) : Handle
  fun process_block = biquad_process_block(handle : Handle, in_pcm : Float32*, out_pcm : Float32*, count : Int32) : Void
  fun peak_level = biquad_peak_level(handle : Handle) : Float32
  fun destroy = biquad_destroy(handle : Handle) : Void
end

init_magic = LibBiquad.static_init_magic
heap_before = GC.stats.heap_size - GC.stats.free_bytes

in_buf = Pointer(Float32).malloc(32)
out_buf = Pointer(Float32).malloc(32)
i = 0
while i < 32
  # Unit step signal (1.0_f32) -> DC steady-state of unity-gain lowpass converges to ~1.0
  in_buf[i] = 1.0_f32
  out_buf[i] = 0.0_f32
  i += 1
end

flt = LibBiquad.create_lowpass(2400.0_f32, 22_050.0_f32, 0.7071_f32)
LibBiquad.process_block(flt, in_buf, out_buf, 32)
tail_milli = (out_buf[31] * 1000.0_f32).round.to_i
peak_milli = (LibBiquad.peak_level(flt) * 1000.0_f32).round.to_i
LibBiquad.destroy(flt)

GC.free(in_buf.as(Void*))
GC.free(out_buf.as(Void*))
heap_after = GC.stats.heap_size - GC.stats.free_bytes

puts "[91_c_abi_cpp_via_c_header_bridge] init_array_magic=0x#{init_magic.to_s(16)} converged=#{tail_milli >= 950 && tail_milli <= 1050}"
puts "[91_c_abi_cpp_via_c_header_bridge] tail_milli=#{tail_milli} peak_milli=#{peak_milli} heap_delta=#{heap_after - heap_before}"
