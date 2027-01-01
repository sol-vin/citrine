# ==============================================================================
# Basic 89 — C-ABI Structs, @[Packed] Unaligned Layouts, Unions & T[N] Arrays
# Section 13: Embedded C-ABI, C/C++ Interop & Systems Primitives
# ==============================================================================
# Demonstrates exact 32-bit MIPS O32 memory layout parity between Crystal `lib`
# declarations and C17: aligned `struct`, `@[Packed] struct` (odd-byte unaligned
# loads & stores safe on PS2 R5900), overlapping `union`, inline `T[N]` arrays,
# `sizeof` / `alignof` / `offsetof`, and `Pointer(CStruct)` stride iteration.

@[Link(sources: ["c_src/wire_codec.c"], cflags: "-O2 -I c_src")]
lib LibWire
  struct Vec3i
    x : Int32
    y : Int32
    z : Int32
  end

  @[Packed]
  struct WireHeader
    magic : UInt8
    seq : UInt16
    payload_crc : UInt32
    bias : Int16
  end

  union FloatBits
    f : Float32
    u : UInt32
    bytes : UInt8[4]
  end

  struct PacketFrame
    hdr : WireHeader
    tag : UInt8[5]
    lanes : Int32[4]
  end

  fun inspect_packed = wire_inspect_packed(hdr : WireHeader*, out_bias : Int32*) : UInt32
  fun populate_frame = wire_populate_frame(frame : PacketFrame*, seq : UInt16) : Int32
  fun sum_vec3_array = wire_sum_vec3_array(pts : Vec3i*, count : Int32) : Int32
end

# 1. Packed odd-offset C struct layout & unaligned R5900 reads/writes
hdr = LibWire::WireHeader.new
hdr.magic = 0x5A_u8
hdr.seq = 0x1020_u16
hdr.payload_crc = 0x00FF_0011_u32
hdr.bias = -777_i16

bias_out = 0
digest = LibWire.inspect_packed(pointerof(hdr), pointerof(bias_out))

# 2. Overlapping IEEE-754 union punning (`1.0_f32` == `0x3F800000`)
fb = LibWire::FloatBits.new
fb.f = 1.0_f32
ieee_hex = fb.u
msb_byte = fb.bytes[3]

# 3. Nested packed struct + inline fixed `UInt8[5]` and `Int32[4]` arrays
pkt = uninitialized LibWire::PacketFrame
c_pkt_sz = LibWire.populate_frame(pointerof(pkt), 77_u16)
tag_str = String.new(pkt.tag)
lane_sum = pkt.lanes[0] + pkt.lanes[1] + pkt.lanes[2] + pkt.lanes[3]

# 4. Contiguous `Pointer(LibWire::Vec3i)` array stride shared with C
pts = Pointer(LibWire::Vec3i).malloc(3)
i = 0
while i < 3
  pts[i].x = (i + 1) * 10
  pts[i].y = (i + 1) * 20
  pts[i].z = (i + 1) * 30
  i += 1
end
vec_total = LibWire.sum_vec3_array(pts, 3)
GC.free(pts.as(Void*))

puts "[89_c_abi_structs_unions_and_packed] packed_sz=#{sizeof(LibWire::WireHeader)} align=#{alignof(LibWire::WireHeader)} crc_off=#{offsetof(LibWire::WireHeader, @payload_crc)} bias=#{bias_out} digest=0x#{digest.to_s(16)}"
puts "[89_c_abi_structs_unions_and_packed] union_u32=0x#{ieee_hex.to_s(16)} msb=0x#{msb_byte.to_s(16)} pkt_sz=#{sizeof(LibWire::PacketFrame)}/#{c_pkt_sz} tag=#{tag_str} lanes=#{lane_sum} vec_sum=#{vec_total}"
