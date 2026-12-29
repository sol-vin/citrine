require "compress/zlib"
require "json"
require "./image_importer"

module Citrine
  module Importers
    # Extended pure-Crystal font decoders for Citrine's `FontImporter`:
    # - Web Open Font Format 1.0 (`.woff` -> uncompressed SFNT `TTF`/`OTF`)
    # - OpenType PostScript `CFF ` (`OTTO`) v1 INDEX / DICT / Type 2 Charstring cubic Bézier outlines
    # - Adobe / X11 Bitmap Distribution Format (`.bdf`) & GNU Unifont (`.hex`)
    # - BitFontMaker2 & Row-Bitmask JSON bitmap fonts (`.json`)
    # - AngelCode BMFont Binary v3 (`"BMF\x03"`) & smart alpha/luminance sheet extraction
    # - Grid Tile-Sheet PNG/BMP bitmap fonts (GB Studio `16x14` + `#FF00FF` variable width, Monogram `16x8`, CP437 `16x16`)
    module FontFormatsExt
      # Standard IBM CP437 codepoints for 16x16 (256-cell) roguelike / RexPaint bitmap sheets (`128..255` + symbols)
      CP437_UNICODE = StaticArray[
        0x0000, 0x263A, 0x263B, 0x2665, 0x2666, 0x2663, 0x2660, 0x2022, 0x25D8, 0x25CB, 0x25D9, 0x2642, 0x2640, 0x266A, 0x266B, 0x263C,
        0x25BA, 0x25C4, 0x2195, 0x203C, 0x00B6, 0x00A7, 0x25AC, 0x21A8, 0x2191, 0x2193, 0x2192, 0x2190, 0x221F, 0x2194, 0x25B2, 0x25BC,
        0x0020, 0x0021, 0x0022, 0x0023, 0x0024, 0x0025, 0x0026, 0x0027, 0x0028, 0x0029, 0x002A, 0x002B, 0x002C, 0x002D, 0x002E, 0x002F,
        0x0030, 0x0031, 0x0032, 0x0033, 0x0034, 0x0035, 0x0036, 0x0037, 0x0038, 0x0039, 0x003A, 0x003B, 0x003C, 0x003D, 0x003E, 0x003F,
        0x0040, 0x0041, 0x0042, 0x0043, 0x0044, 0x0045, 0x0046, 0x0047, 0x0048, 0x0049, 0x004A, 0x004B, 0x004C, 0x004D, 0x004E, 0x004F,
        0x0050, 0x0051, 0x0052, 0x0053, 0x0054, 0x0055, 0x0056, 0x0057, 0x0058, 0x0059, 0x005A, 0x005B, 0x005C, 0x005D, 0x005E, 0x005F,
        0x0060, 0x0061, 0x0062, 0x0063, 0x0064, 0x0065, 0x0066, 0x0067, 0x0068, 0x0069, 0x006A, 0x006B, 0x006C, 0x006D, 0x006E, 0x006F,
        0x0070, 0x0071, 0x0072, 0x0073, 0x0074, 0x0075, 0x0076, 0x0077, 0x0078, 0x0079, 0x007A, 0x007B, 0x007C, 0x007D, 0x007E, 0x2302,
        0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7, 0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
        0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9, 0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
        0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA, 0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
        0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
        0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
        0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
        0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4, 0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
        0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248, 0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0,
      ]

      private def self.be_u16(b : Bytes, off : Int32) : UInt16
        ((b[off].to_u16 << 8) | b[off + 1].to_u16)
      end

      private def self.be_i16(b : Bytes, off : Int32) : Int16
        be_u16(b, off).to_i16!
      end

      private def self.be_u32(b : Bytes, off : Int32) : UInt32
        (b[off].to_u32 << 24) | (b[off + 1].to_u32 << 16) | (b[off + 2].to_u32 << 8) | b[off + 3].to_u32
      end

      private def self.be_i32(b : Bytes, off : Int32) : Int32
        be_u32(b, off).to_i32!
      end

      # ========================================================================
      # 1. Pure-Crystal WOFF 1.0 (`wOFF`) -> Uncompressed SFNT (`TTF`/`OTF`)
      # ========================================================================
      def self.woff1?(bytes : Bytes) : Bool
        bytes.size >= 44 && bytes[0] == 0x77_u8 && bytes[1] == 0x4F_u8 && bytes[2] == 0x46_u8 && bytes[3] == 0x46_u8
      end

      def self.unwrap_woff_if_needed(bytes : Bytes) : Bytes
        return bytes unless woff1?(bytes)
        unwrap_woff1(bytes) || bytes
      end

      def self.unwrap_woff1(bytes : Bytes) : Bytes?
        return nil unless woff1?(bytes)
        flavor = be_u32(bytes, 4)
        num_tables = be_u16(bytes, 12).to_i
        return nil if num_tables <= 0 || num_tables > 128
        return nil if 44 + num_tables * 20 > bytes.size

        # Compute SFNT searchRange, entrySelector, rangeShift
        entry_sel = 0
        pow2 = 1
        while (pow2 << 1) <= num_tables
          pow2 <<= 1
          entry_sel += 1
        end
        search_range = (pow2 * 16).to_u16
        range_shift = (num_tables * 16 - pow2 * 16).to_u16

        table_chunks = Array(Tuple(Bytes, UInt32, Bytes)).new(num_tables)
        num_tables.times do |ti|
          rec = 44 + ti * 20
          tag = bytes[rec, 4]
          c_off = be_u32(bytes, rec + 4).to_i
          c_len = be_u32(bytes, rec + 8).to_i
          o_len = be_u32(bytes, rec + 12).to_i
          csum = be_u32(bytes, rec + 16)
          return nil if c_off < 0 || c_len < 0 || o_len < 0 || c_off + c_len > bytes.size

          raw_tbl = if c_len < o_len
                      mem = IO::Memory.new(o_len)
                      Compress::Zlib::Reader.open(IO::Memory.new(bytes[c_off, c_len])) do |zr|
                        IO.copy(zr, mem)
                      end
                      mem.to_slice
                    else
                      bytes[c_off, o_len]
                    end
          table_chunks << {tag, csum, raw_tbl}
        end

        hdr_size = 12 + num_tables * 16
        total_est = hdr_size + table_chunks.sum { |(_, _, d)| (d.size + 3) & ~3 }
        out_io = IO::Memory.new(total_est)

        out_io.write_bytes(flavor, IO::ByteFormat::BigEndian)
        out_io.write_bytes(num_tables.to_u16, IO::ByteFormat::BigEndian)
        out_io.write_bytes(search_range, IO::ByteFormat::BigEndian)
        out_io.write_bytes(entry_sel.to_u16, IO::ByteFormat::BigEndian)
        out_io.write_bytes(range_shift, IO::ByteFormat::BigEndian)

        cur_off = hdr_size
        table_chunks.each do |(tag, csum, d)|
          out_io.write(tag)
          out_io.write_bytes(csum, IO::ByteFormat::BigEndian)
          out_io.write_bytes(cur_off.to_u32, IO::ByteFormat::BigEndian)
          out_io.write_bytes(d.size.to_u32, IO::ByteFormat::BigEndian)
          cur_off += (d.size + 3) & ~3
        end

        table_chunks.each do |(_, _, d)|
          out_io.write(d)
          pad = ((d.size + 3) & ~3) - d.size
          pad.times { out_io.write_byte(0_u8) }
        end

        out_io.to_slice
      rescue
        nil
      end

      # ========================================================================
      # 2. Pure-Crystal OpenType `CFF ` (`OTTO`) v1 Type 2 Cubic Bézier Decoder
      # ========================================================================
      class ParsedCffTable
        getter charstrings : Array(Bytes)
        getter gsubrs : Array(Bytes)
        getter default_subrs : Array(Bytes)
        getter fd_subrs : Array(Array(Bytes))
        getter fd_select : Array(UInt8)

        def initialize(
          @charstrings : Array(Bytes),
          @gsubrs : Array(Bytes),
          @default_subrs : Array(Bytes),
          @fd_subrs : Array(Array(Bytes)),
          @fd_select : Array(UInt8),
        )
        end

        def local_subrs_for(gid : Int32) : Array(Bytes)
          if !@fd_subrs.empty? && gid >= 0 && gid < @fd_select.size
            fd_i = @fd_select[gid].to_i
            return @fd_subrs[fd_i] if fd_i >= 0 && fd_i < @fd_subrs.size
          end
          @default_subrs
        end
      end

      def self.parse_cff_table(sfnt_bytes : Bytes, cff_off : Int32, cff_len : Int32) : ParsedCffTable?
        return nil if cff_off < 0 || cff_len < 16 || cff_off + cff_len > sfnt_bytes.size
        cff = sfnt_bytes[cff_off, cff_len]
        major = cff[0].to_i
        return nil if major != 1
        hdr_size = cff[2].to_i
        return nil if hdr_size < 4 || hdr_size >= cff.size

        pos = hdr_size
        _names, pos = read_cff_index(cff, pos)
        return nil if pos < 0
        top_dicts, pos = read_cff_index(cff, pos)
        return nil if pos < 0 || top_dicts.empty?
        _strings, pos = read_cff_index(cff, pos)
        return nil if pos < 0
        gsubrs, pos = read_cff_index(cff, pos)
        return nil if pos < 0

        top_dict = decode_cff_dict(top_dicts[0])
        cs_off = top_dict[17]?.try(&.first?.try(&.to_i)) || -1
        return nil if cs_off <= 0 || cs_off >= cff.size

        charstrings, _ = read_cff_index(cff, cs_off)
        return nil if charstrings.empty?

        default_subrs = parse_private_subrs(cff, top_dict)

        # Optional CID-keyed FDArray (1236) & FDSelect (1237)
        fd_subrs = [] of Array(Bytes)
        fd_select = [] of UInt8
        if (fda_off = top_dict[1236]?.try(&.first?.try(&.to_i))) && fda_off > 0 && fda_off < cff.size
          fd_dicts_raw, _ = read_cff_index(cff, fda_off)
          fd_dicts_raw.each do |fdr|
            fdict = decode_cff_dict(fdr)
            fd_subrs << parse_private_subrs(cff, fdict)
          end
          if (fds_off = top_dict[1237]?.try(&.first?.try(&.to_i))) && fds_off > 0 && fds_off < cff.size
            fd_select = parse_fd_select(cff, fds_off, charstrings.size)
          end
        end

        ParsedCffTable.new(charstrings, gsubrs, default_subrs, fd_subrs, fd_select)
      rescue
        nil
      end

      private def self.parse_private_subrs(cff : Bytes, dict : Hash(Int32, Array(Float64))) : Array(Bytes)
        if (priv = dict[18]?) && priv.size >= 2
          p_size = priv[0].to_i
          p_off = priv[1].to_i
          if p_size > 0 && p_off >= 0 && p_off + p_size <= cff.size
            p_dict = decode_cff_dict(cff[p_off, p_size])
            if (subrs_rel = p_dict[19]?.try(&.first?.try(&.to_i))) && subrs_rel > 0
              abs_subrs = p_off + subrs_rel
              if abs_subrs < cff.size
                lsubrs, _ = read_cff_index(cff, abs_subrs)
                return lsubrs
              end
            end
          end
        end
        [] of Bytes
      end

      private def self.parse_fd_select(cff : Bytes, off : Int32, num_glyphs : Int32) : Array(UInt8)
        res = Array(UInt8).new(num_glyphs, 0_u8)
        return res if off >= cff.size
        fmt = cff[off].to_i
        if fmt == 0
          lim = ::Math.min(num_glyphs, cff.size - (off + 1))
          lim.times { |i| res[i] = cff[off + 1 + i] }
        elsif fmt == 3 && off + 5 <= cff.size
          n_ranges = be_u16(cff, off + 1).to_i
          pos = off + 3
          if pos + n_ranges * 3 + 2 <= cff.size
            n_ranges.times do |ri|
              first = be_u16(cff, pos + ri * 3).to_i
              fd_idx = cff[pos + ri * 3 + 2]
              nxt = be_u16(cff, pos + (ri + 1) * 3).to_i
              (first...::Math.min(nxt, num_glyphs)).each { |gi| res[gi] = fd_idx }
            end
          end
        end
        res
      end

      private def self.read_cff_index(cff : Bytes, pos : Int32) : Tuple(Array(Bytes), Int32)
        empty = [] of Bytes
        return {empty, -1} if pos < 0 || pos + 2 > cff.size
        count = be_u16(cff, pos).to_i
        return {empty, pos + 2} if count == 0
        return {empty, -1} if pos + 3 > cff.size
        off_size = cff[pos + 2].to_i
        return {empty, -1} if off_size < 1 || off_size > 4

        off_table_start = pos + 3
        off_table_bytes = (count + 1) * off_size
        data_base = off_table_start + off_table_bytes - 1 # CFF offsets are 1-based!
        return {empty, -1} if off_table_start + off_table_bytes > cff.size

        offsets = Array(Int32).new(count + 1)
        (count + 1).times do |i|
          op = off_table_start + i * off_size
          v = 0
          off_size.times { |k| v = (v << 8) | cff[op + k].to_i }
          offsets << v
        end

        items = Array(Bytes).new(count)
        count.times do |i|
          s = data_base + offsets[i]
          e = data_base + offsets[i + 1]
          return {empty, -1} if s < 0 || e < s || e > cff.size
          items << cff[s, e - s]
        end

        next_pos = data_base + offsets[count]
        {items, next_pos}
      end

      private def self.decode_cff_dict(slice : Bytes) : Hash(Int32, Array(Float64))
        dict = Hash(Int32, Array(Float64)).new
        stack = [] of Float64
        i = 0
        n = slice.size
        while i < n
          b0 = slice[i].to_i
          i += 1
          if b0 >= 32 && b0 <= 246
            stack << (b0 - 139).to_f64
          elsif b0 >= 247 && b0 <= 250
            break if i >= n
            b1 = slice[i].to_i; i += 1
            stack << ((b0 - 247) * 256 + b1 + 108).to_f64
          elsif b0 >= 251 && b0 <= 254
            break if i >= n
            b1 = slice[i].to_i; i += 1
            stack << (-(b0 - 251) * 256 - b1 - 108).to_f64
          elsif b0 == 28
            break if i + 2 > n
            v = ((slice[i].to_u16 << 8) | slice[i + 1].to_u16).to_i16!
            i += 2
            stack << v.to_f64
          elsif b0 == 29
            break if i + 4 > n
            v = ((slice[i].to_u32 << 24) | (slice[i + 1].to_u32 << 16) | (slice[i + 2].to_u32 << 8) | slice[i + 3].to_u32).to_i32!
            i += 4
            stack << v.to_f64
          elsif b0 == 30
            s_buf = String.build do |sio|
              done = false
              while i < n && !done
                byte = slice[i].to_i; i += 1
                {byte >> 4, byte & 0x0F}.each do |nib|
                  case nib
                  when 0..9 then sio << ('0'.ord + nib).chr
                  when 0xA  then sio << '.'
                  when 0xB  then sio << 'e'
                  when 0xC  then sio << "e-"
                  when 0xE  then sio << '-'
                  when 0xF
                    done = true
                    break
                  end
                end
              end
            end
            stack << (s_buf.to_f64? || 0.0)
          elsif b0 <= 21
            op = if b0 == 12
                   break if i >= n
                   b1 = slice[i].to_i; i += 1
                   1200 + b1
                 else
                   b0
                 end
            dict[op] = stack.dup
            stack.clear
          end
        end
        dict
      end

      private def self.subr_bias(count : Int32) : Int32
        if count < 1240
          107
        elsif count < 33_900
          1131
        else
          32_768
        end
      end

      private class T2EvalState
        property x : Float64 = 0.0
        property y : Float64 = 0.0
        property stems : Int32 = 0
        property width_cleared : Bool = false
        property open : Bool = false
        property done : Bool = false
        property stack : Array(Float64) = [] of Float64
        property current : Array(Tuple(Float64, Float64)) = [] of Tuple(Float64, Float64)
        property contours : Array(Array(Tuple(Float64, Float64))) = [] of Array(Tuple(Float64, Float64))

        def close_current! : Nil
          if @current.size >= 3
            @contours << @current
          end
          @current = [] of Tuple(Float64, Float64)
          @open = false
        end

        def move_to!(nx : Float64, ny : Float64) : Nil
          close_current!
          @x = nx
          @y = ny
          @current << {@x, @y}
          @open = true
        end

        def line_to!(nx : Float64, ny : Float64) : Nil
          if !@open
            @current << {@x, @y}
            @open = true
          end
          @x = nx
          @y = ny
          @current << {@x, @y}
        end

        def cubic_to!(x1 : Float64, y1 : Float64, x2 : Float64, y2 : Float64, x3 : Float64, y3 : Float64) : Nil
          if !@open
            @current << {@x, @y}
            @open = true
          end
          x0 = @x
          y0 = @y
          dist = (x1 - x0).abs + (y1 - y0).abs + (x2 - x1).abs + (y2 - y1).abs + (x3 - x2).abs + (y3 - y2).abs
          steps = (dist / 16.0).ceil.to_i.clamp(4, 24)
          (1..steps).each do |si|
            t = si.to_f64 / steps.to_f64
            mt = 1.0 - t
            mt2 = mt * mt
            t2 = t * t
            px = mt2 * mt * x0 + 3.0 * mt2 * t * x1 + 3.0 * mt * t2 * x2 + t2 * t * x3
            py = mt2 * mt * y0 + 3.0 * mt2 * t * y1 + 3.0 * mt * t2 * y2 + t2 * t * y3
            @current << {px, py}
          end
          @x = x3
          @y = y3
        end
      end

      def self.extract_cff_contours(cff : ParsedCffTable, gid : Int32) : Array(Array(Tuple(Float64, Float64)))
        return [] of Array(Tuple(Float64, Float64)) if gid < 0 || gid >= cff.charstrings.size
        cs = cff.charstrings[gid]
        lsubrs = cff.local_subrs_for(gid)
        state = T2EvalState.new
        eval_t2_program(cs, state, lsubrs, cff.gsubrs, 0)
        state.close_current!
        state.contours
      end

      private def self.eval_t2_program(
        prog : Bytes,
        st : T2EvalState,
        lsubrs : Array(Bytes),
        gsubrs : Array(Bytes),
        depth : Int32,
      ) : Nil
        return if depth > 16 || st.done
        s = st.stack
        i = 0
        n = prog.size

        while i < n && !st.done
          b0 = prog[i].to_i
          i += 1

          if b0 >= 32 && b0 <= 246
            s << (b0 - 139).to_f64
          elsif b0 >= 247 && b0 <= 250
            break if i >= n
            b1 = prog[i].to_i; i += 1
            s << ((b0 - 247) * 256 + b1 + 108).to_f64
          elsif b0 >= 251 && b0 <= 254
            break if i >= n
            b1 = prog[i].to_i; i += 1
            s << (-(b0 - 251) * 256 - b1 - 108).to_f64
          elsif b0 == 28
            break if i + 2 > n
            v = ((prog[i].to_u16 << 8) | prog[i + 1].to_u16).to_i16!
            i += 2
            s << v.to_f64
          elsif b0 == 255
            break if i + 4 > n
            v = ((prog[i].to_u32 << 24) | (prog[i + 1].to_u32 << 16) | (prog[i + 2].to_u32 << 8) | prog[i + 3].to_u32).to_i32!
            i += 4
            s << (v.to_f64 / 65536.0)
          else
            case b0
            when 1, 3, 18, 23 # hstem, vstem, hstemhm, vstemhm
              if !st.width_cleared && (s.size & 1) == 1
                st.width_cleared = true
              else
                st.width_cleared = true
              end
              st.stems += (s.size // 2)
              s.clear
            when 19, 20 # hintmask, cntrmask
              if !s.empty?
                st.width_cleared = true
                st.stems += (s.size // 2)
                s.clear
              end
              mask_bytes = (st.stems + 7) // 8
              i += mask_bytes
            when 21 # rmoveto
              if !st.width_cleared
                s.shift if s.size > 2
                st.width_cleared = true
              end
              if s.size >= 2
                st.move_to!(st.x + s[-2], st.y + s[-1])
              end
              s.clear
            when 22 # hmoveto
              if !st.width_cleared
                s.shift if s.size > 1
                st.width_cleared = true
              end
              if s.size >= 1
                st.move_to!(st.x + s[-1], st.y)
              end
              s.clear
            when 4 # vmoveto
              if !st.width_cleared
                s.shift if s.size > 1
                st.width_cleared = true
              end
              if s.size >= 1
                st.move_to!(st.x, st.y + s[-1])
              end
              s.clear
            when 5 # rlineto
              k = 0
              while k + 1 < s.size
                st.line_to!(st.x + s[k], st.y + s[k + 1])
                k += 2
              end
              s.clear
            when 6 # hlineto
              horiz = true
              s.each do |d|
                if horiz
                  st.line_to!(st.x + d, st.y)
                else
                  st.line_to!(st.x, st.y + d)
                end
                horiz = !horiz
              end
              s.clear
            when 7 # vlineto
              horiz = false
              s.each do |d|
                if horiz
                  st.line_to!(st.x + d, st.y)
                else
                  st.line_to!(st.x, st.y + d)
                end
                horiz = !horiz
              end
              s.clear
            when 8 # rrcurveto
              k = 0
              while k + 5 < s.size
                x1 = st.x + s[k]; y1 = st.y + s[k + 1]
                x2 = x1 + s[k + 2]; y2 = y1 + s[k + 3]
                x3 = x2 + s[k + 4]; y3 = y2 + s[k + 5]
                st.cubic_to!(x1, y1, x2, y2, x3, y3)
                k += 6
              end
              s.clear
            when 24 # rcurveline
              k = 0
              while k + 7 < s.size
                x1 = st.x + s[k]; y1 = st.y + s[k + 1]
                x2 = x1 + s[k + 2]; y2 = y1 + s[k + 3]
                x3 = x2 + s[k + 4]; y3 = y2 + s[k + 5]
                st.cubic_to!(x1, y1, x2, y2, x3, y3)
                k += 6
              end
              if k + 1 < s.size
                st.line_to!(st.x + s[k], st.y + s[k + 1])
              end
              s.clear
            when 25 # rlinecurve
              k = 0
              while k + 7 < s.size
                st.line_to!(st.x + s[k], st.y + s[k + 1])
                k += 2
              end
              if k + 5 < s.size
                x1 = st.x + s[k]; y1 = st.y + s[k + 1]
                x2 = x1 + s[k + 2]; y2 = y1 + s[k + 3]
                x3 = x2 + s[k + 4]; y3 = y2 + s[k + 5]
                st.cubic_to!(x1, y1, x2, y2, x3, y3)
              end
              s.clear
            when 26 # vvcurveto
              k = 0
              dx1_first = 0.0
              if (s.size & 3) == 1
                dx1_first = s[0]
                k = 1
              end
              first_seg = true
              while k + 3 < s.size
                dx1 = first_seg ? dx1_first : 0.0
                first_seg = false
                x1 = st.x + dx1; y1 = st.y + s[k]
                x2 = x1 + s[k + 1]; y2 = y1 + s[k + 2]
                x3 = x2; y3 = y2 + s[k + 3]
                st.cubic_to!(x1, y1, x2, y2, x3, y3)
                k += 4
              end
              s.clear
            when 27 # hhcurveto
              k = 0
              dy1_first = 0.0
              if (s.size & 3) == 1
                dy1_first = s[0]
                k = 1
              end
              first_seg = true
              while k + 3 < s.size
                dy1 = first_seg ? dy1_first : 0.0
                first_seg = false
                x1 = st.x + s[k]; y1 = st.y + dy1
                x2 = x1 + s[k + 1]; y2 = y1 + s[k + 2]
                x3 = x2 + s[k + 3]; y3 = y2
                st.cubic_to!(x1, y1, x2, y2, x3, y3)
                k += 4
              end
              s.clear
            when 30, 31 # vhcurveto (30), hvcurveto (31)
              horiz = (b0 == 31)
              k = 0
              while k + 3 < s.size
                has_extra = (k + 5 == s.size)
                if horiz
                  x1 = st.x + s[k]; y1 = st.y
                  x2 = x1 + s[k + 1]; y2 = y1 + s[k + 2]
                  dx3 = has_extra ? s[k + 4] : 0.0
                  x3 = x2 + dx3; y3 = y2 + s[k + 3]
                  st.cubic_to!(x1, y1, x2, y2, x3, y3)
                else
                  x1 = st.x; y1 = st.y + s[k]
                  x2 = x1 + s[k + 1]; y2 = y1 + s[k + 2]
                  dy3 = has_extra ? s[k + 4] : 0.0
                  x3 = x2 + s[k + 3]; y3 = y2 + dy3
                  st.cubic_to!(x1, y1, x2, y2, x3, y3)
                end
                horiz = !horiz
                k += has_extra ? 5 : 4
              end
              s.clear
            when 10 # callsubr
              if !s.empty?
                idx = s.pop.to_i + subr_bias(lsubrs.size)
                if idx >= 0 && idx < lsubrs.size
                  eval_t2_program(lsubrs[idx], st, lsubrs, gsubrs, depth + 1)
                end
              end
            when 29 # callgsubr
              if !s.empty?
                idx = s.pop.to_i + subr_bias(gsubrs.size)
                if idx >= 0 && idx < gsubrs.size
                  eval_t2_program(gsubrs[idx], st, lsubrs, gsubrs, depth + 1)
                end
              end
            when 11 # return
              return
            when 14 # endchar
              st.width_cleared = true
              st.close_current!
              st.done = true
              s.clear
            when 12 # Two-byte escape operator
              break if i >= n
              b1 = prog[i].to_i; i += 1
              case b1
              when 34 # hflex
                if s.size >= 7
                  x1 = st.x + s[0]; y1 = st.y
                  x2 = x1 + s[1]; y2 = y1 + s[2]
                  x3 = x2 + s[3]; y3 = y2
                  x4 = x3 + s[4]; y4 = y2
                  x5 = x4 + s[5]; y5 = st.y
                  x6 = x5 + s[6]; y6 = st.y
                  st.cubic_to!(x1, y1, x2, y2, x3, y3)
                  st.cubic_to!(x4, y4, x5, y5, x6, y6)
                end
                s.clear
              when 35 # flex
                if s.size >= 12
                  x1 = st.x + s[0]; y1 = st.y + s[1]
                  x2 = x1 + s[2]; y2 = y1 + s[3]
                  x3 = x2 + s[4]; y3 = y2 + s[5]
                  x4 = x3 + s[6]; y4 = y3 + s[7]
                  x5 = x4 + s[8]; y5 = y4 + s[9]
                  x6 = x5 + s[10]; y6 = y5 + s[11]
                  st.cubic_to!(x1, y1, x2, y2, x3, y3)
                  st.cubic_to!(x4, y4, x5, y5, x6, y6)
                end
                s.clear
              when 36 # hflex1
                if s.size >= 9
                  x1 = st.x + s[0]; y1 = st.y + s[1]
                  x2 = x1 + s[2]; y2 = y1 + s[3]
                  x3 = x2 + s[4]; y3 = y2
                  x4 = x3 + s[5]; y4 = y2
                  x5 = x4 + s[6]; y5 = y4 + s[7]
                  x6 = x5 + s[8]; y6 = st.y
                  st.cubic_to!(x1, y1, x2, y2, x3, y3)
                  st.cubic_to!(x4, y4, x5, y5, x6, y6)
                end
                s.clear
              when 37 # flex1
                if s.size >= 11
                  dx = s[0] + s[2] + s[4] + s[6] + s[8]
                  dy = s[1] + s[3] + s[5] + s[7] + s[9]
                  x1 = st.x + s[0]; y1 = st.y + s[1]
                  x2 = x1 + s[2]; y2 = y1 + s[3]
                  x3 = x2 + s[4]; y3 = y2 + s[5]
                  x4 = x3 + s[6]; y4 = y3 + s[7]
                  x5 = x4 + s[8]; y5 = y4 + s[9]
                  x6, y6 = dx.abs > dy.abs ? {x5 + s[10], st.y} : {st.x, y5 + s[10]}
                  st.cubic_to!(x1, y1, x2, y2, x3, y3)
                  st.cubic_to!(x4, y4, x5, y5, x6, y6)
                end
                s.clear
              when  3 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << ((a != 0.0 && b != 0.0) ? 1.0 : 0.0)
              when  4 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << ((a != 0.0 || b != 0.0) ? 1.0 : 0.0)
              when  5 then a = s.pop? || 0.0; s << (a == 0.0 ? 1.0 : 0.0)
              when  9 then a = s.pop? || 0.0; s << a.abs
              when 10 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << (b + a)
              when 11 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << (b - a)
              when 12 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << (a != 0.0 ? (b / a) : 0.0)
              when 14 then a = s.pop? || 0.0; s << -a
              when 15 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << (b == a ? 1.0 : 0.0)
              when 18 then s.pop?
              when 23 then v2 = s.pop? || 0.0; v1 = s.pop? || 0.0; s1 = s.pop? || 0.0; s2 = s.pop? || 0.0; s << (v1 <= v2 ? s1 : s2)
              when 24 then a = s.pop? || 0.0; b = s.pop? || 0.0; s << (b * a)
              when 26 then a = s.pop? || 0.0; s << (a >= 0.0 ? ::Math.sqrt(a) : 0.0)
              when 27 then a = s.last?; s << a if a
              when 28 then if s.size >= 2
                s[-1], s[-2] = s[-2], s[-1]
              end
              else
                s.clear
              end
            else
              s.clear
            end
          end
        end
      end

      # ========================================================================
      # 3. Smart Alpha / Luminance Extraction for Bitmap Font Sheets (.fnt / .png)
      # ========================================================================
      # Auto-detects whether an RGBA8888 sheet stores glyph coverage in:
      #   (a) Alpha channel (`min_a < 235`: handles BOTH black-RGB+alpha like "Ant Party (Black).png" and white-RGB+alpha!)
      #   (b) Opaque dark-on-light sheet (e.g. Game Boy DMG light green `[224,248,207,255]`)
      #   (c) Opaque light-on-dark sheet (e.g. white glyphs on `[0,0,0,255]` or `[7,24,33,255]`)
      def self.extract_bitmap_sheet_coverage(rgba : Bytes, src_w : Int32, src_h : Int32, dst : Bytes, dst_stride : Int32) : Nil
        total_px = ::Math.min(src_w * src_h, rgba.size // 4)
        return if total_px <= 0

        min_a = 255
        max_a = 0
        total_px.times do |i|
          a = rgba[(i << 2) + 3].to_i
          min_a = a if a < min_a
          max_a = a if a > max_a
        end

        copy_w = ::Math.min(src_w, dst_stride)
        if min_a < 235 && max_a > 16
          # Alpha-channel masked bitmap sheet (works identically for black-RGB, white-RGB, or colored glyphs!)
          src_h.times do |py|
            copy_w.times do |px|
              si = (py * src_w + px) << 2
              dst[py * dst_stride + px] = rgba[si + 3]
            end
          end
          return
        end

        # Opaque RGB bitmap sheet: determine background luminance from top-left / border corner samples
        c0 = (rgba[0].to_i * 77 + rgba[1].to_i * 150 + rgba[2].to_i * 29) >> 8
        invert = c0 > 128
        min_l = 255
        max_l = 0
        total_px.times do |i|
          si = i << 2
          l = (rgba[si].to_i * 77 + rgba[si + 1].to_i * 150 + rgba[si + 2].to_i * 29) >> 8
          min_l = l if l < min_l
          max_l = l if l > max_l
        end
        span = ::Math.max(1, max_l - min_l)

        src_h.times do |py|
          copy_w.times do |px|
            si = (py * src_w + px) << 2
            l = (rgba[si].to_i * 77 + rgba[si + 1].to_i * 150 + rgba[si + 2].to_i * 29) >> 8
            norm = invert ? (((max_l - l) * 255) // span) : (((l - min_l) * 255) // span)
            dst[py * dst_stride + px] = norm.clamp(0, 255).to_u8
          end
        end
      end

      # Ensures a BitmapFont always includes a space glyph (`32`) and sensible nominal `size` & `base`.
      def self.finalize_bitmap_font_defaults!(font : BitmapFont) : BitmapFont
        if font.line_height > 0 && font.size > font.line_height * 2
          font.size = font.line_height
        end
        if font.line_height > 0 && font.base > font.line_height
          font.base = ::Math.max(1, (font.line_height * 4) // 5)
        end
        unless font.glyphs.has_key?(32)
          sample_adv = font.glyphs['n'.ord]?.try(&.x_advance) ||
                       font.glyphs['0'.ord]?.try(&.x_advance) ||
                       font.glyphs['A'.ord]?.try(&.x_advance) ||
                       ::Math.max(4, font.size // 2)
          font.glyphs[32] = GlyphMetric.new(
            char_code: 32,
            u0: 0.0_f32, v0: 0.0_f32, u1: 0.0_f32, v1: 0.0_f32,
            width: 0, height: 0,
            x_offset: 0, y_offset: 0,
            x_advance: ::Math.max(2, sample_adv),
            page: 0, sx: 0, sy: 0
          )
        end
        font
      end

      # ========================================================================
      # 4. AngelCode BMFont Binary v3 (`"BMF\x03"`) Importer
      # ========================================================================
      def self.bmfont_binary?(bytes : Bytes) : Bool
        bytes.size >= 16 && bytes[0] == 66_u8 && bytes[1] == 77_u8 && bytes[2] == 70_u8 && bytes[3] == 3_u8
      end

      def self.import_fnt_binary(bytes : Bytes, base_dir : String, stem : String) : BitmapFont
        pos = 4
        font_sz = 16
        line_h = 16
        base_px = 13
        page_files = Hash(Int32, String).new
        raw_chars = [] of NamedTuple(id: Int32, x: Int32, y: Int32, w: Int32, h: Int32, xo: Int32, yo: Int32, xa: Int32, pg: Int32)

        while pos + 5 <= bytes.size
          btype = bytes[pos].to_i
          blen = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[pos + 1, 4]).to_i
          pos += 5
          break if blen < 0 || pos + blen > bytes.size
          blk = bytes[pos, blen]
          pos += blen

          case btype
          when 1 # info
            if blk.size >= 2
              sz_raw = IO::ByteFormat::LittleEndian.decode(Int16, blk[0, 2]).to_i
              font_sz = sz_raw.abs.clamp(4, 96)
            end
          when 2 # common
            if blk.size >= 8
              line_h = IO::ByteFormat::LittleEndian.decode(UInt16, blk[0, 2]).to_i
              base_px = IO::ByteFormat::LittleEndian.decode(UInt16, blk[2, 2]).to_i
            end
          when 3 # pages (null-terminated strings)
            pid = 0
            s_start = 0
            blk.size.times do |bi|
              if blk[bi] == 0_u8
                if bi > s_start
                  page_files[pid] = String.new(blk[s_start, bi - s_start])
                  pid += 1
                end
                s_start = bi + 1
              end
            end
          when 4 # chars (20 bytes each)
            cnt = blk.size // 20
            cnt.times do |ci|
              co = ci * 20
              cid = IO::ByteFormat::LittleEndian.decode(UInt32, blk[co, 4]).to_i
              cx = IO::ByteFormat::LittleEndian.decode(UInt16, blk[co + 4, 2]).to_i
              cy = IO::ByteFormat::LittleEndian.decode(UInt16, blk[co + 6, 2]).to_i
              cw = IO::ByteFormat::LittleEndian.decode(UInt16, blk[co + 8, 2]).to_i
              ch = IO::ByteFormat::LittleEndian.decode(UInt16, blk[co + 10, 2]).to_i
              xo = IO::ByteFormat::LittleEndian.decode(Int16, blk[co + 12, 2]).to_i
              yo = IO::ByteFormat::LittleEndian.decode(Int16, blk[co + 14, 2]).to_i
              xa = IO::ByteFormat::LittleEndian.decode(Int16, blk[co + 16, 2]).to_i
              pg = blk[co + 18].to_i
              raw_chars << {id: cid, x: cx, y: cy, w: cw, h: ch, xo: xo, yo: yo, xa: xa, pg: pg}
            end
          end
        end

        decoded_pages = Hash(Int32, TextureAsset).new
        max_pw = 0
        max_ph = 0
        page_files.each do |pid, rel_f|
          img_abs = File.expand_path(rel_f.gsub('\\', '/'), base_dir)
          img_abs = File.join(base_dir, File.basename(rel_f)) unless File.file?(img_abs)
          next unless File.file?(img_abs)
          raw = File.read(img_abs).to_slice
          tex = decode_png_or_bmp(raw)
          if tex
            decoded_pages[pid] = tex
            max_pw = tex.width if tex.width > max_pw
            max_ph = tex.height if tex.height > max_ph
          end
        end

        atlas_w = max_pw > 0 ? next_pot(max_pw).clamp(64, 1024) : 256
        atlas_h = max_ph > 0 ? next_pot(max_ph).clamp(64, 1024) : 256
        page_cnt = ::Math.max(1, (decoded_pages.keys.max? || 0) + 1)

        font = BitmapFont.new(stem, font_sz, atlas_w, atlas_h, page_count: page_cnt)
        font.line_height = line_h if line_h > 0
        font.base = base_px if base_px > 0

        decoded_pages.each do |pid, tex|
          next if pid < 0 || pid >= font.pages.size
          extract_bitmap_sheet_coverage(tex.pixels, tex.width, tex.height, font.pages[pid], atlas_w)
        end

        fw = atlas_w.to_f32
        fh = atlas_h.to_f32
        raw_chars.each do |rc|
          pg = rc[:pg].clamp(0, page_cnt - 1)
          font.glyphs[rc[:id]] = GlyphMetric.new(
            char_code: rc[:id],
            u0: rc[:x].to_f32 / fw, v0: rc[:y].to_f32 / fh,
            u1: (rc[:x] + rc[:w]).to_f32 / fw, v1: (rc[:y] + rc[:h]).to_f32 / fh,
            width: rc[:w], height: rc[:h],
            x_offset: rc[:xo], y_offset: rc[:yo], x_advance: rc[:xa],
            page: pg, sx: rc[:x], sy: rc[:y]
          )
        end

        finalize_bitmap_font_defaults!(font)
      end

      private def self.decode_png_or_bmp(raw : Bytes) : TextureAsset?
        if raw.size >= 8 && raw[0, 8] == Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
          ImageImporter.import_png(raw) rescue nil
        elsif raw.size >= 2 && raw[0] == 0x42_u8 && raw[1] == 0x4D_u8
          ImageImporter.import_bmp(raw) rescue nil
        else
          nil
        end
      end

      private def self.next_pot(v : Int32) : Int32
        p = 1
        while p < v
          p <<= 1
        end
        p
      end

      # ========================================================================
      # 5. Adobe / X11 `.bdf` & GNU Unifont `.hex` Bitmap Font Importers
      # ========================================================================
      def self.import_bdf(
        content : String,
        name : String = "bdf_font",
        allowed_codepoints : Set(Int32)? = nil,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 4,
      ) : BitmapFont
        ascent = 12
        descent = 3
        px_size = 14
        fbb_w = 8
        fbb_h = 14

        glyph_tuples = [] of Tuple(Int32, Int32, Int32, Int32, Int32, Int32, Bytes)
        in_bitmap = false
        cur_enc = -1
        cur_dwx = 8
        bbx_w = 0
        bbx_h = 0
        bbx_xo = 0
        bbx_yo = 0
        row_idx = 0
        cur_bmp = Bytes.empty

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty?

          if in_bitmap
            if line == "ENDCHAR"
              in_bitmap = false
              if cur_enc >= 32 && (allowed_codepoints.nil? || allowed_codepoints.not_nil!.includes?(cur_enc))
                top_yo = ascent - (bbx_yo + bbx_h)
                glyph_tuples << {cur_enc, bbx_w, bbx_h, bbx_xo, top_yo, cur_dwx, cur_bmp}
              end
            elsif row_idx < bbx_h
              row_bytes = (bbx_w + 7) // 8
              hex_clean = line.gsub(/\s+/, "")
              row_bytes.times do |bi|
                hi = bi * 2
                byte_val = (hi + 2 <= hex_clean.size) ? (hex_clean[hi, 2].to_i?(16) || 0) : 0
                8.times do |bit|
                  px_x = bi * 8 + bit
                  break if px_x >= bbx_w
                  if ((byte_val >> (7 - bit)) & 1) != 0
                    cur_bmp[row_idx * bbx_w + px_x] = 255_u8
                  end
                end
              end
              row_idx += 1
            end
            next
          end

          if line.starts_with?("FONTBOUNDINGBOX ")
            pts = line.split(/\s+/)
            if pts.size >= 3
              fbb_w = pts[1].to_i? || fbb_w
              fbb_h = pts[2].to_i? || fbb_h
              px_size = fbb_h
              ascent = (fbb_h * 4) // 5
              descent = fbb_h - ascent
            end
          elsif line.starts_with?("PIXEL_SIZE ")
            px_size = (line.split(/\s+/)[1]?.try(&.to_i?) || px_size).clamp(4, 96)
          elsif line.starts_with?("SIZE ")
            px_size = (line.split(/\s+/)[1]?.try(&.to_i?) || px_size).clamp(4, 96)
          elsif line.starts_with?("FONT_ASCENT ")
            ascent = line.split(/\s+/)[1]?.try(&.to_i?) || ascent
          elsif line.starts_with?("FONT_DESCENT ")
            descent = line.split(/\s+/)[1]?.try(&.to_i?) || descent
          elsif line.starts_with?("STARTCHAR")
            cur_enc = -1
            cur_dwx = fbb_w
            bbx_w = 0
            bbx_h = 0
            bbx_xo = 0
            bbx_yo = 0
          elsif line.starts_with?("ENCODING ")
            pts = line.split(/\s+/)
            cur_enc = pts[1]?.try(&.to_i?) || -1
            if cur_enc < 0 && pts[2]?
              cur_enc = pts[2].to_i? || -1
            end
          elsif line.starts_with?("DWIDTH ")
            cur_dwx = line.split(/\s+/)[1]?.try(&.to_i?) || fbb_w
          elsif line.starts_with?("BBX ")
            pts = line.split(/\s+/)
            if pts.size >= 5
              bbx_w = (pts[1].to_i? || 0).clamp(0, 128)
              bbx_h = (pts[2].to_i? || 0).clamp(0, 128)
              bbx_xo = pts[3].to_i? || 0
              bbx_yo = pts[4].to_i? || 0
            end
          elsif line == "BITMAP"
            in_bitmap = true
            row_idx = 0
            cur_bmp = (bbx_w > 0 && bbx_h > 0) ? Bytes.new(bbx_w * bbx_h, 0_u8) : Bytes.empty
          end
        end

        line_h = ::Math.max(px_size, ascent + descent)
        pack_custom_bitmap_glyphs(name, px_size.clamp(4, 96), ascent, line_h, glyph_tuples, max_page_dim, max_pages)
      end

      def self.import_unifont_hex(
        content : String,
        name : String = "hex_font",
        allowed_codepoints : Set(Int32)? = nil,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 4,
      ) : BitmapFont
        glyph_tuples = [] of Tuple(Int32, Int32, Int32, Int32, Int32, Int32, Bytes)
        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?("#")
          colon = line.index(':')
          next unless colon
          cp = line[0...colon].to_i?(16)
          next unless cp && cp >= 32
          next if allowed_codepoints && !allowed_codepoints.not_nil!.includes?(cp)

          hex = line[(colon + 1)..].strip
          gw, gh = case hex.size
                   when 32 then {8, 16}
                   when 64 then {16, 16}
                   when 16 then {8, 8}
                   else         next
                   end
          bmp = Bytes.new(gw * gh, 0_u8)
          row_chars = (gw // 8) * 2
          gh.times do |ry|
            rhex = hex[ry * row_chars, row_chars]
            rval = rhex.to_u32?(16) || 0_u32
            gw.times do |rx|
              if ((rval >> (gw - 1 - rx)) & 1_u32) != 0_u32
                bmp[ry * gw + rx] = 255_u8
              end
            end
          end
          glyph_tuples << {cp, gw, gh, 0, 0, gw, bmp}
        end

        pack_custom_bitmap_glyphs(name, 16, 14, 16, glyph_tuples, max_page_dim, max_pages)
      end

      # ========================================================================
      # 6. BitFontMaker2 & Row-Bitmask `.json` Bitmap Font Importer
      # ========================================================================
      def self.bitmap_font_json?(json_path : String) : Bool
        return false unless File.file?(json_path) && File.size(json_path) <= 4_000_000
        buf = Bytes.new(1024)
        got = File.open(json_path, "rb") { |f| f.read(buf) }
        return false if got <= 4
        head = String.new(buf[0, got])
        # Match `"65":[0,0,...]` (BitFontMaker2) or `"A":[\n 0,...]` (row-bitmask JSON), excluding GB Studio `"mapping": {}`
        return false if head.includes?("\"mapping\"")
        (head =~ /"(?:[0-9]{1,5}|.)"\s*:\s*\[\s*\d+\s*,/m) != nil
      rescue
        false
      end

      def self.import_bitmap_json(
        content : String,
        fallback_name : String = "bitmap_json",
        allowed_codepoints : Set(Int32)? = nil,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 4,
      ) : BitmapFont
        raw = JSON.parse(content).as_h
        font_name = raw["name"]?.try(&.as_s?) || fallback_name
        is_mono = raw["monospace"]?.try(&.as_bool?) || false
        mono_w = raw["monospacewidth"]?.try { |v| v.as_s?.try(&.to_i?) || v.as_i? } || 0

        raw_rows = Array(Tuple(Int32, Array(UInt32))).new
        max_row_count = 8
        global_min_bit = 32
        global_max_bit = 0

        raw.each do |k, v|
          arr = v.as_a?
          next unless arr && !arr.empty? && arr[0].as_i64?
          cp = if k.size == 1 && !(k[0] >= '0' && k[0] <= '9')
                 k[0].ord
               elsif num = k.to_i?
                 # Distinguish `"0".."9"` single-digit char keys in `monogram-bitmap.json` vs `"33".."8595"` decimal codepoints in BitFontMaker2!
                 (k.size == 1 && !raw.has_key?("65") && raw.has_key?("A")) ? k[0].ord : num
               else
                 k[0].ord
               end
          next if cp < 32
          next if allowed_codepoints && !allowed_codepoints.not_nil!.includes?(cp)

          rows = arr.map { |rv| (rv.as_i64? || 0_i64).clamp(0_i64, UInt32::MAX.to_i64).to_u32 }
          max_row_count = rows.size if rows.size > max_row_count
          rows.each do |bits|
            next if bits == 0_u32
            32.times do |b|
              if ((bits >> b) & 1_u32) != 0_u32
                global_min_bit = b if b < global_min_bit
                global_max_bit = b if b > global_max_bit
              end
            end
          end
          raw_rows << {cp, rows}
        end

        global_min_bit = 0 if global_min_bit > global_max_bit
        # Trim empty top & bottom rows shared across all glyphs so cell height matches real pixel metrics
        min_active_y = max_row_count
        max_active_y = 0
        raw_rows.each do |(_, rows)|
          rows.each_with_index do |bits, ry|
            if bits != 0_u32
              min_active_y = ry if ry < min_active_y
              max_active_y = ry if ry > max_active_y
            end
          end
        end
        if min_active_y > max_active_y
          min_active_y = 0
          max_active_y = max_row_count - 1
        end
        cell_h = (max_active_y - min_active_y + 1).clamp(4, 48)
        default_adv = mono_w > 0 ? mono_w : (global_max_bit - global_min_bit + 2).clamp(4, 24)

        glyph_tuples = [] of Tuple(Int32, Int32, Int32, Int32, Int32, Int32, Bytes)
        raw_rows.each do |(cp, rows)|
          g_min_x = 32
          g_max_x = -1
          g_min_y = max_active_y + 1
          g_max_y = -1
          rows.each_with_index do |bits, ry|
            next if bits == 0_u32
            g_min_y = ry if ry < g_min_y
            g_max_y = ry if ry > g_max_y
            32.times do |b|
              if ((bits >> b) & 1_u32) != 0_u32
                g_min_x = b if b < g_min_x
                g_max_x = b if b > g_max_x
              end
            end
          end

          if g_max_x < g_min_x || g_max_y < g_min_y
            glyph_tuples << {cp, 0, 0, 0, 0, default_adv, Bytes.empty}
            next
          end

          gw = g_max_x - g_min_x + 1
          gh = g_max_y - g_min_y + 1
          bmp = Bytes.new(gw * gh, 0_u8)
          gh.times do |py|
            bits = rows[g_min_y + py]? || 0_u32
            gw.times do |px|
              if ((bits >> (g_min_x + px)) & 1_u32) != 0_u32
                bmp[py * gw + px] = 255_u8
              end
            end
          end

          xoff = is_mono ? ::Math.max(0, g_min_x - global_min_bit) : 0
          yoff = g_min_y - min_active_y
          xadv = is_mono ? ::Math.max(default_adv, xoff + gw + 1) : (gw + 1)
          glyph_tuples << {cp, gw, gh, xoff, yoff, xadv, bmp}
        end

        baseline = (cell_h * 4) // 5
        line_h = cell_h + 1
        pack_custom_bitmap_glyphs(font_name, cell_h, baseline, line_h, glyph_tuples, max_page_dim, max_pages)
      end

      # ========================================================================
      # 7. Grid / Tile-Sheet PNG & BMP Bitmap Font Importer (GB Studio, Monogram, CP437)
      # ========================================================================
      # Returns true ONLY for authentic grid bitmap font sheets (not promotional preview screenshots).
      def self.grid_font_image?(img_path : String) : Bool
        low = img_path.gsub('\\', '/').downcase
        ext = File.extname(low)
        return false unless ext == ".png" || ext == ".bmp"
        return false unless File.file?(img_path) && File.size(img_path) <= 512_000

        base = File.basename(low, ext)
        # Skip multi-page `.fnt` companion textures (`BitPotion_0.png`, `Ant Party (Black).png` next to `.fnt`)
        dir = File.dirname(img_path)
        return false if File.file?(File.join(dir, "#{File.basename(img_path, File.extname(img_path))}.fnt"))
        if md = base.match(/\A(.+)_\d+\z/)
          return false if File.file?(File.join(dir, "#{md[1]}.fnt"))
        end
        # Skip numbered preview images (`alpha_prota_1.png`, `3x3_mono_2.png`) in TTF packs
        if base =~ /_[1-9]\z/ && (Dir.children(dir).any? { |c| c.downcase.ends_with?(".ttf") || c.downcase.ends_with?(".otf") } rescue false)
          return false
        end

        # Accept sheets with sidecar GB Studio `.json` (`"mapping"`), `ascii.png`, `*-bitmap.png`, or 16-column grid dimensions
        has_gbs_json = File.file?(File.join(dir, "#{File.basename(img_path, File.extname(img_path))}.json"))
        is_named_sheet = base == "ascii" || base.includes?("bitmap") || low.includes?("gb_studio") || low.includes?("gb-studio") || low.includes?("rexpaint")
        return false unless has_gbs_json || is_named_sheet

        raw = File.read(img_path).to_slice
        tex = decode_png_or_bmp(raw)
        return false unless tex
        (tex.width % 16 == 0) && (tex.width // 16 >= 4) && (tex.width // 16 <= 24) && (tex.height >= 24)
      rescue
        false
      end

      def self.import_grid_sheet_image(img_path : String, custom_name : String? = nil) : BitmapFont
        raw = File.read(img_path).to_slice
        tex = decode_png_or_bmp(raw) || raise "Unsupported bitmap font image: #{img_path}"

        cols = 16
        cell_w = tex.width // cols
        raise "Invalid grid sheet cell width (#{tex.width})" if cell_w < 3

        rgba = tex.pixels
        # Sample background color from top-left of cell 0 (`' '` space at `(0,0)`, or `(0,0)` corner)
        bg_r = rgba[0].to_i
        bg_g = rgba[1].to_i
        bg_b = rgba[2].to_i
        bg_a = rgba[3].to_i
        bg_lum = (bg_r * 77 + bg_g * 150 + bg_b * 29) >> 8
        use_alpha = bg_a < 40

        row_has_ink = ->(py : Int32) : Bool {
          found = false
          tex.width.times do |px|
            si = (py * tex.width + px) << 2
            r = rgba[si].to_i; g = rgba[si + 1].to_i; b = rgba[si + 2].to_i; a = rgba[si + 3].to_i
            next if r >= 240 && g <= 16 && b >= 240
            if use_alpha
              if a >= 32
                found = true
                break
              end
            elsif (r - bg_r).abs + (g - bg_g).abs + (b - bg_b).abs > 18
              found = true
              break
            end
          end
          found
        }

        rows = if tex.height % 14 == 0 && (tex.height // 14) == cell_w
                 14 # 16x14 GB Studio 224-glyph ASCII sheet (e.g. 128x112 -> 8x8)
               elsif tex.height % 8 == 0 && (tex.height // 8) == cell_w * 2 && !(0...8).any? { |ri| row_has_ink.call((ri + 1) * (tex.height // 8) - 1) }
                 8 # 16x8 128-glyph portrait-cell ASCII+Ext sheet (e.g. Monogram 96x96 -> 6x12)
               elsif tex.height % 16 == 0 && (tex.height // 16) == cell_w
                 16 # 16x16 CP437 256-glyph square tile sheet (e.g. 128x128 -> 8x8)
               elsif tex.height % 14 == 0
                 14
               elsif tex.height % 8 == 0 && (tex.height // 8) >= 6
                 8
               elsif tex.height % 6 == 0
                 6 # 16x6 96-glyph printable ASCII 32..127 sheet
               else
                 ::Math.max(1, tex.height // cell_w)
               end
        cell_h = tex.height // rows
        is_cp437 = (rows == 16 && cell_h == cell_w && !img_path.downcase.includes?("gb"))

        # Check optional GB Studio sidecar JSON (`{"name": "...", "mapping": {...}}`)
        font_name = custom_name || File.basename(img_path, File.extname(img_path))
        sidecar_json = File.join(File.dirname(img_path), "#{File.basename(img_path, File.extname(img_path))}.json")
        if File.file?(sidecar_json)
          if jh = (JSON.parse(File.read(sidecar_json)).as_h? rescue nil)
            if jname = jh["name"]?.try(&.as_s?)
              font_name = jname unless jname.strip.empty?
            end
          end
        end

        # Measure min/max foreground luminance on non-magenta, non-background pixels
        min_l = 255
        max_l = 0
        (tex.width * tex.height).times do |pi|
          si = pi << 2
          r = rgba[si].to_i; g = rgba[si + 1].to_i; b = rgba[si + 2].to_i; a = rgba[si + 3].to_i
          next if a < 32
          next if r >= 240 && g <= 16 && b >= 240 # Skip GB Studio `#FF00FF` variable-width marker!
          l = (r * 77 + g * 150 + b * 29) >> 8
          min_l = l if l < min_l
          max_l = l if l > max_l
        end
        dark_fg_on_light_bg = !use_alpha && (bg_lum > ((min_l + max_l) // 2))
        lum_span = ::Math.max(1, max_l - min_l)

        glyph_tuples = [] of Tuple(Int32, Int32, Int32, Int32, Int32, Int32, Bytes)
        total_cells = cols * rows

        total_cells.times do |cell_idx|
          cp = if is_cp437
                 cell_idx < 256 ? CP437_UNICODE[cell_idx] : -1
               else
                 32 + cell_idx
               end
          next if cp < 32

          cx0 = (cell_idx % cols) * cell_w
          cy0 = (cell_idx // cols) * cell_h

          # Detect GB Studio `#FF00FF` magenta variable-width cutoff column inside this cell!
          eff_w = cell_w
          if !use_alpha
            cell_w.times do |lx|
              si_top = (cy0 * tex.width + (cx0 + lx)) << 2
              r = rgba[si_top].to_i; g = rgba[si_top + 1].to_i; b = rgba[si_top + 2].to_i
              if r >= 240 && g <= 16 && b >= 240
                eff_w = lx
                break
              end
            end
          end

          if cp == 32 || eff_w <= 0
            adv_sp = eff_w > 0 ? eff_w : ::Math.max(3, cell_w // 2)
            glyph_tuples << {32, 0, 0, 0, 0, adv_sp, Bytes.empty}
            next
          end

          bmp = Bytes.new(eff_w * cell_h, 0_u8)
          has_ink = false
          cell_h.times do |ly|
            eff_w.times do |lx|
              si = ((cy0 + ly) * tex.width + (cx0 + lx)) << 2
              r = rgba[si].to_i; g = rgba[si + 1].to_i; b = rgba[si + 2].to_i; a = rgba[si + 3].to_i
              next if r >= 240 && g <= 16 && b >= 240 # `#FF00FF` marker is transparent!

              cov = if use_alpha
                      a
                    else
                      dist_bg = (r - bg_r).abs + (g - bg_g).abs + (b - bg_b).abs
                      if dist_bg <= 18
                        0
                      else
                        l = (r * 77 + g * 150 + b * 29) >> 8
                        v = dark_fg_on_light_bg ? (((max_l - l) * 255) // lum_span) : (((l - min_l) * 255) // lum_span)
                        v.clamp(48, 255)
                      end
                    end
              if cov > 0
                has_ink = true
                bmp[ly * eff_w + lx] = cov.to_u8
              end
            end
          end

          next unless has_ink
          glyph_tuples << {cp, eff_w, cell_h, 0, 0, eff_w, bmp}
        end

        pack_custom_bitmap_glyphs(font_name, cell_h, (cell_h * 7) // 8, cell_h + 1, glyph_tuples, 512, 2)
      end

      # Packs arbitrary bitmap glyph tuples `{codepoint, w, h, xoff, yoff, xadv, bmp}` into a `1..max_pages` POT `BitmapFont`.
      def self.pack_custom_bitmap_glyphs(
        name : String,
        pt : Int32,
        baseline_px : Int32,
        line_height_px : Int32,
        glyphs : Array(Tuple(Int32, Int32, Int32, Int32, Int32, Int32, Bytes)),
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 4,
      ) : BitmapFont
        pad = 2
        cap_dim = max_page_dim.clamp(64, 512)
        atlas_w = 128
        atlas_h = 64

        loop do
          cx = 1; cy = 1; row_h = 0; fits = true
          glyphs.each do |(_, gw, gh, _, _, _, _)|
            next if gw <= 0 || gh <= 0
            if cx + gw + pad > atlas_w
              cx = 1; cy += row_h + pad; row_h = 0
            end
            if cy + gh + pad > atlas_h || gw + 2 > atlas_w
              fits = false; break
            end
            row_h = gh if gh > row_h
            cx += gw + pad
          end
          break if fits
          if atlas_w <= atlas_h && atlas_w < cap_dim
            atlas_w <<= 1
          elsif atlas_h < cap_dim
            atlas_h <<= 1
          else
            break
          end
        end

        req_pages = 1
        cx = 1; cy = 1; row_h = 0
        glyphs.each do |(_, gw, gh, _, _, _, _)|
          next if gw <= 0 || gh <= 0
          if cx + gw + pad > atlas_w
            cx = 1; cy += row_h + pad; row_h = 0
          end
          if cy + gh + pad > atlas_h
            break if req_pages >= max_pages
            req_pages += 1; cx = 1; cy = 1; row_h = 0
          end
          row_h = gh if gh > row_h
          cx += gw + pad
        end

        font = BitmapFont.new(name, pt.clamp(4, 96), atlas_w, atlas_h, page_count: req_pages)
        font.base = baseline_px
        font.line_height = ::Math.max(pt, line_height_px)
        fw = atlas_w.to_f32
        fh = atlas_h.to_f32

        cur_page = 0
        cx = 1; cy = 1; row_h = 0
        glyphs.each do |(cp, gw, gh, xo, yo, xa, bmp)|
          if gw <= 0 || gh <= 0
            font.glyphs[cp] = GlyphMetric.new(cp, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 0, 0, xo, yo, xa, 0, 0, 0)
            next
          end
          if cx + gw + pad > atlas_w
            cx = 1; cy += row_h + pad; row_h = 0
          end
          if cy + gh + pad > atlas_h
            next if cur_page + 1 >= req_pages
            cur_page += 1; cx = 1; cy = 1; row_h = 0
          end

          pg_buf = font.pages[cur_page]
          gh.times do |py|
            gw.times do |px|
              pg_buf[(cy + py) * atlas_w + (cx + px)] = bmp[py * gw + px]
            end
          end

          font.glyphs[cp] = GlyphMetric.new(
            char_code: cp,
            u0: cx.to_f32 / fw, v0: cy.to_f32 / fh,
            u1: (cx + gw).to_f32 / fw, v1: (cy + gh).to_f32 / fh,
            width: gw, height: gh,
            x_offset: xo, y_offset: yo, x_advance: xa,
            page: cur_page, sx: cx, sy: cy
          )
          row_h = gh if gh > row_h
          cx += gw + pad
        end

        finalize_bitmap_font_defaults!(font)
      end

      # Inspects an SFNT (`TTF`/`OTF`/`TTC`/`WOFF`) binary and returns rich metadata:
      # `{family_name, subfamily_name, is_cff, glyph_count, unicode_char_count, script_flags, num_faces}`
      # script_flags bits:
      #   0x01: Latin-Ext, 0x02: Cyrillic, 0x04: Greek, 0x08: Kana (JA),
      #   0x10: CJK Han,   0x20: Hangul (KO), 0x40: Symbols/Arrows/Box
      def self.probe_sfnt_metadata(raw_bytes : Bytes, face_index : Int32 = 0) : NamedTuple(
        family: String,
        subfamily: String,
        is_cff: Bool,
        is_woff: Bool,
        num_faces: Int32,
        num_glyphs: Int32,
        char_count: Int32,
        script_flags: Int32,
        upm: Int32,
      )?
        was_woff = woff1?(raw_bytes)
        bytes = unwrap_woff_if_needed(raw_bytes)
        return nil if bytes.size < 16

        num_faces = 1
        sfnt_base = 0
        if bytes[0, 4] == "ttcf".to_slice
          num_faces = be_u32(bytes, 8).to_i
          return nil if num_faces <= 0 || 12 + num_faces * 4 > bytes.size
          fi = face_index.clamp(0, num_faces - 1)
          sfnt_base = be_u32(bytes, 12 + fi * 4).to_i
          return nil if sfnt_base < 0 || sfnt_base + 12 > bytes.size
        end

        num_tables = be_u16(bytes, sfnt_base + 4).to_i
        return nil if num_tables <= 0 || sfnt_base + 12 + num_tables * 16 > bytes.size

        tables = Hash(String, Tuple(Int32, Int32)).new
        num_tables.times do |ti|
          rec = sfnt_base + 12 + ti * 16
          tag = String.new(bytes[rec, 4])
          off = be_u32(bytes, rec + 8).to_i
          len = be_u32(bytes, rec + 12).to_i
          tables[tag] = {off, len} if off >= 0 && len > 0 && off + len <= bytes.size
        end

        is_cff = tables.has_key?("CFF ") || tables.has_key?("CFF2")
        upm = if (ht = tables["head"]?) && ht[1] >= 22
                v = be_u16(bytes, ht[0] + 18).to_i
                v > 0 ? v : 1000
              else
                1000
              end
        num_glyphs = if (mt = tables["maxp"]?) && mt[1] >= 6
                       be_u16(bytes, mt[0] + 4).to_i
                     else
                       0
                     end

        family = ""
        subfamily = ""
        if nt = tables["name"]?
          family, subfamily = parse_sfnt_name_table(bytes, nt[0], nt[1])
        end

        char_cnt = 0
        sflags = 0
        if ct = tables["cmap"]?
          char_cnt, sflags = scan_cmap_coverage(bytes, ct[0], ct[1])
        end

        {
          family:       family,
          subfamily:    subfamily,
          is_cff:       is_cff,
          is_woff:      was_woff,
          num_faces:    num_faces,
          num_glyphs:   num_glyphs,
          char_count:   char_cnt,
          script_flags: sflags,
          upm:          upm,
        }
      rescue
        nil
      end

      private def self.parse_sfnt_name_table(b : Bytes, off : Int32, len : Int32) : Tuple(String, String)
        return {"", ""} if len < 6 || off + len > b.size
        count = be_u16(b, off + 2).to_i
        str_off = off + be_u16(b, off + 4).to_i
        fam = ""
        sub = ""
        pref_fam = ""
        pref_sub = ""

        count.times do |i|
          rec = off + 6 + i * 12
          break if rec + 12 > off + len
          plat = be_u16(b, rec).to_i
          enc = be_u16(b, rec + 2).to_i
          lang = be_u16(b, rec + 4).to_i
          nid = be_u16(b, rec + 6).to_i
          slen = be_u16(b, rec + 8).to_i
          soff = str_off + be_u16(b, rec + 10).to_i
          next unless nid == 1 || nid == 2 || nid == 16 || nid == 17
          next if slen <= 0 || soff < off || soff + slen > off + len

          decoded = if plat == 3 || plat == 0
                      # UTF-16BE
                      String.build do |sio|
                        j = 0
                        while j + 1 < slen
                          cu = be_u16(b, soff + j).to_i
                          j += 2
                          if cu >= 0xD800 && cu <= 0xDBFF && j + 1 < slen
                            lo = be_u16(b, soff + j).to_i
                            if lo >= 0xDC00 && lo <= 0xDFFF
                              j += 2
                              cp = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00)
                              sio << cp.chr
                            end
                          elsif cu >= 32 && cu != 0xFEFF
                            sio << cu.chr
                          end
                        end
                      end
                    elsif plat == 1 && enc == 0
                      String.build do |sio|
                        slen.times do |bi|
                          ch = b[soff + bi]
                          sio << ch.chr if ch >= 32_u8 && ch < 127_u8
                        end
                      end
                    else
                      ""
                    end
          clean = decoded.strip
          next if clean.empty?

          # Prefer English (0x0409) or Unicode platform
          is_en = (plat == 3 && (lang == 0x0409 || fam.empty?)) || plat == 0
          case nid
          when 16 then pref_fam = clean if is_en || pref_fam.empty?
          when 17 then pref_sub = clean if is_en || pref_sub.empty?
          when  1 then fam = clean if is_en || fam.empty?
          when  2 then sub = clean if is_en || sub.empty?
          end
        end

        {pref_fam.empty? ? fam : pref_fam, pref_sub.empty? ? sub : pref_sub}
      end

      private def self.scan_cmap_coverage(b : Bytes, cmap_off : Int32, cmap_len : Int32) : Tuple(Int32, Int32)
        return {0, 0} if cmap_len < 4
        num_sub = be_u16(b, cmap_off + 2).to_i
        best_sub = -1
        best_rank = -1
        num_sub.times do |si|
          rec = cmap_off + 4 + si * 8
          break if rec + 8 > cmap_off + cmap_len
          plat = be_u16(b, rec).to_i
          enc = be_u16(b, rec + 2).to_i
          sub = cmap_off + be_u32(b, rec + 4).to_i
          next if sub < cmap_off || sub + 6 > cmap_off + cmap_len
          fmt = be_u16(b, sub).to_i
          next unless fmt == 12 || fmt == 4 || fmt == 6 || fmt == 0
          rank = fmt == 12 ? 100 : (fmt == 4 && (plat == 3 || plat == 0) ? 90 : (fmt == 4 ? 75 : 40))
          if rank > best_rank
            best_rank = rank
            best_sub = sub
          end
        end
        return {0, 0} if best_sub < 0

        fmt = be_u16(b, best_sub).to_i
        count = 0
        flags = 0
        mark_range = ->(c0 : Int32, c1 : Int32) {
          return if c1 < 32 || c0 > 0x10FFFF
          a = ::Math.max(32, c0)
          z = ::Math.min(0x10FFFF, c1)
          return if z < a
          count += (z - a + 1)
          flags |= 0x01 if a <= 0x024F && z >= 0x00A1
          flags |= 0x01 if a <= 0x1EFF && z >= 0x1E00
          flags |= 0x02 if a <= 0x052F && z >= 0x0400
          flags |= 0x04 if a <= 0x03FF && z >= 0x0370
          flags |= 0x08 if a <= 0x30FF && z >= 0x3041
          flags |= 0x10 if a <= 0x9FFF && z >= 0x4E00
          flags |= 0x20 if a <= 0xD7AF && z >= 0xAC00
          flags |= 0x40 if a <= 0x27BF && z >= 0x2190
        }

        if fmt == 12 && best_sub + 16 <= cmap_off + cmap_len
          n_groups = be_u32(b, best_sub + 12).to_i
          n_groups.times do |gi|
            gp = best_sub + 16 + gi * 12
            break if gp + 12 > cmap_off + cmap_len
            s_cp = be_u32(b, gp).to_i
            e_cp = be_u32(b, gp + 4).to_i
            gid0 = be_u32(b, gp + 8).to_i
            mark_range.call(s_cp, e_cp) if gid0 > 0 || s_cp >= 32
          end
        elsif fmt == 4 && best_sub + 14 <= cmap_off + cmap_len
          seg_cnt = be_u16(b, best_sub + 6).to_i // 2
          end_p = best_sub + 14
          start_p = end_p + seg_cnt * 2 + 2
          delta_p = start_p + seg_cnt * 2
          roff_p = delta_p + seg_cnt * 2
          if roff_p + seg_cnt * 2 <= cmap_off + cmap_len
            seg_cnt.times do |si|
              ec = be_u16(b, end_p + si * 2).to_i
              sc = be_u16(b, start_p + si * 2).to_i
              next if sc == 0xFFFF && ec == 0xFFFF
              mark_range.call(sc, ec)
            end
          end
        elsif fmt == 6 && best_sub + 10 <= cmap_off + cmap_len
          first = be_u16(b, best_sub + 6).to_i
          ecnt = be_u16(b, best_sub + 8).to_i
          mark_range.call(first, first + ecnt - 1) if ecnt > 0
        elsif fmt == 0 && best_sub + 262 <= cmap_off + cmap_len
          (32..255).each do |ci|
            mark_range.call(ci, ci) if b[best_sub + 6 + ci] > 0_u8
          end
        end

        {count, flags}
      end
    end
  end
end
