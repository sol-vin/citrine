# Citrine Managed Virtual Filesystem & Zero-Pointer Binary Reader
# Modular engine abstraction - require "citrine/fs"

require "../citrine"

module Citrine
  # GC-managed file readers over the unified PS2 VFS (`.PAK` archives, ISO9660 DVD/CD,
  # Memory Card `mc0:/mc1:`, USB `mass:`, HDD `hdd0:`, and Host `host:`).
  module FS
    def self.exists?(path : String) : Bool
      File.exists?(path)
    end

    def self.size(path : String) : Int32
      File.size(path)
    end

    # Reads an entire VFS file into a GC-managed `Bytes` slice (returns an empty `Bytes` if missing).
    def self.read_bytes(path : String) : Bytes
      sz = File.size(path)
      return Bytes.new(0) if sz <= 0
      buf = Bytes.new(sz)
      got = File.read_at(path, 0, buf, sz)
      return Bytes.new(0) if got <= 0
      buf
    end

    # Reads an entire UTF-8 / ASCII text file from the VFS into a GC-managed `String`.
    def self.read_text(path : String) : String
      File.read(path)
    end
  end

  # Pointer-free little-endian binary reader backed by a GC-managed `Bytes` buffer.
  # Supports both sequential cursor streaming (`#u8`, `#u16`, `#i32`, `#u32`, `#f32`)
  # and O(1) random-access word/byte indexing (`#i32_at`, `#u32_at`, `#f32_at`, `#vec3_at`).
  class BinaryReader
    getter data : Bytes
    property pos : Int32

    def initialize(@data : Bytes, @pos : Int32 = 0)
    end

    def self.open(path : String) : BinaryReader
      BinaryReader.new(FS.read_bytes(path), 0)
    end

    def size : Int32
      @data.size
    end

    def empty? : Bool
      @data.size == 0
    end

    def eof? : Bool
      @pos >= @data.size
    end

    def seek(offset : Int32) : Int32
      @pos = offset < 0 ? 0 : (offset > @data.size ? @data.size : offset)
      @pos
    end

    def skip(count : Int32) : Int32
      seek(@pos + count)
    end

    def magic?(expected4 : String) : Bool
      return false if @data.size < 4 || expected4.bytesize < 4
      @data[0] == expected4.byte_at(0) &&
        @data[1] == expected4.byte_at(1) &&
        @data[2] == expected4.byte_at(2) &&
        @data[3] == expected4.byte_at(3)
    end

    def u8_at(byte_off : Int32) : Int32
      return 0 if byte_off < 0 || byte_off >= @data.size
      @data[byte_off].to_i32
    end

    def u16_at(byte_off : Int32) : Int32
      return 0 if byte_off < 0 || byte_off + 2 > @data.size
      @data[byte_off].to_i32 | (@data[byte_off + 1].to_i32 << 8)
    end

    def i32_at_byte(byte_off : Int32) : Int32
      return 0 if byte_off < 0 || byte_off + 4 > @data.size
      @data[byte_off].to_i32 |
        (@data[byte_off + 1].to_i32 << 8) |
        (@data[byte_off + 2].to_i32 << 16) |
        (@data[byte_off + 3].to_i32 << 24)
    end

    def f32_at_byte(byte_off : Int32) : Float32
      Float32.from_bits(i32_at_byte(byte_off))
    end

    def i32_at(word_idx : Int32) : Int32
      i32_at_byte(word_idx << 2)
    end

    def u32_at(word_idx : Int32) : UInt32
      i32_at_byte(word_idx << 2).to_u32
    end

    def f32_at(word_idx : Int32) : Float32
      Float32.from_bits(i32_at_byte(word_idx << 2))
    end

    def vec3_at(word_idx : Int32) : Vector3
      base = word_idx << 2
      Vector3.new(
        Float32.from_bits(i32_at_byte(base)),
        Float32.from_bits(i32_at_byte(base + 4)),
        Float32.from_bits(i32_at_byte(base + 8))
      )
    end

    def u8 : Int32
      v = u8_at(@pos)
      @pos += 1 if @pos < @data.size
      v
    end

    def u16 : Int32
      v = u16_at(@pos)
      @pos += 2
      v
    end

    def i32 : Int32
      v = i32_at_byte(@pos)
      @pos += 4
      v
    end

    def u32 : UInt32
      i32.to_u32
    end

    def f32 : Float32
      Float32.from_bits(i32)
    end
  end
end
