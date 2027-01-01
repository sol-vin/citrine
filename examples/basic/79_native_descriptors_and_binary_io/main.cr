# ==============================================================================
# Basic 79 — `native_descriptor!`, `BinaryReader` & `IO::Memory` Packets
# Section 11: PS2 Memory, Overlays & Coprocessors (Console-Only)
# ==============================================================================
# `native_descriptor!` synthesizes a zero-overhead 16-byte-aligned C-ABI struct
# wrapper over `Pointer(UInt32)` for EE/VU0/DMA hardware blocks, while
# `BinaryReader` parses little-endian binary streams with zero pointer math.

require "citrine/fs"

@[Flags]
enum DmaCtrlFlags
  ChainMode
  IrqEnable
  SprScratch
end

native_descriptor! VifPacketHeader, words: 6 do
  u32 :magic
  i32 :vertex_count
  f32 :scale_factor
  bool :compressed
  flags :ctrl, DmaCtrlFlags
  u32 :checksum
end

hdr = VifPacketHeader.new
hdr.magic = 0x43564946_u32 # "FVIC" LE -> "CIVF"
hdr.vertex_count = 256
hdr.scale_factor = 2.5_f32
hdr.compressed = true
hdr.ctrl = DmaCtrlFlags::ChainMode | DmaCtrlFlags::SprScratch
hdr.checksum = 0x00C0FFEE_u32

# Serialize a binary chunk into `Bytes` and inspect it via `BinaryReader`
raw = Bytes.new(16)
raw[0] = 'C'.ord.to_u8
raw[1] = 'P'.ord.to_u8
raw[2] = 'K'.ord.to_u8
raw[3] = '1'.ord.to_u8
raw[4] = 0x34_u8
raw[5] = 0x12_u8 # u16 LE = 0x1234 (4660)
raw[6] = 0x78_u8
raw[7] = 0x56_u8
raw[8] = 0x34_u8
raw[9] = 0x12_u8 # i32 LE at byte 6 = 0x12345678

reader = BinaryReader.new(raw)
has_magic = reader.magic?("CPK1")
reader.skip(4)
ver_u16 = reader.u16
tag_i32 = reader.i32_at_byte(6)

puts "[79_native_descriptors_and_binary_io] desc_words=#{VifPacketHeader::WORDS} verts=#{hdr.vertex_count} scale=#{hdr.scale_factor} comp=#{hdr.compressed}"
puts "[79_native_descriptors_and_binary_io] flags_chain=#{hdr.ctrl.includes?(DmaCtrlFlags::ChainMode)} raw_w0=#{hdr[0]} checksum=#{hdr.checksum}"
puts "[79_native_descriptors_and_binary_io] binary_magic=#{has_magic} ver=#{ver_u16} payload_tag=#{tag_i32}"

hdr.free
