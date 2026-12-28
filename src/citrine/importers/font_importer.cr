require "json"
require "../gs/gif_packet_builder"

module Citrine
  module Importers
    struct GlyphMetric
      property char_code : Int32
      property u0 : Float32
      property v0 : Float32
      property u1 : Float32
      property v1 : Float32
      property width : Int32
      property height : Int32
      property x_offset : Int32
      property y_offset : Int32
      property x_advance : Int32
      property page : Int32
      property sx : Int32
      property sy : Int32

      def initialize(
        @char_code : Int32,
        @u0 : Float32, @v0 : Float32, @u1 : Float32, @v1 : Float32,
        @width : Int32, @height : Int32,
        @x_offset : Int32, @y_offset : Int32, @x_advance : Int32,
        @page : Int32 = 0,
        @sx : Int32 = -1,
        @sy : Int32 = -1,
      )
      end

      def xadvance : Int32
        @x_advance
      end

      def xoffset : Int32
        @x_offset
      end

      def yoffset : Int32
        @y_offset
      end
    end

    class BitmapFont
      property name : String
      property size : Int32
      property atlas_width : Int32
      property atlas_height : Int32
      property line_height : Int32
      property base : Int32
      property glyphs : Hash(Int32, GlyphMetric)
      property atlas_pixels : Bytes
      property pages : Array(Bytes)

      def initialize(@name : String, @size : Int32, @atlas_width : Int32, @atlas_height : Int32, page_count : Int32 = 1)
        @line_height = (@size * 1.2).round.to_i
        @base = (@size * 0.82).round.to_i
        @glyphs = {} of Int32 => GlyphMetric
        eff_pages = ::Math.max(1, page_count)
        @pages = Array(Bytes).new(eff_pages) { Bytes.new(@atlas_width * @atlas_height, 0_u8) }
        @atlas_pixels = @pages[0]
      end

      def page_count : Int32
        @pages.size
      end

      def vram_bytes : Int32
        @pages.size * (@atlas_width * @atlas_height + 1024)
      end

      def texture_w : Int32
        @atlas_width
      end

      def texture_h : Int32
        @atlas_height
      end

      def to_cbf : Bytes
        FontImporter.export_cbf(self)
      end

      def [](char : Char) : GlyphMetric
        @glyphs[char.ord]
      end

      def []?(char : Char) : GlyphMetric?
        @glyphs[char.ord]?
      end

      def has_key?(char : Char) : Bool
        @glyphs.has_key?(char.ord)
      end
    end

    class FontImporter
      private record RasterizedGlyph,
        char_code : Int32,
        width : Int32,
        height : Int32,
        x_offset : Int32,
        y_offset : Int32,
        x_advance : Int32,
        bitmap : Bytes

      private record ParsedTtfFace,
        bytes : Bytes,
        units_per_em : Int32,
        loca_fmt : Int32,
        ascent_fu : Int32,
        descent_fu : Int32,
        line_gap_fu : Int32,
        num_hmetrics : Int32,
        num_glyphs : Int32,
        hmtx_off : Int32,
        hmtx_len : Int32,
        cmap_sub_off : Int32,
        cmap_end : Int32,
        loca_off : Int32,
        loca_len : Int32,
        glyf_off : Int32,
        glyf_len : Int32

      private def self.parse_sfnt_face(bytes : Bytes, face_index : Int32 = 0) : ParsedTtfFace?
        return nil if bytes.size < 12
        sfnt_base = 0
        if bytes.size >= 16 && bytes[0] == 116_u8 && bytes[1] == 116_u8 && bytes[2] == 99_u8 && bytes[3] == 102_u8 # "ttcf"
          num_fonts = be_u32(bytes, 8).to_i
          return nil if num_fonts <= 0 || 12 + num_fonts * 4 > bytes.size
          f_idx = face_index.clamp(0, num_fonts - 1)
          sfnt_base = be_u32(bytes, 12 + f_idx * 4).to_i
          return nil if sfnt_base < 0 || sfnt_base + 12 > bytes.size
        end

        num_tables = be_u16(bytes, sfnt_base + 4).to_i
        return nil if num_tables <= 0 || sfnt_base + 12 + num_tables * 16 > bytes.size

        tables = {} of String => Tuple(Int32, Int32)
        num_tables.times do |ti|
          rec = sfnt_base + 12 + ti * 16
          tag = String.new(bytes[rec, 4])
          off = be_u32(bytes, rec + 8).to_i
          len = be_u32(bytes, rec + 12).to_i
          if off >= 0 && len > 0 && off + len <= bytes.size
            tables[tag] = {off, len}
          end
        end

        head_t = tables["head"]?
        hhea_t = tables["hhea"]?
        maxp_t = tables["maxp"]?
        hmtx_t = tables["hmtx"]?
        cmap_t = tables["cmap"]?
        loca_t = tables["loca"]?
        glyf_t = tables["glyf"]?
        return nil unless head_t && hhea_t && maxp_t && hmtx_t && cmap_t && loca_t && glyf_t

        head_off, head_len = head_t
        hhea_off, hhea_len = hhea_t
        maxp_off, maxp_len = maxp_t
        hmtx_off, hmtx_len = hmtx_t
        cmap_off, cmap_len = cmap_t
        loca_off, loca_len = loca_t
        glyf_off, glyf_len = glyf_t
        return nil if head_len < 54 || hhea_len < 36 || maxp_len < 6

        units_per_em = be_u16(bytes, head_off + 18).to_i
        units_per_em = 1000 if units_per_em <= 0
        loca_fmt = be_i16(bytes, head_off + 50).to_i
        ascent_fu = be_i16(bytes, hhea_off + 4).to_i
        descent_fu = be_i16(bytes, hhea_off + 6).to_i
        line_gap_fu = be_i16(bytes, hhea_off + 8).to_i
        num_hmetrics = be_u16(bytes, hhea_off + 34).to_i
        num_glyphs = be_u16(bytes, maxp_off + 4).to_i
        return nil if num_glyphs <= 0 || num_hmetrics <= 0

        best_sub = select_best_cmap_subtable(bytes, cmap_off, cmap_len)
        return nil if best_sub < 0

        ParsedTtfFace.new(
          bytes: bytes,
          units_per_em: units_per_em,
          loca_fmt: loca_fmt,
          ascent_fu: ascent_fu > 0 ? ascent_fu : (units_per_em * 0.8).to_i,
          descent_fu: descent_fu,
          line_gap_fu: line_gap_fu,
          num_hmetrics: num_hmetrics,
          num_glyphs: num_glyphs,
          hmtx_off: hmtx_off,
          hmtx_len: hmtx_len,
          cmap_sub_off: best_sub,
          cmap_end: cmap_off + cmap_len,
          loca_off: loca_off,
          loca_len: loca_len,
          glyf_off: glyf_off,
          glyf_len: glyf_len
        )
      end

      private def self.select_best_cmap_subtable(b : Bytes, cmap_off : Int32, cmap_len : Int32) : Int32
        return -1 if cmap_len < 4
        num_sub = be_u16(b, cmap_off + 2).to_i
        best_sub_off = -1
        best_rank = -1
        num_sub.times do |si|
          rec = cmap_off + 4 + si * 8
          break if rec + 8 > cmap_off + cmap_len
          plat = be_u16(b, rec).to_i
          enc = be_u16(b, rec + 2).to_i
          rel = be_u32(b, rec + 4).to_i
          sub = cmap_off + rel
          next if sub < cmap_off || sub + 6 > cmap_off + cmap_len
          fmt = be_u16(b, sub).to_i
          next unless fmt == 12 || fmt == 4 || fmt == 6 || fmt == 0
          rank = case {plat, enc, fmt}
                 when {3, 10, 12} then 100
                 when {0, _, 12}  then 95
                 when {3, 1, 4}   then 90
                 when {0, _, 4}   then 85
                 when {3, 0, 4}   then 80
                 else                  fmt == 4 ? 70 : (fmt == 12 ? 75 : (fmt == 6 ? 40 : 20))
                 end
          if rank > best_rank
            best_rank = rank
            best_sub_off = sub
          end
        end
        best_sub_off
      end

      # Builds a sorted set of Unicode codepoints from preset script tags and any corpus text.
      def self.expand_unicode_codepoints(
        presets : Array(Symbol) = [:ascii],
        corpus : String = "",
      ) : Array(Int32)
        set = Set(Int32).new
        (32..126).each { |c| set << c }
        set << 0xFFFD # Unicode replacement character

        presets.each do |tag|
          case tag
          when :ascii
            (32..126).each { |c| set << c }
          when :latin_ext, :latin1
            (0x00A0..0x024F).each { |c| set << c }
          when :punctuation, :symbols
            (0x2010..0x203E).each { |c| set << c }
            [0x2190, 0x2191, 0x2192, 0x2193, 0x25A0, 0x25B2, 0x25B6, 0x25BC, 0x25C0, 0x25CF, 0x2605, 0x2606, 0x266A, 0x266B].each { |c| set << c }
          when :hiragana
            (0x3041..0x309F).each { |c| set << c }
          when :katakana
            (0x30A0..0x30FF).each { |c| set << c }
            (0x31F0..0x31FF).each { |c| set << c }
          when :cjk_symbols, :cjk_punctuation
            (0x3000..0x303F).each { |c| set << c }
            (0xFF01..0xFF9F).each { |c| set << c }
          when :jis_common
            # Frequent Japanese Kanji starter range when no explicit corpus is supplied
            (0x4E00..0x51FF).each { |c| set << c }
          end
        end

        corpus.each_char do |ch|
          ord = ch.ord
          set << ord if ord >= 32 && ord != 0x7F && ord != 0xFEFF
        end

        set.to_a.sort!
      end

      # Rasterizes an arbitrary Unicode + CJK character set across a primary `.ttf`/`.ttc` font
      # and optional `fallback_fonts`, packing glyphs into `1..max_pages` `PSMT8` pages (`CBF2`).
      def self.import_unicode_ttf(
        bytes : Bytes,
        point_size : Int32 = 16,
        name : String = "unicode_font",
        presets : Array(Symbol) = [:ascii, :latin_ext, :punctuation, :hiragana, :katakana, :cjk_symbols],
        corpus : String = "",
        fallback_fonts : Array(Bytes) = [] of Bytes,
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 8,
        face_index : Int32 = 0,
      ) : BitmapFont
        pt = point_size.clamp(6, 72)
        faces = [] of ParsedTtfFace
        if primary = parse_sfnt_face(bytes, face_index)
          faces << primary
        end
        fallback_fonts.each do |fb|
          if f = parse_sfnt_face(fb, 0)
            faces << f
          end
        end
        return bake_builtin_5x7(name, pt) if faces.empty?

        lead = faces[0]
        lead_scale = pt.to_f64 / lead.units_per_em.to_f64
        baseline_px = (lead.ascent_fu.to_f64 * lead_scale).ceil.to_i
        raw_line_h = ((lead.ascent_fu - lead.descent_fu + lead.line_gap_fu).to_f64 * lead_scale).ceil.to_i
        line_height_px = ::Math.max(pt, raw_line_h)

        codepoints = expand_unicode_codepoints(presets, corpus)
        raster_glyphs = Array(RasterizedGlyph).new(codepoints.size)
        sub_rows = pixel_snap ? 1 : 16

        codepoints.each do |char_code|
          if char_code == 32
            adv_fu, _ = read_hmtx(lead.bytes, lead.hmtx_off, lead.hmtx_len, lead.num_hmetrics, 0)
            gid_sp = lookup_cmap_subtable(lead.bytes, lead.cmap_sub_off, lead.cmap_end, 32)
            if gid_sp > 0 && gid_sp < lead.num_glyphs
              adv_fu, _ = read_hmtx(lead.bytes, lead.hmtx_off, lead.hmtx_len, lead.num_hmetrics, gid_sp)
            end
            x_adv = (adv_fu.to_f64 * lead_scale).round.to_i
            x_adv = ::Math.max(2, pt // 3) if x_adv <= 0
            raster_glyphs << RasterizedGlyph.new(32, 0, 0, 0, 0, x_adv, Bytes.empty)
            next
          elsif char_code == 0x3000 # Ideographic fullwidth space
            raster_glyphs << RasterizedGlyph.new(0x3000, 0, 0, 0, 0, pt, Bytes.empty)
            next
          end

          chosen_face : ParsedTtfFace? = nil
          chosen_gid = 0
          faces.each do |fc|
            g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, char_code)
            if g == 0 && char_code < 256
              g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, 0xF000 + char_code)
            end
            if g <= 0 && char_code >= 97 && char_code <= 122
              g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, char_code - 32)
            elsif g <= 0 && char_code >= 65 && char_code <= 90
              g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, char_code + 32)
            end
            if g > 0 && g < fc.num_glyphs
              chosen_face = fc
              chosen_gid = g
              break
            end
          end

          unless chosen_face
            # Synthesize crisp toad/box for 0xFFFD if font lacks it; skip other missing non-ASCII glyphs
            if char_code == 0xFFFD
              bw = ::Math.max(6, pt - 2)
              bh = ::Math.max(8, pt - 2)
              box = Bytes.new(bw * bh, 0_u8)
              bh.times do |by|
                bw.times do |bx|
                  if bx == 0 || bx == bw - 1 || by == 0 || by == bh - 1
                    box[by * bw + bx] = 220_u8
                  end
                end
              end
              raster_glyphs << RasterizedGlyph.new(0xFFFD, bw, bh, 1, ::Math.max(0, baseline_px - bh), bw + 2, box)
            end
            next
          end

          fc = chosen_face.not_nil!
          px_scale = pt.to_f64 / fc.units_per_em.to_f64
          adv_fu, _ = read_hmtx(fc.bytes, fc.hmtx_off, fc.hmtx_len, fc.num_hmetrics, chosen_gid)
          x_adv = (adv_fu.to_f64 * px_scale).round.to_i
          x_adv = (char_code >= 0x3000 ? pt : ::Math.max(1, pt // 2)) if x_adv <= 0

          contours = extract_glyph_contours(fc.bytes, fc.loca_off, fc.loca_len, fc.loca_fmt, fc.glyf_off, fc.glyf_len, fc.num_glyphs, chosen_gid, 0)
          if contours.empty?
            raster_glyphs << RasterizedGlyph.new(char_code, 0, 0, 0, 0, x_adv, Bytes.empty)
            next
          end

          min_x = Float64::MAX
          min_y = Float64::MAX
          max_x = -Float64::MAX
          max_y = -Float64::MAX
          px_contours = contours.map do |ctr|
            ctr.map do |(fx, fy)|
              sx = fx * px_scale
              sy = baseline_px.to_f64 - fy * px_scale
              min_x = sx if sx < min_x
              max_x = sx if sx > max_x
              min_y = sy if sy < min_y
              max_y = sy if sy > max_y
              {sx, sy}
            end
          end

          ix0 = min_x.floor.to_i
          iy0 = min_y.floor.to_i
          ix1 = max_x.ceil.to_i + (bold ? 1 : 0)
          iy1 = max_y.ceil.to_i
          gw = (ix1 - ix0).clamp(1, 128)
          gh = (iy1 - iy0).clamp(1, 128)

          bmp = rasterize_contours(px_contours, ix0, iy0, gw, gh, sub_rows, pixel_snap, bold, contrast_gamma)
          eff_adv = bold ? (x_adv + 1) : x_adv
          raster_glyphs << RasterizedGlyph.new(char_code, gw, gh, ix0, iy0, eff_adv, bmp)
        end

        pack_multipage_glyphs(name, pt, baseline_px, line_height_px, raster_glyphs, max_page_dim: max_page_dim, max_pages: max_pages)
      end

      # Parses TrueType (`.ttf`) SFNT outlines in pure Crystal (with built-in 5x7 bitmap fallback for
      # outline-less SFNT stubs) and bakes an anti-aliased 8-bit `PSMT8` GS glyph atlas (`CBF1`).
      def self.import_ttf(
        bytes : Bytes,
        point_size : Int32 = 16,
        name : String = "font",
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
      ) : BitmapFont
        pt = point_size.clamp(6, 72)
        return bake_builtin_5x7(name, pt) if bytes.size < 12

        num_tables = be_u16(bytes, 4).to_i
        return bake_builtin_5x7(name, pt) if num_tables <= 0 || 12 + num_tables * 16 > bytes.size

        tables = {} of String => Tuple(Int32, Int32)
        num_tables.times do |ti|
          rec = 12 + ti * 16
          tag = String.new(bytes[rec, 4])
          off = be_u32(bytes, rec + 8).to_i
          len = be_u32(bytes, rec + 12).to_i
          if off >= 0 && len > 0 && off + len <= bytes.size
            tables[tag] = {off, len}
          end
        end

        head_t = tables["head"]?
        hhea_t = tables["hhea"]?
        maxp_t = tables["maxp"]?
        hmtx_t = tables["hmtx"]?
        cmap_t = tables["cmap"]?
        loca_t = tables["loca"]?
        glyf_t = tables["glyf"]?

        unless head_t && hhea_t && maxp_t && hmtx_t && cmap_t && loca_t && glyf_t
          return bake_builtin_5x7(name, pt)
        end

        head_off, head_len = head_t
        hhea_off, hhea_len = hhea_t
        maxp_off, maxp_len = maxp_t
        hmtx_off, hmtx_len = hmtx_t
        cmap_off, cmap_len = cmap_t
        loca_off, loca_len = loca_t
        glyf_off, glyf_len = glyf_t

        return bake_builtin_5x7(name, pt) if head_len < 54 || hhea_len < 36 || maxp_len < 6

        units_per_em = be_u16(bytes, head_off + 18).to_i
        units_per_em = 1000 if units_per_em <= 0
        loca_fmt = be_i16(bytes, head_off + 50).to_i

        ascent_fu = be_i16(bytes, hhea_off + 4).to_i
        descent_fu = be_i16(bytes, hhea_off + 6).to_i
        line_gap_fu = be_i16(bytes, hhea_off + 8).to_i
        num_hmetrics = be_u16(bytes, hhea_off + 34).to_i
        num_glyphs = be_u16(bytes, maxp_off + 4).to_i
        return bake_builtin_5x7(name, pt) if num_glyphs <= 0 || num_hmetrics <= 0

        px_scale = pt.to_f64 / units_per_em.to_f64
        ascent_fu = (units_per_em * 0.8).to_i if ascent_fu <= 0
        baseline_px = (ascent_fu.to_f64 * px_scale).ceil.to_i
        raw_line_h = ((ascent_fu - descent_fu + line_gap_fu).to_f64 * px_scale).ceil.to_i
        line_height_px = ::Math.max(pt, raw_line_h)

        raster_glyphs = Array(RasterizedGlyph).new(95)
        sub_rows = pixel_snap ? 1 : 16

        (32..126).each do |char_code|
          gid = lookup_cmap_glyph(bytes, cmap_off, cmap_len, char_code)
          if gid <= 0 && char_code >= 97 && char_code <= 122
            # All-caps display fonts sometimes map only uppercase A..Z
            gid = lookup_cmap_glyph(bytes, cmap_off, cmap_len, char_code - 32)
          elsif gid <= 0 && char_code >= 65 && char_code <= 90
            gid = lookup_cmap_glyph(bytes, cmap_off, cmap_len, char_code + 32)
          end
          gid = 0 if gid < 0 || gid >= num_glyphs

          adv_fu, _lsb_fu = read_hmtx(bytes, hmtx_off, hmtx_len, num_hmetrics, gid)
          x_adv = (adv_fu.to_f64 * px_scale).round.to_i
          x_adv = ::Math.max(1, pt // 3) if x_adv <= 0

          if char_code == 32
            raster_glyphs << RasterizedGlyph.new(32, 0, 0, 0, 0, x_adv, Bytes.empty)
            next
          end

          contours = extract_glyph_contours(bytes, loca_off, loca_len, loca_fmt, glyf_off, glyf_len, num_glyphs, gid, 0)
          if contours.empty?
            raster_glyphs << RasterizedGlyph.new(char_code, 0, 0, 0, 0, x_adv, Bytes.empty)
            next
          end

          # Transform contours to pixel space (origin at (0, baseline_px), +Y downward)
          min_x = Float64::MAX
          min_y = Float64::MAX
          max_x = -Float64::MAX
          max_y = -Float64::MAX
          px_contours = contours.map do |ctr|
            ctr.map do |(fx, fy)|
              sx = fx * px_scale
              sy = baseline_px.to_f64 - fy * px_scale
              min_x = sx if sx < min_x
              max_x = sx if sx > max_x
              min_y = sy if sy < min_y
              max_y = sy if sy > max_y
              {sx, sy}
            end
          end

          ix0 = min_x.floor.to_i
          iy0 = min_y.floor.to_i
          ix1 = max_x.ceil.to_i + (bold ? 1 : 0)
          iy1 = max_y.ceil.to_i
          gw = (ix1 - ix0).clamp(1, 128)
          gh = (iy1 - iy0).clamp(1, 128)

          bmp = rasterize_contours(px_contours, ix0, iy0, gw, gh, sub_rows, pixel_snap, bold, contrast_gamma)
          eff_adv = bold ? (x_adv + 1) : x_adv
          raster_glyphs << RasterizedGlyph.new(char_code, gw, gh, ix0, iy0, eff_adv, bmp)
        end

        pack_rasterized_glyphs(name, pt, baseline_px, line_height_px, raster_glyphs)
      end

      # Parses AngelCode `.fnt` (text) bitmap font descriptor, optionally copying pixel alpha/luma
      # from a decoded `RGBA8888` page buffer (`page_rgba`, `page_w`, `page_h`).
      def self.import_fnt(
        content : String,
        name : String = "fnt_font",
        page_rgba : Bytes? = nil,
        page_w : Int32 = 0,
        page_h : Int32 = 0,
      ) : BitmapFont
        atlas_w = page_w > 0 ? next_pow2(page_w).clamp(64, 1024) : 256
        atlas_h = page_h > 0 ? next_pow2(page_h).clamp(64, 1024) : 256
        font_sz = 16

        content.each_line do |line|
          s = line.strip
          if s.starts_with?("info ")
            if md = s.match(/size=(-?\d+)/)
              font_sz = md[1].to_i.abs.clamp(6, 72)
            end
          elsif s.starts_with?("common ")
            s.scan(/(\w+)=(-?\d+)/) do |m|
              if m[1] == "scaleW" && page_w <= 0
                atlas_w = next_pow2(m[2].to_i.clamp(64, 1024))
              elsif m[1] == "scaleH" && page_h <= 0
                atlas_h = next_pow2(m[2].to_i.clamp(64, 1024))
              end
            end
          end
        end

        font = BitmapFont.new(name, font_sz, atlas_w, atlas_h)

        if rgba = page_rgba
          copy_w = ::Math.min(page_w, atlas_w)
          copy_h = ::Math.min(page_h, atlas_h)
          copy_h.times do |py|
            copy_w.times do |px|
              si = (py * page_w + px) * 4
              if si + 3 < rgba.size
                r = rgba[si].to_i
                g = rgba[si + 1].to_i
                b = rgba[si + 2].to_i
                a = rgba[si + 3].to_i
                lum = (r * 77 + g * 150 + b * 29) >> 8
                # Support both white+alpha PNG pages and white-on-black opaque bitmap pages
                eff_a = a < 255 ? ((a * ::Math.max(lum, a)) // 255) : lum
                font.atlas_pixels[py * atlas_w + px] = eff_a.clamp(0, 255).to_u8
              end
            end
          end
        end

        fw = atlas_w.to_f32
        fh = atlas_h.to_f32
        content.each_line do |line|
          line = line.strip
          if line.starts_with?("common ")
            line.scan(/(\w+)=(-?\d+)/) do |m|
              key = m[1]
              val = m[2].to_i
              if key == "lineHeight"
                font.line_height = val
              elsif key == "base"
                font.base = val
              end
            end
          elsif line.starts_with?("char id=")
            params = {} of String => Int32
            line.scan(/(\w+)=(-?\d+)/) do |m|
              params[m[1]] = m[2].to_i
            end

            if id = params["id"]?
              x = params["x"]? || 0
              y = params["y"]? || 0
              w = params["width"]? || 8
              h = params["height"]? || 16
              font.glyphs[id] = GlyphMetric.new(
                char_code: id,
                u0: x.to_f32 / fw,
                v0: y.to_f32 / fh,
                u1: (x + w).to_f32 / fw,
                v1: (y + h).to_f32 / fh,
                width: w,
                height: h,
                x_offset: params["xoffset"]? || 0,
                y_offset: params["yoffset"]? || 0,
                x_advance: params["xadvance"]? || w
              )
            end
          end
        end

        font
      end

      # Serializes `BitmapFont` to Citrine Bitmap Font (`CBF1` for single-page ASCII, `CBF2` for Unicode / multi-page)
      # for PlayStation 2 GS upload.
      def self.export_cbf(font : BitmapFont) : Bytes
        has_unicode = font.glyphs.each_key.any? { |code| code >= 128 }
        is_multipage = font.pages.size > 1

        if !has_unicode && !is_multipage
          io = IO::Memory.new
          io.write("CBF1".to_slice)
          ver_u16 = (0x0200 | font.line_height.clamp(6, 255)).to_u16
          io.write_bytes(ver_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(font.size.to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(font.atlas_width.to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(font.atlas_height.to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(font.glyphs.size.to_u32, IO::ByteFormat::LittleEndian)

          font.glyphs.each_value do |g|
            io.write_bytes(g.char_code.to_u32, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.u0, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.v0, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.u1, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.v1, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.width.to_u16, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.height.to_u16, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.x_offset.to_i16, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.y_offset.to_i16, IO::ByteFormat::LittleEndian)
            io.write_bytes(g.x_advance.to_u16, IO::ByteFormat::LittleEndian)
          end

          io.write(font.atlas_pixels)
          return io.to_slice
        end

        # CBF2: Compact 20-byte integer-UV glyph records + 1..N PSMT8 atlas pages for Unicode & CJK!
        sorted_glyphs = font.glyphs.values.sort_by(&.char_code)
        page_cnt = ::Math.max(1, font.pages.size)
        fw = font.atlas_width.to_f32
        fh = font.atlas_height.to_f32

        io = IO::Memory.new(20 + sorted_glyphs.size * 20 + page_cnt * font.atlas_width * font.atlas_height)
        io.write("CBF2".to_slice)
        ver_u16 = (0x0200 | font.line_height.clamp(6, 255)).to_u16
        io.write_bytes(ver_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(font.size.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(font.atlas_width.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(font.atlas_height.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(sorted_glyphs.size.to_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(page_cnt.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(font.base.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)

        sorted_glyphs.each do |g|
          px_sx = g.sx >= 0 ? g.sx : (g.u0 * fw + 0.5_f32).to_i
          px_sy = g.sy >= 0 ? g.sy : (g.v0 * fh + 0.5_f32).to_i
          io.write_bytes(g.char_code.to_u32, IO::ByteFormat::LittleEndian)
          io.write_bytes(px_sx.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(px_sy.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(g.width.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(g.height.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
          io.write_bytes(g.x_offset.clamp(-32768, 32767).to_i16, IO::ByteFormat::LittleEndian)
          io.write_bytes(g.y_offset.clamp(-32768, 32767).to_i16, IO::ByteFormat::LittleEndian)
          io.write_bytes(g.x_advance.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
          io.write_byte(g.page.clamp(0, page_cnt - 1).to_u8)
          io.write_byte(1_u8)
        end

        font.pages.each do |pg|
          io.write(pg)
        end
        io.to_slice
      end

      # -----------------------------------------------------------------------
      # Internal TrueType SFNT Readers & Scanline Contour Rasterizer
      # -----------------------------------------------------------------------

      private def self.be_u16(b : Bytes, off : Int32) : UInt16
        return 0_u16 if off < 0 || off + 2 > b.size
        ((b[off].to_u16 << 8) | b[off + 1].to_u16)
      end

      private def self.be_i16(b : Bytes, off : Int32) : Int16
        be_u16(b, off).to_i16!
      end

      private def self.be_u32(b : Bytes, off : Int32) : UInt32
        return 0_u32 if off < 0 || off + 4 > b.size
        (b[off].to_u32 << 24) | (b[off + 1].to_u32 << 16) | (b[off + 2].to_u32 << 8) | b[off + 3].to_u32
      end

      private def self.next_pow2(v : Int32) : Int32
        p = 16
        while p < v && p < 1024
          p <<= 1
        end
        p
      end

      private def self.read_hmtx(b : Bytes, hmtx_off : Int32, hmtx_len : Int32, num_hm : Int32, gid : Int32) : Tuple(Int32, Int32)
        if gid < num_hm
          pos = hmtx_off + gid * 4
          return {0, 0} if pos + 4 > hmtx_off + hmtx_len
          {be_u16(b, pos).to_i, be_i16(b, pos + 2).to_i}
        else
          last_adv_pos = hmtx_off + (num_hm - 1) * 4
          adv = last_adv_pos + 2 <= hmtx_off + hmtx_len ? be_u16(b, last_adv_pos).to_i : 0
          lsb_pos = hmtx_off + num_hm * 4 + (gid - num_hm) * 2
          lsb = lsb_pos + 2 <= hmtx_off + hmtx_len ? be_i16(b, lsb_pos).to_i : 0
          {adv, lsb}
        end
      end

      private def self.lookup_cmap_glyph(b : Bytes, cmap_off : Int32, cmap_len : Int32, code : Int32) : Int32
        return 0 if cmap_len < 4
        num_sub = be_u16(b, cmap_off + 2).to_i
        best_sub_off = -1
        best_rank = -1

        num_sub.times do |si|
          rec = cmap_off + 4 + si * 8
          break if rec + 8 > cmap_off + cmap_len
          plat = be_u16(b, rec).to_i
          enc = be_u16(b, rec + 2).to_i
          rel = be_u32(b, rec + 4).to_i
          sub = cmap_off + rel
          next if sub < cmap_off || sub + 6 > cmap_off + cmap_len
          fmt = be_u16(b, sub).to_i
          next unless fmt == 12 || fmt == 4 || fmt == 6 || fmt == 0

          rank = case {plat, enc, fmt}
                 when {3, 10, 12} then 100
                 when {0, _, 12}  then 95
                 when {3, 1, 4}   then 90
                 when {0, _, 4}   then 85
                 when {3, 0, 4}   then 80 # Windows Symbol cmap (maps 0xF000 + code)
                 else                  fmt == 4 ? 70 : (fmt == 12 ? 75 : (fmt == 6 ? 40 : 20))
                 end
          if rank > best_rank
            best_rank = rank
            best_sub_off = sub
          end
        end

        return 0 if best_sub_off < 0
        gid = lookup_cmap_subtable(b, best_sub_off, cmap_off + cmap_len, code)
        if gid == 0 && code < 256
          # Symbol font fallback (0xF020..0xF07E)
          gid = lookup_cmap_subtable(b, best_sub_off, cmap_off + cmap_len, 0xF000 + code)
        end
        gid
      end

      private def self.lookup_cmap_subtable(b : Bytes, sub : Int32, cmap_end : Int32, code : Int32) : Int32
        fmt = be_u16(b, sub).to_i
        case fmt
        when 0
          return 0 if code < 0 || code >= 256 || sub + 6 + code >= cmap_end
          b[sub + 6 + code].to_i
        when 6
          return 0 if sub + 10 > cmap_end
          first_c = be_u16(b, sub + 6).to_i
          cnt = be_u16(b, sub + 8).to_i
          idx = code - first_c
          return 0 if idx < 0 || idx >= cnt || sub + 10 + idx * 2 + 2 > cmap_end
          be_u16(b, sub + 10 + idx * 2).to_i
        when 4
          return 0 if code < 0 || code > 0xFFFF || sub + 14 > cmap_end
          seg_count = be_u16(b, sub + 6).to_i // 2
          end_codes = sub + 14
          start_codes = end_codes + seg_count * 2 + 2
          id_deltas = start_codes + seg_count * 2
          id_range_offs = id_deltas + seg_count * 2
          return 0 if id_range_offs + seg_count * 2 > cmap_end

          lo = 0
          hi = seg_count - 1
          while lo <= hi
            mid = (lo + hi) >> 1
            ec = be_u16(b, end_codes + mid * 2).to_i
            if code > ec
              lo = mid + 1
            else
              sc = be_u16(b, start_codes + mid * 2).to_i
              if code < sc
                hi = mid - 1
              else
                delta = be_i16(b, id_deltas + mid * 2).to_i
                roff_pos = id_range_offs + mid * 2
                roff = be_u16(b, roff_pos).to_i
                if roff == 0
                  return (code + delta) & 0xFFFF
                else
                  g_addr = roff_pos + roff + (code - sc) * 2
                  return 0 if g_addr + 2 > cmap_end
                  g = be_u16(b, g_addr).to_i
                  return 0 if g == 0
                  return (g + delta) & 0xFFFF
                end
              end
            end
          end
          0
        when 12
          return 0 if sub + 16 > cmap_end
          num_groups = be_u32(b, sub + 12).to_i
          grp_base = sub + 16
          lo = 0
          hi = num_groups - 1
          while lo <= hi
            mid = (lo + hi) >> 1
            gpos = grp_base + mid * 12
            break if gpos + 12 > cmap_end
            sc = be_u32(b, gpos).to_i64
            ec = be_u32(b, gpos + 4).to_i64
            if code.to_i64 < sc
              hi = mid - 1
            elsif code.to_i64 > ec
              lo = mid + 1
            else
              sg = be_u32(b, gpos + 8).to_i64
              return (sg + (code.to_i64 - sc)).to_i
            end
          end
          0
        else
          0
        end
      end

      private def self.glyph_loca_span(
        b : Bytes,
        loca_off : Int32,
        loca_len : Int32,
        loca_fmt : Int32,
        glyf_len : Int32,
        num_glyphs : Int32,
        gid : Int32,
      ) : Tuple(Int32, Int32)
        return {0, 0} if gid < 0 || gid >= num_glyphs
        if loca_fmt == 0
          p = loca_off + gid * 2
          return {0, 0} if p + 4 > loca_off + loca_len
          o0 = be_u16(b, p).to_i * 2
          o1 = be_u16(b, p + 2).to_i * 2
          return {0, 0} if o1 <= o0 || o1 > glyf_len
          {o0, o1}
        else
          p = loca_off + gid * 4
          return {0, 0} if p + 8 > loca_off + loca_len
          o0 = be_u32(b, p).to_i
          o1 = be_u32(b, p + 4).to_i
          return {0, 0} if o1 <= o0 || o1 > glyf_len
          {o0, o1}
        end
      end

      private def self.extract_glyph_contours(
        b : Bytes,
        loca_off : Int32,
        loca_len : Int32,
        loca_fmt : Int32,
        glyf_off : Int32,
        glyf_len : Int32,
        num_glyphs : Int32,
        gid : Int32,
        depth : Int32,
      ) : Array(Array(Tuple(Float64, Float64)))
        contours_out = [] of Array(Tuple(Float64, Float64))
        return contours_out if depth > 6
        o0, o1 = glyph_loca_span(b, loca_off, loca_len, loca_fmt, glyf_len, num_glyphs, gid)
        return contours_out if o1 - o0 < 10

        gpos = glyf_off + o0
        gend = glyf_off + o1
        num_contours = be_i16(b, gpos).to_i

        if num_contours > 0
          end_pts_pos = gpos + 10
          return contours_out if end_pts_pos + num_contours * 2 + 2 > gend
          end_pts = Array(Int32).new(num_contours) { |ci| be_u16(b, end_pts_pos + ci * 2).to_i }
          num_pts = end_pts.last + 1
          return contours_out if num_pts <= 0 || num_pts > 8192

          insn_len_pos = end_pts_pos + num_contours * 2
          insn_len = be_u16(b, insn_len_pos).to_i
          cur = insn_len_pos + 2 + insn_len
          return contours_out if cur >= gend

          flags = Array(UInt8).new(num_pts, 0_u8)
          fi = 0
          while fi < num_pts && cur < gend
            fl = b[cur]
            cur += 1
            flags[fi] = fl
            fi += 1
            if (fl & 0x08_u8) != 0_u8 && cur < gend
              rep = b[cur].to_i
              cur += 1
              rep.times do
                break if fi >= num_pts
                flags[fi] = fl
                fi += 1
              end
            end
          end

          xs = Array(Float64).new(num_pts, 0.0)
          x_acc = 0
          num_pts.times do |pi|
            fl = flags[pi]
            if (fl & 0x02_u8) != 0_u8
              break if cur >= gend
              dx = b[cur].to_i
              cur += 1
              x_acc += ((fl & 0x10_u8) != 0_u8) ? dx : -dx
            elsif (fl & 0x10_u8) == 0_u8
              break if cur + 2 > gend
              x_acc += be_i16(b, cur).to_i
              cur += 2
            end
            xs[pi] = x_acc.to_f64
          end

          ys = Array(Float64).new(num_pts, 0.0)
          y_acc = 0
          num_pts.times do |pi|
            fl = flags[pi]
            if (fl & 0x04_u8) != 0_u8
              break if cur >= gend
              dy = b[cur].to_i
              cur += 1
              y_acc += ((fl & 0x20_u8) != 0_u8) ? dy : -dy
            elsif (fl & 0x20_u8) == 0_u8
              break if cur + 2 > gend
              y_acc += be_i16(b, cur).to_i
              cur += 2
            end
            ys[pi] = y_acc.to_f64
          end

          c_start = 0
          end_pts.each do |c_end|
            if c_end >= c_start && c_end < num_pts
              poly = flatten_truetype_contour(xs, ys, flags, c_start, c_end)
              contours_out << poly if poly.size >= 3
            end
            c_start = c_end + 1
          end
        elsif num_contours < 0
          # Compound glyph
          cur = gpos + 10
          more = true
          while more && cur + 4 <= gend
            cflags = be_u16(b, cur).to_i
            sub_gid = be_u16(b, cur + 2).to_i
            cur += 4

            dx = 0.0
            dy = 0.0
            if (cflags & 0x0001) != 0
              break if cur + 4 > gend
              if (cflags & 0x0002) != 0
                dx = be_i16(b, cur).to_f64
                dy = be_i16(b, cur + 2).to_f64
              end
              cur += 4
            else
              break if cur + 2 > gend
              if (cflags & 0x0002) != 0
                ax = b[cur].to_i
                ay = b[cur + 1].to_i
                ax -= 256 if ax >= 128
                ay -= 256 if ay >= 128
                dx = ax.to_f64
                dy = ay.to_f64
              end
              cur += 2
            end

            m00 = 1.0
            m01 = 0.0
            m10 = 0.0
            m11 = 1.0
            if (cflags & 0x0008) != 0
              break if cur + 2 > gend
              m00 = be_i16(b, cur).to_f64 / 16384.0
              m11 = m00
              cur += 2
            elsif (cflags & 0x0040) != 0
              break if cur + 4 > gend
              m00 = be_i16(b, cur).to_f64 / 16384.0
              m11 = be_i16(b, cur + 2).to_f64 / 16384.0
              cur += 4
            elsif (cflags & 0x0080) != 0
              break if cur + 8 > gend
              m00 = be_i16(b, cur).to_f64 / 16384.0
              m01 = be_i16(b, cur + 2).to_f64 / 16384.0
              m10 = be_i16(b, cur + 4).to_f64 / 16384.0
              m11 = be_i16(b, cur + 6).to_f64 / 16384.0
              cur += 8
            end

            sub_ctrs = extract_glyph_contours(b, loca_off, loca_len, loca_fmt, glyf_off, glyf_len, num_glyphs, sub_gid, depth + 1)
            sub_ctrs.each do |ctr|
              contours_out << ctr.map do |(px, py)|
                {m00 * px + m10 * py + dx, m01 * px + m11 * py + dy}
              end
            end

            more = (cflags & 0x0020) != 0
          end
        end

        contours_out
      end

      private def self.flatten_truetype_contour(
        xs : Array(Float64),
        ys : Array(Float64),
        flags : Array(UInt8),
        c_start : Int32,
        c_end : Int32,
      ) : Array(Tuple(Float64, Float64))
        m = c_end - c_start + 1
        return [] of Tuple(Float64, Float64) if m < 2

        # Expand implied on-curve midpoints between consecutive off-curve control points
        pts = Array(Tuple(Float64, Float64, Bool)).new(m * 2)
        m.times do |i|
          idx = c_start + i
          on_c = (flags[idx] & 0x01_u8) != 0_u8
          pts << {xs[idx], ys[idx], on_c}
          nxt = c_start + ((i + 1) % m)
          nxt_on = (flags[nxt] & 0x01_u8) != 0_u8
          if !on_c && !nxt_on
            pts << {(xs[idx] + xs[nxt]) * 0.5, (ys[idx] + ys[nxt]) * 0.5, true}
          end
        end

        # Rotate list so pts[0] is guaranteed on-curve
        first_on = pts.index { |p| p[2] }
        return [] of Tuple(Float64, Float64) unless first_on
        if first_on > 0
          pts = pts[first_on..-1] + pts[0...first_on]
        end

        poly = Array(Tuple(Float64, Float64)).new(pts.size * 3)
        n = pts.size
        curr_x, curr_y, _ = pts[0]
        poly << {curr_x, curr_y}
        i = 1
        steps = 6
        while i < n
          px, py, on_c = pts[i]
          if on_c
            poly << {px, py}
            curr_x = px
            curr_y = py
            i += 1
          else
            # Quadratic Bezier: curr -> (px, py) -> next (guaranteed on-curve after midpoint expansion!)
            nx, ny, _ = pts[(i + 1) % n]
            (1..steps).each do |s|
              t = s.to_f64 / steps.to_f64
              mt = 1.0 - t
              bx = mt * mt * curr_x + 2.0 * mt * t * px + t * t * nx
              by = mt * mt * curr_y + 2.0 * mt * t * py + t * t * ny
              if s < steps || (i + 1) < n
                poly << {bx, by}
              end
            end
            curr_x = nx
            curr_y = ny
            i += 2
          end
        end

        poly
      end

      private def self.rasterize_contours(
        contours : Array(Array(Tuple(Float64, Float64))),
        ix0 : Int32,
        iy0 : Int32,
        gw : Int32,
        gh : Int32,
        sub_rows : Int32,
        pixel_snap : Bool,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
      ) : Bytes
        bmp = Bytes.new(gw * gh, 0_u8)
        accum = Array(Float64).new(gw, 0.0)
        hits = Array(Tuple(Float64, Int32)).new(32)
        inv_rows = 1.0 / sub_rows.to_f64
        eff_gamma = contrast_gamma.clamp(0.35, 1.5)

        gh.times do |row|
          accum.fill(0.0)
          py_base = (iy0 + row).to_f64

          sub_rows.times do |sr|
            y_samp = py_base + (sr.to_f64 + 0.5) * inv_rows
            hits.clear

            contours.each do |ctr|
              cn = ctr.size
              next if cn < 2
              cn.times do |ei|
                x0, y0 = ctr[ei]
                x1, y1 = ctr[(ei + 1) % cn]
                if y0 <= y_samp && y_samp < y1
                  t = (y_samp - y0) / (y1 - y0)
                  hits << {x0 + t * (x1 - x0), 1}
                elsif y1 <= y_samp && y_samp < y0
                  t = (y_samp - y0) / (y1 - y0)
                  hits << {x0 + t * (x1 - x0), -1}
                end
              end
            end

            next if hits.size < 2
            hits.sort_by!(&.[0])

            winding = 0
            span_start = 0.0
            hits.each do |(hx, dir)|
              prev_w = winding
              winding += dir
              if prev_w == 0 && winding != 0
                span_start = hx
              elsif prev_w != 0 && winding == 0
                s0 = span_start - ix0.to_f64
                s1 = hx - ix0.to_f64
                if s1 > s0
                  c0 = s0.floor.to_i.clamp(0, gw - 1)
                  c1 = (s1.ceil.to_i - 1).clamp(0, gw - 1)
                  (c0..c1).each do |col|
                    left = ::Math.max(s0, col.to_f64)
                    right = ::Math.min(s1, (col + 1).to_f64)
                    if right > left
                      accum[col] += (right - left)
                    end
                  end
                end
              end
            end
          end

          gw.times do |col|
            cov = (accum[col] * inv_rows).clamp(0.0, 1.0)
            alpha = if pixel_snap
                      cov >= 0.42 ? 255_u8 : 0_u8
                    elsif cov > 0.0
                      ((cov ** eff_gamma) * 255.0 + 0.5).to_i.clamp(0, 255).to_u8
                    else
                      0_u8
                    end
            bmp[row * gw + col] = alpha
          end
        end

        if bold && !pixel_snap
          src = bmp.dup
          gh.times do |row|
            r_off = row * gw
            gw.times do |col|
              c0 = src[r_off + col].to_i
              cl = col > 0 ? ((src[r_off + col - 1].to_i * 224) // 255) : 0
              cu = row > 0 ? ((src[(row - 1) * gw + col].to_i * 148) // 255) : 0
              m = c0 > cl ? c0 : cl
              m = cu if cu > m
              norm = m.to_f64 / 255.0
              bmp[r_off + col] = norm > 0.0 ? ((norm ** 0.80) * 255.0 + 0.5).to_i.clamp(0, 255).to_u8 : 0_u8
            end
          end
        end

        bmp
      end

      private def self.pack_multipage_glyphs(
        name : String,
        pt : Int32,
        baseline_px : Int32,
        line_height_px : Int32,
        glyphs : Array(RasterizedGlyph),
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 8,
      ) : BitmapFont
        pad = 1
        cap_dim = next_pow2(max_page_dim).clamp(128, 1024)
        atlas_w = 256
        atlas_h = 256

        # First see if all glyphs fit onto a single page <= cap_dim x cap_dim
        loop do
          cx = 1
          cy = 1
          row_h = 0
          fits = true
          glyphs.each do |rg|
            next if rg.width <= 0 || rg.height <= 0
            if cx + rg.width + pad > atlas_w
              cx = 1
              cy += row_h + pad
              row_h = 0
            end
            if cy + rg.height + pad > atlas_h || rg.width + 2 > atlas_w
              fits = false
              break
            end
            row_h = rg.height if rg.height > row_h
            cx += rg.width + pad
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

        # Dry-run multi-page count at (atlas_w x atlas_h)
        req_pages = 1
        cx = 1
        cy = 1
        row_h = 0
        glyphs.each do |rg|
          next if rg.width <= 0 || rg.height <= 0
          if cx + rg.width + pad > atlas_w
            cx = 1
            cy += row_h + pad
            row_h = 0
          end
          if cy + rg.height + pad > atlas_h
            break if req_pages >= max_pages
            req_pages += 1
            cx = 1
            cy = 1
            row_h = 0
          end
          row_h = rg.height if rg.height > row_h
          cx += rg.width + pad
        end

        font = BitmapFont.new(name, pt, atlas_w, atlas_h, page_count: req_pages)
        font.base = baseline_px
        font.line_height = line_height_px
        fw = atlas_w.to_f32
        fh = atlas_h.to_f32

        cur_page = 0
        cx = 1
        cy = 1
        row_h = 0

        glyphs.each do |rg|
          if rg.width <= 0 || rg.height <= 0
            font.glyphs[rg.char_code] = GlyphMetric.new(
              char_code: rg.char_code,
              u0: 0.0_f32, v0: 0.0_f32, u1: 0.0_f32, v1: 0.0_f32,
              width: 0, height: 0,
              x_offset: rg.x_offset, y_offset: rg.y_offset,
              x_advance: rg.x_advance,
              page: 0, sx: 0, sy: 0
            )
            next
          end

          if cx + rg.width + pad > atlas_w
            cx = 1
            cy += row_h + pad
            row_h = 0
          end

          if cy + rg.height + pad > atlas_h
            next if cur_page + 1 >= req_pages
            cur_page += 1
            cx = 1
            cy = 1
            row_h = 0
          end

          pg_buf = font.pages[cur_page]
          rg.height.times do |py|
            rg.width.times do |px|
              pg_buf[(cy + py) * atlas_w + (cx + px)] = rg.bitmap[py * rg.width + px]
            end
          end

          font.glyphs[rg.char_code] = GlyphMetric.new(
            char_code: rg.char_code,
            u0: cx.to_f32 / fw,
            v0: cy.to_f32 / fh,
            u1: (cx + rg.width).to_f32 / fw,
            v1: (cy + rg.height).to_f32 / fh,
            width: rg.width,
            height: rg.height,
            x_offset: rg.x_offset,
            y_offset: rg.y_offset,
            x_advance: rg.x_advance,
            page: cur_page,
            sx: cx,
            sy: cy
          )
          row_h = rg.height if rg.height > row_h
          cx += rg.width + pad
        end

        font
      end

      private def self.pack_rasterized_glyphs(
        name : String,
        pt : Int32,
        baseline_px : Int32,
        line_height_px : Int32,
        glyphs : Array(RasterizedGlyph),
      ) : BitmapFont
        pad = 2
        atlas_w = 256
        atlas_h = 256

        # Dry-run shelf layout to determine if 256x512 or 512x512 is needed for large point sizes
        loop do
          cx = 1
          cy = 1
          row_h = 0
          fits = true
          glyphs.each do |rg|
            next if rg.width <= 0 || rg.height <= 0
            if cx + rg.width + pad > atlas_w
              cx = 1
              cy += row_h + pad
              row_h = 0
            end
            if cy + rg.height + pad > atlas_h || rg.width + 2 > atlas_w
              fits = false
              break
            end
            row_h = rg.height if rg.height > row_h
            cx += rg.width + pad
          end
          break if fits
          if atlas_w <= atlas_h && atlas_w < 512
            atlas_w <<= 1
          elsif atlas_h < 512
            atlas_h <<= 1
          else
            break
          end
        end

        font = BitmapFont.new(name, pt, atlas_w, atlas_h)
        font.base = baseline_px
        font.line_height = line_height_px
        fw = atlas_w.to_f32
        fh = atlas_h.to_f32

        cx = 1
        cy = 1
        row_h = 0
        glyphs.each do |rg|
          if rg.width <= 0 || rg.height <= 0
            font.glyphs[rg.char_code] = GlyphMetric.new(
              char_code: rg.char_code,
              u0: 0.0_f32, v0: 0.0_f32, u1: 0.0_f32, v1: 0.0_f32,
              width: 0, height: 0,
              x_offset: rg.x_offset, y_offset: rg.y_offset,
              x_advance: rg.x_advance
            )
            next
          end

          if cx + rg.width + pad > atlas_w
            cx = 1
            cy += row_h + pad
            row_h = 0
          end

          if cy + rg.height < atlas_h && cx + rg.width < atlas_w
            rg.height.times do |py|
              rg.width.times do |px|
                font.atlas_pixels[(cy + py) * atlas_w + (cx + px)] = rg.bitmap[py * rg.width + px]
              end
            end
          end

          font.glyphs[rg.char_code] = GlyphMetric.new(
            char_code: rg.char_code,
            u0: cx.to_f32 / fw,
            v0: cy.to_f32 / fh,
            u1: (cx + rg.width).to_f32 / fw,
            v1: (cy + rg.height).to_f32 / fh,
            width: rg.width,
            height: rg.height,
            x_offset: rg.x_offset,
            y_offset: rg.y_offset,
            x_advance: rg.x_advance
          )
          row_h = rg.height if rg.height > row_h
          cx += rg.width + pad
        end

        font
      end

      # Crisp 5x7 ASCII bitmap fallback when an SFNT stub lacks outline `glyf` tables.
      private def self.bake_builtin_5x7(name : String, pt : Int32) : BitmapFont
        scale = ::Math.max(1, (pt + 4) // 8)
        gw = 5 * scale
        gh = 7 * scale
        adv = 6 * scale
        baseline_px = gh
        line_h = 8 * scale
        table = Citrine::GS::GifPacketBuilder::FONT_5X7

        glyphs = Array(RasterizedGlyph).new(95)
        (32..126).each do |code|
          if code == 32
            glyphs << RasterizedGlyph.new(32, 0, 0, 0, 0, adv, Bytes.empty)
            next
          end
          ch = code.chr
          cols = table[ch]? || table[ch.upcase]? || table['?']
          bmp = Bytes.new(gw * gh, 0_u8)
          5.times do |cx|
            col_bits = cols[cx]? || 0
            7.times do |cy|
              if ((col_bits >> cy) & 1) != 0
                scale.times do |sy|
                  scale.times do |sx|
                    bmp[(cy * scale + sy) * gw + (cx * scale + sx)] = 255_u8
                  end
                end
              end
            end
          end
          glyphs << RasterizedGlyph.new(code, gw, gh, 0, 0, adv, bmp)
        end

        pack_rasterized_glyphs(name, pt, baseline_px, line_h, glyphs)
      end
    end
  end
end
