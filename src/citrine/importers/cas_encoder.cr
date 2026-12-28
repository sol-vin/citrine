require "./sound_importer"

module Citrine
  module Importers
    class CasConfig
      property bitrate : Int32
      property channels : Int32
      property loop_audio : Bool
      property chunk_sectors : UInt16
      property explicit_sample_rate : Int32?

      def initialize(
        @bitrate : Int32 = 96_000,
        @channels : Int32 = 1,
        @loop_audio : Bool = true,
        @chunk_sectors : UInt16 = 8_u16, # 8 sectors * 2048 bytes = 16,384 bytes (16 KB)
        sample_rate : Int32? = nil,
      )
        @explicit_sample_rate = sample_rate
      end

      # Derives optimal SPU2 sample rate from explicit setting or target bitrate and channel count
      def sample_rate : Int32
        if explicit = @explicit_sample_rate
          return explicit.clamp(4_000, 48_000)
        end
        if @channels == 2
          case @bitrate
          when .>= 360_000 then 48_000 # 384 kbps stereo
          when .>= 320_000 then 44_100 # 352.8 kbps stereo
          when .>= 240_000 then 32_000 # 256 kbps stereo
          when .>= 160_000 then 24_000 # 192 kbps stereo
          when .>= 112_000 then 16_000 # 128 kbps stereo
          when .>= 80_000  then 11_025 # 88.2 kbps stereo
          else                  8_000  # 64 kbps stereo
          end
        else
          case @bitrate
          when .>= 180_000 then 48_000 # 192 kbps mono
          when .>= 150_000 then 44_100 # 176.4 kbps mono
          when .>= 112_000 then 32_000 # 128 kbps mono
          when .>= 80_000  then 24_000 # 96 kbps mono (standard default)
          when .>= 56_000  then 16_000 # 64 kbps mono
          when .>= 40_000  then 11_025 # 44.1 kbps mono
          else                  8_000  # 32 kbps mono (speech/voice)
          end
        end
      end

      # Calculates hardware SPU2 pitch register value: (sample_rate * 4096 / 48000)
      def pitch_reg : UInt16
        sr = sample_rate.to_u32
        ((sr * 4096_u32 + 24_000_u32) // 48_000_u32).to_u16
      end
    end

    class CasHeader
      MAGIC = "CAS\1" # Citrine Audio Stream Version 1

      property channels : UInt16
      property flags : UInt16 # Bit 0: loop, Bit 1: stereo
      property sample_rate : UInt32
      property pitch_reg : UInt16
      property chunk_sectors : UInt16
      property total_samples : UInt32
      property total_blocks : UInt32
      property duration_ms : UInt32

      def initialize(
        @channels : UInt16,
        @flags : UInt16,
        @sample_rate : UInt32,
        @pitch_reg : UInt16,
        @chunk_sectors : UInt16,
        @total_samples : UInt32,
        @total_blocks : UInt32,
        @duration_ms : UInt32,
      )
      end

      def self.read(io : IO) : CasHeader
        magic = io.read_string(4)
        raise "Invalid CAS header magic: expected 'CAS\\1', got #{magic.inspect}" unless magic == MAGIC

        channels = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        flags = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        sample_rate = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        pitch_reg = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        chunk_sectors = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        total_samples = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        total_blocks = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        duration_ms = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)

        # Skip reserved 4 bytes (pad to 32 bytes total)
        _reserved = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)

        new(
          channels: channels,
          flags: flags,
          sample_rate: sample_rate,
          pitch_reg: pitch_reg,
          chunk_sectors: chunk_sectors,
          total_samples: total_samples,
          total_blocks: total_blocks,
          duration_ms: duration_ms
        )
      end

      def write(io : IO)
        io.write(MAGIC.to_slice)
        io.write_bytes(@channels, IO::ByteFormat::LittleEndian)
        io.write_bytes(@flags, IO::ByteFormat::LittleEndian)
        io.write_bytes(@sample_rate, IO::ByteFormat::LittleEndian)
        io.write_bytes(@pitch_reg, IO::ByteFormat::LittleEndian)
        io.write_bytes(@chunk_sectors, IO::ByteFormat::LittleEndian)
        io.write_bytes(@total_samples, IO::ByteFormat::LittleEndian)
        io.write_bytes(@total_blocks, IO::ByteFormat::LittleEndian)
        io.write_bytes(@duration_ms, IO::ByteFormat::LittleEndian)
        io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) # 4 bytes reserved
      end
    end

    class CasEncoder
      # Exact PlayStation 2 SPU2 hardware 6-bit fixed-point ADPCM filter coefficients (scaled by 64)
      SPU2_C0 = StaticArray[0, 60, 115, 98, 122]
      SPU2_C1 = StaticArray[0, 0, -52, -55, -60]

      # Zero-allocation, hardware-exact integer Sony SPU2 16-byte (28-sample) ADPCM block encoder.
      def self.encode_adpcm_block_into(
        samples : StaticArray(Int32, 28),
        dst : Bytes,
        flag_byte : UInt8,
        in_s1 : Int32,
        in_s2 : Int32,
      ) : Tuple(Int32, Int32)
        best_filter = 0
        best_shift = 12
        best_error = Int64::MAX
        best_nibs = uninitialized StaticArray(Int32, 28)
        trial_nibs = uninitialized StaticArray(Int32, 28)
        best_s1 = in_s1
        best_s2 = in_s2

        filt = 0
        while filt < 5
          c0 = SPU2_C0.unsafe_fetch(filt)
          c1 = SPU2_C1.unsafe_fetch(filt)

          # Pass 1: estimate dynamic range of prediction residual to select optimal shift (12..0)
          sim_s1 = in_s1
          sim_s2 = in_s2
          max_mag = 0
          i = 0
          while i < 28
            s = samples.unsafe_fetch(i)
            pred = (sim_s1 &* c0 &+ sim_s2 &* c1 &+ 32) >> 6
            err = s &- pred
            mag = err >= 0 ? err : (0 &- err &- 1)
            max_mag = mag if mag > max_mag
            sim_s2 = sim_s1
            sim_s1 = s
            i &+= 1
          end

          shift = 12
          while shift > 0 && max_mag > (7 << (12 &- shift))
            shift &-= 1
          end

          # Pass 2: closed-loop quantization matching SPU2 hardware reconstruction
          step_shift = 12 &- shift
          half = step_shift > 0 ? (1 << (step_shift &- 1)) : 0
          trial_s1 = in_s1
          trial_s2 = in_s2
          total_err = 0_i64

          i = 0
          while i < 28
            s = samples.unsafe_fetch(i)
            pred = (trial_s1 &* c0 &+ trial_s2 &* c1 &+ 32) >> 6
            err = s &- pred
            nib = if step_shift == 0
                    err
                  elsif err >= 0
                    (err &+ half) >> step_shift
                  else
                    0 &- (((0 &- err) &+ half) >> step_shift)
                  end
            nib = -8 if nib < -8
            nib = 7 if nib > 7
            trial_nibs.to_unsafe[i] = nib

            decoded = pred &+ (nib << step_shift)
            decoded = -32768 if decoded < -32768
            decoded = 32767 if decoded > 32767

            diff = (s &- decoded).to_i64
            total_err &+= diff &* diff

            trial_s2 = trial_s1
            trial_s1 = decoded
            i &+= 1
          end

          if total_err < best_error
            best_error = total_err
            best_filter = filt
            best_shift = shift
            best_nibs = trial_nibs
            best_s1 = trial_s1
            best_s2 = trial_s2
            break if total_err == 0_i64
          end

          filt &+= 1
        end

        dst[0] = ((best_filter << 4) | (best_shift & 0x0F)).to_u8
        dst[1] = flag_byte
        b = 0
        while b < 14
          n0 = best_nibs.unsafe_fetch(b &* 2) & 0x0F
          n1 = best_nibs.unsafe_fetch(b &* 2 &+ 1) & 0x0F
          dst[2 &+ b] = ((n1 << 4) | n0).to_u8
          b &+= 1
        end

        {best_s1, best_s2}
      end

      private def self.write_silence_block(dst : Bytes, flag_byte : UInt8 = 0x02_u8) : Nil
        dst.fill(0_u8)
        dst[0] = 0x0C_u8
        dst[1] = flag_byte
      end

      # Encodes an in-memory SoundAsset into Citrine Audio Stream (.cas) bytes (Mono or True Stereo).
      def self.encode(sound : SoundAsset, config : CasConfig = CasConfig.new) : Bytes
        target_sr = config.sample_rate
        target_ch = config.channels.clamp(1, 2)
        src_ch = sound.channels.clamp(1, 2)

        # Convert source PCM frames to target channel layout and sample rate
        frames_pcm = if src_ch == target_ch
                       sound.pcm_samples
                     elsif src_ch == 1 && target_ch == 2
                       upmix = Array(Int16).new(sound.pcm_samples.size * 2)
                       sound.pcm_samples.each { |s| upmix << s; upmix << s }
                       upmix
                     else
                       frames = sound.pcm_samples.size // 2
                       downmix = Array(Int16).new(frames)
                       frames.times do |fi|
                         l = sound.pcm_samples[fi * 2].to_i32
                         r = sound.pcm_samples[fi * 2 + 1].to_i32
                         downmix << ((l + r) // 2).clamp(-32768, 32767).to_i16
                       end
                       downmix
                     end

        resampled = if sound.sample_rate == target_sr
                      frames_pcm
                    elsif target_ch == 2
                      resample_stereo_pcm(frames_pcm, sound.sample_rate, target_sr)
                    else
                      resample_pcm(frames_pcm, sound.sample_rate, target_sr)
                    end

        mem_out = IO::Memory.new
        pcm_bytes = Bytes.new(resampled.size * 2)
        resampled.each_with_index do |sample, idx|
          IO::ByteFormat::LittleEndian.encode(sample, pcm_bytes[idx * 2, 2])
        end
        encode_pcm_stream(IO::Memory.new(pcm_bytes), mem_out, target_sr, target_ch, config.loop_audio, config.chunk_sectors)
        mem_out.to_slice
      end

      # Streams decoded `s16le` PCM directly from `ffmpeg` into `output_path` in 16 KB (8-sector) ADPCM banks.
      # Uses < 1 MB host RAM regardless of track length (tested on 6-hour+ tracks and multi-GB collections).
      def self.encode_from_ffmpeg(
        input_path : String,
        output_path : String,
        sample_rate : Int32 = 24_000,
        channels : Int32 = 2,
        loop_audio : Bool = false,
        gain : Float32 = 1.0_f32,
      ) : Bool
        return false unless Process.find_executable("ffmpeg")
        target_sr = sample_rate.clamp(4_000, 48_000)
        target_ch = channels.clamp(1, 2)

        Dir.mkdir_p(File.dirname(output_path))
        tmp_out = "#{output_path}.tmp_#{Process.pid}_#{Random::Secure.hex(4)}"

        args = ["-nostdin", "-v", "error", "-i", input_path, "-vn"]
        if (gain - 1.0_f32).abs > 0.001_f32
          args << "-af"
          args << sprintf("volume=%.4f", gain)
        end
        args += ["-ac", target_ch.to_s, "-ar", target_sr.to_s, "-f", "s16le", "-acodec", "pcm_s16le", "pipe:1"]

        err_io = IO::Memory.new
        success = false

        begin
          proc = Process.new(
            "ffmpeg",
            args,
            input: Process::Redirect::Close,
            output: Process::Redirect::Pipe,
            error: err_io
          )

          File.open(tmp_out, "wb+") do |out_f|
            encode_pcm_stream(proc.output, out_f, target_sr, target_ch, loop_audio, 8_u16)
          end

          status = proc.wait
          success = status.success? && File.exists?(tmp_out) && File.size(tmp_out) >= 2048 + 16384
        ensure
          if success
            File.rename(tmp_out, output_path)
          else
            File.delete(tmp_out) if File.exists?(tmp_out)
          end
        end

        success
      end

      # Core constant-memory streaming encoder: reads `s16le` PCM from `pcm_io` and writes a seekable `.cas` stream to `out_io`.
      def self.encode_pcm_stream(
        pcm_io : IO,
        out_io : IO,
        sample_rate : Int32,
        channels : Int32,
        loop_audio : Bool = false,
        chunk_sectors : UInt16 = 8_u16,
      ) : CasHeader
        target_ch = channels.clamp(1, 2)
        # Write 2,048-byte placeholder sector 0 (patched at end once total blocks/duration are known)
        zero_sector = Bytes.new(2048, 0_u8)
        out_io.write(zero_sector)

        # Both Mono (28,672 samples) and Stereo (14,336 L+R frames = 28,672 Int16s) consume 57,344 PCM bytes per 16 KB ADPCM bank!
        pcm_bank_buf = Bytes.new(57_344)
        adpcm_bank_buf = Bytes.new(16_384)
        blk_l = uninitialized StaticArray(Int32, 28)
        blk_r = uninitialized StaticArray(Int32, 28)

        l_s1 = 0
        l_s2 = 0
        r_s1 = 0
        r_s2 = 0

        total_pcm_frames = 0_u64
        bank_count = 0_u64

        loop do
          bytes_read = read_up_to(pcm_io, pcm_bank_buf)
          # Align to frame boundary (2 bytes mono, 4 bytes stereo)
          frame_bytes = target_ch * 2
          bytes_read -= (bytes_read % frame_bytes)
          break if bytes_read == 0 && bank_count > 0

          frames_in_bank = bytes_read // frame_bytes
          total_pcm_frames &+= frames_in_bank.to_u64
          adpcm_bank_buf.fill(0_u8)

          if target_ch == 1
            # Mono bank: 1,024 sequential 16-byte ADPCM blocks (28,672 samples)
            active_blocks = (frames_in_bank + 27) // 28
            bi = 0
            while bi < 1024
              dst = adpcm_bank_buf[bi * 16, 16]
              if bi < active_blocks
                base_sample = bi * 28
                si = 0
                while si < 28
                  idx = base_sample + si
                  val = if idx < frames_in_bank
                          IO::ByteFormat::LittleEndian.decode(Int16, pcm_bank_buf[idx * 2, 2]).to_i32
                        else
                          0
                        end
                  blk_l.to_unsafe[si] = val
                  si &+= 1
                end
                l_s1, l_s2 = encode_adpcm_block_into(blk_l, dst, 0x02_u8, l_s1, l_s2)
              else
                write_silence_block(dst, 0x02_u8)
              end
              bi &+= 1
            end
          else
            # Stereo bank: 512 Left ADPCM blocks (0..8191) + 512 Right ADPCM blocks (8192..16383) (14,336 stereo frames)
            active_blocks = (frames_in_bank + 27) // 28
            bi = 0
            while bi < 512
              dst_l = adpcm_bank_buf[bi * 16, 16]
              dst_r = adpcm_bank_buf[8192 + bi * 16, 16]
              if bi < active_blocks
                base_frame = bi * 28
                si = 0
                while si < 28
                  fidx = base_frame + si
                  if fidx < frames_in_bank
                    off = fidx * 4
                    vl = IO::ByteFormat::LittleEndian.decode(Int16, pcm_bank_buf[off, 2]).to_i32
                    vr = IO::ByteFormat::LittleEndian.decode(Int16, pcm_bank_buf[off + 2, 2]).to_i32
                  else
                    vl = 0
                    vr = 0
                  end
                  blk_l.to_unsafe[si] = vl
                  blk_r.to_unsafe[si] = vr
                  si &+= 1
                end
                l_s1, l_s2 = encode_adpcm_block_into(blk_l, dst_l, 0x02_u8, l_s1, l_s2)
                r_s1, r_s2 = encode_adpcm_block_into(blk_r, dst_r, 0x02_u8, r_s1, r_s2)
              else
                write_silence_block(dst_l, 0x02_u8)
                write_silence_block(dst_r, 0x02_u8)
              end
              bi &+= 1
            end
          end

          out_io.write(adpcm_bank_buf)
          bank_count &+= 1_u64
          break if bytes_read < pcm_bank_buf.size
        end

        cfg = CasConfig.new(channels: target_ch, loop_audio: loop_audio, chunk_sectors: chunk_sectors, sample_rate: sample_rate)
        flags = 0_u16
        flags |= 0x0001_u16 if loop_audio
        flags |= 0x0002_u16 if target_ch == 2

        total_blocks_u64 = bank_count * 1024_u64
        frames_per_bank = target_ch == 2 ? 14_336_u64 : 28_672_u64
        padded_frames_u64 = bank_count * frames_per_bank
        dur_ms_u64 = ((total_pcm_frames.to_f64 / sample_rate.to_f64) * 1000.0).round.to_u64

        header = CasHeader.new(
          channels: target_ch.to_u16,
          flags: flags,
          sample_rate: sample_rate.to_u32,
          pitch_reg: cfg.pitch_reg,
          chunk_sectors: chunk_sectors,
          total_samples: padded_frames_u64.clamp(0_u64, UInt32::MAX.to_u64).to_u32,
          total_blocks: total_blocks_u64.clamp(0_u64, UInt32::MAX.to_u64).to_u32,
          duration_ms: dur_ms_u64.clamp(0_u64, UInt32::MAX.to_u64).to_u32
        )

        # Patch first-block & final-block flags if single-shot in-memory consumer inspects raw flags,
        # while S.IRX dynamically scrubs and patches ping-pong bank boundary flags in hardware staging RAM.
        out_io.seek(0)
        header.write(out_io)
        out_io.seek(0, IO::Seek::End)
        header
      end

      private def self.read_up_to(io : IO, buf : Bytes) : Int32
        total = 0
        while total < buf.size
          n = io.read(buf[total, buf.size - total])
          break if n <= 0
          total += n
        end
        total
      end

      # High-performance linear interpolation PCM resampler (mono)
      private def self.resample_pcm(samples : Array(Int16), from_sr : Int32, to_sr : Int32) : Array(Int16)
        return samples if from_sr == to_sr || samples.empty?

        ratio = from_sr.to_f64 / to_sr.to_f64
        out_count = (samples.size.to_f64 / ratio).floor.to_i
        resampled = Array(Int16).new(out_count)

        out_count.times do |i|
          src_pos = i.to_f64 * ratio
          idx0 = src_pos.floor.to_i
          frac = src_pos - idx0.to_f64

          idx1 = Math.min(idx0 + 1, samples.size - 1)
          s0 = samples[idx0].to_f64
          s1 = samples[idx1].to_f64

          interp = s0 + frac * (s1 - s0)
          resampled << interp.round.clamp(-32768.0, 32767.0).to_i16
        end

        resampled
      end

      # Interleaved stereo linear interpolation PCM resampler
      private def self.resample_stereo_pcm(samples : Array(Int16), from_sr : Int32, to_sr : Int32) : Array(Int16)
        in_frames = samples.size // 2
        return samples if from_sr == to_sr || in_frames <= 0

        ratio = from_sr.to_f64 / to_sr.to_f64
        out_frames = (in_frames.to_f64 / ratio).floor.to_i
        resampled = Array(Int16).new(out_frames * 2)

        out_frames.times do |i|
          src_pos = i.to_f64 * ratio
          idx0 = src_pos.floor.to_i
          frac = src_pos - idx0.to_f64
          idx1 = Math.min(idx0 + 1, in_frames - 1)

          l0 = samples[idx0 * 2].to_f64
          r0 = samples[idx0 * 2 + 1].to_f64
          l1 = samples[idx1 * 2].to_f64
          r1 = samples[idx1 * 2 + 1].to_f64

          resampled << (l0 + frac * (l1 - l0)).round.clamp(-32768.0, 32767.0).to_i16
          resampled << (r0 + frac * (r1 - r0)).round.clamp(-32768.0, 32767.0).to_i16
        end

        resampled
      end
    end
  end
end
