require "../importers/image_importer"
require "../importers/texture_conditioner"
require "./context"

module Citrine
  module Tools
    # Compile-time Texture & Cover-Art Importer for Citrine Tools (`require "citrine/tools"`).
    # Supports 32-bit truecolor `PSMCT32` (e.g. 512x512 = 1.00 MB GS VRAM hero cover art),
    # 16-bit `PSMCT16`, adaptive Median-Cut 256-color `PSMT8`, dominant/accent color palette extraction,
    # and multi-image thumbnail grid atlas packing.
    module TextureImporter
      struct ThemePalette
        property bg_top : StaticArray(UInt8, 3)
        property bg_bottom : StaticArray(UInt8, 3)
        property accent : StaticArray(UInt8, 3)

        def initialize(
          @bg_top : StaticArray(UInt8, 3) = StaticArray[26_u8, 30_u8, 44_u8],
          @bg_bottom : StaticArray(UInt8, 3) = StaticArray[12_u8, 12_u8, 16_u8],
          @accent : StaticArray(UInt8, 3) = StaticArray[30_u8, 215_u8, 96_u8],
        )
        end
      end

      # Decodes an image via `ffmpeg` (or generates a sleek procedural fallback if `input_path` is nil/missing),
      # extracts its ambient Spotify theme palette, and writes a `CBT1` `.cbt` texture (`PSMCT32`, `PSMCT16`, or `PSMT8`).
      def self.import_cbt(
        input_path : String?,
        output_path : String,
        width : Int32 = 256,
        height : Int32 = 256,
        format : Importers::GSColorFormat = Importers::GSColorFormat::PSMT8,
        crop_square : Bool = true,
        nearest : Bool = false,
        fallback_seed : UInt32 = 0x517CC1B7_u32,
      ) : Tuple(Int32, ThemePalette)
        w = Importers::TextureConditioner.nearest_pot(width, 16, 1024)
        h = Importers::TextureConditioner.nearest_pot(height, 16, 1024)

        rgba = decode_or_generate_rgba(input_path, w, h, crop_square: crop_square, nearest: nearest, seed: fallback_seed)
        theme = extract_theme_palette(rgba, w, h)

        tex = case format
              when Importers::GSColorFormat::PSMCT32
                Importers::TextureAsset.new(w, h, Importers::GSColorFormat::PSMCT32, rgba)
              when Importers::GSColorFormat::PSMCT16
                encode_psmct16(rgba, w, h)
              else
                pal_tex, _ = Importers::TextureConditioner.quantize_psmt8_adaptive(rgba, w, h, alpha_cutout: false)
                pal_tex
              end

        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, tex.to_cbt)
        {tex.vram_bytes, theme}
      end

      # Packs up to `cols * rows` cover art thumbnails into a single `PSMT8` sprite-sheet `.cbt`
      # (e.g. `4x4` of `128x128` covers inside one `512x512` `PSMT8` page = `257 KB` GS VRAM!).
      def self.pack_thumbnail_sheet(
        image_paths : Array(String?),
        output_path : String,
        cols : Int32 = 4,
        rows : Int32 = 4,
        sheet_width : Int32 = 512,
        sheet_height : Int32 = 512,
      ) : Int32
        sw = Importers::TextureConditioner.nearest_pot(sheet_width, 64, 512)
        sh = Importers::TextureConditioner.nearest_pot(sheet_height, 64, 512)
        cw = ::Math.max(8, sw // ::Math.max(1, cols))
        ch = ::Math.max(8, sh // ::Math.max(1, rows))

        sheet_rgba = Bytes.new(sw * sh * 4, 0_u8)
        image_paths.each_with_index do |img_p, idx|
          break if idx >= cols * rows
          cx = (idx % cols) * cw
          cy = (idx // cols) * ch
          cell_rgba = decode_or_generate_rgba(img_p, cw, ch, crop_square: true, nearest: false, seed: (0x9E3779B9_u32 &* (idx + 1).to_u32))
          ch.times do |ry|
            sheet_rgba[((cy + ry) * sw + cx) * 4, cw * 4].copy_from(cell_rgba[ry * cw * 4, cw * 4])
          end
        end

        tex, _ = Importers::TextureConditioner.quantize_psmt8_adaptive(sheet_rgba, sw, sh, alpha_cutout: false)
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, tex.to_cbt)
        tex.vram_bytes
      end

      # Extracts a dark Spotify-style ambient top/bottom backdrop gradient + vibrant legible accent color from RGBA pixels.
      def self.extract_theme_palette(rgba : Bytes, width : Int32, height : Int32) : ThemePalette
        px_count = width * height
        return ThemePalette.new if px_count <= 0 || rgba.size < px_count * 4

        sum_r = 0_u64
        sum_g = 0_u64
        sum_b = 0_u64
        weight_total = 0_u64

        best_sat_score = -1.0_f64
        acc_r = 30_u8
        acc_g = 215_u8
        acc_b = 96_u8

        step = ::Math.max(1, px_count // 4096)
        i = 0
        while i < px_count
          off = i << 2
          r = rgba[off].to_u64
          g = rgba[off + 1].to_u64
          b = rgba[off + 2].to_u64
          a = rgba[off + 3].to_u64
          if a >= 128_u64
            max_c = ::Math.max(r, ::Math.max(g, b)).to_f64
            min_c = ::Math.min(r, ::Math.min(g, b)).to_f64
            delta = max_c - min_c
            sat = max_c > 1.0 ? (delta / max_c) : 0.0
            val = max_c / 255.0

            w = (1_u64 + (sat * 6.0).to_u64)
            sum_r += r * w
            sum_g += g * w
            sum_b += b * w
            weight_total += w

            # Prefer vibrant, mid-to-bright saturated colors for the UI accent highlight
            if val >= 0.28 && sat >= 0.22
              score = sat * 1.4 + val * 0.6
              if score > best_sat_score
                best_sat_score = score
                # Boost value slightly so accent pops cleanly on #121212 dark cards
                boost = val < 0.72 ? (0.78 / ::Math.max(0.28, val)) : 1.05
                acc_r = (r.to_f64 * boost).round.clamp(48.0, 255.0).to_u8
                acc_g = (g.to_f64 * boost).round.clamp(48.0, 255.0).to_u8
                acc_b = (b.to_f64 * boost).round.clamp(48.0, 255.0).to_u8
              end
            end
          end
          i += step
        end

        if weight_total == 0_u64
          return ThemePalette.new
        end

        avg_r = (sum_r // weight_total).to_f64
        avg_g = (sum_g // weight_total).to_f64
        avg_b = (sum_b // weight_total).to_f64

        # Ambient Spotify top wash (~34% brightness of dominant hue, clamped so white text always has >= 7:1 contrast)
        top_r = (avg_r * 0.36 + 10.0).round.clamp(16.0, 96.0).to_u8
        top_g = (avg_g * 0.36 + 11.0).round.clamp(16.0, 96.0).to_u8
        top_b = (avg_b * 0.38 + 14.0).round.clamp(20.0, 108.0).to_u8

        bot_r = (top_r.to_f64 * 0.30 + 6.0).round.clamp(8.0, 24.0).to_u8
        bot_g = (top_g.to_f64 * 0.30 + 7.0).round.clamp(8.0, 24.0).to_u8
        bot_b = (top_b.to_f64 * 0.32 + 9.0).round.clamp(10.0, 28.0).to_u8

        ThemePalette.new(
          bg_top: StaticArray[top_r, top_g, top_b],
          bg_bottom: StaticArray[bot_r, bot_g, bot_b],
          accent: StaticArray[acc_r, acc_g, acc_b]
        )
      end

      private def self.decode_or_generate_rgba(
        input_path : String?,
        w : Int32,
        h : Int32,
        crop_square : Bool,
        nearest : Bool,
        seed : UInt32,
      ) : Bytes
        expected = w * h * 4
        if (ip = input_path) && File.file?(ip) && Process.find_executable("ffmpeg")
          sflag = nearest ? "neighbor" : "lanczos"
          vf = if crop_square
                 "format=rgba,scale=#{w}:#{h}:force_original_aspect_ratio=increase:flags=#{sflag},crop=#{w}:#{h}"
               else
                 "format=rgba,scale=#{w}:#{h}:force_original_aspect_ratio=decrease:flags=#{sflag},pad=#{w}:#{h}:(ow-iw)/2:(oh-ih)/2:color=0x121216FF"
               end
          out_io = IO::Memory.new(expected)
          status = Process.run(
            "ffmpeg",
            ["-nostdin", "-v", "error", "-i", ip, "-vf", vf, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"],
            input: Process::Redirect::Close,
            output: out_io,
            error: Process::Redirect::Close
          ) rescue nil
          raw = out_io.to_slice
          if status && status.success? && raw.size >= expected
            res_buf = Bytes.new(expected)
            res_buf.copy_from(raw[0, expected])
            return res_buf
          end
        end

        generate_vinyl_placeholder_rgba(w, h, seed)
      end

      private def self.generate_vinyl_placeholder_rgba(w : Int32, h : Int32, seed : UInt32) : Bytes
        buf = Bytes.new(w * h * 4)
        h0 = ((seed >> 3) & 0xFF_u32).to_i
        base_r = (36 + (h0 * 73) % 110).to_u8
        base_g = (32 + (h0 * 131) % 110).to_u8
        base_b = (48 + (h0 * 197) % 120).to_u8

        cx = w.to_f32 * 0.5_f32
        cy = h.to_f32 * 0.5_f32
        max_r = ::Math.min(cx, cy) * 0.82_f32
        lbl_r = max_r * 0.36_f32
        hole_r = max_r * 0.08_f32

        h.times do |y|
          fy = y.to_f32 - cy
          t = y.to_f32 / ::Math.max(1, h - 1).to_f32
          bg_r = (base_r.to_f32 * (1.0_f32 - 0.45_f32 * t)).to_u8
          bg_g = (base_g.to_f32 * (1.0_f32 - 0.45_f32 * t)).to_u8
          bg_b = (base_b.to_f32 * (1.0_f32 - 0.45_f32 * t)).to_u8

          w.times do |x|
            fx = x.to_f32 - cx
            dist = ::Math.sqrt((fx * fx + fy * fy).to_f64).to_f32
            off = (y * w + x) << 2
            if dist <= hole_r
              buf[off] = 16_u8; buf[off + 1] = 16_u8; buf[off + 2] = 20_u8; buf[off + 3] = 255_u8
            elsif dist <= lbl_r
              buf[off] = (base_r.to_i + 65).clamp(0, 255).to_u8
              buf[off + 1] = (base_g.to_i + 65).clamp(0, 255).to_u8
              buf[off + 2] = (base_b.to_i + 65).clamp(0, 255).to_u8
              buf[off + 3] = 255_u8
            elsif dist <= max_r
              groove = (((dist * 0.9_f32).to_i & 3) == 0) ? 34_u8 : 22_u8
              buf[off] = groove; buf[off + 1] = groove; buf[off + 2] = (groove + 6_u8); buf[off + 3] = 255_u8
            else
              buf[off] = bg_r; buf[off + 1] = bg_g; buf[off + 2] = bg_b; buf[off + 3] = 255_u8
            end
          end
        end
        buf
      end

      private def self.encode_psmct16(rgba : Bytes, w : Int32, h : Int32) : Importers::TextureAsset
        px_count = w * h
        res_buf = Bytes.new(px_count * 2)
        px_count.times do |i|
          r = (rgba[i * 4].to_u16 >> 3) & 0x1F_u16
          g = (rgba[i * 4 + 1].to_u16 >> 3) & 0x1F_u16
          b = (rgba[i * 4 + 2].to_u16 >> 3) & 0x1F_u16
          a = rgba[i * 4 + 3] >= 128_u8 ? 0x8000_u16 : 0x0000_u16
          v = a | (b << 10) | (g << 5) | r
          res_buf[i * 2] = (v & 0xFF_u16).to_u8
          res_buf[i * 2 + 1] = ((v >> 8) & 0xFF_u16).to_u8
        end
        Importers::TextureAsset.new(w, h, Importers::GSColorFormat::PSMCT16, res_buf)
      end
    end
  end
end
