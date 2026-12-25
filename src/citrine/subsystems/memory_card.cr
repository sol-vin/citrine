module Citrine
  # Sony PlayStation 2 Memory Card Subsystem (MCMAN / MCSERV / FILEIO)
  # Provides compliant paths and genuine 964-byte `"PS2D"` Shift-JIS `icon.sys` structures for `mc0:` / `mc1:`.
  module MemoryCard
    enum Port : UInt8
      Slot1 = 0 # mc0:
      Slot2 = 1 # mc1:
    end

    # Official 964-byte Sony PS2 Browser `icon.sys` descriptor (`"PS2D"` magic + Shift-JIS full-width title).
    struct IconSys
      property title_japanese_or_english : String
      property line_break_position : UInt16
      property background_transparency : UInt32
      property bg_color_top_left : StaticArray(UInt32, 4)
      property bg_color_top_right : StaticArray(UInt32, 4)
      property bg_color_bottom_left : StaticArray(UInt32, 4)
      property bg_color_bottom_right : StaticArray(UInt32, 4)

      def initialize(
        @title_japanese_or_english : String = "Citrine Save Data",
        @line_break_position : UInt16 = 32_u16,
        @background_transparency : UInt32 = 0x60_u32,
        @bg_color_top_left : StaticArray(UInt32, 4) = StaticArray[16_u32, 32_u32, 96_u32, 128_u32],
        @bg_color_top_right : StaticArray(UInt32, 4) = StaticArray[16_u32, 32_u32, 96_u32, 128_u32],
        @bg_color_bottom_left : StaticArray(UInt32, 4) = StaticArray[8_u32, 16_u32, 48_u32, 128_u32],
        @bg_color_bottom_right : StaticArray(UInt32, 4) = StaticArray[8_u32, 16_u32, 48_u32, 128_u32],
      )
      end

      # Converts ASCII printable characters (`0x20..0x7E`) into full-width Shift-JIS (`0x8140` / `0x824F..0x829A`)
      # required by the Sony PS2 Memory Card Browser.
      def self.ascii_to_shift_jis(text : String, max_bytes : Int32 = 68) : Bytes
        out = Bytes.new(max_bytes, 0_u8)
        pos = 0
        text.each_byte do |ch|
          break if pos + 2 > max_bytes
          hi, lo = case ch
                   when 0x20_u8
                     {0x81_u8, 0x40_u8}
                   when 0x30_u8..0x39_u8
                     {0x82_u8, (0x4F_u8 + (ch - 0x30_u8))}
                   when 0x41_u8..0x5A_u8
                     {0x82_u8, (0x60_u8 + (ch - 0x41_u8))}
                   when 0x61_u8..0x7A_u8
                     {0x82_u8, (0x81_u8 + (ch - 0x61_u8))}
                   when 0x2D_u8
                     {0x81_u8, 0x7C_u8}
                   when 0x2E_u8
                     {0x81_u8, 0x44_u8}
                   when 0x5F_u8
                     {0x81_u8, 0x51_u8}
                   else
                     {0x81_u8, 0x40_u8}
                   end
          out[pos] = hi
          out[pos + 1] = lo
          pos += 2
        end
        out
      end

      # Serializes a compliant 964-byte Sony PS2 `"PS2D"` `icon.sys` binary buffer.
      def to_slice : Bytes
        buf = Bytes.new(964, 0_u8)
        # +0..3: "PS2D"
        buf[0] = 'P'.ord.to_u8
        buf[1] = 'S'.ord.to_u8
        buf[2] = '2'.ord.to_u8
        buf[3] = 'D'.ord.to_u8
        # +4..5: reserved (0), +6..7: line_break_position (Shift-JIS byte offset)
        IO::ByteFormat::LittleEndian.encode(@line_break_position, buf[6, 2])
        # +12..15: background_transparency
        IO::ByteFormat::LittleEndian.encode(@background_transparency, buf[12, 4])
        # +16..79: 4 RGBA corner colors (16 bytes each)
        {@bg_color_top_left, @bg_color_top_right, @bg_color_bottom_left, @bg_color_bottom_right}.each_with_index do |col, c_idx|
          4.times do |ch_idx|
            IO::ByteFormat::LittleEndian.encode(col[ch_idx], buf[16 + c_idx * 16 + ch_idx * 4, 4])
          end
        end
        # +80..127: 3 Light direction vectors (Float32 x 4 each)
        IO::ByteFormat::LittleEndian.encode(0.5_f32, buf[80, 4])
        IO::ByteFormat::LittleEndian.encode(0.5_f32, buf[84, 4])
        IO::ByteFormat::LittleEndian.encode(0.5_f32, buf[88, 4])
        # +128..191: 3 Light RGB colors + Ambient RGB (Float32 x 4 each)
        4.times do |l_idx|
          val = l_idx == 3 ? 0.5_f32 : 0.4_f32
          3.times do |c_idx|
            IO::ByteFormat::LittleEndian.encode(val, buf[128 + l_idx * 16 + c_idx * 4, 4])
          end
        end
        # +192..259: 68-byte Shift-JIS title
        sjis = self.class.ascii_to_shift_jis(@title_japanese_or_english, 68)
        buf[192, 68].copy_from(sjis)
        # +260..323, +324..387, +388..451: 3 x 64-byte icon filenames (list, copy, del)
        icon_name = "icon.icn".to_slice
        buf[260, icon_name.size].copy_from(icon_name)
        buf[324, icon_name.size].copy_from(icon_name)
        buf[388, icon_name.size].copy_from(icon_name)
        buf
      end
    end

    def self.save_path(title_id : String, filename : String, port : Port = Port::Slot1) : String
      slot = port == Port::Slot1 ? "mc0" : "mc1"
      "#{slot}:/#{title_id}/#{filename}"
    end
  end
end
