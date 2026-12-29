require "json"
require "./image_importer"
require "./font_formats_ext"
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

      def [](codepoint : Int32) : GlyphMetric
        @glyphs[codepoint]
      end

      def []?(char : Char) : GlyphMetric?
        @glyphs[char.ord]?
      end

      def []?(codepoint : Int32) : GlyphMetric?
        @glyphs[codepoint]?
      end

      def has_key?(char : Char) : Bool
        @glyphs.has_key?(char.ord)
      end

      def has_key?(codepoint : Int32) : Bool
        @glyphs.has_key?(codepoint)
      end
    end

    struct FallbackFontSpec
      property bytes : Bytes
      property point_size : Int32
      property pixel_snap : Bool?
      property y_offset : Int32
      property face_index : Int32

      def initialize(
        @bytes : Bytes,
        @point_size : Int32 = 0,
        @pixel_snap : Bool? = nil,
        @y_offset : Int32 = 0,
        @face_index : Int32 = 0,
      )
      end
    end

    class FontImporter
      SUPPORTED_EXTENSIONS = [".ttf", ".ttc", ".otf", ".otc", ".woff", ".fnt", ".bdf", ".hex", ".json", ".png", ".bmp"]

      def self.bitmap_format?(path : String) : Bool
        ext = File.extname(path).downcase
        ext == ".fnt" || ext == ".bdf" || ext == ".hex" || ext == ".json" || ext == ".png" || ext == ".bmp"
      end

      def self.supported_font_file?(path : String) : Bool
        return false unless File.file?(path)
        ext = File.extname(path).downcase
        case ext
        when ".ttf", ".ttc", ".otf", ".otc", ".woff", ".fnt", ".bdf", ".hex"
          true
        when ".json"
          FontFormatsExt.bitmap_font_json?(path)
        when ".png", ".bmp"
          FontFormatsExt.grid_font_image?(path)
        else
          false
        end
      end

      # Unified multi-format font file importer supporting:
      # - `.ttf`, `.ttc` (TrueType `glyf` outlines & collections)
      # - `.otf`, `.otc` (OpenType `glyf` AND PostScript `CFF ` v1 Type 2 Charstring cubic Bézier outlines)
      # - `.woff` (WOFF 1.0 zlib-compressed SFNT wrapping `glyf` or `CFF `)
      # - `.fnt` (AngelCode BMFont Text, XML, and Binary v3 `"BMF\x03"` + `.png`/`.bmp` pages)
      # - `.bdf` (Adobe / X11 Bitmap Distribution Format) & `.hex` (GNU Unifont)
      # - `.json` (BitFontMaker2 decimal-codepoint & row-bitmask JSON bitmap fonts)
      # - `.png`, `.bmp` (Grid tile-sheet bitmap fonts: GB Studio `16x14` + `#FF00FF` variable width, Monogram `16x8`, CP437 `16x16`)
      def self.import_font_file(
        font_path : String,
        point_size : Int32 = 0,
        name : String? = nil,
        unicode : Bool = true,
        presets : Array(Symbol) = [:ascii, :latin_ext, :punctuation, :symbols],
        corpus : String = "",
        fallback_fonts : Array(Bytes) = [] of Bytes,
        fallback_specs : Array(FallbackFontSpec) = [] of FallbackFontSpec,
        pixel_snap : Bool? = nil,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.75,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 4,
        face_index : Int32 = 0,
        normalize_pixel_metrics : Bool? = nil,
      ) : BitmapFont
        ext = File.extname(font_path).downcase
        stem = name || File.basename(font_path, ext)

        case ext
        when ".fnt"
          return import_fnt_file(font_path, stem)
        when ".bdf"
          allowed = unicode ? Set.new(expand_unicode_codepoints(presets, corpus)) : Set.new((32..126).to_a)
          return FontFormatsExt.import_bdf(File.read(font_path), stem, allowed, max_page_dim, max_pages)
        when ".hex"
          allowed = unicode ? Set.new(expand_unicode_codepoints(presets, corpus)) : Set.new((32..126).to_a)
          return FontFormatsExt.import_unifont_hex(File.read(font_path), stem, allowed, max_page_dim, max_pages)
        when ".json"
          allowed = unicode ? Set.new(expand_unicode_codepoints(presets, corpus)) : nil
          return FontFormatsExt.import_bitmap_json(File.read(font_path), stem, allowed, max_page_dim, max_pages)
        when ".png", ".bmp"
          return FontFormatsExt.import_grid_sheet_image(font_path, stem)
        end

        raw_bytes = File.read(font_path).to_slice
        native_pt = detect_native_pixel_size(raw_bytes, face_index)
        eff_pt = point_size > 0 ? point_size : (native_pt || 20)
        eff_snap = pixel_snap.nil? ? (native_pt != nil && point_size <= 0) : pixel_snap.not_nil!
        eff_norm = normalize_pixel_metrics.nil? ? eff_snap : normalize_pixel_metrics.not_nil!

        if unicode
          import_unicode_ttf(
            raw_bytes,
            point_size: eff_pt,
            name: stem,
            presets: presets,
            corpus: corpus,
            fallback_fonts: fallback_fonts,
            fallback_specs: fallback_specs,
            pixel_snap: eff_snap,
            bold: bold,
            contrast_gamma: contrast_gamma,
            max_page_dim: max_page_dim,
            max_pages: max_pages,
            face_index: face_index,
            normalize_pixel_metrics: eff_norm
          )
        else
          import_ttf(
            raw_bytes,
            point_size: eff_pt,
            name: stem,
            pixel_snap: eff_snap,
            bold: bold,
            contrast_gamma: contrast_gamma,
            normalize_pixel_metrics: eff_norm
          )
        end
      end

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
        glyf_len : Int32,
        cff_table : FontFormatsExt::ParsedCffTable? = nil

      private def self.parse_sfnt_face(raw_bytes : Bytes, face_index : Int32 = 0) : ParsedTtfFace?
        bytes = FontFormatsExt.unwrap_woff_if_needed(raw_bytes)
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
        cff_t = tables["CFF "]?
        return nil unless head_t && hhea_t && maxp_t && hmtx_t && cmap_t

        head_off, head_len = head_t
        hhea_off, hhea_len = hhea_t
        maxp_off, maxp_len = maxp_t
        hmtx_off, hmtx_len = hmtx_t
        cmap_off, cmap_len = cmap_t
        return nil if head_len < 54 || hhea_len < 36 || maxp_len < 6

        loca_off = 0
        loca_len = 0
        glyf_off = 0
        glyf_len = 0
        parsed_cff : FontFormatsExt::ParsedCffTable? = nil

        if loca_t && glyf_t
          loca_off, loca_len = loca_t
          glyf_off, glyf_len = glyf_t
        elsif cff_t
          parsed_cff = FontFormatsExt.parse_cff_table(bytes, cff_t[0], cff_t[1])
          return nil unless parsed_cff && !parsed_cff.not_nil!.charstrings.empty?
        else
          return nil
        end

        units_per_em = be_u16(bytes, head_off + 18).to_i
        units_per_em = 1000 if units_per_em <= 0
        loca_fmt = be_i16(bytes, head_off + 50).to_i
        ascent_fu = be_i16(bytes, hhea_off + 4).to_i
        descent_fu = be_i16(bytes, hhea_off + 6).to_i
        line_gap_fu = be_i16(bytes, hhea_off + 8).to_i
        num_hmetrics = be_u16(bytes, hhea_off + 34).to_i
        num_glyphs = be_u16(bytes, maxp_off + 4).to_i
        if cff = parsed_cff
          num_glyphs = ::Math.max(num_glyphs, cff.charstrings.size)
        end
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
          glyf_len: glyf_len,
          cff_table: parsed_cff
        )
      end

      private def self.extract_face_contours(fc : ParsedTtfFace, gid : Int32) : Array(Array(Tuple(Float64, Float64)))
        if fc.glyf_len > 0
          extract_glyph_contours(fc.bytes, fc.loca_off, fc.loca_len, fc.loca_fmt, fc.glyf_off, fc.glyf_len, fc.num_glyphs, gid, 0)
        elsif cff = fc.cff_table
          FontFormatsExt.extract_cff_contours(cff, gid)
        else
          [] of Array(Tuple(Float64, Float64))
        end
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

      # Returns true if the SFNT / WOFF binary contains PostScript `CFF ` / `CFF2` outlines without a TrueType `glyf` table.
      def self.cff_only?(raw_bytes : Bytes, face_index : Int32 = 0) : Bool
        bytes = FontFormatsExt.unwrap_woff_if_needed(raw_bytes)
        return false if bytes.size < 16
        sfnt_base = 0
        if bytes[0, 4] == "ttcf".to_slice
          num_fonts = be_u32(bytes, 8).to_i
          return false if num_fonts <= 0 || 12 + num_fonts * 4 > bytes.size
          f_idx = face_index.clamp(0, num_fonts - 1)
          sfnt_base = be_u32(bytes, 12 + f_idx * 4).to_i
          return false if sfnt_base < 0 || sfnt_base + 12 > bytes.size
        end
        num_tables = be_u16(bytes, sfnt_base + 4).to_i
        return false if num_tables <= 0 || sfnt_base + 12 + num_tables * 16 > bytes.size

        has_glyf = false
        has_cff = false
        num_tables.times do |ti|
          rec = sfnt_base + 12 + ti * 16
          tag = String.new(bytes[rec, 4])
          has_glyf = true if tag == "glyf"
          has_cff = true if tag == "CFF " || tag == "CFF2"
        end
        has_cff && !has_glyf
      end

      # Returns true ONLY when an SFNT uses OpenType Variable `CFF2` without `glyf` or `CFF ` v1.
      def self.cff2_only?(raw_bytes : Bytes, face_index : Int32 = 0) : Bool
        bytes = FontFormatsExt.unwrap_woff_if_needed(raw_bytes)
        return false if bytes.size < 16
        sfnt_base = 0
        if bytes[0, 4] == "ttcf".to_slice
          num_fonts = be_u32(bytes, 8).to_i
          return false if num_fonts <= 0 || 12 + num_fonts * 4 > bytes.size
          f_idx = face_index.clamp(0, num_fonts - 1)
          sfnt_base = be_u32(bytes, 12 + f_idx * 4).to_i
          return false if sfnt_base < 0 || sfnt_base + 12 > bytes.size
        end
        num_tables = be_u16(bytes, sfnt_base + 4).to_i
        return false if num_tables <= 0 || sfnt_base + 12 + num_tables * 16 > bytes.size

        has_glyf_or_cff1 = false
        has_cff2 = false
        num_tables.times do |ti|
          rec = sfnt_base + 12 + ti * 16
          tag = String.new(bytes[rec, 4])
          has_glyf_or_cff1 = true if tag == "glyf" || tag == "CFF "
          has_cff2 = true if tag == "CFF2"
        end
        has_cff2 && !has_glyf_or_cff1
      end

      # Detects the native `1x` SFNT `point_size` (`unitsPerEm / pixel_quantum_fu`) of a pixel-grid TrueType/OpenType/WOFF font,
      # or returns `nil` for smooth scalable vector outline fonts.
      def self.detect_native_pixel_size(bytes : Bytes, face_index : Int32 = 0) : Int32?
        face = parse_sfnt_face(bytes, face_index)
        return nil unless face
        upm = face.units_per_em
        return nil if upm <= 0

        on_curve_only = 0
        curved = 0
        step_counts = Hash(Int32, Int32).new(0)
        b = face.bytes
        sample_lim = ::Math.min(face.num_glyphs, 180)

        if face.glyf_len <= 0 && (cff = face.cff_table)
          (1...sample_lim).each do |gid|
            ctrs = FontFormatsExt.extract_cff_contours(cff, gid)
            next if ctrs.empty?
            is_rectilinear = true
            ctrs.each do |ctr|
              n = ctr.size
              next if n < 3
              run_dir = 0 # 1 = horiz, 2 = vert
              run_len = 0.0
              first_dir = 0
              first_len = 0.0
              n.times do |pi|
                x0, y0 = ctr[pi]
                x1, y1 = ctr[(pi + 1) % n]
                dx = (x1 - x0).abs
                dy = (y1 - y0).abs
                next if dx < 0.05 && dy < 0.05
                if dx >= 0.5 && dy >= 0.5
                  is_rectilinear = false
                  if run_len > 4.0
                    il = run_len.round.to_i
                    step_counts[il] = step_counts[il] + 1
                  end
                  run_dir = 0
                  run_len = 0.0
                else
                  d = dx >= dy ? 1 : 2
                  seg_l = dx + dy
                  if d == run_dir
                    run_len += seg_l
                  else
                    if run_dir != 0
                      if first_dir == 0
                        first_dir = run_dir
                        first_len = run_len
                      elsif run_len > 4.0
                        il = run_len.round.to_i
                        step_counts[il] = step_counts[il] + 1
                      end
                    end
                    run_dir = d
                    run_len = seg_l
                  end
                end
              end
              if run_dir != 0
                if run_dir == first_dir && first_dir != 0
                  tot_l = (run_len + first_len).round.to_i
                  step_counts[tot_l] = step_counts[tot_l] + 1 if tot_l > 4
                else
                  if first_len > 4.0
                    il0 = first_len.round.to_i
                    step_counts[il0] = step_counts[il0] + 1
                  end
                  if run_len > 4.0
                    il1 = run_len.round.to_i
                    step_counts[il1] = step_counts[il1] + 1
                  end
                end
              end
            end
            if is_rectilinear
              on_curve_only += 1
            else
              curved += 1
            end
          end
        end

        (face.glyf_len > 0 ? (1...sample_lim) : (0...0)).each do |gid|
          o0, o1 = glyph_loca_span(b, face.loca_off, face.loca_len, face.loca_fmt, face.glyf_len, face.num_glyphs, gid)
          next if o1 - o0 < 12
          gpos = face.glyf_off + o0
          gend = face.glyf_off + o1
          nc = be_i16(b, gpos).to_i
          next if nc <= 0 || nc > 64
          ends_pos = gpos + 10
          next if ends_pos + nc * 2 + 2 > gend
          npts = be_u16(b, ends_pos + (nc - 1) * 2).to_i + 1
          next if npts <= 2 || npts > 512
          ins_len = be_u16(b, ends_pos + nc * 2).to_i
          fp = ends_pos + nc * 2 + 2 + ins_len
          next if fp >= gend

          flags = Array(UInt8).new(npts)
          while flags.size < npts && fp < gend
            fl = b[fp]
            fp += 1
            flags << fl
            if (fl & 8_u8) != 0 && fp < gend
              rep = b[fp].to_i
              fp += 1
              rep.times { flags << fl if flags.size < npts }
            end
          end
          next if flags.size < npts

          if flags.any? { |fl| (fl & 1_u8) == 0 }
            curved += 1
          else
            on_curve_only += 1
          end

          xs = Array(Int32).new(npts, 0)
          cur_x = 0
          ok = true
          npts.times do |pi|
            fl = flags[pi]
            if (fl & 2_u8) != 0
              if fp >= gend
                ok = false
                break
              end
              dx = b[fp].to_i
              fp += 1
              cur_x += ((fl & 16_u8) != 0 ? dx : -dx)
            elsif (fl & 16_u8) == 0
              if fp + 2 > gend
                ok = false
                break
              end
              cur_x += be_i16(b, fp).to_i
              fp += 2
            end
            xs[pi] = cur_x
          end
          next unless ok

          ys = Array(Int32).new(npts, 0)
          cur_y = 0
          npts.times do |pi|
            fl = flags[pi]
            if (fl & 4_u8) != 0
              if fp >= gend
                ok = false
                break
              end
              dy = b[fp].to_i
              fp += 1
              cur_y += ((fl & 32_u8) != 0 ? dy : -dy)
            elsif (fl & 32_u8) == 0
              if fp + 2 > gend
                ok = false
                break
              end
              cur_y += be_i16(b, fp).to_i
              fp += 2
            end
            ys[pi] = cur_y
          end
          next unless ok

          start_i = 0
          nc.times do |ci|
            end_i = be_u16(b, ends_pos + ci * 2).to_i
            break if end_i >= npts
            (start_i..end_i).each do |pi|
              nj = pi == end_i ? start_i : pi + 1
              dx = (xs[nj] - xs[pi]).abs
              dy = (ys[nj] - ys[pi]).abs
              if (dx == 0 && dy > 4) || (dy == 0 && dx > 4)
                len = dx + dy
                step_counts[len] = step_counts[len] + 1
              end
            end
            start_i = end_i + 1
          end
        end

        tot = on_curve_only + curved
        return nil if tot == 0 || (on_curve_only.to_f64 / tot.to_f64) < 0.75 || step_counts.empty?

        total_segs = step_counts.values.sum
        min_freq = ::Math.max(4, (total_segs * 0.05).to_i)
        candidates = step_counts.select { |len, cnt| cnt >= min_freq && len >= 8 && len <= (upm // 2) }
        return nil if candidates.empty?

        # Prefer smallest frequent step quantum `q` that divides `units_per_em` cleanly (within +-2 fu jitter)
        sorted_lens = candidates.keys.sort!
        clean_div = sorted_lens.find do |q|
          pt_cand = (upm.to_f64 / q.to_f64).round.to_i
          pt_cand >= 4 && pt_cand <= 40 && (upm - pt_cand * q).abs <= ::Math.max(4, pt_cand * 2)
        end
        q_chosen = clean_div || sorted_lens.first
        pt_est = (upm.to_f64 / q_chosen.to_f64).round.to_i
        (pt_est >= 4 && pt_est <= 40) ? pt_est : nil
      end

      # Builds a sorted set of Unicode codepoints from preset script tags and NFC-normalized corpus text.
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
          when :latin_ext_additional, :vietnamese
            (0x00A0..0x024F).each { |c| set << c }
            (0x1E00..0x1EFF).each { |c| set << c }
          when :cyrillic
            (0x0400..0x052F).each { |c| set << c }
          when :greek
            (0x0370..0x03FF).each { |c| set << c }
          when :currency
            (0x20A0..0x20CF).each { |c| set << c }
            [0x00A2, 0x00A3, 0x00A5, 0x2103, 0x2116, 0x2122].each { |c| set << c }
          when :punctuation, :symbols
            [0x00A9, 0x00AB, 0x00AE, 0x00B0, 0x00B1, 0x00B7, 0x00BB, 0x00D7, 0x00F7].each { |c| set << c }
            (0x2010..0x203E).each { |c| set << c }
            [
              0x2122, 0x2190, 0x2191, 0x2192, 0x2193, 0x2212, 0x2219, 0x22EF,
              0x25A0, 0x25A1, 0x25B2, 0x25B3, 0x25B6, 0x25B7, 0x25BC, 0x25BD, 0x25C0, 0x25C1, 0x25CB, 0x25CF,
              0x2605, 0x2606, 0x2669, 0x266A, 0x266B, 0x266C,
            ].each { |c| set << c }
          when :hiragana
            (0x3041..0x309F).each { |c| set << c }
          when :katakana
            (0x30A0..0x30FF).each { |c| set << c }
            (0x31F0..0x31FF).each { |c| set << c }
          when :cjk_symbols, :cjk_punctuation
            (0x3000..0x303F).each { |c| set << c }
            (0xFF01..0xFF9F).each { |c| set << c }
          when :hangul_jamo
            (0x1100..0x11FF).each { |c| set << c }
            (0x3130..0x318F).each { |c| set << c }
          when :jis_common
            # Frequent Japanese Kanji starter range when no explicit corpus is supplied
            (0x4E00..0x51FF).each { |c| set << c }
          end
        end

        norm_corpus = corpus.empty? ? "" : (corpus.unicode_normalize(:nfc) rescue corpus)
        norm_corpus.each_char do |ch|
          ord = ch.ord
          next if ord < 32 || ord == 0x7F || ord == 0xFEFF
          next if zero_width_codepoint?(ord)
          set << ord
        end

        set.to_a.sort!
      end

      def self.zero_width_codepoint?(c : Int32) : Bool
        (c >= 0x0300 && c <= 0x036F) ||
          (c >= 0x1AB0 && c <= 0x1AFF) ||
          (c >= 0x1DC0 && c <= 0x1DFF) ||
          (c >= 0x200B && c <= 0x200F) ||
          (c >= 0x20D0 && c <= 0x20FF) ||
          (c >= 0xFE00 && c <= 0xFE0F) ||
          (c >= 0xFE20 && c <= 0xFE2F) ||
          c == 0xFEFF
      end

      private def self.typographic_fallback_candidates(code : Int32) : Array(Int32)
        case code
        when 0x301C                                         then [0xFF5E, 0x007E] # Japanese wave dash <-> fullwidth tilde -> '~'
        when 0xFF5E                                         then [0x301C, 0x007E]
        when 0x2014                                         then [0x2015, 0x2013, 0x002D] # em-dash <-> horizontal bar -> en-dash -> '-'
        when 0x2015                                         then [0x2014, 0x2013, 0x002D]
        when 0x2010, 0x2011, 0x2012, 0x2013, 0x2212         then [0x2013, 0x002D]
        when 0x2018, 0x2019, 0x201A, 0x201B, 0x2032, 0x02BC then [0x0027]
        when 0x201C, 0x201D, 0x201E, 0x2033                 then [0x0022]
        when 0x2022                                         then [0x00B7, 0x2219, 0x30FB, 0x002A]
        when 0x00B7                                         then [0x2022, 0x2219, 0x30FB, 0x002E]
        when 0x30FB                                         then [0x2022, 0x00B7]
        when 0x00A0, 0x2000..0x200A, 0x202F, 0x205F         then [32]
        else                                                     [] of Int32
        end
      end

      private record ResolvedFaceEntry,
        face : ParsedTtfFace,
        point_size : Int32,
        pixel_snap : Bool,
        y_offset : Int32

      private def self.lookup_face_glyph(fc : ParsedTtfFace, code : Int32) : Int32
        g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, code)
        if g == 0 && code < 256
          g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, 0xF000 + code)
        end
        if g <= 0 && code >= 97 && code <= 122
          g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, code - 32)
        elsif g <= 0 && code >= 65 && code <= 90
          g = lookup_cmap_subtable(fc.bytes, fc.cmap_sub_off, fc.cmap_end, code + 32)
        end
        (g > 0 && g < fc.num_glyphs) ? g : 0
      end

      private def self.measure_face_cap_height_px(fc : ParsedTtfFace, pt : Int32) : Int32
        gid = lookup_face_glyph(fc, 'H'.ord)
        gid = lookup_face_glyph(fc, 'A'.ord) if gid <= 0
        return (pt * 7) // 10 if gid <= 0
        ctrs = extract_face_contours(fc, gid)
        return (pt * 7) // 10 if ctrs.empty?
        scale = pt.to_f64 / fc.units_per_em.to_f64
        min_y = Float64::MAX
        max_y = -Float64::MAX
        ctrs.each do |c|
          c.each do |(_, fy)|
            py = fy * scale
            min_y = py if py < min_y
            max_y = py if py > max_y
          end
        end
        ::Math.max(1, (max_y.ceil.to_i - min_y.floor.to_i))
      end

      # Rasterizes an arbitrary Unicode + CJK character set across a primary `.ttf`/`.ttc` font
      # and optional per-face `fallback_specs` (or `fallback_fonts`), packing glyphs into `1..max_pages` `PSMT8` pages (`CBF2`).
      def self.import_unicode_ttf(
        bytes : Bytes,
        point_size : Int32 = 16,
        name : String = "unicode_font",
        presets : Array(Symbol) = [:ascii, :latin_ext, :punctuation, :hiragana, :katakana, :cjk_symbols],
        corpus : String = "",
        fallback_fonts : Array(Bytes) = [] of Bytes,
        fallback_specs : Array(FallbackFontSpec) = [] of FallbackFontSpec,
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 8,
        face_index : Int32 = 0,
        normalize_pixel_metrics : Bool = false,
      ) : BitmapFont
        eff_pt = if point_size <= 0
                   (detect_native_pixel_size(bytes, face_index) || 16).clamp(4, 96)
                 else
                   point_size.clamp(4, 96)
                 end

        entries = [] of ResolvedFaceEntry
        if primary = parse_sfnt_face(bytes, face_index)
          entries << ResolvedFaceEntry.new(primary, eff_pt, pixel_snap, 0)
        end

        primary_cap_px = entries.empty? ? ((eff_pt * 7) // 10) : measure_face_cap_height_px(entries[0].face, eff_pt)

        fallback_specs.each do |spec|
          if f = parse_sfnt_face(spec.bytes, spec.face_index)
            fb_snap = spec.pixel_snap.nil? ? pixel_snap : spec.pixel_snap.not_nil!
            fb_pt = if spec.point_size > 0
                      spec.point_size.clamp(4, 96)
                    elsif npt = detect_native_pixel_size(spec.bytes, spec.face_index)
                      npt.clamp(4, 96)
                    else
                      eff_pt
                    end
            entries << ResolvedFaceEntry.new(f, fb_pt, fb_snap, spec.y_offset)
          end
        end

        fallback_fonts.each do |fb_bytes|
          if f = parse_sfnt_face(fb_bytes, 0)
            fb_pt = if normalize_pixel_metrics
                      if npt = detect_native_pixel_size(fb_bytes, 0)
                        npt.clamp(4, 96)
                      else
                        fb_cap_at_pt = measure_face_cap_height_px(f, eff_pt)
                        fb_cap_at_pt > 0 ? ((eff_pt.to_f64 * primary_cap_px.to_f64 / fb_cap_at_pt.to_f64).round.to_i.clamp(6, 96)) : eff_pt
                      end
                    else
                      eff_pt
                    end
            entries << ResolvedFaceEntry.new(f, fb_pt, pixel_snap, 0)
          end
        end

        return bake_builtin_5x7(name, eff_pt) if entries.empty?

        lead_entry = entries[0]
        lead = lead_entry.face
        lead_scale = lead_entry.point_size.to_f64 / lead.units_per_em.to_f64
        baseline_px = (lead.ascent_fu.to_f64 * lead_scale).ceil.to_i
        raw_line_h = ((lead.ascent_fu - lead.descent_fu + lead.line_gap_fu).to_f64 * lead_scale).ceil.to_i
        line_height_px = ::Math.max(lead_entry.point_size, raw_line_h)

        codepoints = expand_unicode_codepoints(presets, corpus)
        raster_glyphs = Array(RasterizedGlyph).new(codepoints.size)

        codepoints.each do |char_code|
          if char_code == 32
            adv_fu, _ = read_hmtx(lead.bytes, lead.hmtx_off, lead.hmtx_len, lead.num_hmetrics, 0)
            gid_sp = lookup_cmap_subtable(lead.bytes, lead.cmap_sub_off, lead.cmap_end, 32)
            if gid_sp > 0 && gid_sp < lead.num_glyphs
              adv_fu, _ = read_hmtx(lead.bytes, lead.hmtx_off, lead.hmtx_len, lead.num_hmetrics, gid_sp)
            end
            x_adv = (adv_fu.to_f64 * lead_scale).round.to_i
            x_adv = ::Math.max(2, primary_cap_px // 2) if x_adv <= 0
            raster_glyphs << RasterizedGlyph.new(32, 0, 0, 0, 0, x_adv, Bytes.empty)
            next
          elsif char_code == 0x3000 # Ideographic fullwidth space
            fw_adv = entries.size > 1 ? entries[1].point_size : lead_entry.point_size
            raster_glyphs << RasterizedGlyph.new(0x3000, 0, 0, 0, 0, fw_adv, Bytes.empty)
            next
          end

          chosen_entry : ResolvedFaceEntry? = nil
          chosen_gid = 0
          entries.each do |ent|
            g = lookup_face_glyph(ent.face, char_code)
            if g > 0
              chosen_entry = ent
              chosen_gid = g
              break
            end
          end

          # Try Unicode typographic / Shift-JIS wave-dash equivalents if all faces lacked `char_code`
          if chosen_entry.nil?
            typographic_fallback_candidates(char_code).each do |alt_code|
              if alt_code == 32
                sp_adv = raster_glyphs.find { |rg| rg.char_code == 32 }.try(&.x_advance) || ::Math.max(2, primary_cap_px // 2)
                raster_glyphs << RasterizedGlyph.new(char_code, 0, 0, 0, 0, sp_adv, Bytes.empty)
                chosen_gid = -1
                break
              end
              entries.each do |ent|
                g = lookup_face_glyph(ent.face, alt_code)
                if g > 0
                  chosen_entry = ent
                  chosen_gid = g
                  break
                end
              end
              break if chosen_entry
            end
            next if chosen_gid == -1
          end

          unless chosen_entry
            if char_code == 0xFFFD
              bw = ::Math.max(4, primary_cap_px - 1)
              bh = ::Math.max(5, primary_cap_px)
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

          ent = chosen_entry.not_nil!
          fc = ent.face
          px_scale = ent.point_size.to_f64 / fc.units_per_em.to_f64
          sub_rows = ent.pixel_snap ? 1 : 16
          face_base = (baseline_px + ent.y_offset).to_f64

          adv_fu, _ = read_hmtx(fc.bytes, fc.hmtx_off, fc.hmtx_len, fc.num_hmetrics, chosen_gid)
          x_adv = (adv_fu.to_f64 * px_scale).round.to_i
          x_adv = (char_code >= 0x3000 ? ent.point_size : ::Math.max(1, ent.point_size // 2)) if x_adv <= 0

          contours = extract_face_contours(fc, chosen_gid)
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
              sy = face_base - fy * px_scale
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

          bmp = rasterize_contours(px_contours, ix0, iy0, gw, gh, sub_rows, ent.pixel_snap, bold, contrast_gamma)
          eff_adv = bold ? (x_adv + 1) : x_adv
          raster_glyphs << RasterizedGlyph.new(char_code, gw, gh, ix0, iy0, eff_adv, bmp)
        end

        nominal_sz = eff_pt
        if normalize_pixel_metrics || point_size <= 0
          raster_glyphs, nominal_sz, baseline_px, line_height_px = normalize_rasterized_metrics(raster_glyphs, nominal_sz, baseline_px, line_height_px)
        end

        pack_multipage_glyphs(name, nominal_sz, baseline_px, line_height_px, raster_glyphs, max_page_dim: max_page_dim, max_pages: max_pages)
      end

      private def self.normalize_rasterized_metrics(
        glyphs : Array(RasterizedGlyph),
        nominal_pt : Int32,
        baseline_px : Int32,
        line_height_px : Int32,
      ) : Tuple(Array(RasterizedGlyph), Int32, Int32, Int32)
        min_top = Int32::MAX
        max_bot = 0
        glyphs.each do |rg|
          next if rg.width <= 0 || rg.height <= 0 || rg.char_code == 0xFFFD
          min_top = rg.y_offset if rg.y_offset < min_top
          bot = rg.y_offset + rg.height
          max_bot = bot if bot > max_bot
        end
        return {glyphs, nominal_pt, baseline_px, line_height_px} if min_top == Int32::MAX || max_bot <= min_top

        top_trim = min_top > 0 ? min_top : 0
        shifted = if top_trim > 0
                    glyphs.map do |rg|
                      if rg.width > 0 && rg.height > 0
                        RasterizedGlyph.new(rg.char_code, rg.width, rg.height, rg.x_offset, rg.y_offset - top_trim, rg.x_advance, rg.bitmap)
                      else
                        rg
                      end
                    end
                  else
                    glyphs
                  end

        vis_h = ::Math.max(4, max_bot - top_trim)
        new_base = ::Math.max(1, baseline_px - top_trim)
        new_lh = vis_h + ::Math.max(1, (vis_h + 3) // 5)
        {shifted, vis_h, new_base, new_lh}
      end

      # Parses TrueType/OpenType/WOFF (`.ttf` / `.otf` `glyf` or `CFF ` / `.woff`) outlines in pure Crystal
      # (with built-in 5x7 bitmap fallback for outline-less SFNT stubs) and bakes an 8-bit `PSMT8` GS glyph atlas (`CBF1`).
      def self.import_ttf(
        bytes : Bytes,
        point_size : Int32 = 16,
        name : String = "font",
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
        normalize_pixel_metrics : Bool = false,
      ) : BitmapFont
        pt = point_size <= 0 ? (detect_native_pixel_size(bytes, 0) || 16).clamp(4, 96) : point_size.clamp(4, 96)
        face = parse_sfnt_face(bytes, 0)
        return bake_builtin_5x7(name, pt) unless face

        px_scale = pt.to_f64 / face.units_per_em.to_f64
        baseline_px = (face.ascent_fu.to_f64 * px_scale).ceil.to_i
        raw_line_h = ((face.ascent_fu - face.descent_fu + face.line_gap_fu).to_f64 * px_scale).ceil.to_i
        line_height_px = ::Math.max(pt, raw_line_h)

        raster_glyphs = Array(RasterizedGlyph).new(95)
        sub_rows = pixel_snap ? 1 : 16

        (32..126).each do |char_code|
          gid = lookup_face_glyph(face, char_code)
          adv_fu, _lsb_fu = read_hmtx(face.bytes, face.hmtx_off, face.hmtx_len, face.num_hmetrics, gid)
          x_adv = (adv_fu.to_f64 * px_scale).round.to_i
          x_adv = ::Math.max(1, pt // 3) if x_adv <= 0

          if char_code == 32
            raster_glyphs << RasterizedGlyph.new(32, 0, 0, 0, 0, x_adv, Bytes.empty)
            next
          end

          contours = extract_face_contours(face, gid)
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

        nominal_sz = pt
        if normalize_pixel_metrics || point_size <= 0
          raster_glyphs, nominal_sz, baseline_px, line_height_px = normalize_rasterized_metrics(raster_glyphs, nominal_sz, baseline_px, line_height_px)
        end

        pack_rasterized_glyphs(name, nominal_sz, baseline_px, line_height_px, raster_glyphs)
      end

      # Loads an AngelCode `.fnt` (text, XML, or Binary v3 `"BMF\x03"`) bitmap font file from disk along with its `1..N`
      # companion `.png` / `.bmp` page images into a `BitmapFont` (`CBF1` or multi-page `CBF2`).
      def self.import_fnt_file(fnt_path : String, name : String? = nil) : BitmapFont
        stem = name || File.basename(fnt_path, File.extname(fnt_path))
        base_dir = File.dirname(File.expand_path(fnt_path))
        raw_bytes = File.read(fnt_path).to_slice
        if FontFormatsExt.bmfont_binary?(raw_bytes)
          return FontFormatsExt.import_fnt_binary(raw_bytes, base_dir, stem)
        end
        content = String.new(raw_bytes)

        page_files = Hash(Int32, String).new
        content.scan(/page\s+id=(\d+)\s+file="([^"]+)"/) do |m|
          page_files[m[1].to_i] = m[2]
        end
        content.scan(/<page\s+[^>]*id="(\d+)"[^>]*file="([^"]+)"/) do |m|
          page_files[m[1].to_i] = m[2]
        end

        if page_files.empty?
          ["#{stem}_0.png", "#{stem}.png", "#{stem}_0.bmp", "#{stem}.bmp"].each do |cand|
            if File.file?(File.join(base_dir, cand))
              page_files[0] = cand
              break
            end
          end
        end

        decoded_pages = Hash(Int32, TextureAsset).new
        max_pw = 0
        max_ph = 0
        page_files.each do |pid, rel_f|
          img_abs = File.expand_path(rel_f.gsub('\\', '/'), base_dir)
          img_abs = File.join(base_dir, File.basename(rel_f)) unless File.file?(img_abs)
          unless File.file?(img_abs)
            ["#{stem}.png", "#{stem}_#{pid}.png", "#{stem}.bmp", "#{stem}_#{pid}.bmp"].each do |alt|
              cand = File.join(base_dir, alt)
              if File.file?(cand)
                img_abs = cand
                break
              end
            end
          end
          next unless File.file?(img_abs)
          raw = File.read(img_abs).to_slice
          tex = if raw.size >= 8 && raw[0, 8] == Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
                  ImageImporter.import_png(raw) rescue nil
                elsif raw.size >= 2 && raw[0] == 0x42_u8 && raw[1] == 0x4D_u8
                  ImageImporter.import_bmp(raw) rescue nil
                else
                  nil
                end
          if tex
            decoded_pages[pid] = tex
            max_pw = tex.width if tex.width > max_pw
            max_ph = tex.height if tex.height > max_ph
          end
        end

        if decoded_pages.size <= 1 && !content.lstrip.starts_with?("<")
          p0 = decoded_pages[0]?
          return FontFormatsExt.finalize_bitmap_font_defaults!(
            import_fnt(content, stem, p0.try(&.pixels), p0 ? p0.width : 0, p0 ? p0.height : 0)
          )
        end

        atlas_w = max_pw > 0 ? next_pow2(max_pw).clamp(64, 1024) : 256
        atlas_h = max_ph > 0 ? next_pow2(max_ph).clamp(64, 1024) : 256
        font_sz = content.match(/size=["']?(-?\d+)/).try { |m| m[1].to_i.abs.clamp(4, 96) } || 16
        page_cnt = ::Math.max(1, (decoded_pages.keys.max? || 0) + 1)

        font = BitmapFont.new(stem, font_sz, atlas_w, atlas_h, page_count: page_cnt)
        if lh = content.match(/lineHeight=["']?(\d+)/).try { |m| m[1].to_i }
          font.line_height = lh
        end
        if bs = content.match(/base=["']?(\d+)/).try { |m| m[1].to_i }
          font.base = bs
        end

        decoded_pages.each do |pid, tex|
          next if pid < 0 || pid >= font.pages.size
          FontFormatsExt.extract_bitmap_sheet_coverage(tex.pixels, tex.width, tex.height, font.pages[pid], atlas_w)
        end

        fw = atlas_w.to_f32
        fh = atlas_h.to_f32
        add_fnt_char = ->(params : Hash(String, Int32)) {
          if id = params["id"]?
            x = params["x"]? || 0
            y = params["y"]? || 0
            w = params["width"]? || 0
            h = params["height"]? || 0
            pg = (params["page"]? || 0).clamp(0, page_cnt - 1)
            font.glyphs[id] = GlyphMetric.new(
              char_code: id,
              u0: x.to_f32 / fw, v0: y.to_f32 / fh,
              u1: (x + w).to_f32 / fw, v1: (y + h).to_f32 / fh,
              width: w, height: h,
              x_offset: params["xoffset"]? || 0,
              y_offset: params["yoffset"]? || 0,
              x_advance: params["xadvance"]? || w,
              page: pg, sx: x, sy: y
            )
          end
        }

        content.each_line do |raw_l|
          s = raw_l.strip
          if s.starts_with?("char ") || s.starts_with?("<char ")
            params = {} of String => Int32
            s.scan(/(\w+)=["']?(-?\d+)/) { |m| params[m[1]] = m[2].to_i }
            add_fnt_char.call(params)
          end
        end

        FontFormatsExt.finalize_bitmap_font_defaults!(font)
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
          FontFormatsExt.extract_bitmap_sheet_coverage(rgba, page_w, page_h, font.atlas_pixels, atlas_w)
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
          ver_u16 = (0x0200 | font.line_height.clamp(4, 255)).to_u16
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
        atlas_w = 128
        atlas_h = 64

        # First see if all glyphs fit onto a single page <= cap_dim x cap_dim (starting from 1 GS PSMT8 page = 128x64)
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
