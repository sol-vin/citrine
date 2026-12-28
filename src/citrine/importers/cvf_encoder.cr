require "io/memory"
require "json"
require "./image_importer"
require "./sound_importer"
require "./cas_encoder"

module Citrine
  module Importers
    # Encodes, decodes, and verifies PlayStation 2 `CVF1` and `CVF2` (Citrine Video Format)
    # sector-interleaved video + SPU2 ADPCM audio streams.
    #
    # - `CVF1`: Legacy fixed-stride `PSMT8` + CSM1 CLUT + mono ADPCM container (preserved for backwards compatibility).
    # - `CVF2`: Variable-sector `PSMCT16` (32,768-color RGB5551 + 4x4 ordered Bayer dithering) SWAR 4x4 block
    #   + temporal P-frame delta codec (`SKIP` / `FLAT` / `CCC4` / `RAW16`), GOP keyframe LBA seek index,
    #   exact rational `fps_num/fps_den`, and continuous 4-block-aligned True Stereo SPU2 ADPCM slices.
    module CvfEncoder
      SECTOR_SIZE    = 2048
      MAGIC          = "CVF1"
      FRAME_MAGIC    = "FRAM"
      MAGIC_V2       = "CVF2"
      FRAME_MAGIC_V2 = "FRM2"

      FLAG_HAS_AUDIO = 0x0001_u16
      FLAG_LOOP      = 0x0002_u16
      FLAG_STEREO    = 0x0004_u16
      FLAG_DITHERED  = 0x0008_u16

      FRAME_FLAG_KEYFRAME = 0x0001_u16
      CODEC_CCC16_SWAR    =    0x01_u8

      # Classic 4x4 Bayer ordered dither thresholds (`B_16 * 16 + 8`, range `8..248`, mean `128`)
      # Exact 1-LSB sub-step dithering in `(c8 * 31 + thresh) // 255`: pure 0 -> 0, pure 255 -> 31 (noiseless black/white!).
      BAYER_4X4_THRESH = StaticArray[
        8, 136, 40, 168,
        200, 72, 232, 104,
        56, 184, 24, 152,
        248, 120, 216, 88,
      ]

      # 8-step closed-loop GOP quality ladder: `{skip_sad, skip_max, flat_sad, flat_max, raw_sse}`
      QUALITY_LADDER = StaticArray[
        {4, 1, 4, 1, 18},           # 0: :ultra (~41+ dB PSNR)
        {10, 1, 8, 1, 44},          # 1: :high  (~37-39 dB PSNR)
        {18, 2, 14, 2, 96},         # 2: :balanced_hi
        {28, 2, 22, 2, 210},        # 3: :balanced
        {40, 3, 32, 3, 480},        # 4: :dvd_film (fits 3h 24fps film on single DVD-5)
        {56, 4, 46, 3, 1200},       # 5: :long_play
        {76, 5, 64, 4, 9_999_999},  # 6: :extended_play (disables 32B RAW16 blocks)
        {104, 6, 88, 5, 9_999_999}, # 7: :max_compress
      ]

      struct CvfHeader
        property version : UInt16
        property flags : UInt16
        property width : UInt16
        property height : UInt16
        property fps : UInt16
        property psm : UInt8
        property tw_th : UInt8
        property frame_count : UInt32
        property sectors_per_frame : UInt16
        property audio_pitch_reg : UInt16
        property audio_slot_bytes : UInt32
        property pixel_bytes : UInt32
        property clut_bytes : UInt32

        def initialize(
          @version : UInt16,
          @flags : UInt16,
          @width : UInt16,
          @height : UInt16,
          @fps : UInt16,
          @psm : UInt8,
          @tw_th : UInt8,
          @frame_count : UInt32,
          @sectors_per_frame : UInt16,
          @audio_pitch_reg : UInt16,
          @audio_slot_bytes : UInt32,
          @pixel_bytes : UInt32,
          @clut_bytes : UInt32,
        )
        end
      end

      struct Cvf2IndexEntry
        include JSON::Serializable

        property sector_offset : UInt32
        property frame_index : UInt32
        property audio_block_index : UInt32
        property packet_sectors : UInt16
        property flags : UInt16

        def initialize(
          @sector_offset : UInt32,
          @frame_index : UInt32,
          @audio_block_index : UInt32,
          @packet_sectors : UInt16,
          @flags : UInt16 = FRAME_FLAG_KEYFRAME,
        )
        end
      end

      struct Cvf2Header
        include JSON::Serializable

        property version : UInt16
        property flags : UInt16
        property width : UInt16
        property height : UInt16
        property fps_num : UInt32
        property fps_den : UInt32
        property frame_count : UInt32
        property total_sectors : UInt32
        property index_start_sector : UInt32
        property index_entry_count : UInt32
        property data_start_sector : UInt32
        property audio_sample_rate : UInt32
        property audio_pitch_reg : UInt16
        property audio_channels : UInt16
        property total_audio_blocks_per_ch : UInt32
        property max_packet_sectors : UInt16
        property gop_frames : UInt16
        property duration_ms : UInt32
        property codec_id : UInt8
        property psm : UInt8
        property aspect_num : UInt8
        property aspect_den : UInt8
        property first_packet_sectors : UInt16

        def initialize(
          @version : UInt16,
          @flags : UInt16,
          @width : UInt16,
          @height : UInt16,
          @fps_num : UInt32,
          @fps_den : UInt32,
          @frame_count : UInt32,
          @total_sectors : UInt32,
          @index_start_sector : UInt32,
          @index_entry_count : UInt32,
          @data_start_sector : UInt32,
          @audio_sample_rate : UInt32,
          @audio_pitch_reg : UInt16,
          @audio_channels : UInt16,
          @total_audio_blocks_per_ch : UInt32,
          @max_packet_sectors : UInt16,
          @gop_frames : UInt16,
          @duration_ms : UInt32,
          @codec_id : UInt8 = CODEC_CCC16_SWAR,
          @psm : UInt8 = GSColorFormat::PSMCT16.value,
          @aspect_num : UInt8 = 16_u8,
          @aspect_den : UInt8 = 9_u8,
          @first_packet_sectors : UInt16 = 1_u16,
        )
        end

        def fps_f64 : Float64
          @fps_den > 0_u32 ? (@fps_num.to_f64 / @fps_den.to_f64) : 24.0
        end

        def stereo? : Bool
          (@flags & FLAG_STEREO) != 0_u16 && @audio_channels == 2_u16
        end

        def has_audio? : Bool
          (@flags & FLAG_HAS_AUDIO) != 0_u16 && @audio_channels > 0_u16
        end

        def byte_size : UInt64
          @total_sectors.to_u64 * SECTOR_SIZE.to_u64
        end
      end

      struct Cvf2EncodeConfig
        property width : Int32
        property height : Int32
        property fps_num : Int32
        property fps_den : Int32
        property audio_rate : Int32
        property audio_channels : Int32
        property audio_stream_index : Int32
        property loop_video : Bool
        property dither : Bool
        property gop_frames : Int32
        property quality : Symbol
        property target_max_bytes : UInt64
        property aspect_num : UInt8
        property aspect_den : UInt8
        property workers : Int32
        property worker_exe : String?
        property start_sec : Float64
        property duration_sec : Float64?

        def initialize(
          @width : Int32 = 384,
          @height : Int32 = 288,
          @fps_num : Int32 = 24,
          @fps_den : Int32 = 1,
          @audio_rate : Int32 = 24_000,
          @audio_channels : Int32 = 2,
          @audio_stream_index : Int32 = -1,
          @loop_video : Bool = false,
          @dither : Bool = true,
          @gop_frames : Int32 = 24,
          @quality : Symbol = :auto,
          @target_max_bytes : UInt64 = 3_950_000_000_u64,
          @aspect_num : UInt8 = 16_u8,
          @aspect_den : UInt8 = 9_u8,
          @workers : Int32 = 1,
          @worker_exe : String? = nil,
          @start_sec : Float64 = 0.0,
          @duration_sec : Float64? = nil,
        )
        end
      end

      struct Cvf2AccuracyReport
        getter header : Cvf2Header
        getter keyframes_verified : Int32
        getter frames_sampled : Int32
        getter mean_psnr_db : Float64
        getter min_psnr_db : Float64
        getter video_duration_sec : Float64
        getter audio_duration_sec : Float64
        getter av_drift_ms : Float64
        getter index_monotonic : Bool
        getter packet_chain_valid : Bool

        def initialize(
          @header : Cvf2Header,
          @keyframes_verified : Int32,
          @frames_sampled : Int32,
          @mean_psnr_db : Float64,
          @min_psnr_db : Float64,
          @video_duration_sec : Float64,
          @audio_duration_sec : Float64,
          @av_drift_ms : Float64,
          @index_monotonic : Bool,
          @packet_chain_valid : Bool,
        )
        end
      end

      def self.ceil_log2(val : Int32) : UInt8
        p = 0_u8
        n = 1
        while n < val && p < 10_u8
          n <<= 1
          p += 1_u8
        end
        p
      end

      def self.align16_dim(val : Int32, min_v : Int32 = 16, max_v : Int32 = 512) : Int32
        (((val + 8) // 16) * 16).clamp(min_v, max_v)
      end

      # ========================================================================
      # Bit-Exact SWAR RGB5551 Interpolation (Identical to R5900 `Citrine_VideoDecodeCvf2`)
      # ========================================================================
      @[AlwaysInline]
      def self.swar_interp_p1(c0 : UInt16, c1 : UInt16) : UInt16
        rb0 = c0.to_u32 & 0x7C1F_u32
        rb1 = c1.to_u32 & 0x7C1F_u32
        g0 = c0.to_u32 & 0x03E0_u32
        g1 = c1.to_u32 & 0x03E0_u32
        rb = ((rb0 &* 3_u32 &+ rb1 &+ 0x0802_u32) >> 2) & 0x7C1F_u32
        g = ((g0 &* 3_u32 &+ g1 &+ 0x0040_u32) >> 2) & 0x03E0_u32
        (0x8000_u32 | rb | g).to_u16
      end

      @[AlwaysInline]
      def self.swar_interp_p2(c0 : UInt16, c1 : UInt16) : UInt16
        rb0 = c0.to_u32 & 0x7C1F_u32
        rb1 = c1.to_u32 & 0x7C1F_u32
        g0 = c0.to_u32 & 0x03E0_u32
        g1 = c1.to_u32 & 0x03E0_u32
        rb = ((rb0 &+ rb1 &* 3_u32 &+ 0x0802_u32) >> 2) & 0x7C1F_u32
        g = ((g0 &+ g1 &* 3_u32 &+ 0x0040_u32) >> 2) & 0x03E0_u32
        (0x8000_u32 | rb | g).to_u16
      end

      @[AlwaysInline]
      def self.rgb888_to_psmct16(r8 : Int32, g8 : Int32, b8 : Int32, bayer_thresh : Int32 = 127) : UInt16
        r5 = (r8.clamp(0, 255) &* 31 &+ bayer_thresh) // 255
        g5 = (g8.clamp(0, 255) &* 31 &+ bayer_thresh) // 255
        b5 = (b8.clamp(0, 255) &* 31 &+ bayer_thresh) // 255
        (0x8000 | (b5 << 10) | (g5 << 5) | r5).to_u16
      end

      @[AlwaysInline]
      def self.psmct16_to_rgb888(c : UInt16) : Tuple(Int32, Int32, Int32)
        r5 = (c.to_i32) & 0x1F
        g5 = (c.to_i32 >> 5) & 0x1F
        b5 = (c.to_i32 >> 10) & 0x1F
        {(r5 << 3) | (r5 >> 2), (g5 << 3) | (g5 >> 2), (b5 << 3) | (b5 >> 2)}
      end

      # Converts an `rgb24` frame (`width * height * 3` bytes) into `PSMCT16` (`Slice(UInt16)`) with optional 4x4 Bayer dithering.
      def self.quantize_rgb24_to_psmct16!(
        rgb24 : Bytes,
        dst_u16 : Slice(UInt16),
        width : Int32,
        height : Int32,
        dither : Bool = true,
      ) : Nil
        y = 0
        src_i = 0
        dst_i = 0
        while y < height
          dy_base = (y & 3) << 2
          x = 0
          while x < width
            th = dither ? BAYER_4X4_THRESH.unsafe_fetch(dy_base | (x & 3)) : 127
            r = rgb24.unsafe_fetch(src_i).to_i32
            g = rgb24.unsafe_fetch(src_i &+ 1).to_i32
            b = rgb24.unsafe_fetch(src_i &+ 2).to_i32
            dst_u16.to_unsafe[dst_i] = rgb888_to_psmct16(r, g, b, th)
            src_i &+= 3
            dst_i &+= 1
            x &+= 1
          end
          y &+= 1
        end
      end

      # Encodes a single `PSMCT16` frame (`src_u16`) against and updating `recon_canvas` (`Slice(UInt16)`),
      # writing the compressed `CVF2` video payload into `work_buf` and returning its exact byte length.
      def self.encode_cvf2_frame_into(
        src_u16 : Slice(UInt16),
        recon_canvas : Slice(UInt16),
        width : Int32,
        height : Int32,
        is_keyframe : Bool,
        q_level : Int32,
        work_buf : Bytes,
      ) : Int32
        bw = width >> 2
        bh = height >> 2
        total_blocks = bw * bh
        tag_bytes = ((total_blocks + 15) >> 4) << 2
        work_buf[0, tag_bytes].fill(0_u8)

        skip_sad_lim, skip_max_lim, flat_sad_lim, flat_max_lim, raw_sse_lim = QUALITY_LADDER[q_level.clamp(0, 7)]

        data_pos = tag_bytes
        b_idx = 0

        blk_c = uninitialized StaticArray(UInt16, 16)
        blk_r = uninitialized StaticArray(Int32, 16)
        blk_g = uninitialized StaticArray(Int32, 16)
        blk_b = uninitialized StaticArray(Int32, 16)
        pal_c = uninitialized StaticArray(UInt16, 4)
        pal_r = uninitialized StaticArray(Int32, 4)
        pal_g = uninitialized StaticArray(Int32, 4)
        pal_b = uninitialized StaticArray(Int32, 4)

        by = 0
        while by < bh
          row0_off = (by << 2) * width
          bx = 0
          while bx < bw
            base_px = row0_off + (bx << 2)

            # Gather 4x4 source block & measure temporal delta against recon_canvas
            temp_sad = 0
            temp_max = 0
            sum_r = 0
            sum_g = 0
            sum_b = 0
            min_r = 31; max_r = 0
            min_g = 31; max_g = 0
            min_b = 31; max_b = 0

            k = 0
            ry = 0
            while ry < 4
              roff = base_px + ry * width
              rx = 0
              while rx < 4
                sc = src_u16.unsafe_fetch(roff + rx)
                blk_c.to_unsafe[k] = sc
                sr = sc.to_i32 & 0x1F
                sg = (sc.to_i32 >> 5) & 0x1F
                sb = (sc.to_i32 >> 10) & 0x1F
                blk_r.to_unsafe[k] = sr
                blk_g.to_unsafe[k] = sg
                blk_b.to_unsafe[k] = sb

                sum_r &+= sr
                sum_g &+= sg
                sum_b &+= sb
                min_r = sr if sr < min_r; max_r = sr if sr > max_r
                min_g = sg if sg < min_g; max_g = sg if sg > max_g
                min_b = sb if sb < min_b; max_b = sb if sb > max_b

                unless is_keyframe
                  pc = recon_canvas.unsafe_fetch(roff + rx)
                  dr = (sr &- (pc.to_i32 & 0x1F)).abs
                  dg = (sg &- ((pc.to_i32 >> 5) & 0x1F)).abs
                  db = (sb &- ((pc.to_i32 >> 10) & 0x1F)).abs
                  temp_sad &+= dr &+ (dg << 1) &+ db
                  m = dr > dg ? dr : dg
                  m = db if db > m
                  temp_max = m if m > temp_max
                end

                k &+= 1
                rx &+= 1
              end
              ry &+= 1
            end

            # Project 4x4 block along its dominant RGB bounding-box diagonal (handles isoluminant chroma edges too!)
            ax_r = (max_r &- min_r)
            ax_g = (max_g &- min_g) << 1
            ax_b = (max_b &- min_b)
            if (ax_r | ax_g | ax_b) == 0
              c_min = blk_c.unsafe_fetch(0)
              c_max = c_min
            else
              min_proj = Int32::MAX
              max_proj = Int32::MIN
              c_min = blk_c.unsafe_fetch(0)
              c_max = c_min
              pk = 0
              while pk < 16
                pr = blk_r.unsafe_fetch(pk) &* ax_r &+ blk_g.unsafe_fetch(pk) &* ax_g &+ blk_b.unsafe_fetch(pk) &* ax_b
                if pr < min_proj
                  min_proj = pr
                  c_min = blk_c.unsafe_fetch(pk)
                end
                if pr > max_proj
                  max_proj = pr
                  c_max = blk_c.unsafe_fetch(pk)
                end
                pk &+= 1
              end
            end

            tag = 0_u8

            # Mode 00: Temporal SKIP (0 bytes)
            if !is_keyframe && temp_sad <= skip_sad_lim && temp_max <= skip_max_lim
              tag = 0_u8
            else
              # Check Mode 01: FLAT (2 bytes)
              avg_r = (sum_r &+ 8) >> 4
              avg_g = (sum_g &+ 8) >> 4
              avg_b = (sum_b &+ 8) >> 4
              flat_sad = 0
              flat_max = 0
              k = 0
              while k < 16
                dr = (blk_r.unsafe_fetch(k) &- avg_r).abs
                dg = (blk_g.unsafe_fetch(k) &- avg_g).abs
                db = (blk_b.unsafe_fetch(k) &- avg_b).abs
                flat_sad &+= dr &+ (dg << 1) &+ db
                m = dr > dg ? dr : dg
                m = db if db > m
                flat_max = m if m > flat_max
                k &+= 1
              end

              if c_min == c_max || (flat_sad <= flat_sad_lim && flat_max <= flat_max_lim)
                tag = 1_u8
                flat_c = (0x8000 | (avg_b << 10) | (avg_g << 5) | avg_r).to_u16
                work_buf.to_unsafe[data_pos] = (flat_c & 0xFF_u16).to_u8
                work_buf.to_unsafe[data_pos &+ 1] = ((flat_c >> 8) & 0xFF_u16).to_u8
                data_pos &+= 2

                ry = 0
                while ry < 4
                  roff = base_px + ry * width
                  recon_canvas.to_unsafe[roff] = flat_c
                  recon_canvas.to_unsafe[roff &+ 1] = flat_c
                  recon_canvas.to_unsafe[roff &+ 2] = flat_c
                  recon_canvas.to_unsafe[roff &+ 3] = flat_c
                  ry &+= 1
                end
              else
                # Evaluate Mode 10: CCC4 (8 bytes SWAR 4-color interpolation)
                p1 = swar_interp_p1(c_min, c_max)
                p2 = swar_interp_p2(c_min, c_max)
                pal_c.to_unsafe[0] = c_min
                pal_c.to_unsafe[1] = p1
                pal_c.to_unsafe[2] = p2
                pal_c.to_unsafe[3] = c_max

                pi = 0
                while pi < 4
                  pc = pal_c.unsafe_fetch(pi).to_i32
                  pal_r.to_unsafe[pi] = pc & 0x1F
                  pal_g.to_unsafe[pi] = (pc >> 5) & 0x1F
                  pal_b.to_unsafe[pi] = (pc >> 10) & 0x1F
                  pi &+= 1
                end

                idx_word = 0_u32
                ccc_sse = 0
                k = 0
                while k < 16
                  sr = blk_r.unsafe_fetch(k)
                  sg = blk_g.unsafe_fetch(k)
                  sb = blk_b.unsafe_fetch(k)
                  best_p = 0_u32
                  best_d = Int32::MAX
                  pi = 0
                  while pi < 4
                    dr = sr &- pal_r.unsafe_fetch(pi)
                    dg = sg &- pal_g.unsafe_fetch(pi)
                    db = sb &- pal_b.unsafe_fetch(pi)
                    d = dr &* dr &+ ((dg &* dg) << 1) &+ db &* db
                    if d < best_d
                      best_d = d
                      best_p = pi.to_u32
                      break if d == 0
                    end
                    pi &+= 1
                  end
                  ccc_sse &+= best_d
                  idx_word |= (best_p << (k << 1))
                  k &+= 1
                end

                if ccc_sse <= raw_sse_lim
                  tag = 2_u8
                  IO::ByteFormat::LittleEndian.encode(c_min, work_buf[data_pos, 2])
                  IO::ByteFormat::LittleEndian.encode(c_max, work_buf[data_pos &+ 2, 2])
                  IO::ByteFormat::LittleEndian.encode((idx_word & 0xFFFF_u32).to_u16, work_buf[data_pos &+ 4, 2])
                  IO::ByteFormat::LittleEndian.encode(((idx_word >> 16) & 0xFFFF_u32).to_u16, work_buf[data_pos &+ 6, 2])
                  data_pos &+= 8

                  k = 0
                  ry = 0
                  while ry < 4
                    roff = base_px + ry * width
                    rx = 0
                    while rx < 4
                      sel = (idx_word >> (k << 1)) & 3_u32
                      recon_canvas.to_unsafe[roff + rx] = pal_c.unsafe_fetch(sel.to_i32)
                      k &+= 1
                      rx &+= 1
                    end
                    ry &+= 1
                  end
                else
                  # Mode 11: RAW16 (32 bytes lossless 16 x u16)
                  tag = 3_u8
                  k = 0
                  ry = 0
                  while ry < 4
                    roff = base_px + ry * width
                    rx = 0
                    while rx < 4
                      sc = blk_c.unsafe_fetch(k)
                      recon_canvas.to_unsafe[roff + rx] = sc
                      IO::ByteFormat::LittleEndian.encode(sc, work_buf[data_pos, 2])
                      data_pos &+= 2
                      k &+= 1
                      rx &+= 1
                    end
                    ry &+= 1
                  end
                end
              end
            end

            if tag != 0_u8
              t_byte = b_idx >> 2
              t_shift = (b_idx & 3) << 1
              work_buf.to_unsafe[t_byte] = work_buf.unsafe_fetch(t_byte) | (tag << t_shift)
            end

            b_idx &+= 1
            bx &+= 1
          end
          by &+= 1
        end

        data_pos
      end

      # Pure-Crystal bit-exact reference decoder matching `Citrine_VideoDecodeCvf2` on MIPS R5900.
      def self.decode_cvf2_frame!(
        canvas : Slice(UInt16),
        width : Int32,
        height : Int32,
        payload : Bytes,
      ) : Bool
        return false if payload.empty? || width <= 0 || height <= 0 || canvas.size < width * height
        bw = width >> 2
        bh = height >> 2
        total_blocks = bw * bh
        tag_bytes = ((total_blocks + 15) >> 4) << 2
        return false if payload.size < tag_bytes

        data_pos = tag_bytes
        b_idx = 0
        pal = uninitialized StaticArray(UInt16, 4)

        by = 0
        while by < bh
          row0_off = (by << 2) * width
          bx = 0
          while bx < bw
            base_px = row0_off + (bx << 2)
            tag = (payload.unsafe_fetch(b_idx >> 2) >> ((b_idx & 3) << 1)) & 3_u8

            case tag
            when 0_u8
              # SKIP: leave canvas untouched
            when 1_u8
              return false if data_pos + 2 > payload.size
              c = IO::ByteFormat::LittleEndian.decode(UInt16, payload[data_pos, 2])
              data_pos &+= 2
              ry = 0
              while ry < 4
                roff = base_px + ry * width
                canvas.to_unsafe[roff] = c
                canvas.to_unsafe[roff &+ 1] = c
                canvas.to_unsafe[roff &+ 2] = c
                canvas.to_unsafe[roff &+ 3] = c
                ry &+= 1
              end
            when 2_u8
              return false if data_pos + 8 > payload.size
              c0 = IO::ByteFormat::LittleEndian.decode(UInt16, payload[data_pos, 2])
              c1 = IO::ByteFormat::LittleEndian.decode(UInt16, payload[data_pos &+ 2, 2])
              idx_lo = IO::ByteFormat::LittleEndian.decode(UInt16, payload[data_pos &+ 4, 2]).to_u32
              idx_hi = IO::ByteFormat::LittleEndian.decode(UInt16, payload[data_pos &+ 6, 2]).to_u32
              data_pos &+= 8
              idx_word = idx_lo | (idx_hi << 16)

              pal.to_unsafe[0] = c0
              pal.to_unsafe[1] = swar_interp_p1(c0, c1)
              pal.to_unsafe[2] = swar_interp_p2(c0, c1)
              pal.to_unsafe[3] = c1

              ry = 0
              while ry < 4
                roff = base_px + ry * width
                rx = 0
                while rx < 4
                  px_c = pal.unsafe_fetch((idx_word & 3_u32).to_i32)
                  idx_word >>= 2
                  canvas.to_unsafe[roff + rx] = px_c
                  rx &+= 1
                end
                ry &+= 1
              end
            else
              return false if data_pos + 32 > payload.size
              ry = 0
              while ry < 4
                roff = base_px + ry * width
                rx = 0
                while rx < 4
                  c = IO::ByteFormat::LittleEndian.decode(UInt16, payload[data_pos, 2])
                  data_pos &+= 2
                  canvas.to_unsafe[roff + rx] = c
                  rx &+= 1
                end
                ry &+= 1
              end
            end

            b_idx &+= 1
            bx &+= 1
          end
          by &+= 1
        end
        true
      end

      # Computes Peak Signal-to-Noise Ratio (dB) between two `PSMCT16` or `RGB24` frames.
      def self.compute_psnr_rgb24_vs_psmct16(rgb24 : Bytes, decoded_u16 : Slice(UInt16), width : Int32, height : Int32) : Float64
        px_count = width * height
        return 99.0 if px_count <= 0
        sse = 0.0_f64
        i = 0
        while i < px_count
          r_ref = rgb24[i * 3].to_i32
          g_ref = rgb24[i * 3 + 1].to_i32
          b_ref = rgb24[i * 3 + 2].to_i32
          r_dec, g_dec, b_dec = psmct16_to_rgb888(decoded_u16[i])
          dr = (r_ref - r_dec).to_f64
          dg = (g_ref - g_dec).to_f64
          db = (b_ref - b_dec).to_f64
          sse += dr * dr + dg * dg + db * db
          i += 1
        end
        mse = sse / (px_count.to_f64 * 3.0)
        return 99.0 if mse < 1.0e-6
        10.0 * ::Math.log10((255.0 * 255.0) / mse)
      end

      def self.compute_psnr_psmct16(ref_u16 : Slice(UInt16), dec_u16 : Slice(UInt16)) : Float64
        n = ::Math.min(ref_u16.size, dec_u16.size)
        return 99.0 if n <= 0
        sse = 0.0_f64
        n.times do |i|
          r0, g0, b0 = psmct16_to_rgb888(ref_u16[i])
          r1, g1, b1 = psmct16_to_rgb888(dec_u16[i])
          dr = (r0 - r1).to_f64
          dg = (g0 - g1).to_f64
          db = (b0 - b1).to_f64
          sse += dr * dr + dg * dg + db * db
        end
        mse = sse / (n.to_f64 * 3.0)
        return 99.0 if mse < 1.0e-6
        10.0 * ::Math.log10((255.0 * 255.0) / mse)
      end

      # Encodes an in-memory array of `PSMCT32` / `PSMCT16` `TextureAsset` frames + optional `SoundAsset` into `CVF2` bytes.
      def self.encode_cvf2(
        frames : Array(TextureAsset),
        fps_num : Int32 = 24,
        fps_den : Int32 = 1,
        sound : SoundAsset? = nil,
        loop_video : Bool = false,
        quality : Int32 = 1,
        gop_frames : Int32 = 24,
        dither : Bool = true,
        aspect_num : UInt8 = 16_u8,
        aspect_den : UInt8 = 9_u8,
      ) : Bytes
        raise ArgumentError.new("CVF2 requires at least 1 frame") if frames.empty?
        w = align16_dim(frames.first.width)
        h = align16_dim(frames.first.height)
        gop = gop_frames.clamp(1, 240)

        # 1. Encode continuous mono/stereo ADPCM audio padded to 4-block (64B) alignment
        has_audio = sound != nil && sound.not_nil!.pcm_samples.size > 0
        aud_ch = 0
        aud_sr = 24_000
        aud_pitch = 0_u16
        left_blocks = Bytes.empty
        right_blocks = Bytes.empty
        total_quads = 0_u64

        if has_audio
          snd = sound.not_nil!
          aud_ch = snd.channels.clamp(1, 2)
          aud_sr = snd.sample_rate.clamp(8_000, 48_000)
          aud_pitch = ((aud_sr.to_u64 * 4096_u64 + 24_000_u64) // 48_000_u64).to_u16
          left_blocks, right_blocks = encode_sound_asset_to_channel_adpcm(snd, aud_ch)
          total_quads = (left_blocks.size // 64).to_u64
        end

        num_frames = frames.size
        est_keyframes = ((num_frames + gop - 1) // gop) + 1
        index_sectors = ((est_keyframes * 16 + SECTOR_SIZE - 1) // SECTOR_SIZE).clamp(1, 65535)
        data_start_sec = 1_u32 + index_sectors.to_u32

        out_io = IO::Memory.new
        zero_sec = Bytes.new(SECTOR_SIZE, 0_u8)
        data_start_sec.times { out_io.write(zero_sec) }

        src_u16 = Slice(UInt16).new(w * h, 0x8000_u16)
        recon_u16 = Slice(UInt16).new(w * h, 0x8000_u16)
        max_vid_work = ((w >> 2) * (h >> 2)) * 34 + 64
        work_buf = Bytes.new(max_vid_work)

        keyframes = [] of Cvf2IndexEntry
        cur_sector = data_start_sec
        max_pkt_secs = 1_u16
        first_pkt_secs = 1_u16
        prev_pkt : Bytes? = nil
        prev_is_kf = false
        prev_frame_idx = 0_u32
        prev_aud_blk_pos = 0_u32

        frames.each_with_index do |tex, fi|
          texture_to_psmct16_slice!(tex, src_u16, w, h, dither)
          is_kf = (fi % gop) == 0
          vlen = encode_cvf2_frame_into(src_u16, recon_u16, w, h, is_kf, quality, work_buf)

          q0 = ((fi.to_u64 * total_quads) // num_frames.to_u64)
          q1 = (((fi + 1).to_u64 * total_quads) // num_frames.to_u64)
          blks_this = ((q1 - q0) * 4_u64).clamp(0_u64, 256_u64).to_u16
          blk_pos = (q0 * 4_u64).to_u32

          pkt = build_frm2_packet(
            frame_index: fi.to_u32,
            is_keyframe: is_kf,
            audio_channels: aud_ch,
            audio_block_pos: blk_pos,
            audio_blocks_per_ch: blks_this,
            left_adpcm: left_blocks,
            right_adpcm: right_blocks,
            video_payload: work_buf[0, vlen]
          )
          this_secs = (pkt.size // SECTOR_SIZE).to_u16
          max_pkt_secs = this_secs if this_secs > max_pkt_secs
          first_pkt_secs = this_secs if fi == 0

          if pp = prev_pkt
            IO::ByteFormat::LittleEndian.encode(this_secs, pp[10, 2])
            if prev_is_kf
              keyframes << Cvf2IndexEntry.new(cur_sector, prev_frame_idx, prev_aud_blk_pos, (pp.size // SECTOR_SIZE).to_u16)
            end
            out_io.write(pp)
            cur_sector += (pp.size // SECTOR_SIZE).to_u32
          end

          prev_pkt = pkt
          prev_is_kf = is_kf
          prev_frame_idx = fi.to_u32
          prev_aud_blk_pos = blk_pos
        end

        if pp = prev_pkt
          IO::ByteFormat::LittleEndian.encode(0_u16, pp[10, 2])
          if prev_is_kf
            keyframes << Cvf2IndexEntry.new(cur_sector, prev_frame_idx, prev_aud_blk_pos, (pp.size // SECTOR_SIZE).to_u16)
          end
          out_io.write(pp)
          cur_sector += (pp.size // SECTOR_SIZE).to_u32
        end

        dur_ms = ((num_frames.to_f64 * fps_den.to_f64 * 1000.0) / ::Math.max(1, fps_num).to_f64).round.to_u32
        flags = 0_u16
        flags |= FLAG_HAS_AUDIO if has_audio
        flags |= FLAG_LOOP if loop_video
        flags |= FLAG_STEREO if has_audio && aud_ch == 2
        flags |= FLAG_DITHERED if dither

        hdr = Cvf2Header.new(
          version: 2_u16,
          flags: flags,
          width: w.to_u16,
          height: h.to_u16,
          fps_num: fps_num.to_u32,
          fps_den: ::Math.max(1, fps_den).to_u32,
          frame_count: num_frames.to_u32,
          total_sectors: cur_sector,
          index_start_sector: 1_u32,
          index_entry_count: keyframes.size.to_u32,
          data_start_sector: data_start_sec,
          audio_sample_rate: has_audio ? aud_sr.to_u32 : 0_u32,
          audio_pitch_reg: aud_pitch,
          audio_channels: has_audio ? aud_ch.to_u16 : 0_u16,
          total_audio_blocks_per_ch: (total_quads * 4_u64).to_u32,
          max_packet_sectors: max_pkt_secs,
          gop_frames: gop.to_u16,
          duration_ms: dur_ms,
          codec_id: CODEC_CCC16_SWAR,
          psm: GSColorFormat::PSMCT16.value,
          aspect_num: aspect_num,
          aspect_den: aspect_den,
          first_packet_sectors: first_pkt_secs
        )

        write_cvf2_header_and_index!(out_io, hdr, keyframes)
        out_io.to_slice
      end

      # Constant-memory, optionally multi-process parallel FFmpeg -> `CVF2` streaming encoder.
      # Capable of encoding 3-hour 1080p HEVC MKV films into a single DVD-5 `.cvf` in < 64 MB RAM.
      def self.encode_cvf2_from_ffmpeg(
        input_path : String,
        output_path : String,
        config : Cvf2EncodeConfig = Cvf2EncodeConfig.new,
        &progress : (Int32, Int32) -> Nil
      ) : Cvf2Header?
        return nil unless Process.find_executable("ffmpeg")
        w = align16_dim(config.width)
        h = align16_dim(config.height)
        fnum = ::Math.max(1, config.fps_num)
        fden = ::Math.max(1, config.fps_den)
        fps_f = fnum.to_f64 / fden.to_f64
        gop = config.gop_frames.clamp(1, 240)

        # Probe source duration if not explicitly bounded
        total_dur_sec = config.duration_sec || probe_duration_seconds(input_path)
        total_dur_sec = 1.0 if total_dur_sec <= 0.05
        est_total_frames = ::Math.max(1, (total_dur_sec * fps_f).round.to_i)

        Dir.mkdir_p(File.dirname(output_path))
        uid = "#{Process.pid}_#{Random::Secure.hex(4)}"
        tmp_out = "#{output_path}.tmp_#{uid}"
        tmp_aud_l = "#{output_path}.audL_#{uid}.bin"
        tmp_aud_r = "#{output_path}.audR_#{uid}.bin"
        seg_files = [] of String

        success = false
        final_hdr : Cvf2Header? = nil

        begin
          # 1. Stream-encode continuous SPU2 ADPCM audio soundtrack (1-ch or 2-ch) to flat 64B-aligned temp files
          aud_ch = config.audio_channels.clamp(0, 2)
          aud_sr = config.audio_rate.clamp(8_000, 48_000)
          total_quads = 0_u64
          if aud_ch > 0
            total_quads = stream_ffmpeg_audio_to_adpcm_files(
              input_path,
              tmp_aud_l,
              tmp_aud_r,
              sample_rate: aud_sr,
              channels: aud_ch,
              audio_stream_index: config.audio_stream_index,
              start_sec: config.start_sec,
              duration_sec: config.duration_sec
            )
            aud_ch = 0 if total_quads == 0_u64
          end

          audio_total_bytes = total_quads * 64_u64 * aud_ch.to_u64
          # Reserve sector overhead (~1.2 KB average padding/frame + header/index) when calculating video byte budget
          sector_pad_reserve = est_total_frames.to_u64 * 1152_u64 + 4_194_304_u64
          reserved = audio_total_bytes + sector_pad_reserve
          target_vid_bytes = if config.target_max_bytes > reserved + 8_388_608_u64
                               config.target_max_bytes - reserved
                             else
                               8_388_608_u64
                             end

          base_q = select_initial_quality(config.quality, w, h, est_total_frames, target_vid_bytes)

          # Reserve generous keyframe index sectors upfront so single-pass muxing never shifts data_start_sector
          max_keyframes = ((est_total_frames + gop - 1) // gop) + 256
          index_sectors = ((max_keyframes * 16 + SECTOR_SIZE - 1) // SECTOR_SIZE).clamp(1, 65535)
          data_start_sec = 1_u32 + index_sectors.to_u32

          use_parallel = config.workers > 1 && total_dur_sec >= 30.0 && config.worker_exe != nil && File.exists?(config.worker_exe.not_nil!)

          if use_parallel
            # Parallel GOP-aligned segment encoding across multiple `--release` worker processes!
            wexe = config.worker_exe.not_nil!
            gops_per_seg = ::Math.max(8, ((est_total_frames // gop) + config.workers * 2 - 1) // (config.workers * 2))
            frames_per_seg = gops_per_seg * gop
            num_segs = (est_total_frames + frames_per_seg - 1) // frames_per_seg

            seg_specs = Array(Tuple(Int32, Float64, Int32, UInt64, String)).new(num_segs)
            num_segs.times do |si|
              sf_start = si * frames_per_seg
              sf_count = (si == num_segs - 1) ? (est_total_frames + 120 - sf_start) : frames_per_seg
              s_time = config.start_sec + (sf_start.to_f64 * fden.to_f64 / fnum.to_f64)
              seg_budget = ((target_vid_bytes.to_f64 * sf_count.to_f64) / ::Math.max(1, est_total_frames).to_f64).round.to_u64
              s_file = "#{output_path}.vseg#{sprintf("%03d", si)}_#{uid}.bin"
              seg_files << s_file
              seg_specs << {si, s_time, sf_count, seg_budget, s_file}
            end

            jobs = ::Math.min(config.workers, seg_specs.size)
            cursor = 0
            done_segs = 0
            active = [] of Tuple(Int32, Process)

            while cursor < seg_specs.size || !active.empty?
              while cursor < seg_specs.size && active.size < jobs
                si, stime, scnt, sbud, sfile = seg_specs[cursor]
                cursor += 1
                max_t = config.duration_sec ? ::Math.max(0.1, (config.start_sec + config.duration_sec.not_nil!) - stime) : 0.0
                w_args = [
                  "cvf2_seg_worker",
                  input_path,
                  sfile,
                  w.to_s,
                  h.to_s,
                  fnum.to_s,
                  fden.to_s,
                  gop.to_s,
                  base_q.to_s,
                  (config.dither ? "1" : "0"),
                  sprintf("%.6f", stime),
                  scnt.to_s,
                  sbud.to_s,
                  sprintf("%.6f", max_t),
                ]
                proc = Process.new(
                  wexe,
                  w_args,
                  input: Process::Redirect::Close,
                  output: Process::Redirect::Close,
                  error: Process::Redirect::Close
                )
                active << {si, proc}
              end

              unless active.empty?
                si, proc = active.shift
                st = proc.wait
                _, stime, scnt, sbud, sfile = seg_specs[si]
                unless st.success? && File.exists?(sfile) && File.size(sfile) >= 4
                  max_t = config.duration_sec ? ::Math.max(0.1, (config.start_sec + config.duration_sec.not_nil!) - stime) : 0.0
                  ok_retry = encode_segment_to_vseg(
                    input_path, sfile, w, h, fnum, fden, gop, base_q, config.dither, stime, scnt, sbud, max_t
                  )
                  return nil unless ok_retry
                end
                done_segs += 1
                progress.call(::Math.min(est_total_frames, done_segs * frames_per_seg), est_total_frames)
              end
            end

            # Count exact total encoded frames across all `.vseg` segment headers
            actual_total_frames = 0
            seg_files.each do |sf|
              File.open(sf, "rb") do |f|
                actual_total_frames += f.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
              end
            end
            return nil if actual_total_frames <= 0

            final_hdr = mux_vseg_files_to_cvf2(
              tmp_out, seg_files, tmp_aud_l, tmp_aud_r,
              w, h, fnum, fden, gop, aud_sr, aud_ch, total_quads,
              actual_total_frames, data_start_sec, config
            )
          else
            # Single-process constant-memory streaming FFmpeg -> `.vseg` -> mux
            single_vseg = "#{output_path}.vseg_all_#{uid}.bin"
            seg_files << single_vseg
            max_t = config.duration_sec || 0.0
            ok_seg = encode_segment_to_vseg(
              input_path, single_vseg, w, h, fnum, fden, gop, base_q, config.dither,
              config.start_sec, 0, target_vid_bytes, max_t, est_total_frames
            ) do |cur_f|
              progress.call(cur_f, est_total_frames)
            end
            return nil unless ok_seg && File.exists?(single_vseg)

            actual_total_frames = File.open(single_vseg, "rb") { |f| f.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i }
            return nil if actual_total_frames <= 0

            final_hdr = mux_vseg_files_to_cvf2(
              tmp_out, [single_vseg], tmp_aud_l, tmp_aud_r,
              w, h, fnum, fden, gop, aud_sr, aud_ch, total_quads,
              actual_total_frames, data_start_sec, config
            )
          end

          success = final_hdr != nil && File.exists?(tmp_out) && File.size(tmp_out) >= (data_start_sec.to_i + 1) * SECTOR_SIZE
        ensure
          File.delete(tmp_aud_l) if File.exists?(tmp_aud_l)
          File.delete(tmp_aud_r) if File.exists?(tmp_aud_r)
          seg_files.each { |sf| File.delete(sf) if File.exists?(sf) }
          if success
            File.delete(output_path) if File.exists?(output_path)
            File.rename(tmp_out, output_path)
          else
            File.delete(tmp_out) if File.exists?(tmp_out)
          end
        end

        final_hdr
      end

      def self.encode_cvf2_from_ffmpeg(
        input_path : String,
        output_path : String,
        config : Cvf2EncodeConfig = Cvf2EncodeConfig.new,
      ) : Cvf2Header?
        encode_cvf2_from_ffmpeg(input_path, output_path, config) { |_, _| }
      end

      # Worker entry point invoked by parallel compile-time tools (`["cvf2_seg_worker", ...]`).
      def self.run_segment_worker_cli(argv : Array(String)) : Bool
        input_p = argv[0]
        out_vseg = argv[1]
        w = argv[2].to_i
        h = argv[3].to_i
        fnum = argv[4].to_i
        fden = argv[5].to_i
        gop = argv[6].to_i
        base_q = argv[7].to_i
        dither = argv[8] == "1"
        start_sec = argv[9].to_f64
        max_frames = argv[10].to_i
        budget = argv[11].to_u64
        max_dur = argv[12].to_f64
        encode_segment_to_vseg(input_p, out_vseg, w, h, fnum, fden, gop, base_q, dither, start_sec, max_frames, budget, max_dur)
      end

      # Streams raw `rgb24` frames from `ffmpeg` into a compact `.vseg` segment file (`u32 frame_count`, then `[u8 is_kf, u32 len, payload]...`).
      def self.encode_segment_to_vseg(
        input_path : String,
        out_vseg_path : String,
        w : Int32,
        h : Int32,
        fnum : Int32,
        fden : Int32,
        gop : Int32,
        base_q : Int32,
        dither : Bool,
        start_sec : Float64,
        max_frames : Int32,
        target_bytes : UInt64,
        max_dur_sec : Float64 = 0.0,
        est_frames_hint : Int32 = 0,
        &on_frame : Int32 -> Nil
      ) : Bool
        vf = "fps=#{fnum}/#{fden},scale=#{w}:#{h}:force_original_aspect_ratio=decrease:flags=bicubic,pad=#{w}:#{h}:(ow-iw)/2:(oh-ih)/2:color=0x000000"
        args = ["-nostdin", "-v", "error"]
        if start_sec > 0.001
          args << "-ss" << sprintf("%.6f", start_sec)
        end
        args << "-i" << input_path
        if max_dur_sec > 0.001
          args << "-t" << sprintf("%.6f", max_dur_sec)
        end
        if max_frames > 0
          args << "-frames:v" << max_frames.to_s
        end
        args += ["-an", "-sn", "-vf", vf, "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1"]

        rgb_buf = Bytes.new(w * h * 3)
        src_u16 = Slice(UInt16).new(w * h, 0x8000_u16)
        recon_u16 = Slice(UInt16).new(w * h, 0x8000_u16)
        work_buf = Bytes.new(((w >> 2) * (h >> 2)) * 34 + 64)

        est_frames = if max_frames > 0
                       max_frames
                     elsif est_frames_hint > 0
                       est_frames_hint
                     else
                       ::Math.max(1, ((max_dur_sec > 0.0 ? max_dur_sec : 60.0) * fnum.to_f64 / fden.to_f64).round.to_i)
                     end
        cur_q = base_q.clamp(0, 7)
        min_q = ::Math.max(0, base_q - 1)
        written_vid_bytes = 0_u64
        encoded_frames = 0

        proc = Process.new(
          "ffmpeg",
          args,
          input: Process::Redirect::Close,
          output: Process::Redirect::Pipe,
          error: Process::Redirect::Close
        )

        File.open(out_vseg_path, "wb+") do |out_f|
          out_f.write_bytes(0_u32, IO::ByteFormat::LittleEndian) # placeholder frame_count

          loop do
            break if max_frames > 0 && encoded_frames >= max_frames
            got = read_exact_or_eof(proc.output, rgb_buf)
            break if got < rgb_buf.size

            is_kf = (encoded_frames % gop) == 0
            # Adjust GOP quality dial at every keyframe after the first GOP to track target_bytes smoothly
            if is_kf && encoded_frames > 0 && target_bytes > 0_u64 && est_frames > 0
              expected_so_far = (target_bytes.to_f64 * encoded_frames.to_f64) / est_frames.to_f64
              if written_vid_bytes.to_f64 > expected_so_far * 1.12
                cur_q = (cur_q + 2).clamp(0, 7)
              elsif written_vid_bytes.to_f64 > expected_so_far * 1.03
                cur_q = (cur_q + 1).clamp(0, 7)
              elsif written_vid_bytes.to_f64 < expected_so_far * 0.82
                cur_q = (cur_q - 1).clamp(min_q, 7)
              end
            end

            quantize_rgb24_to_psmct16!(rgb_buf, src_u16, w, h, dither)
            vlen = encode_cvf2_frame_into(src_u16, recon_u16, w, h, is_kf, cur_q, work_buf)

            out_f.write_byte(is_kf ? 1_u8 : 0_u8)
            out_f.write_bytes(vlen.to_u32, IO::ByteFormat::LittleEndian)
            out_f.write(work_buf[0, vlen])

            written_vid_bytes &+= vlen.to_u64
            encoded_frames += 1
            on_frame.call(encoded_frames) if (encoded_frames & 63) == 0
          end

          out_f.seek(0)
          out_f.write_bytes(encoded_frames.to_u32, IO::ByteFormat::LittleEndian)
        end

        st = proc.wait
        (st.success? || encoded_frames > 0) && encoded_frames > 0
      end

      def self.encode_segment_to_vseg(
        input_path : String,
        out_vseg_path : String,
        w : Int32,
        h : Int32,
        fnum : Int32,
        fden : Int32,
        gop : Int32,
        base_q : Int32,
        dither : Bool,
        start_sec : Float64,
        max_frames : Int32,
        target_bytes : UInt64,
        max_dur_sec : Float64 = 0.0,
        est_frames_hint : Int32 = 0,
      ) : Bool
        encode_segment_to_vseg(input_path, out_vseg_path, w, h, fnum, fden, gop, base_q, dither, start_sec, max_frames, target_bytes, max_dur_sec, est_frames_hint) { |_| }
      end

      # Reads `CVF2` master header from the first 96+ bytes of a `.cvf` file or buffer.
      def self.read_cvf2_header(bytes : Bytes) : Cvf2Header
        raise ArgumentError.new("CVF2 header buffer too small") if bytes.size < 66
        io = IO::Memory.new(bytes)
        magic = io.read_string(4)
        raise ArgumentError.new("Invalid CVF2 magic: #{magic.inspect}") unless magic == MAGIC_V2

        ver = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        flags = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        w = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        h = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        fnum = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        fden = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        fcnt = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        tsecs = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        idx_sec = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        idx_cnt = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        dat_sec = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        asr = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        apitch = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        ach = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        ablks = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        mpkt = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        gop = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        dur_ms = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        cid = io.read_byte || CODEC_CCC16_SWAR
        psm = io.read_byte || GSColorFormat::PSMCT16.value
        anum = io.read_byte || 16_u8
        aden = io.read_byte || 9_u8
        fpkt = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)

        Cvf2Header.new(
          ver, flags, w, h, fnum, fden, fcnt, tsecs, idx_sec, idx_cnt, dat_sec,
          asr, apitch, ach, ablks, mpkt, gop, dur_ms, cid, psm, anum, aden, fpkt
        )
      end

      def self.read_cvf2_header_from_file(path : String) : Cvf2Header
        buf = Bytes.new(128)
        File.open(path, "rb") { |f| f.read_fully(buf[0, 66]) }
        read_cvf2_header(buf)
      end

      def self.read_cvf2_index_from_file(path : String, hdr : Cvf2Header? = nil) : Array(Cvf2IndexEntry)
        h = hdr || read_cvf2_header_from_file(path)
        entries = Array(Cvf2IndexEntry).new(h.index_entry_count.to_i)
        File.open(path, "rb") do |f|
          f.seek(h.index_start_sector.to_i64 * SECTOR_SIZE.to_i64)
          h.index_entry_count.times do
            sec_off = f.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
            f_idx = f.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
            a_idx = f.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
            p_secs = f.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
            fl = f.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
            entries << Cvf2IndexEntry.new(sec_off, f_idx, a_idx, p_secs, fl)
          end
        end
        entries
      end

      # Comprehensive `CVF2` container & visual accuracy verifier:
      # - Validates sector alignment, monotonic GOP keyframe LBA seek table, and `next_packet_sectors` chain
      # - Verifies A/V sample clock agreement (`|audio_dur - video_dur|`)
      # - Optionally compares decoded `CVF2` frames against source `input_video_path` via `ffmpeg` to measure real PSNR (dB)!
      def self.verify_cvf2(
        cvf_path : String,
        source_video_path : String? = nil,
        sample_keyframes : Int32 = 8,
      ) : Cvf2AccuracyReport
        fsize = File.size(cvf_path).to_u64
        raise "CVF2 file '#{cvf_path}' is not 2,048B sector-aligned (#{fsize} bytes)" unless (fsize % SECTOR_SIZE.to_u64) == 0_u64

        hdr = read_cvf2_header_from_file(cvf_path)
        raise "CVF2 total_sectors mismatch (#{hdr.total_sectors} * 2048 != #{fsize})" unless hdr.byte_size == fsize

        index = read_cvf2_index_from_file(cvf_path, hdr)
        index_ok = !index.empty? && index.first.frame_index == 0_u32 && index.first.sector_offset == hdr.data_start_sector

        prev_sec = 0_u32
        prev_fi = 0_u32
        index.each_with_index do |ent, idx|
          if idx > 0
            index_ok = false if ent.sector_offset <= prev_sec || ent.frame_index <= prev_fi
          end
          prev_sec = ent.sector_offset
          prev_fi = ent.frame_index
        end

        vid_dur = (hdr.frame_count.to_f64 * hdr.fps_den.to_f64) / ::Math.max(1_u32, hdr.fps_num).to_f64
        aud_dur = if hdr.has_audio? && hdr.audio_sample_rate > 0_u32
                    (hdr.total_audio_blocks_per_ch.to_f64 * 28.0) / hdr.audio_sample_rate.to_f64
                  else
                    vid_dur
                  end
        av_drift_ms = (vid_dur - aud_dur).abs * 1000.0

        # Sample evenly-spaced keyframes across the entire file (including near EOF past 2 GiB on feature films!)
        step = ::Math.max(1, index.size // ::Math.max(1, sample_keyframes))
        chosen = [] of Cvf2IndexEntry
        i = 0
        while i < index.size && chosen.size < sample_keyframes
          chosen << index[i]
          i += step
        end
        if !index.empty? && chosen.last != index.last
          chosen << index.last
        end

        w = hdr.width.to_i32
        h = hdr.height.to_i32
        canvas = Slice(UInt16).new(w * h, 0x8000_u16)
        pkt_buf = Bytes.new(::Math.max(1, hdr.max_packet_sectors.to_i32) * SECTOR_SIZE)
        chain_ok = true
        psnrs = [] of Float64

        vf = "scale=#{w}:#{h}:force_original_aspect_ratio=decrease:flags=bicubic,pad=#{w}:#{h}:(ow-iw)/2:(oh-ih)/2:color=0x000000"

        File.open(cvf_path, "rb") do |f|
          chosen.each do |kf|
            byte_off = kf.sector_offset.to_i64 * SECTOR_SIZE.to_i64
            read_len = kf.packet_sectors.to_i32 * SECTOR_SIZE
            if byte_off + read_len.to_i64 > fsize.to_i64 || read_len > pkt_buf.size
              chain_ok = false
              next
            end
            f.seek(byte_off)
            f.read_fully(pkt_buf[0, read_len])

            unless pkt_buf[0, 4] == FRAME_MAGIC_V2.to_slice
              chain_ok = false
              next
            end
            p_fidx = IO::ByteFormat::LittleEndian.decode(UInt32, pkt_buf[4, 4])
            p_this = IO::ByteFormat::LittleEndian.decode(UInt16, pkt_buf[8, 2])
            p_next = IO::ByteFormat::LittleEndian.decode(UInt16, pkt_buf[10, 2])
            p_flgs = IO::ByteFormat::LittleEndian.decode(UInt16, pkt_buf[12, 2])
            p_ablk = IO::ByteFormat::LittleEndian.decode(UInt16, pkt_buf[14, 2])
            p_vlen = IO::ByteFormat::LittleEndian.decode(UInt32, pkt_buf[16, 4]).to_i32

            if p_fidx != kf.frame_index || p_this != kf.packet_sectors || (p_flgs & FRAME_FLAG_KEYFRAME) == 0_u16
              chain_ok = false
              next
            end
            if (p_ablk % 4_u16) != 0_u16
              chain_ok = false
            end

            # Verify next_packet_sectors points to a valid `"FRM2"` header when not on the final frame
            if p_fidx + 1_u32 < hdr.frame_count
              if p_next == 0_u16
                chain_ok = false
              else
                next_off = (kf.sector_offset + p_this.to_u32).to_i64 * SECTOR_SIZE.to_i64
                hdr_peek = Bytes.new(16)
                f.seek(next_off)
                f.read_fully(hdr_peek)
                if hdr_peek[0, 4] != FRAME_MAGIC_V2.to_slice ||
                   IO::ByteFormat::LittleEndian.decode(UInt32, hdr_peek[4, 4]) != p_fidx + 1_u32 ||
                   IO::ByteFormat::LittleEndian.decode(UInt16, hdr_peek[8, 2]) != p_next
                  chain_ok = false
                end
              end
            end

            aud_bytes = p_ablk.to_i32 * 16 * hdr.audio_channels.to_i32
            vid_off = 32 + aud_bytes
            if vid_off + p_vlen > read_len
              chain_ok = false
              next
            end

            unless decode_cvf2_frame!(canvas, w, h, pkt_buf[vid_off, p_vlen])
              chain_ok = false
              next
            end

            if (src_p = source_video_path) && File.exists?(src_p) && Process.find_executable("ffmpeg")
              t_sec = (kf.frame_index.to_f64 * hdr.fps_den.to_f64) / ::Math.max(1_u32, hdr.fps_num).to_f64
              coarse_ss = ::Math.max(0.0, t_sec - 1.5)
              fine_ss = t_sec - coarse_ss
              ref_io = IO::Memory.new(w * h * 3)
              ff_args = ["-nostdin", "-v", "error"]
              ff_args << "-ss" << sprintf("%.6f", coarse_ss) if coarse_ss > 0.001
              ff_args << "-i" << src_p
              ff_args << "-ss" << sprintf("%.6f", fine_ss) if fine_ss > 0.0005
              ff_args += ["-vf", vf, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1"]
              st = Process.run(
                "ffmpeg",
                ff_args,
                input: Process::Redirect::Close,
                output: ref_io,
                error: Process::Redirect::Close
              ) rescue nil
              ref_slice = ref_io.to_slice
              if st && st.success? && ref_slice.size >= w * h * 3
                psnrs << compute_psnr_rgb24_vs_psmct16(ref_slice[0, w * h * 3], canvas, w, h)
              end
            end
          end
        end

        mean_psnr = psnrs.empty? ? 0.0 : (psnrs.sum / psnrs.size.to_f64)
        min_psnr = psnrs.empty? ? 0.0 : psnrs.min

        Cvf2AccuracyReport.new(
          header: hdr,
          keyframes_verified: chosen.size,
          frames_sampled: psnrs.size,
          mean_psnr_db: mean_psnr,
          min_psnr_db: min_psnr,
          video_duration_sec: vid_dur,
          audio_duration_sec: aud_dur,
          av_drift_ms: av_drift_ms,
          index_monotonic: index_ok,
          packet_chain_valid: chain_ok
        )
      end

      # ========================================================================
      # Legacy `CVF1` Encoder & Header Reader (100% Backwards-Compatible)
      # ========================================================================

      # Applies PlayStation 2 GS CSM1 256-color palette swizzling (swapping indices 8..15 and 16..23
      # in every 32-entry block) and scales alpha `0..255 -> 0..0x80` for GS `TCC=1` modulation.
      def self.swizzle_csm1_rgba(pal : Bytes) : Bytes
        out = Bytes.new(1024, 0_u8)
        count = ::Math.min(256, pal.size // 4)
        count.times do |i|
          dst_idx = (i & ~0x18) | ((i & 0x08) << 1) | ((i & 0x10) >> 1)
          src_off = i * 4
          dst_off = dst_idx * 4
          r = pal[src_off]
          g = pal[src_off + 1]
          b = pal[src_off + 2]
          a = pal[src_off + 3]
          gs_a = a == 255_u8 ? 0x80_u8 : ((a.to_u16 + 1_u16) >> 1).to_u8
          out[dst_off] = r
          out[dst_off + 1] = g
          out[dst_off + 2] = b
          out[dst_off + 3] = gs_a
        end
        out
      end

      # Encodes an array of `TextureAsset` frames and an optional `SoundAsset` soundtrack into legacy `CVF1` bytes.
      def self.encode(
        frames : Array(TextureAsset),
        fps : Int32 = 15,
        sound : SoundAsset? = nil,
        loop_video : Bool = false,
      ) : Bytes
        raise ArgumentError.new("CVF requires at least 1 frame") if frames.empty?

        first = frames.first
        w = first.width
        h = first.height
        tw = ceil_log2(w)
        th = ceil_log2(h)
        tw_th = ((tw << 4) | (th & 0x0F_u8)).to_u8

        psm = GSColorFormat::PSMT8.value
        pixel_bytes = (w * h).to_u32
        clut_bytes = 1024_u32

        has_audio = sound != nil && sound.not_nil!.pcm_samples.size > 0
        audio_blocks = Bytes.empty
        audio_pitch = 0_u16
        audio_slot_bytes = 0_u32

        if has_audio
          snd = sound.not_nil!
          sr = snd.sample_rate.clamp(8000, 48000)
          audio_pitch = ((sr.to_u64 * 4096_u64 + 24000_u64) // 48000_u64).to_u16
          audio_blocks = SoundImporter.encode_raw_blocks(snd, loop_audio: loop_video)
          total_blocks = audio_blocks.size // 16
          blocks_per_frame = ((total_blocks + frames.size - 1) // frames.size).clamp(1, 4096)
          audio_slot_bytes = (blocks_per_frame * 16).to_u32
        end

        raw_frame_bytes = 16_u32 + audio_slot_bytes + clut_bytes + ((pixel_bytes + 15_u32) & ~15_u32)
        sectors_per_frame = ((raw_frame_bytes + SECTOR_SIZE.to_u32 - 1_u32) // SECTOR_SIZE.to_u32).to_u16
        frame_stride = sectors_per_frame.to_i * SECTOR_SIZE

        flags = 0_u16
        flags |= FLAG_HAS_AUDIO if has_audio
        flags |= FLAG_LOOP if loop_video

        total_bytes = SECTOR_SIZE + frames.size * frame_stride
        io = IO::Memory.new(total_bytes)

        # 1. CVF1 Header Sector (2,048 bytes)
        io.write(MAGIC.to_slice)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(flags, IO::ByteFormat::LittleEndian)
        io.write_bytes(w.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(h.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(fps.to_u16, IO::ByteFormat::LittleEndian)
        io.write_byte(psm)
        io.write_byte(tw_th)
        io.write_bytes(frames.size.to_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(sectors_per_frame, IO::ByteFormat::LittleEndian)
        io.write_bytes(audio_pitch, IO::ByteFormat::LittleEndian)
        io.write_bytes(audio_slot_bytes, IO::ByteFormat::LittleEndian)
        io.write_bytes(pixel_bytes, IO::ByteFormat::LittleEndian)
        io.write_bytes(clut_bytes, IO::ByteFormat::LittleEndian)
        while io.pos < SECTOR_SIZE
          io.write_byte(0_u8)
        end

        # 2. Fixed-Stride Sector-Aligned Frame Records
        audio_cursor = 0
        frames.each_with_index do |raw_tex, f_idx|
          frame_start_pos = io.pos
          pal_tex = raw_tex.format == GSColorFormat::PSMT8 ? raw_tex : ImageImporter.to_psmt8(raw_tex)

          actual_audio_len = 0_u32
          if has_audio && audio_cursor < audio_blocks.size
            avail = audio_blocks.size - audio_cursor
            take = ::Math.min(avail, audio_slot_bytes.to_i)
            actual_audio_len = take.to_u32
          end

          # Frame Header (16 bytes)
          io.write(FRAME_MAGIC.to_slice)
          io.write_bytes(f_idx.to_u32, IO::ByteFormat::LittleEndian)
          io.write_bytes(actual_audio_len, IO::ByteFormat::LittleEndian)
          io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)

          # Interleaved Audio Slot (`audio_slot_bytes`)
          if audio_slot_bytes > 0
            if actual_audio_len > 0
              aud_slice = Bytes.new(actual_audio_len.to_i)
              aud_slice.copy_from(audio_blocks[audio_cursor, actual_audio_len.to_i])
              if actual_audio_len >= 16
                aud_slice[actual_audio_len.to_i - 15] |= 0x01_u8
              end
              io.write(aud_slice)
              audio_cursor += actual_audio_len.to_i
            end
            rem_aud = audio_slot_bytes.to_i - actual_audio_len.to_i
            rem_aud.times { io.write_byte(0_u8) }
          end

          # Pre-swizzled CSM1 CLUT (1,024 bytes)
          raw_pal = pal_tex.palette || Bytes.new(1024, 255_u8)
          io.write(swizzle_csm1_rgba(raw_pal))

          # 8-bit Texels (`w * h` bytes)
          if pal_tex.pixels.size >= pixel_bytes.to_i
            io.write(pal_tex.pixels[0, pixel_bytes.to_i])
          else
            io.write(pal_tex.pixels)
            (pixel_bytes.to_i - pal_tex.pixels.size).times { io.write_byte(0_u8) }
          end

          # Pad frame record to `sectors_per_frame * 2048`
          target_end = frame_start_pos + frame_stride
          while io.pos < target_end
            io.write_byte(0_u8)
          end
        end

        io.to_slice
      end

      def self.read_header(bytes : Bytes) : CvfHeader
        raise ArgumentError.new("CVF buffer too small") if bytes.size < 40
        io = IO::Memory.new(bytes)
        magic = io.read_string(4)
        raise ArgumentError.new("Invalid CVF magic: #{magic.inspect}") unless magic == MAGIC

        ver = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        flags = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        w = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        h = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        fps = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        psm = io.read_byte || 0x13_u8
        tw_th = io.read_byte || 0_u8
        fcnt = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        spf = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        apitch = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        aslot = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        pbytes = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        cbytes = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)

        CvfHeader.new(ver, flags, w, h, fps, psm, tw_th, fcnt, spf, apitch, aslot, pbytes, cbytes)
      end

      # ========================================================================
      # Private Helpers for `CVF2` Streaming & Muxing
      # ========================================================================

      private def self.select_initial_quality(
        preset : Symbol,
        w : Int32,
        h : Int32,
        est_frames : Int32,
        target_vid_bytes : UInt64,
      ) : Int32
        case preset
        when :ultra     then return 0
        when :high      then return 1
        when :balanced  then return 3
        when :dvd_film  then return 4
        when :long_play then return 5
        end

        # Auto-select initial quality dial from per-frame byte budget vs raw PSMCT16 frame size
        bytes_per_frame = target_vid_bytes.to_f64 / ::Math.max(1, est_frames).to_f64
        raw_16_bytes = (w * h * 2).to_f64
        ratio = bytes_per_frame / ::Math.max(1.0, raw_16_bytes)
        if ratio >= 0.45
          0 # :ultra
        elsif ratio >= 0.22
          1 # :high
        elsif ratio >= 0.13
          2 # :balanced_hi
        elsif ratio >= 0.085
          3 # :balanced
        elsif ratio >= 0.055
          4 # :dvd_film (~12 KB/frame @ 384x288)
        elsif ratio >= 0.038
          5 # :long_play
        else
          6 # :extended_play
        end
      end

      private def self.probe_duration_seconds(input_path : String) : Float64
        return 0.0 unless Process.find_executable("ffprobe")
        out_io = IO::Memory.new
        st = Process.run(
          "ffprobe",
          ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", input_path],
          input: Process::Redirect::Close,
          output: out_io,
          error: Process::Redirect::Close
        ) rescue nil
        return 0.0 unless st && st.success?
        doc = JSON.parse(out_io.to_s) rescue nil
        return 0.0 unless doc
        if d_s = doc.dig?("format", "duration").try(&.as_s?)
          if (v = d_s.to_f64?) && v > 0.0
            return v
          end
        end
        if streams = doc["streams"]?.try(&.as_a?)
          streams.each do |s|
            if ds = s["duration"]?.try(&.as_s?)
              if (v = ds.to_f64?) && v > 0.0
                return v
              end
            end
          end
        end
        0.0
      end

      private def self.read_exact_or_eof(io : IO, buf : Bytes) : Int32
        total = 0
        while total < buf.size
          n = io.read(buf[total, buf.size - total])
          break if n <= 0
          total += n
        end
        total
      end

      private def self.texture_to_psmct16_slice!(
        tex : TextureAsset,
        dst : Slice(UInt16),
        w : Int32,
        h : Int32,
        dither : Bool,
      ) : Nil
        dst.fill(0x8000_u16)
        copy_w = ::Math.min(w, tex.width)
        copy_h = ::Math.min(h, tex.height)
        case tex.format
        when GSColorFormat::PSMCT16
          copy_h.times do |y|
            copy_w.times do |x|
              so = (y * tex.width + x) * 2
              break if so + 2 > tex.pixels.size
              dst[y * w + x] = IO::ByteFormat::LittleEndian.decode(UInt16, tex.pixels[so, 2]) | 0x8000_u16
            end
          end
        when GSColorFormat::PSMT8
          pal = tex.palette || Bytes.new(1024, 255_u8)
          copy_h.times do |y|
            dy_base = (y & 3) << 2
            copy_w.times do |x|
              si = y * tex.width + x
              break if si >= tex.pixels.size
              pidx = tex.pixels[si].to_i32 * 4
              r = pal[pidx].to_i32
              g = pal[pidx + 1].to_i32
              b = pal[pidx + 2].to_i32
              d = dither ? BAYER_4X4_THRESH[dy_base | (x & 3)] : 127
              dst[y * w + x] = rgb888_to_psmct16(r, g, b, d)
            end
          end
        else
          # PSMCT32 RGBA
          copy_h.times do |y|
            dy_base = (y & 3) << 2
            copy_w.times do |x|
              so = (y * tex.width + x) * 4
              break if so + 4 > tex.pixels.size
              r = tex.pixels[so].to_i32
              g = tex.pixels[so + 1].to_i32
              b = tex.pixels[so + 2].to_i32
              d = dither ? BAYER_4X4_THRESH[dy_base | (x & 3)] : 127
              dst[y * w + x] = rgb888_to_psmct16(r, g, b, d)
            end
          end
        end
      end

      private def self.encode_sound_asset_to_channel_adpcm(snd : SoundAsset, channels : Int32) : Tuple(Bytes, Bytes)
        ch = channels.clamp(1, 2)
        src_ch = snd.channels.clamp(1, 2)
        frames_cnt = snd.pcm_samples.size // src_ch
        # Pad total blocks to a multiple of 4 blocks (4 * 28 = 112 PCM frames) for 64B SPU2 DMA alignment
        quads = ::Math.max(1, (frames_cnt + 111) // 112)
        total_blocks = quads * 4

        left_out = Bytes.new(total_blocks * 16, 0_u8)
        right_out = ch == 2 ? Bytes.new(total_blocks * 16, 0_u8) : Bytes.empty

        blk_l = uninitialized StaticArray(Int32, 28)
        blk_r = uninitialized StaticArray(Int32, 28)
        l_s1 = 0; l_s2 = 0
        r_s1 = 0; r_s2 = 0

        total_blocks.times do |bi|
          base_f = bi * 28
          28.times do |si|
            fi = base_f + si
            if fi < frames_cnt
              if src_ch == 2
                sl = snd.pcm_samples[fi * 2].to_i32
                sr = snd.pcm_samples[fi * 2 + 1].to_i32
                if ch == 2
                  blk_l.to_unsafe[si] = sl
                  blk_r.to_unsafe[si] = sr
                else
                  blk_l.to_unsafe[si] = (sl + sr) >> 1
                end
              else
                s = snd.pcm_samples[fi].to_i32
                blk_l.to_unsafe[si] = s
                blk_r.to_unsafe[si] = s if ch == 2
              end
            else
              blk_l.to_unsafe[si] = 0
              blk_r.to_unsafe[si] = 0 if ch == 2
            end
          end
          l_s1, l_s2 = CasEncoder.encode_adpcm_block_into(blk_l, left_out[bi * 16, 16], 0x02_u8, l_s1, l_s2)
          if ch == 2
            r_s1, r_s2 = CasEncoder.encode_adpcm_block_into(blk_r, right_out[bi * 16, 16], 0x02_u8, r_s1, r_s2)
          end
        end

        {left_out, right_out}
      end

      # Streams `s16le` PCM directly from `ffmpeg` into continuous 4-block (64B) aligned ADPCM files (`left_path`, `right_path`),
      # returning `total_quads` (`total_blocks_per_ch // 4`), or `0` if input has no audio track.
      private def self.stream_ffmpeg_audio_to_adpcm_files(
        input_path : String,
        left_path : String,
        right_path : String,
        sample_rate : Int32,
        channels : Int32,
        audio_stream_index : Int32 = -1,
        start_sec : Float64 = 0.0,
        duration_sec : Float64? = nil,
      ) : UInt64
        ch = channels.clamp(1, 2)
        args = ["-nostdin", "-v", "error"]
        if start_sec > 0.001
          args << "-ss" << sprintf("%.6f", start_sec)
        end
        args << "-i" << input_path
        if dur = duration_sec
          args << "-t" << sprintf("%.6f", dur) if dur > 0.001
        end
        if audio_stream_index >= 0
          args << "-map" << "0:#{audio_stream_index}"
        end
        args += ["-vn", "-sn", "-ac", ch.to_s, "-ar", sample_rate.to_s, "-f", "s16le", "-acodec", "pcm_s16le", "pipe:1"]

        # Read in chunks of 256 quads = 1,024 blocks = 28,672 frames (`28,672 * ch * 2` PCM bytes)
        quad_batch = 256
        frames_per_quad = 112 # 4 blocks * 28 samples
        frame_bytes = ch * 2
        pcm_buf = Bytes.new(quad_batch * frames_per_quad * frame_bytes)
        adpcm_l = Bytes.new(quad_batch * 64)
        adpcm_r = Bytes.new(ch == 2 ? quad_batch * 64 : 0)

        blk_l = uninitialized StaticArray(Int32, 28)
        blk_r = uninitialized StaticArray(Int32, 28)
        l_s1 = 0; l_s2 = 0
        r_s1 = 0; r_s2 = 0
        total_quads = 0_u64

        proc = Process.new(
          "ffmpeg",
          args,
          input: Process::Redirect::Close,
          output: Process::Redirect::Pipe,
          error: Process::Redirect::Close
        )

        File.open(left_path, "wb") do |fl|
          File.open(right_path, "wb") do |fr|
            loop do
              got = read_exact_or_eof(proc.output, pcm_buf)
              got -= (got % frame_bytes)
              break if got <= 0

              pcm_frames = got // frame_bytes
              quads_here = (pcm_frames + frames_per_quad - 1) // frames_per_quad
              blocks_here = quads_here * 4

              blocks_here.times do |bi|
                base_f = bi * 28
                28.times do |si|
                  fi = base_f + si
                  if fi < pcm_frames
                    if ch == 2
                      off = fi * 4
                      blk_l.to_unsafe[si] = IO::ByteFormat::LittleEndian.decode(Int16, pcm_buf[off, 2]).to_i32
                      blk_r.to_unsafe[si] = IO::ByteFormat::LittleEndian.decode(Int16, pcm_buf[off + 2, 2]).to_i32
                    else
                      blk_l.to_unsafe[si] = IO::ByteFormat::LittleEndian.decode(Int16, pcm_buf[fi * 2, 2]).to_i32
                    end
                  else
                    blk_l.to_unsafe[si] = 0
                    blk_r.to_unsafe[si] = 0 if ch == 2
                  end
                end
                l_s1, l_s2 = CasEncoder.encode_adpcm_block_into(blk_l, adpcm_l[bi * 16, 16], 0x02_u8, l_s1, l_s2)
                if ch == 2
                  r_s1, r_s2 = CasEncoder.encode_adpcm_block_into(blk_r, adpcm_r[bi * 16, 16], 0x02_u8, r_s1, r_s2)
                end
              end

              fl.write(adpcm_l[0, blocks_here * 16])
              fr.write(adpcm_r[0, blocks_here * 16]) if ch == 2
              total_quads &+= quads_here.to_u64

              break if got < pcm_buf.size
            end
          end
        end

        proc.wait
        total_quads
      rescue
        0_u64
      end

      private def self.build_frm2_packet(
        frame_index : UInt32,
        is_keyframe : Bool,
        audio_channels : Int32,
        audio_block_pos : UInt32,
        audio_blocks_per_ch : UInt16,
        left_adpcm : Bytes,
        right_adpcm : Bytes,
        video_payload : Bytes,
      ) : Bytes
        chan_bytes = audio_blocks_per_ch.to_i32 * 16
        aud_total = audio_channels > 0 ? (chan_bytes * audio_channels) : 0
        raw_len = 32 + aud_total + video_payload.size
        secs = ((raw_len + SECTOR_SIZE - 1) // SECTOR_SIZE).clamp(1, 65535)
        pkt = Bytes.new(secs * SECTOR_SIZE, 0_u8)

        pkt[0, 4].copy_from(FRAME_MAGIC_V2.to_slice)
        IO::ByteFormat::LittleEndian.encode(frame_index, pkt[4, 4])
        IO::ByteFormat::LittleEndian.encode(secs.to_u16, pkt[8, 2])
        IO::ByteFormat::LittleEndian.encode(0_u16, pkt[10, 2]) # next_packet_sectors stamped when next frame arrives
        IO::ByteFormat::LittleEndian.encode(is_keyframe ? FRAME_FLAG_KEYFRAME : 0_u16, pkt[12, 2])
        IO::ByteFormat::LittleEndian.encode(audio_channels > 0 ? audio_blocks_per_ch : 0_u16, pkt[14, 2])
        IO::ByteFormat::LittleEndian.encode(video_payload.size.to_u32, pkt[16, 4])
        IO::ByteFormat::LittleEndian.encode(audio_block_pos, pkt[20, 4])

        cursor = 32
        if audio_channels > 0 && chan_bytes > 0
          src_off = audio_block_pos.to_i32 * 16
          if src_off + chan_bytes <= left_adpcm.size
            pkt[cursor, chan_bytes].copy_from(left_adpcm[src_off, chan_bytes])
          end
          cursor += chan_bytes
          if audio_channels == 2
            if src_off + chan_bytes <= right_adpcm.size
              pkt[cursor, chan_bytes].copy_from(right_adpcm[src_off, chan_bytes])
            end
            cursor += chan_bytes
          end
        end

        pkt[cursor, video_payload.size].copy_from(video_payload)
        pkt
      end

      private def self.mux_vseg_files_to_cvf2(
        out_path : String,
        seg_files : Array(String),
        left_adpcm_path : String,
        right_adpcm_path : String,
        w : Int32,
        h : Int32,
        fnum : Int32,
        fden : Int32,
        gop : Int32,
        aud_sr : Int32,
        aud_ch : Int32,
        total_quads : UInt64,
        total_frames : Int32,
        data_start_sec : UInt32,
        config : Cvf2EncodeConfig,
      ) : Cvf2Header
        has_audio = aud_ch > 0 && total_quads > 0_u64
        aud_pitch = has_audio ? (((aud_sr.to_u64 * 4096_u64 + 24_000_u64) // 48_000_u64).to_u16) : 0_u16

        keyframes = [] of Cvf2IndexEntry
        cur_sector = data_start_sec
        max_pkt_secs = 1_u16
        first_pkt_secs = 1_u16
        global_fi = 0

        prev_pkt : Bytes? = nil
        prev_is_kf = false
        prev_fi = 0_u32
        prev_aud_pos = 0_u32

        aud_l_buf = Bytes.new(256 * 16)
        aud_r_buf = Bytes.new(256 * 16)
        vid_buf = Bytes.new(((w >> 2) * (h >> 2)) * 34 + 64)
        zero_sec = Bytes.new(SECTOR_SIZE, 0_u8)

        File.open(out_path, "wb+") do |out_f|
          data_start_sec.times { out_f.write(zero_sec) }

          fl_opt = (has_audio && File.exists?(left_adpcm_path)) ? File.open(left_adpcm_path, "rb") : nil
          fr_opt = (has_audio && aud_ch == 2 && File.exists?(right_adpcm_path)) ? File.open(right_adpcm_path, "rb") : nil

          begin
            seg_files.each do |sf|
              File.open(sf, "rb") do |seg_io|
                seg_cnt = seg_io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
                seg_cnt.times do
                  kf_byte = seg_io.read_byte || 0_u8
                  is_kf = kf_byte != 0_u8
                  vlen = seg_io.read_bytes(UInt32, IO::ByteFormat::LittleEndian).to_i
                  if vlen > vid_buf.size
                    vid_buf = Bytes.new(vlen)
                  end
                  seg_io.read_fully(vid_buf[0, vlen])

                  # Proportional Bresenham 4-block (64B) ADPCM slice allocation — zero cumulative drift over 3+ hours!
                  q0 = (global_fi.to_u64 * total_quads) // total_frames.to_u64
                  q1 = ((global_fi + 1).to_u64 * total_quads) // total_frames.to_u64
                  quads_here = (q1 - q0).clamp(0_u64, 64_u64) # max 64 quads = 256 blocks = 4,096 B/ch per frame
                  blks_here = (quads_here * 4_u64).to_u16
                  blk_pos = (q0 * 4_u64).to_u32
                  chan_bytes = blks_here.to_i32 * 16

                  aud_l_buf[0, chan_bytes].fill(0_u8) if chan_bytes > 0
                  aud_r_buf[0, chan_bytes].fill(0_u8) if chan_bytes > 0
                  if has_audio && chan_bytes > 0
                    if fl = fl_opt
                      read_exact_or_eof(fl, aud_l_buf[0, chan_bytes])
                    end
                    if aud_ch == 2
                      if fr = fr_opt
                        read_exact_or_eof(fr, aud_r_buf[0, chan_bytes])
                      end
                    end
                  end

                  aud_total = has_audio ? (chan_bytes * aud_ch) : 0
                  raw_len = 32 + aud_total + vlen
                  secs = ((raw_len + SECTOR_SIZE - 1) // SECTOR_SIZE).clamp(1, 65535)
                  pkt = Bytes.new(secs * SECTOR_SIZE, 0_u8)
                  pkt[0, 4].copy_from(FRAME_MAGIC_V2.to_slice)
                  IO::ByteFormat::LittleEndian.encode(global_fi.to_u32, pkt[4, 4])
                  IO::ByteFormat::LittleEndian.encode(secs.to_u16, pkt[8, 2])
                  IO::ByteFormat::LittleEndian.encode(0_u16, pkt[10, 2])
                  IO::ByteFormat::LittleEndian.encode(is_kf ? FRAME_FLAG_KEYFRAME : 0_u16, pkt[12, 2])
                  IO::ByteFormat::LittleEndian.encode(has_audio ? blks_here : 0_u16, pkt[14, 2])
                  IO::ByteFormat::LittleEndian.encode(vlen.to_u32, pkt[16, 4])
                  IO::ByteFormat::LittleEndian.encode(blk_pos, pkt[20, 4])

                  cur_off = 32
                  if has_audio && chan_bytes > 0
                    pkt[cur_off, chan_bytes].copy_from(aud_l_buf[0, chan_bytes])
                    cur_off += chan_bytes
                    if aud_ch == 2
                      pkt[cur_off, chan_bytes].copy_from(aud_r_buf[0, chan_bytes])
                      cur_off += chan_bytes
                    end
                  end
                  pkt[cur_off, vlen].copy_from(vid_buf[0, vlen])

                  this_secs = secs.to_u16
                  max_pkt_secs = this_secs if this_secs > max_pkt_secs
                  first_pkt_secs = this_secs if global_fi == 0

                  if pp = prev_pkt
                    IO::ByteFormat::LittleEndian.encode(this_secs, pp[10, 2])
                    if prev_is_kf && keyframes.size < ((data_start_sec.to_i - 1) * (SECTOR_SIZE // 16))
                      keyframes << Cvf2IndexEntry.new(cur_sector, prev_fi, prev_aud_pos, (pp.size // SECTOR_SIZE).to_u16)
                    end
                    out_f.write(pp)
                    cur_sector += (pp.size // SECTOR_SIZE).to_u32
                  end

                  prev_pkt = pkt
                  prev_is_kf = is_kf
                  prev_fi = global_fi.to_u32
                  prev_aud_pos = blk_pos
                  global_fi += 1
                end
              end
            end
          ensure
            fl_opt.try(&.close)
            fr_opt.try(&.close)
          end

          if pp = prev_pkt
            IO::ByteFormat::LittleEndian.encode(0_u16, pp[10, 2])
            if prev_is_kf && keyframes.size < ((data_start_sec.to_i - 1) * (SECTOR_SIZE // 16))
              keyframes << Cvf2IndexEntry.new(cur_sector, prev_fi, prev_aud_pos, (pp.size // SECTOR_SIZE).to_u16)
            end
            out_f.write(pp)
            cur_sector += (pp.size // SECTOR_SIZE).to_u32
          end

          dur_ms = ((global_fi.to_f64 * fden.to_f64 * 1000.0) / ::Math.max(1, fnum).to_f64).round.clamp(0.0, UInt32::MAX.to_f64).to_u32
          flags = 0_u16
          flags |= FLAG_HAS_AUDIO if has_audio
          flags |= FLAG_LOOP if config.loop_video
          flags |= FLAG_STEREO if has_audio && aud_ch == 2
          flags |= FLAG_DITHERED if config.dither

          hdr = Cvf2Header.new(
            version: 2_u16,
            flags: flags,
            width: w.to_u16,
            height: h.to_u16,
            fps_num: fnum.to_u32,
            fps_den: fden.to_u32,
            frame_count: global_fi.to_u32,
            total_sectors: cur_sector,
            index_start_sector: 1_u32,
            index_entry_count: keyframes.size.to_u32,
            data_start_sector: data_start_sec,
            audio_sample_rate: has_audio ? aud_sr.to_u32 : 0_u32,
            audio_pitch_reg: aud_pitch,
            audio_channels: has_audio ? aud_ch.to_u16 : 0_u16,
            total_audio_blocks_per_ch: (has_audio ? (total_quads * 4_u64).to_u32 : 0_u32),
            max_packet_sectors: max_pkt_secs,
            gop_frames: gop.to_u16,
            duration_ms: dur_ms,
            codec_id: CODEC_CCC16_SWAR,
            psm: GSColorFormat::PSMCT16.value,
            aspect_num: config.aspect_num,
            aspect_den: config.aspect_den,
            first_packet_sectors: first_pkt_secs
          )

          write_cvf2_header_and_index!(out_f, hdr, keyframes)
          out_f.flush
          return hdr
        end
      end

      private def self.write_cvf2_header_and_index!(io : IO, hdr : Cvf2Header, keyframes : Array(Cvf2IndexEntry)) : Nil
        sec0 = Bytes.new(SECTOR_SIZE, 0_u8)
        m_io = IO::Memory.new(sec0)
        m_io.write(MAGIC_V2.to_slice)
        m_io.write_bytes(hdr.version, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.flags, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.width, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.height, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.fps_num, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.fps_den, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.frame_count, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.total_sectors, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.index_start_sector, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.index_entry_count, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.data_start_sector, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.audio_sample_rate, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.audio_pitch_reg, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.audio_channels, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.total_audio_blocks_per_ch, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.max_packet_sectors, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.gop_frames, IO::ByteFormat::LittleEndian)
        m_io.write_bytes(hdr.duration_ms, IO::ByteFormat::LittleEndian)
        m_io.write_byte(hdr.codec_id)
        m_io.write_byte(hdr.psm)
        m_io.write_byte(hdr.aspect_num)
        m_io.write_byte(hdr.aspect_den)
        m_io.write_bytes(hdr.first_packet_sectors, IO::ByteFormat::LittleEndian)

        io.seek(0)
        io.write(sec0)

        idx_bytes_cap = (hdr.data_start_sector.to_i - 1) * SECTOR_SIZE
        if idx_bytes_cap > 0
          idx_buf = Bytes.new(idx_bytes_cap, 0_u8)
          idx_io = IO::Memory.new(idx_buf)
          keyframes.each do |kf|
            break if idx_io.pos + 16 > idx_bytes_cap
            idx_io.write_bytes(kf.sector_offset, IO::ByteFormat::LittleEndian)
            idx_io.write_bytes(kf.frame_index, IO::ByteFormat::LittleEndian)
            idx_io.write_bytes(kf.audio_block_index, IO::ByteFormat::LittleEndian)
            idx_io.write_bytes(kf.packet_sectors, IO::ByteFormat::LittleEndian)
            idx_io.write_bytes(kf.flags, IO::ByteFormat::LittleEndian)
          end
          io.seek(hdr.index_start_sector.to_i64 * SECTOR_SIZE.to_i64)
          io.write(idx_buf)
        end

        io.seek(0, IO::Seek::End)
      end
    end
  end
end
