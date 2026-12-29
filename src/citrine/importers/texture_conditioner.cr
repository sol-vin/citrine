require "./image_importer"

module Citrine
  module Importers
    # Generic PlayStation 2 Graphics Synthesizer texture conditioning pipeline.
    # Provides fast pure-Crystal PNG/JPEG/BMP dimension probing, power-of-two dimension budgeting,
    # adaptive median-cut 256-color `PSMT8` palette quantization (preserving alpha translucency & cutouts),
    # sub-rectangle (`AtlasTexture`) extraction, and procedural gradient/noise `.cbt` generation.
    module TextureConditioner
      enum FitMode
        Stretch    # Fills full [0..1] UV range (standard for 3D UV meshes, walls, skyboxes, sized billboards)
        ContainPad # Preserves aspect ratio inside POT canvas with transparent padding
      end

      record CropRect, x : Int32, y : Int32, width : Int32, height : Int32

      record ConditionedInfo,
        source_width : Int32,
        source_height : Int32,
        pot_width : Int32,
        pot_height : Int32,
        vram_bytes : Int32,
        has_translucency : Bool

      private class ColorBox
        property pixels : Array(StaticArray(UInt8, 4))
        property min_r : UInt8 = 255_u8
        property max_r : UInt8 = 0_u8
        property min_g : UInt8 = 255_u8
        property max_g : UInt8 = 0_u8
        property min_b : UInt8 = 255_u8
        property max_b : UInt8 = 0_u8
        property min_a : UInt8 = 255_u8
        property max_a : UInt8 = 0_u8

        def initialize(@pixels : Array(StaticArray(UInt8, 4)))
          recompute_bounds!
        end

        def recompute_bounds!
          @min_r = @min_g = @min_b = @min_a = 255_u8
          @max_r = @max_g = @max_b = @max_a = 0_u8
          @pixels.each do |px|
            r, g, b, a = px[0], px[1], px[2], px[3]
            @min_r = r if r < @min_r
            @max_r = r if r > @max_r
            @min_g = g if g < @min_g
            @max_g = g if g > @max_g
            @min_b = b if b < @min_b
            @max_b = b if b > @max_b
            @min_a = a if a < @min_a
            @max_a = a if a > @max_a
          end
        end

        def max_span : Int32
          return 0 if @pixels.size <= 1
          sr = (@max_r - @min_r).to_i
          sg = (@max_g - @min_g).to_i
          sb = (@max_b - @min_b).to_i
          sa = (@max_a - @min_a).to_i
          ::Math.max(::Math.max(sr, sg), ::Math.max(sb, sa))
        end

        def dominant_channel : Int32
          sr = (@max_r - @min_r).to_i
          sg = (@max_g - @min_g).to_i
          sb = (@max_b - @min_b).to_i
          sa = (@max_a - @min_a).to_i
          if sa >= sr && sa >= sg && sa >= sb
            3
          elsif sg >= sr && sg >= sb
            1
          elsif sr >= sb
            0
          else
            2
          end
        end

        def centroid : StaticArray(UInt8, 4)
          return StaticArray[0_u8, 0_u8, 0_u8, 0_u8] if @pixels.empty?
          sr = 0_u64
          sg = 0_u64
          sb = 0_u64
          sa = 0_u64
          @pixels.each do |px|
            sr += px[0].to_u64
            sg += px[1].to_u64
            sb += px[2].to_u64
            sa += px[3].to_u64
          end
          cnt = @pixels.size.to_u64
          StaticArray[
            (sr // cnt).to_u8,
            (sg // cnt).to_u8,
            (sb // cnt).to_u8,
            (sa // cnt).to_u8,
          ]
        end
      end

      # Fast header-only dimension reader for PNG, JPEG, and BMP without spawning external processes.
      def self.probe_image_size(path : String) : Tuple(Int32, Int32)
        return {128, 128} unless File.exists?(path)
        File.open(path, "rb") do |f|
          hdr = Bytes.new(32)
          read_n = f.read(hdr)
          return {128, 128} if read_n < 16

          # 1. PNG (\x89PNG\r\n\x1a\n + len + IHDR + width_be32 + height_be32)
          if hdr[0, 8] == Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] && read_n >= 24
            w = IO::ByteFormat::BigEndian.decode(Int32, hdr[16, 4])
            h = IO::ByteFormat::BigEndian.decode(Int32, hdr[20, 4])
            return {w.clamp(1, 16384), h.clamp(1, 16384)}
          end

          # 2. BMP ("BM" + ... + width_le32 at 18 + height_le32 at 22)
          if hdr[0] == 0x42_u8 && hdr[1] == 0x4D_u8 && read_n >= 26
            w = IO::ByteFormat::LittleEndian.decode(Int32, hdr[18, 4]).abs
            h = IO::ByteFormat::LittleEndian.decode(Int32, hdr[22, 4]).abs
            return {w.clamp(1, 16384), h.clamp(1, 16384)}
          end

          # 3. JPEG (\xFF\xD8 ... scan for SOF0..SOF3/SOF5..SOF15 markers)
          if hdr[0] == 0xFF_u8 && hdr[1] == 0xD8_u8
            f.seek(2)
            seg = Bytes.new(9)
            while (b = f.read_byte)
              next unless b == 0xFF_u8
              marker = f.read_byte
              break unless marker
              while marker == 0xFF_u8
                marker = f.read_byte
                break unless marker
              end
              break unless marker
              next if marker == 0xD8_u8 || marker == 0x01_u8 || (marker >= 0xD0_u8 && marker <= 0xD9_u8)

              len_hi = f.read_byte
              len_lo = f.read_byte
              break unless len_hi && len_lo
              seg_len = (len_hi.to_i << 8) | len_lo.to_i
              break if seg_len < 2

              is_sof = (marker >= 0xC0_u8 && marker <= 0xCF_u8) && marker != 0xC4_u8 && marker != 0xC8_u8 && marker != 0xCC_u8
              if is_sof && seg_len >= 7
                if f.read_fully?(seg[0, 5])
                  h = (seg[1].to_i << 8) | seg[2].to_i
                  w = (seg[3].to_i << 8) | seg[4].to_i
                  return {w.clamp(1, 16384), h.clamp(1, 16384)} if w > 0 && h > 0
                end
                break
              else
                f.skip(seg_len - 2) rescue break
              end
            end
          end
        end
        {128, 128}
      end

      def self.nearest_pot(val : Int32, min_dim : Int32 = 16, max_dim : Int32 = 512) : Int32
        clamped = val.clamp(min_dim, max_dim)
        p = min_dim
        while (p << 1) <= max_dim && (p << 1) <= clamped
          p <<= 1
        end
        # Round up to next power of two if significantly closer and within max_dim
        if (p << 1) <= max_dim && (clamped - p) > ((p << 1) - clamped)
          p <<= 1
        end
        p
      end

      # Smallest power-of-two `>= val` clamped to `[min_dim, max_dim]` so pixel-art textures never round down.
      def self.ceil_pot(val : Int32, min_dim : Int32 = 16, max_dim : Int32 = 512) : Int32
        clamped = val.clamp(min_dim, max_dim)
        p = min_dim
        while p < clamped && (p << 1) <= max_dim
          p <<= 1
        end
        p
      end

      def self.choose_pot_size(
        src_w : Int32,
        src_h : Int32,
        max_dim : Int32 = 256,
        min_dim : Int32 = 16,
      ) : Tuple(Int32, Int32)
        return {min_dim, min_dim} if src_w <= 0 || src_h <= 0
        scale = if src_w >= src_h && src_w > max_dim
                  max_dim.to_f64 / src_w.to_f64
                elsif src_h > src_w && src_h > max_dim
                  max_dim.to_f64 / src_h.to_f64
                else
                  1.0
                end
        tw = nearest_pot((src_w.to_f64 * scale).round.to_i, min_dim, max_dim)
        th = nearest_pot((src_h.to_f64 * scale).round.to_i, min_dim, max_dim)
        {tw, th}
      end

      # High-fidelity adaptive Median-Cut 256-color `PSMT8` quantizer.
      # Reserves palette index 0 for fully transparent pixels (alpha < 16) and partitions
      # non-transparent colors in 4D RGBA space across indices 1..255.
      def self.quantize_psmt8_adaptive(
        rgba : Bytes,
        width : Int32,
        height : Int32,
        alpha_cutout : Bool = false,
      ) : Tuple(TextureAsset, Bool)
        pixel_count = width * height
        palette = Bytes.new(256 * 4, 0_u8)
        indices = Bytes.new(pixel_count, 0_u8)
        has_translucency = false

        # Downsample unique quantized 6-6-6-4 colors for ultra-fast median-cut box splitting
        seen_samples = Hash(UInt32, StaticArray(UInt8, 4)).new
        i = 0
        while i < pixel_count
          base = i << 2
          r = rgba[base]
          g = rgba[base + 1]
          b = rgba[base + 2]
          a = rgba[base + 3]

          if alpha_cutout
            a = a >= 120_u8 ? 255_u8 : 0_u8
          elsif a >= 16_u8 && a < 244_u8
            has_translucency = true
          end

          if a >= 16_u8
            key = ((r.to_u32 >> 2) << 16) | ((g.to_u32 >> 2) << 10) | ((b.to_u32 >> 2) << 4) | (a.to_u32 >> 4)
            seen_samples[key] ||= StaticArray[r, g, b, a]
          end
          i += 1
        end

        samples = seen_samples.values
        if samples.empty?
          return {TextureAsset.new(width, height, GSColorFormat::PSMT8, indices, palette), false}
        end

        boxes = [ColorBox.new(samples)]
        while boxes.size < 255
          # Pick splittable box with largest color-channel span (weighted slightly by population)
          best_idx = -1
          best_score = 0
          boxes.each_with_index do |bx, b_idx|
            span = bx.max_span
            next if span <= 0
            score = span * 8 + ::Math.min(64, bx.pixels.size)
            if score > best_score
              best_score = score
              best_idx = b_idx
            end
          end
          break if best_idx < 0

          target = boxes[best_idx]
          ch = target.dominant_channel
          target.pixels.sort_by! { |px| px[ch] }
          mid = target.pixels.size // 2
          left_px = target.pixels[0...mid]
          right_px = target.pixels[mid..-1]
          break if left_px.empty? || right_px.empty?

          boxes[best_idx] = ColorBox.new(left_px)
          boxes << ColorBox.new(right_px)
        end

        pal_count = boxes.size
        pal_entries = Array(StaticArray(UInt8, 4)).new(pal_count)
        boxes.each_with_index do |bx, idx|
          c = bx.centroid
          pal_entries << c
          poff = (idx + 1) << 2
          palette[poff] = c[0]
          palette[poff + 1] = c[1]
          palette[poff + 2] = c[2]
          palette[poff + 3] = c[3]
        end

        # Memoized 18-bit lookup cache for nearest palette centroid
        lut_cache = Hash(UInt32, UInt8).new
        i = 0
        while i < pixel_count
          base = i << 2
          r = rgba[base]
          g = rgba[base + 1]
          b = rgba[base + 2]
          a = rgba[base + 3]
          a = (a >= 120_u8 ? 255_u8 : 0_u8) if alpha_cutout

          if a < 16_u8
            indices[i] = 0_u8
          else
            key = ((r.to_u32 >> 3) << 13) | ((g.to_u32 >> 3) << 8) | ((b.to_u32 >> 3) << 3) | (a.to_u32 >> 5)
            indices[i] = lut_cache[key] ||= begin
              best_p = 1_u8
              best_dist = Int32::MAX
              pal_entries.each_with_index do |pe, pidx|
                dr = r.to_i - pe[0].to_i
                dg = g.to_i - pe[1].to_i
                db = b.to_i - pe[2].to_i
                da = (a.to_i - pe[3].to_i) * 2
                dist = dr * dr + dg * dg + db * db + da * da
                if dist < best_dist
                  best_dist = dist
                  best_p = (pidx + 1).to_u8
                  break if dist == 0
                end
              end
              best_p
            end
          end
          i += 1
        end

        {TextureAsset.new(width, height, GSColorFormat::PSMT8, indices, palette), has_translucency}
      end

      # Scans decoded RGBA pixels to compute the tight non-transparent (`alpha > alpha_threshold`) crop rectangle.
      def self.detect_opaque_crop(path : String, alpha_threshold : UInt8 = 16_u8) : CropRect?
        return nil unless File.exists?(path)
        w, h = probe_image_size(path)
        return nil if w <= 0 || h <= 0
        mem = IO::Memory.new(w * h * 4)
        status = Process.run(
          "ffmpeg",
          ["-nostdin", "-v", "error", "-i", path, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1"],
          input: Process::Redirect::Close, output: mem, error: Process::Redirect::Close
        )
        raw = mem.to_slice
        return nil unless status.success? && raw.size >= w * h * 4

        min_x = w
        max_x = -1
        min_y = h
        max_y = -1
        h.times do |y|
          row_base = y * w * 4
          w.times do |x|
            if raw[row_base + x * 4 + 3] > alpha_threshold
              min_x = x if x < min_x
              max_x = x if x > max_x
              min_y = y if y < min_y
              max_y = y if y > max_y
            end
          end
        end
        return nil if max_x < min_x || max_y < min_y
        CropRect.new(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
      end

      # Converts any image file into a POT-budgeted, adaptive-paletted `CBT1` texture on disk.
      def self.condition_to_cbt(
        input_path : String,
        output_path : String,
        max_dim : Int32 = 256,
        min_dim : Int32 = 16,
        explicit_width : Int32? = nil,
        explicit_height : Int32? = nil,
        fit_mode : FitMode = FitMode::Stretch,
        crop : CropRect? = nil,
        alpha_cutout : Bool = false,
        trim_transparent : Bool = false,
        nearest_scale : Bool = false,
      ) : ConditionedInfo
        src_w, src_h = probe_image_size(input_path)
        eff_crop = crop || (trim_transparent ? detect_opaque_crop(input_path) : nil)
        eff_src_w = eff_crop ? eff_crop.width : src_w
        eff_src_h = eff_crop ? eff_crop.height : src_h

        pot_w, pot_h = if explicit_width && explicit_height
                         {nearest_pot(explicit_width, min_dim, 512), nearest_pot(explicit_height, min_dim, 512)}
                       elsif nearest_scale && eff_src_w <= max_dim && eff_src_h <= max_dim
                         {ceil_pot(eff_src_w, min_dim, max_dim), ceil_pot(eff_src_h, min_dim, max_dim)}
                       else
                         choose_pot_size(eff_src_w, eff_src_h, max_dim: max_dim, min_dim: min_dim)
                       end

        scale_flag = nearest_scale ? "neighbor" : "lanczos"
        filters = ["format=rgba"]
        if cr = eff_crop
          filters << "crop=#{cr.width}:#{cr.height}:#{cr.x}:#{cr.y}"
        end
        case fit_mode
        when FitMode::Stretch
          filters << "scale=#{pot_w}:#{pot_h}:flags=#{scale_flag}"
        when FitMode::ContainPad
          filters << "scale=#{pot_w}:#{pot_h}:force_original_aspect_ratio=decrease:flags=#{scale_flag}"
          filters << "pad=#{pot_w}:#{pot_h}:(ow-iw)/2:(oh-ih)/2:color=0x00000000"
        end

        out_rgba = IO::Memory.new(pot_w * pot_h * 4)
        args = [
          "-nostdin", "-v", "error",
          "-i", input_path,
          "-vf", filters.join(","),
          "-frames:v", "1",
          "-f", "rawvideo",
          "-pix_fmt", "rgba",
          "pipe:1",
        ]
        expected = pot_w * pot_h * 4
        ffmpeg_ok = false
        if Process.find_executable("ffmpeg")
          begin
            status = Process.run("ffmpeg", args, input: Process::Redirect::Close, output: out_rgba, error: Process::Redirect::Close)
            ffmpeg_ok = status.success? && out_rgba.size >= expected
          rescue
            ffmpeg_ok = false
          end
        end

        pixels = if ffmpeg_ok
                   out_rgba.to_slice[0, expected]
                 else
                   decode_and_resample_pure_crystal(input_path, pot_w, pot_h, fit_mode, eff_crop, nearest_scale)
                 end

        tex, translucent = quantize_psmt8_adaptive(pixels, pot_w, pot_h, alpha_cutout: alpha_cutout)
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, tex.to_cbt)

        ConditionedInfo.new(
          source_width: eff_src_w,
          source_height: eff_src_h,
          pot_width: pot_w,
          pot_height: pot_h,
          vram_bytes: tex.vram_bytes,
          has_translucency: translucent
        )
      end

      # Pure-Crystal procedural 1D/2D linear gradient `.cbt` generator.
      def self.bake_gradient_cbt(
        stops : Array(Tuple(Float32, StaticArray(UInt8, 4))),
        output_path : String,
        width : Int32 = 64,
        height : Int32 = 64,
        from_x : Float32 = 0.0_f32,
        from_y : Float32 = 0.0_f32,
        to_x : Float32 = 0.0_f32,
        to_y : Float32 = 1.0_f32,
      ) : ConditionedInfo
        w = nearest_pot(width, 16, 512)
        h = nearest_pot(height, 16, 512)
        sorted = stops.empty? ? [{0.0_f32, StaticArray[255_u8, 255_u8, 255_u8, 255_u8]}] : stops.sort_by(&.[0])

        dx = to_x - from_x
        dy = to_y - from_y
        len_sq = dx * dx + dy * dy
        len_sq = 1.0_f32 if len_sq < 0.0001_f32

        rgba = Bytes.new(w * h * 4)
        h.times do |py|
          ny = h > 1 ? (py.to_f32 / (h - 1).to_f32) : 0.0_f32
          w.times do |px|
            nx = w > 1 ? (px.to_f32 / (w - 1).to_f32) : 0.0_f32
            t = (((nx - from_x) * dx + (ny - from_y) * dy) / len_sq).clamp(0.0_f32, 1.0_f32)
            col = sample_gradient(sorted, t)
            off = (py * w + px) << 2
            rgba[off] = col[0]
            rgba[off + 1] = col[1]
            rgba[off + 2] = col[2]
            rgba[off + 3] = col[3]
          end
        end

        tex, translucent = quantize_psmt8_adaptive(rgba, w, h)
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, tex.to_cbt)
        ConditionedInfo.new(w, h, w, h, tex.vram_bytes, translucent)
      end

      # Pure-Crystal tiling 2D fractal value-noise `.cbt` generator (for procedural clouds/static/fog).
      def self.bake_noise_cbt(
        output_path : String,
        width : Int32 = 128,
        height : Int32 = 128,
        octaves : Int32 = 4,
        base_cells : Int32 = 6,
        seed : UInt32 = 0x517CC1B7_u32,
        alpha_from_luma : Bool = true,
      ) : ConditionedInfo
        w = nearest_pot(width, 16, 512)
        h = nearest_pot(height, 16, 512)
        rgba = Bytes.new(w * h * 4)

        hash2d = ->(gx : Int32, gy : Int32, s : UInt32) : Float32 {
          hx = (gx.to_u32 &* 0x27D4EB2D_u32) ^ (gy.to_u32 &* 0x85EBCA6B_u32) ^ s
          hx = (hx ^ (hx >> 15)) &* 0x2C1B3C6D_u32
          hx = (hx ^ (hx >> 12)) &* 0x297A2D39_u32
          hx = hx ^ (hx >> 15)
          (hx & 0xFFFF_u32).to_f32 / 65535.0_f32
        }

        h.times do |py|
          ny = py.to_f32 / h.to_f32
          w.times do |px|
            nx = px.to_f32 / w.to_f32
            amp = 1.0_f32
            amp_sum = 0.0_f32
            val = 0.0_f32
            cells = ::Math.max(2, base_cells)

            octaves.times do |oct|
              fx = nx * cells.to_f32
              fy = ny * cells.to_f32
              ix0 = fx.floor.to_i
              iy0 = fy.floor.to_i
              tx = fx - ix0.to_f32
              ty = fy - iy0.to_f32
              sx = tx * tx * (3.0_f32 - 2.0_f32 * tx)
              sy = ty * ty * (3.0_f32 - 2.0_f32 * ty)

              x0 = ix0 % cells
              x1 = (ix0 + 1) % cells
              y0 = iy0 % cells
              y1 = (iy0 + 1) % cells
              s_oct = seed ^ (oct.to_u32 &* 0x9E3779B9_u32)

              c00 = hash2d.call(x0, y0, s_oct)
              c10 = hash2d.call(x1, y0, s_oct)
              c01 = hash2d.call(x0, y1, s_oct)
              c11 = hash2d.call(x1, y1, s_oct)

              nx0 = c00 + (c10 - c00) * sx
              nx1 = c01 + (c11 - c01) * sx
              val += (nx0 + (nx1 - nx0) * sy) * amp
              amp_sum += amp
              amp *= 0.5_f32
              cells *= 2
            end

            n_norm = (val / ::Math.max(0.001_f32, amp_sum)).clamp(0.0_f32, 1.0_f32)
            luma = (n_norm * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
            off = (py * w + px) << 2
            rgba[off] = 255_u8
            rgba[off + 1] = 255_u8
            rgba[off + 2] = 255_u8
            rgba[off + 3] = alpha_from_luma ? luma : 255_u8
            if !alpha_from_luma
              rgba[off] = luma
              rgba[off + 1] = luma
              rgba[off + 2] = luma
            end
          end
        end

        tex, translucent = quantize_psmt8_adaptive(rgba, w, h)
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, tex.to_cbt)
        ConditionedInfo.new(w, h, w, h, tex.vram_bytes, translucent)
      end

      # Packs multiple animation frame images into a single POT `cols x rows` `PSMT8` sprite-sheet `.cbt`
      # so multi-frame 2D/3D sprites consume only 1 GS texture descriptor slot!
      def self.pack_spritesheet_cbt(
        frame_paths : Array(String),
        output_path : String,
        cols : Int32,
        rows : Int32,
        sheet_width : Int32 = 256,
        sheet_height : Int32 = 256,
        alpha_cutout : Bool = false,
        trim_transparent : Bool = false,
      ) : ConditionedInfo
        sw = nearest_pot(sheet_width, 32, 512)
        sh = nearest_pot(sheet_height, 32, 512)
        cw = ::Math.max(1, sw // ::Math.max(1, cols))
        ch = ::Math.max(1, sh // ::Math.max(1, rows))

        src_w0, src_h0 = frame_paths.empty? ? {cw, ch} : probe_image_size(frame_paths[0])
        sheet_rgba = Bytes.new(sw * sh * 4, 0_u8)

        frame_paths.each_with_index do |fpath, idx|
          break if idx >= cols * rows
          cx = (idx % cols) * cw
          cy = (idx // cols) * ch

          vf_parts = ["format=rgba"]
          if trim_transparent
            if tcrop = detect_opaque_crop(fpath)
              vf_parts << "crop=#{tcrop.width}:#{tcrop.height}:#{tcrop.x}:#{tcrop.y}"
            end
            inner_w = ::Math.max(4, cw - 8)
            inner_h = ::Math.max(4, ch - 8)
            vf_parts << "scale=#{inner_w}:#{inner_h}:force_original_aspect_ratio=decrease:flags=lanczos"
            vf_parts << "pad=#{cw}:#{ch}:(ow-iw)/2:(oh-ih)/2:color=0x00000000"
          else
            vf_parts << "scale=#{cw}:#{ch}:flags=lanczos"
          end

          out_rgba = IO::Memory.new(cw * ch * 4)
          args = [
            "-nostdin", "-v", "error",
            "-i", fpath,
            "-vf", vf_parts.join(","),
            "-frames:v", "1",
            "-f", "rawvideo",
            "-pix_fmt", "rgba",
            "pipe:1",
          ]
          status = Process.run("ffmpeg", args, input: Process::Redirect::Close, output: out_rgba, error: Process::Redirect::Close)
          raw = out_rgba.to_slice
          expected = cw * ch * 4
          if status.success? && raw.size >= expected
            ch.times do |ry|
              src_off = ry * cw * 4
              dst_off = ((cy + ry) * sw + cx) * 4
              sheet_rgba[dst_off, cw * 4].copy_from(raw[src_off, cw * 4])
            end
          end
        end

        tex, translucent = quantize_psmt8_adaptive(sheet_rgba, sw, sh, alpha_cutout: alpha_cutout)
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, tex.to_cbt)
        ConditionedInfo.new(src_w0, src_h0, sw, sh, tex.vram_bytes, translucent)
      end

      # Projects a 2:1 equirectangular panorama image into 6 seamless `PSMT8` cubemap face `.cbt` files
      # (`0:-X, 1:+X, 2:+Z, 3:-Z, 4:+Y, 5:-Y`) matching `MeshImporter.create_skybox_cubemap_meshes`
      # and Godot 4's `PanoramaSkyMaterial` + `Environment.sky_rotation.y` (`yaw_rad`).
      def self.bake_equirectangular_cubemap_cbts(
        input_path : String,
        out_dir : String,
        prefix : String = "sky",
        face_dim : Int32 = 256,
        yaw_rad : Float32 = 0.0_f32,
        nearest_sample : Bool = false,
      ) : Array(Tuple(String, ConditionedInfo))
        dim = nearest_pot(face_dim, 32, 512)
        src_w, src_h = probe_image_size(input_path)
        dec_w, dec_h = if nearest_sample
                         {src_w.clamp(16, 2048), src_h.clamp(16, 1024)}
                       else
                         {::Math.min(1024, ::Math.max(256, src_w)), ::Math.min(512, ::Math.max(128, src_h))}
                       end

        out_rgba = IO::Memory.new(dec_w * dec_h * 4)
        sflag = nearest_sample ? "neighbor" : "lanczos"
        args = [
          "-nostdin", "-v", "error",
          "-i", input_path,
          "-vf", "format=rgba,scale=#{dec_w}:#{dec_h}:flags=#{sflag}",
          "-frames:v", "1",
          "-f", "rawvideo",
          "-pix_fmt", "rgba",
          "pipe:1",
        ]
        status = Process.run("ffmpeg", args, input: Process::Redirect::Close, output: out_rgba, error: Process::Redirect::Close)
        raw = out_rgba.to_slice
        expected = dec_w * dec_h * 4
        pano = (status.success? && raw.size >= expected) ? raw[0, expected] : Bytes.new(expected, 128_u8)

        cos_y = ::Math.cos(yaw_rad.to_f64).to_f32
        sin_y = ::Math.sin(yaw_rad.to_f64).to_f32
        inv_two_pi = (1.0 / (2.0 * ::Math::PI)).to_f32
        inv_pi = (1.0 / ::Math::PI).to_f32
        denom = ::Math.max(1, dim - 1).to_f32

        Dir.mkdir_p(out_dir)
        results = Array(Tuple(String, ConditionedInfo)).new(6)

        6.times do |face|
          face_rgba = Bytes.new(dim * dim * 4)
          dim.times do |py|
            t = 1.0_f32 - 2.0_f32 * (py.to_f32 / denom)
            dim.times do |px|
              s = 2.0_f32 * (px.to_f32 / denom) - 1.0_f32
              dx, dy, dz = case face
                           when 0 then {-1.0_f32, t, -s}
                           when 1 then {1.0_f32, t, s}
                           when 2 then {-s, t, 1.0_f32}
                           when 3 then {s, t, -1.0_f32}
                           when 4 then {t, 1.0_f32, -s}
                           else        {-t, -1.0_f32, -s}
                           end

              inv_len = 1.0_f32 / ::Math.sqrt((dx * dx + dy * dy + dz * dz).to_f64).to_f32
              ndx = dx * inv_len
              ndy = (dy * inv_len).clamp(-1.0_f32, 1.0_f32)
              ndz = dz * inv_len

              # Rotate lookup ray by -yaw_rad around +Y (matching Godot Environment.sky_rotation.y)
              rx = cos_y * ndx - sin_y * ndz
              rz = sin_y * ndx + cos_y * ndz

              u = ::Math.atan2(rx.to_f64, (-rz).to_f64).to_f32 * inv_two_pi + 0.5_f32
              u -= u.floor
              v = (::Math.acos(ndy.to_f64).to_f32 * inv_pi).clamp(0.0_f32, 1.0_f32)

              dst = (py * dim + px) << 2
              if nearest_sample
                nx = (u * dec_w.to_f32).floor.to_i % dec_w
                nx += dec_w if nx < 0
                ny = (v * dec_h.to_f32).floor.to_i.clamp(0, dec_h - 1)
                so = (ny * dec_w + nx) << 2
                face_rgba[dst] = pano[so]
                face_rgba[dst + 1] = pano[so + 1]
                face_rgba[dst + 2] = pano[so + 2]
                face_rgba[dst + 3] = 255_u8
              else
                # Bilinear sample from decoded equirectangular RGBA (wrap X, clamp Y)
                fx = u * dec_w.to_f32 - 0.5_f32
                fy = (v * (dec_h - 1).to_f32).clamp(0.0_f32, (dec_h - 1).to_f32)
                x0 = fx.floor.to_i
                tx = fx - x0.to_f32
                x0_w = x0 % dec_w
                x0_w += dec_w if x0_w < 0
                x1_w = (x0_w + 1) % dec_w

                y0 = fy.floor.to_i.clamp(0, dec_h - 1)
                y1 = ::Math.min(dec_h - 1, y0 + 1)
                ty = fy - y0.to_f32

                o00 = (y0 * dec_w + x0_w) << 2
                o10 = (y0 * dec_w + x1_w) << 2
                o01 = (y1 * dec_w + x0_w) << 2
                o11 = (y1 * dec_w + x1_w) << 2

                3.times do |ch|
                  c0 = pano[o00 + ch].to_f32 + (pano[o10 + ch].to_f32 - pano[o00 + ch].to_f32) * tx
                  c1 = pano[o01 + ch].to_f32 + (pano[o11 + ch].to_f32 - pano[o01 + ch].to_f32) * tx
                  face_rgba[dst + ch] = (c0 + (c1 - c0) * ty).round.clamp(0.0_f32, 255.0_f32).to_u8
                end
                face_rgba[dst + 3] = 255_u8
              end
            end
          end

          tex, translucent = quantize_psmt8_adaptive(face_rgba, dim, dim)
          fn = "#{prefix}#{face}.cbt"
          File.write(File.join(out_dir, fn), tex.to_cbt)
          results << {fn, ConditionedInfo.new(dim, dim, dim, dim, tex.vram_bytes, translucent)}
        end

        results
      end

      private def self.decode_and_resample_pure_crystal(
        input_path : String,
        dst_w : Int32,
        dst_h : Int32,
        fit_mode : FitMode,
        crop : CropRect?,
        nearest_scale : Bool,
      ) : Bytes
        out = Bytes.new(dst_w * dst_h * 4, 0_u8)
        return Bytes.new(dst_w * dst_h * 4, 255_u8) unless File.file?(input_path)

        raw_file = File.read(input_path).to_slice
        src_tex = if raw_file.size >= 8 && raw_file[0, 8] == Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
                    ImageImporter.import_png(raw_file) rescue nil
                  elsif raw_file.size >= 2 && raw_file[0] == 0x42_u8 && raw_file[1] == 0x4D_u8
                    ImageImporter.import_bmp(raw_file) rescue nil
                  else
                    nil
                  end
        return Bytes.new(dst_w * dst_h * 4, 255_u8) unless src_tex

        sw = src_tex.width
        sh = src_tex.height
        sp = src_tex.pixels
        cx = crop ? crop.x.clamp(0, sw - 1) : 0
        cy = crop ? crop.y.clamp(0, sh - 1) : 0
        cw = crop ? crop.width.clamp(1, sw - cx) : sw
        ch = crop ? crop.height.clamp(1, sh - cy) : sh

        target_x0 = 0
        target_y0 = 0
        target_w = dst_w
        target_h = dst_h
        if fit_mode == FitMode::ContainPad
          scale = ::Math.min(dst_w.to_f32 / cw.to_f32, dst_h.to_f32 / ch.to_f32)
          target_w = ::Math.max(1, (cw.to_f32 * scale).round.to_i)
          target_h = ::Math.max(1, (ch.to_f32 * scale).round.to_i)
          target_x0 = (dst_w - target_w) // 2
          target_y0 = (dst_h - target_h) // 2
        end

        target_h.times do |ty|
          dy = target_y0 + ty
          next if dy < 0 || dy >= dst_h
          fy = ((ty.to_f32 + 0.5_f32) * ch.to_f32 / target_h.to_f32) - 0.5_f32
          target_w.times do |tx|
            dx = target_x0 + tx
            next if dx < 0 || dx >= dst_w
            fx = ((tx.to_f32 + 0.5_f32) * cw.to_f32 / target_w.to_f32) - 0.5_f32
            doff = (dy * dst_w + dx) << 2

            if nearest_scale
              sx = (cx + (tx * cw) // target_w).clamp(0, sw - 1)
              sy = (cy + (ty * ch) // target_h).clamp(0, sh - 1)
              soff = (sy * sw + sx) << 2
              out[doff] = sp[soff]
              out[doff + 1] = sp[soff + 1]
              out[doff + 2] = sp[soff + 2]
              out[doff + 3] = sp[soff + 3]
            else
              ix0 = fx.floor.to_i
              iy0 = fy.floor.to_i
              wx = fx - ix0.to_f32
              wy = fy - iy0.to_f32
              sx0 = (cx + ix0.clamp(0, cw - 1)).clamp(0, sw - 1)
              sx1 = (cx + (ix0 + 1).clamp(0, cw - 1)).clamp(0, sw - 1)
              sy0 = (cy + iy0.clamp(0, ch - 1)).clamp(0, sh - 1)
              sy1 = (cy + (iy0 + 1).clamp(0, ch - 1)).clamp(0, sh - 1)
              o00 = (sy0 * sw + sx0) << 2
              o10 = (sy0 * sw + sx1) << 2
              o01 = (sy1 * sw + sx0) << 2
              o11 = (sy1 * sw + sx1) << 2
              4.times do |c|
                top = sp[o00 + c].to_f32 * (1.0_f32 - wx) + sp[o10 + c].to_f32 * wx
                bot = sp[o01 + c].to_f32 * (1.0_f32 - wx) + sp[o11 + c].to_f32 * wx
                out[doff + c] = (top * (1.0_f32 - wy) + bot * wy).round.clamp(0.0_f32, 255.0_f32).to_u8
              end
            end
          end
        end
        out
      end

      private def self.sample_gradient(
        stops : Array(Tuple(Float32, StaticArray(UInt8, 4))),
        t : Float32,
      ) : StaticArray(UInt8, 4)
        return stops[0][1] if stops.size == 1 || t <= stops[0][0]
        last = stops.size - 1
        return stops[last][1] if t >= stops[last][0]

        (0...last).each do |i|
          t0, c0 = stops[i]
          t1, c1 = stops[i + 1]
          if t >= t0 && t <= t1
            span = t1 - t0
            f = span > 0.0001_f32 ? ((t - t0) / span) : 0.0_f32
            return StaticArray[
              (c0[0].to_f32 + (c1[0].to_f32 - c0[0].to_f32) * f).round.clamp(0.0_f32, 255.0_f32).to_u8,
              (c0[1].to_f32 + (c1[1].to_f32 - c0[1].to_f32) * f).round.clamp(0.0_f32, 255.0_f32).to_u8,
              (c0[2].to_f32 + (c1[2].to_f32 - c0[2].to_f32) * f).round.clamp(0.0_f32, 255.0_f32).to_u8,
              (c0[3].to_f32 + (c1[3].to_f32 - c0[3].to_f32) * f).round.clamp(0.0_f32, 255.0_f32).to_u8,
            ]
          end
        end
        stops[last][1]
      end
    end
  end
end
