require "io/memory"
require "./image_importer"
require "./sound_importer"

module Citrine
  module Importers
    # Encodes and inspects PlayStation 2 `CVF1` (Citrine Video Format v1) sector-interleaved
    # full-motion video + SPU2 ADPCM audio streams.
    #
    # Every frame occupies a fixed `sectors_per_frame * 2048` byte stride containing:
    #   - 16-byte `"FRAM"` header
    #   - Optional 16B-aligned SPU2 4-bit ADPCM audio slice
    #   - Pre-swizzled CSM1 256-color RGBA32 CLUT (1,024 bytes for `PSMT8`)
    #   - 16B-aligned GS texel buffer (`PSMT8` or `PSMCT16`)
    #
    # This layout enables O(1) frame seeking (`header_lba + 1 + frame * sectors_per_frame`),
    # zero laser thrashing between audio and video tracks, and zero-CPU direct `DMA2 GIF IMAGE` upload.
    module CvfEncoder
      SECTOR_SIZE = 2048
      MAGIC       = "CVF1"
      FRAME_MAGIC = "FRAM"

      FLAG_HAS_AUDIO = 0x0001_u16
      FLAG_LOOP      = 0x0002_u16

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

      def self.ceil_log2(val : Int32) : UInt8
        p = 0_u8
        n = 1
        while n < val && p < 10_u8
          n <<= 1
          p += 1_u8
        end
        p
      end

      # Applies PlayStation 2 GS CSM1 256-color palette swizzling (swapping indices 8..15 and 16..23
      # in every 32-entry block) and scales alpha `0..255 -> 0..0x80` for GS `TCC=1` modulation.
      def self.swizzle_csm1_rgba(pal : Bytes) : Bytes
        out = Bytes.new(1024, 0_u8)
        count = Math.min(256, pal.size // 4)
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

      # Encodes an array of `TextureAsset` frames and an optional `SoundAsset` soundtrack into `CVF1` bytes.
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
            take = Math.min(avail, audio_slot_bytes.to_i)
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
    end
  end
end
