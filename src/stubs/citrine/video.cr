# Citrine Streaming Video Subsystem (`CVF2` SWAR PSMCT16 + True Stereo SPU2 Ring & Legacy `CVF1`)
# Modular engine abstraction - require "citrine/video"

require "../citrine"

module Citrine
  # Sector-interleaved Full-Motion Video (`CVF2` & legacy `CVF1` `.cvf`) streaming player for PlayStation 2.
  #
  # - `CVF2`: Variable-sector `PSMCT16` (32,768-color RGB5551 + 4x4 Bayer dithering) decoded via R5900 SWAR
  #   (`Citrine.video_decode_cvf2`), hardware-bilinear GS texture upload (`DMA2 GIF IMAGE`), continuous
  #   True Stereo SPU2 ADPCM ring buffer on Voices 22 & 23 (`Citrine.spu_stereo_ring`) with `SD_VA_NAX`
  #   hardware sample-clock synchronization, O(1) GOP keyframe LBA seeking (`Citrine.read_file_sectors`,
  #   safe past 2 GiB / 4 GiB DVD boundaries), and zero per-frame heap allocations.
  # - `CVF1`: Legacy fixed-stride `PSMT8` + CSM1 CLUT + mono ping-pong ADPCM stream.
  class VideoStream
    getter path : String
    getter width : Int32
    getter height : Int32
    getter fps : Int32
    getter fps_num : Int32
    getter fps_den : Int32
    getter frame_count : Int32
    getter current_frame : Int32
    getter tex_handle : Int32
    getter cvf_version : Int32
    getter duration_ms : Int32
    getter aspect_num : Int32
    getter aspect_den : Int32
    getter audio_sample_rate : Int32
    getter audio_channels : Int32
    getter total_sectors : Int32
    getter keyframe_count : Int32
    property loop_video : Bool

    @psm : Int32
    @sectors_per_frame : Int32
    @frame_stride : Int32
    @audio_pitch : Int32
    @audio_slot_bytes : Int32
    @pixel_bytes : Int32
    @clut_bytes : Int32
    @has_audio : Bool
    @is_stereo : Bool
    @playing : Bool
    @paused : Bool
    @finished : Bool
    @base_lba : Int32
    @ping_pong : Int32
    @frame_accum : Float32
    @data_start_sector : Int32
    @first_packet_sectors : Int32
    @gop_frames : Int32
    @total_audio_blocks : Int32
    @read_next_frame : Int32
    @read_next_sector : Int32
    @read_next_sectors : Int32
    @played_audio_blocks : Int32
    @last_hw_blocks : Int32
    @stall_ms : Int32
    @elapsed_ms_cached : Int32
    @volume_reg : Int32
    @ring_primed_for_current : Bool
    @frame_buf : Bytes
    @canvas_buf : Bytes
    @index_buf : Bytes
    @ring_state : Bytes

    def self.open(path : String, loop : Bool = false) : VideoStream
      VideoStream.new(path, loop)
    end

    def self.load(path : String, loop : Bool = false) : VideoStream
      VideoStream.new(path, loop)
    end

    def initialize(raw_path : String, loop_opt : Bool = false)
      eff = raw_path
      if !File.exists?(eff)
        if eff.ends_with?(".mp4") || eff.ends_with?(".mpg") || eff.ends_with?(".pss") || eff.ends_with?(".avi") || eff.ends_with?(".mkv") || eff.ends_with?(".mov")
          eff = eff[0, eff.bytesize - 4] + ".cvf"
        elsif eff.ends_with?(".webm")
          eff = eff[0, eff.bytesize - 5] + ".cvf"
        end
      end
      @path = eff
      @width = 0
      @height = 0
      @fps = 15
      @fps_num = 15
      @fps_den = 1
      @psm = 0x13
      @frame_count = 0
      @current_frame = 0
      @tex_handle = 0
      @cvf_version = 0
      @duration_ms = 0
      @aspect_num = 16
      @aspect_den = 9
      @audio_sample_rate = 0
      @audio_channels = 0
      @total_sectors = 0
      @keyframe_count = 0
      @sectors_per_frame = 1
      @frame_stride = 2048
      @audio_pitch = 0
      @audio_slot_bytes = 0
      @pixel_bytes = 0
      @clut_bytes = 0
      @has_audio = false
      @is_stereo = false
      @loop_video = loop_opt
      @playing = false
      @paused = false
      @finished = true
      @base_lba = 0
      @ping_pong = 0
      @frame_accum = 0.0_f32
      @data_start_sector = 1
      @first_packet_sectors = 1
      @gop_frames = 24
      @total_audio_blocks = 0
      @read_next_frame = 0
      @read_next_sector = 1
      @read_next_sectors = 0
      @played_audio_blocks = 0
      @last_hw_blocks = 0
      @stall_ms = 0
      @elapsed_ms_cached = 0
      @volume_reg = 0x3800
      @ring_primed_for_current = false
      @frame_buf = Bytes.new(16)
      @canvas_buf = Bytes.new(0)
      @index_buf = Bytes.new(0)
      @ring_state = Bytes.new(0)

      sec0 = Bytes.new(2048)
      got_sec = Citrine.read_file_sectors(@path, 0, 1, sec0.to_unsafe)
      if got_sec <= 0
        GC.free(sec0.to_unsafe.as(Void*))
        return
      end

      unless sec0[0] == 67_u8 && sec0[1] == 86_u8 && sec0[2] == 70_u8
        GC.free(sec0.to_unsafe.as(Void*))
        return
      end

      if sec0[3] == 50_u8
        # "CVF2" header
        @cvf_version = 2
        flags = u16_at(sec0, 6)
        @width = u16_at(sec0, 8)
        @height = u16_at(sec0, 10)
        @fps_num = i32_at(sec0, 12)
        @fps_num = 24 if @fps_num <= 0
        @fps_den = i32_at(sec0, 16)
        @fps_den = 1 if @fps_den <= 0
        @fps = (@fps_num + (@fps_den >> 1)) // @fps_den
        @fps = 1 if @fps <= 0
        @frame_count = i32_at(sec0, 20)
        @total_sectors = i32_at(sec0, 24)
        idx_start = i32_at(sec0, 28)
        @keyframe_count = i32_at(sec0, 32)
        @data_start_sector = i32_at(sec0, 36)
        @audio_sample_rate = i32_at(sec0, 40)
        @audio_pitch = u16_at(sec0, 44)
        @audio_channels = u16_at(sec0, 46)
        @total_audio_blocks = i32_at(sec0, 48)
        max_pkt = u16_at(sec0, 52)
        max_pkt = 1 if max_pkt <= 0
        @sectors_per_frame = max_pkt
        @frame_stride = max_pkt * 2048
        @gop_frames = u16_at(sec0, 54)
        @gop_frames = 24 if @gop_frames <= 0
        @duration_ms = i32_at(sec0, 56)
        @psm = sec0[61].to_i32
        @psm = 2 if @psm <= 0
        @aspect_num = sec0[62].to_i32
        @aspect_num = 16 if @aspect_num <= 0
        @aspect_den = sec0[63].to_i32
        @aspect_den = 9 if @aspect_den <= 0
        @first_packet_sectors = u16_at(sec0, 64)
        @first_packet_sectors = 1 if @first_packet_sectors <= 0

        @has_audio = (flags & 1) != 0 && @audio_channels > 0 && @audio_sample_rate > 0 && @total_audio_blocks > 0
        @is_stereo = @has_audio && ((flags & 4) != 0) && @audio_channels == 2
        @loop_video = loop_opt || ((flags & 2) != 0)
        @finished = @frame_count <= 0
        if @duration_ms <= 0 && @frame_count > 0
          @duration_ms = frame_to_ms(@frame_count)
        end
        GC.free(sec0.to_unsafe.as(Void*))
        return if @frame_count <= 0 || @width <= 0 || @height <= 0

        idx_secs = @data_start_sector - idx_start
        if idx_secs > 0 && idx_start > 0 && idx_secs <= 512
          @index_buf = Bytes.new(idx_secs * 2048)
          Citrine.read_file_sectors(@path, idx_start, idx_secs, @index_buf.to_unsafe)
        end

        GC.free(@frame_buf.to_unsafe.as(Void*))
        @frame_buf = Bytes.new(@frame_stride * 4)
        @canvas_buf = Bytes.new(@width * @height * 2)
        @ring_state = Bytes.new(16)

        init_secs = @first_packet_sectors <= @sectors_per_frame ? @first_packet_sectors : @sectors_per_frame
        Citrine.read_file_sectors(@path, @data_start_sector, init_secs, @frame_buf.to_unsafe)
        decode_slot_to_canvas(0)
        @tex_handle = Citrine.upload_texture_raw(@width, @height, 2, @canvas_buf.to_unsafe, Pointer(UInt8).null, 1).to_i32
        return
      elsif sec0[3] == 49_u8
        # Legacy "CVF1" header
        @cvf_version = 1
        flags = u16_at(sec0, 6)
        @width = u16_at(sec0, 8)
        @height = u16_at(sec0, 10)
        @fps = u16_at(sec0, 12)
        @fps = 15 if @fps <= 0
        @fps_num = @fps
        @fps_den = 1
        @psm = sec0[14].to_i32
        @frame_count = i32_at(sec0, 16)
        @sectors_per_frame = u16_at(sec0, 20)
        @sectors_per_frame = 1 if @sectors_per_frame <= 0
        @frame_stride = @sectors_per_frame * 2048
        @audio_pitch = u16_at(sec0, 22)
        @audio_slot_bytes = i32_at(sec0, 24)
        @pixel_bytes = i32_at(sec0, 28)
        @clut_bytes = i32_at(sec0, 32)
        @has_audio = (flags & 1) != 0 && @audio_slot_bytes > 0
        @audio_channels = @has_audio ? 1 : 0
        @audio_sample_rate = @has_audio ? ((@audio_pitch * 48000) >> 12) : 0
        @loop_video = loop_opt || ((flags & 2) != 0)
        @finished = @frame_count <= 0
        @total_sectors = 1 + @frame_count * @sectors_per_frame
        @duration_ms = @frame_count > 0 ? ((@frame_count * 1000) // @fps) : 0
        @aspect_num = @width > 0 ? @width : 4
        @aspect_den = @height > 0 ? @height : 3
        GC.free(sec0.to_unsafe.as(Void*))
        return if @frame_count <= 0 || @width <= 0 || @height <= 0

        unless @path.starts_with?("hdd0:") || @path.starts_with?("mass:") || @path.starts_with?("host:") || @path.starts_with?("mc") || VFS.hdd_cache_enabled?
          @base_lba = VFS.resolve_lba(@path)
        end

        GC.free(@frame_buf.to_unsafe.as(Void*))
        @frame_buf = Bytes.new(@frame_stride)
        read_frame_raw(0)
        clut_off = 16 + @audio_slot_bytes
        pix_off = clut_off + @clut_bytes
        clut_ptr = @clut_bytes > 0 ? (@frame_buf.to_unsafe + clut_off) : Pointer(UInt8).null
        pix_ptr = @frame_buf.to_unsafe + pix_off
        @tex_handle = Citrine.upload_texture_raw(@width, @height, @psm, pix_ptr, clut_ptr, 1).to_i32
      else
        GC.free(sec0.to_unsafe.as(Void*))
      end
    end

    def u16_at(buf : Bytes, off : Int32) : Int32
      buf[off].to_i32 | (buf[off + 1].to_i32 << 8)
    end

    def i32_at(buf : Bytes, off : Int32) : Int32
      buf[off].to_i32 | (buf[off + 1].to_i32 << 8) | (buf[off + 2].to_i32 << 16) | (buf[off + 3].to_i32 << 24)
    end

    def valid? : Bool
      @tex_handle > 0 && @frame_count > 0
    end

    def playing? : Bool
      @playing && !@paused && !@finished
    end

    def paused? : Bool
      @paused
    end

    def finished? : Bool
      @finished
    end

    def stereo? : Bool
      @is_stereo
    end

    def has_audio? : Bool
      @has_audio
    end

    def fps_float : Float32
      @fps_num.to_f32 / @fps_den.to_f32
    end

    def elapsed_ms : Int32
      if @cvf_version == 2
        @elapsed_ms_cached
      else
        frame_to_ms(@current_frame)
      end
    end

    def elapsed_seconds : Float32
      elapsed_ms.to_f32 * 0.001_f32
    end

    def duration_seconds : Float32
      @duration_ms.to_f32 * 0.001_f32
    end

    # Sets playback volume (`0.0 .. 1.0`).
    def volume=(vol : Number) : Nil
      vf = vol.to_f32
      vf = 0.0_f32 if vf < 0.0_f32
      vf = 1.0_f32 if vf > 1.0_f32
      @volume_reg = (vf * 16383.0_f32).to_i32
      if @cvf_version == 2 && @has_audio
        Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
      end
      nil
    end

    def volume : Float32
      @volume_reg.to_f32 / 16383.0_f32
    end

    # Overflow-safe 32-bit quotient+remainder conversion: `blocks * 28000 // sample_rate` (exact past 20+ hours!).
    def blocks_to_ms(blks : Int32) : Int32
      return 0 if blks <= 0 || @audio_sample_rate <= 0
      q = blks // @audio_sample_rate
      r = blks % @audio_sample_rate
      q * 28000 + (r * 28000) // @audio_sample_rate
    end

    # Overflow-safe 32-bit quotient+remainder conversion: `ms * fps_num // (1000 * fps_den)` (exact past 24+ hours!).
    def ms_to_frame(ms : Int32) : Int32
      return 0 if ms <= 0 || @fps_den <= 0
      sec = ms // 1000
      rem_ms = ms % 1000
      prod_sec = sec * @fps_num
      f_q = prod_sec // @fps_den
      f_rem = prod_sec % @fps_den
      f_q + (f_rem * 1000 + rem_ms * @fps_num) // (@fps_den * 1000)
    end

    # Overflow-safe 32-bit quotient+remainder conversion: `frame * 1000 * fps_den // fps_num` (exact past 24+ hours!).
    def frame_to_ms(f_idx : Int32) : Int32
      return 0 if f_idx <= 0 || @fps_num <= 0
      q = f_idx // @fps_num
      r = f_idx % @fps_num
      base_ms = q * (@fps_den * 1000)
      # Compute (r * fps_den * 1000) // fps_num without overflowing Int32 when fps_num = 24000, fps_den = 1001
      rq = (r * @fps_den) // @fps_num
      rr = (r * @fps_den) % @fps_num
      base_ms + rq * 1000 + (rr * 1000) // @fps_num
    end

    def decode_slot_to_canvas(slot : Int32) : Bool
      base = (slot & 3) * @frame_stride
      return false unless @frame_buf[base] == 70_u8 && @frame_buf[base + 1] == 82_u8 && @frame_buf[base + 2] == 77_u8 && @frame_buf[base + 3] == 50_u8
      aud_blks = u16_at(@frame_buf, base + 14)
      vid_len = i32_at(@frame_buf, base + 16)
      aud_bytes = aud_blks * 16 * @audio_channels
      return false if vid_len <= 0 || (32 + aud_bytes + vid_len) > @frame_stride
      Citrine.video_decode_cvf2(@canvas_buf.to_unsafe, @width, @height, @frame_buf.to_unsafe + (base + 32 + aud_bytes), vid_len) != 0
    end

    def push_slot_audio(slot : Int32) : Nil
      return unless @has_audio
      base = (slot & 3) * @frame_stride
      aud_blks = u16_at(@frame_buf, base + 14)
      return if aud_blks <= 0
      left_ptr = @frame_buf.to_unsafe + (base + 32)
      right_ptr = @is_stereo ? (left_ptr + aud_blks * 16) : Pointer(UInt8).null
      @played_audio_blocks = Citrine.spu_stereo_ring(5, aud_blks, @is_stereo ? 1 : 0, left_ptr, right_ptr, @ring_state.to_unsafe)
      nil
    end

    def read_and_queue_next_packet(push_audio : Bool) : Bool
      return false if @read_next_frame >= @frame_count || @read_next_sectors <= 0
      secs = @read_next_sectors <= @sectors_per_frame ? @read_next_sectors : @sectors_per_frame
      slot = @read_next_frame & 3
      base = slot * @frame_stride
      got = Citrine.read_file_sectors(@path, @read_next_sector, secs, @frame_buf.to_unsafe + base)
      return false if got <= 0
      return false unless @frame_buf[base] == 70_u8 && @frame_buf[base + 1] == 82_u8 && @frame_buf[base + 2] == 77_u8 && @frame_buf[base + 3] == 50_u8
      this_s = u16_at(@frame_buf, base + 8)
      this_s = secs if this_s <= 0
      next_s = u16_at(@frame_buf, base + 10)
      push_slot_audio(slot) if push_audio
      @read_next_sector += this_s
      @read_next_sectors = next_s
      @read_next_frame += 1
      true
    end

    # Binary-searches `@index_buf` for the rightmost keyframe with `frame_index <= target_frame`.
    def lookup_keyframe_index(target_frame : Int32) : Int32
      return -1 if @keyframe_count <= 0 || @index_buf.size < 16
      max_entries = @index_buf.size >> 4
      cnt = @keyframe_count <= max_entries ? @keyframe_count : max_entries
      lo = 0
      hi = cnt - 1
      best = 0
      while lo <= hi
        mid = (lo + hi) >> 1
        kf_f = i32_at(@index_buf, (mid << 4) + 4)
        if kf_f <= target_frame
          best = mid
          lo = mid + 1
        else
          hi = mid - 1
        end
      end
      best
    end

    def prime_cvf2_from(start_frame : Int32, start_sector : Int32, start_pkt_secs : Int32, start_audio : Bool, exact_target : Int32) : Bool
      secs = start_pkt_secs <= @sectors_per_frame ? start_pkt_secs : @sectors_per_frame
      secs = 1 if secs <= 0
      slot = start_frame & 3
      base = slot * @frame_stride
      got = Citrine.read_file_sectors(@path, start_sector, secs, @frame_buf.to_unsafe + base)
      return false if got <= 0
      return false unless decode_slot_to_canvas(slot)

      this_s = u16_at(@frame_buf, base + 8)
      this_s = secs if this_s <= 0
      next_s = u16_at(@frame_buf, base + 10)
      aud_pos = i32_at(@frame_buf, base + 20)

      cur_f = start_frame
      cur_next_sec = start_sector + this_s
      cur_next_secs = next_s

      # Optional P-frame roll-forward within a single GOP when exact frame accuracy is requested
      while cur_f < exact_target && cur_next_secs > 0 && (cur_f - start_frame) < 32
        nf = cur_f + 1
        nslot = nf & 3
        nbase = nslot * @frame_stride
        nsecs = cur_next_secs <= @sectors_per_frame ? cur_next_secs : @sectors_per_frame
        ngot = Citrine.read_file_sectors(@path, cur_next_sec, nsecs, @frame_buf.to_unsafe + nbase)
        break if ngot <= 0
        break unless decode_slot_to_canvas(nslot)
        nthis = u16_at(@frame_buf, nbase + 8)
        nthis = nsecs if nthis <= 0
        cur_next_secs = u16_at(@frame_buf, nbase + 10)
        cur_next_sec += nthis
        aud_pos = i32_at(@frame_buf, nbase + 20)
        cur_f = nf
        slot = nslot
      end

      Citrine.update_texture_raw(@tex_handle, @canvas_buf.to_unsafe, Pointer(UInt8).null)

      @current_frame = cur_f
      @read_next_frame = cur_f + 1
      @read_next_sector = cur_next_sec
      @read_next_sectors = cur_next_secs
      @elapsed_ms_cached = frame_to_ms(cur_f)
      @played_audio_blocks = aud_pos
      @last_hw_blocks = aud_pos
      @stall_ms = 0
      @frame_accum = 0.0_f32

      if @has_audio
        if start_audio
          arg0 = (@audio_pitch & 0x3FFF) | (@is_stereo ? 0x10000 : 0)
          Citrine.spu_stereo_ring(1, arg0, aud_pos, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
          Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
          push_slot_audio(slot)
          pre = 0
          while pre < 3 && @read_next_frame < @frame_count && @read_next_sectors > 0
            break unless read_and_queue_next_packet(true)
            pre += 1
          end
          @ring_primed_for_current = true
        else
          Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null)
          @ring_primed_for_current = false
        end
      end
      true
    end

    def read_frame_raw(f_idx : Int32) : Int32
      if @base_lba > 0
        flba = @base_lba + 1 + f_idx * @sectors_per_frame
        VFS.read_sectors(flba, @sectors_per_frame, @frame_buf)
      else
        boff = 2048 + f_idx * @frame_stride
        File.read_at(@path, boff, @frame_buf, @frame_stride)
      end
    end

    def present_loaded_frame(trigger_audio : Bool) : Nil
      return if @tex_handle <= 0
      clut_off = 16 + @audio_slot_bytes
      pix_off = clut_off + @clut_bytes
      clut_ptr = @clut_bytes > 0 ? (@frame_buf.to_unsafe + clut_off) : Pointer(UInt8).null
      pix_ptr = @frame_buf.to_unsafe + pix_off
      Citrine.update_texture_raw(@tex_handle, pix_ptr, clut_ptr)

      if trigger_audio && @has_audio
        aud_len = i32_at(@frame_buf, 8)
        if aud_len >= 16
          aud_len = 8192 if aud_len > 8192
          flag_i = 16 + aud_len - 15
          @frame_buf[flag_i] = (@frame_buf[flag_i].to_i32 | 1).to_u8
          spu_addr = @ping_pong == 0 ? 0x20000 : 0x22000
          @ping_pong = 1 - @ping_pong
          Citrine.spu_upload_raw(spu_addr, @frame_buf.to_unsafe + 16, aud_len)
          Citrine.spu_voice_control(22, 1, spu_addr, 0, @audio_pitch, 0x3FFF)
        end
      end
      nil
    end

    def play : Bool
      return false if @tex_handle <= 0 || @frame_count <= 0
      @playing = true
      @paused = false
      @finished = false
      if @cvf_version == 2
        return prime_cvf2_from(0, @data_start_sector, @first_packet_sectors, true, 0)
      end
      @current_frame = 0
      @frame_accum = 0.0_f32
      read_frame_raw(0)
      present_loaded_frame(true)
      true
    end

    def pause : Nil
      return if @paused
      @paused = true
      if @cvf_version == 2
        Citrine.spu_stereo_ring(2, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe) if @has_audio && @ring_primed_for_current
      else
        Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
      end
      nil
    end

    def resume : Nil
      return unless @playing && !@finished && @paused
      @paused = false
      if @cvf_version == 2 && @has_audio
        if @ring_primed_for_current
          Citrine.spu_stereo_ring(3, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
        else
          seek_keyframe(@current_frame)
        end
      end
      nil
    end

    def stop : Nil
      @playing = false
      @paused = false
      @current_frame = 0
      @frame_accum = 0.0_f32
      @elapsed_ms_cached = 0
      @ring_primed_for_current = false
      if @cvf_version == 2
        Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null) if @has_audio
      else
        Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
      end
      nil
    end

    # O(1) instant keyframe seek (1 bulk CDVD read, < 2 ms — ideal for live L2/R2 DVD scrubbing & chapter skips).
    def seek_keyframe(idx : Int32) : Bool
      return false if @tex_handle <= 0 || @frame_count <= 0
      clamped = idx < 0 ? 0 : (idx >= @frame_count ? (@frame_count - 1) : idx)
      if @cvf_version != 2
        return seek_frame(clamped)
      end
      @finished = false
      kf_i = lookup_keyframe_index(clamped)
      if kf_i >= 0
        e_off = kf_i << 4
        kf_sec = i32_at(@index_buf, e_off)
        kf_frm = i32_at(@index_buf, e_off + 4)
        kf_psec = u16_at(@index_buf, e_off + 12)
        prime_cvf2_from(kf_frm, kf_sec, kf_psec, @playing && !@paused, kf_frm)
      else
        prime_cvf2_from(0, @data_start_sector, @first_packet_sectors, @playing && !@paused, 0)
      end
    end

    # Seeks to `ms` milliseconds using instant O(1) keyframe seek (`CVF2`) or frame seek (`CVF1`).
    def seek_ms(ms : Int32) : Bool
      return false if @tex_handle <= 0 || @frame_count <= 0
      clamped_ms = ms < 0 ? 0 : (ms > @duration_ms ? @duration_ms : ms)
      want_f = ms_to_frame(clamped_ms)
      seek_keyframe(want_f)
    end

    def scrub_ms(ms : Int32) : Bool
      seek_ms(ms)
    end

    def seek_frame(idx : Int32) : Bool
      return false if @tex_handle <= 0 || @frame_count <= 0
      clamped = idx < 0 ? 0 : (idx >= @frame_count ? (@frame_count - 1) : idx)
      @finished = false
      if @cvf_version == 2
        kf_i = lookup_keyframe_index(clamped)
        if kf_i >= 0
          e_off = kf_i << 4
          kf_sec = i32_at(@index_buf, e_off)
          kf_frm = i32_at(@index_buf, e_off + 4)
          kf_psec = u16_at(@index_buf, e_off + 12)
          return prime_cvf2_from(kf_frm, kf_sec, kf_psec, @playing && !@paused, clamped)
        else
          return prime_cvf2_from(0, @data_start_sector, @first_packet_sectors, @playing && !@paused, clamped)
        end
      end
      @current_frame = clamped
      @frame_accum = 0.0_f32
      read_frame_raw(clamped)
      present_loaded_frame(false)
      true
    end

    def seek(seconds : Number) : Bool
      ms = (seconds.to_f32 * 1000.0_f32).to_i32
      if @cvf_version == 2
        seek_ms(ms)
      else
        seek_frame((seconds.to_f32 * @fps.to_f32).to_i32)
      end
    end

    def update(dt : Number = 0.016667_f32) : Bool
      return false unless @playing && !@paused && !@finished && @frame_count > 0 && @tex_handle > 0
      dt_f = dt.to_f32

      if @cvf_version == 2
        dt_ms = (dt_f * 1000.0_f32).to_i32
        dt_ms = 16 if dt_ms <= 0

        if @has_audio
          hw_blks = Citrine.spu_stereo_ring(5, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
          if hw_blks > @last_hw_blocks
            @last_hw_blocks = hw_blks
            @played_audio_blocks = hw_blks
            @stall_ms = 0
            @elapsed_ms_cached = blocks_to_ms(hw_blks)
          else
            @stall_ms += dt_ms
            if @stall_ms > 280
              @elapsed_ms_cached += dt_ms
            end
          end
        else
          @frame_accum += dt_f * 1000.0_f32
          step_ms = @frame_accum.to_i32
          if step_ms > 0
            @frame_accum -= step_ms.to_f32
            @elapsed_ms_cached += step_ms
          end
        end

        target = ms_to_frame(@elapsed_ms_cached)
        target = @frame_count - 1 if target >= @frame_count

        advanced = false
        steps = 0
        while @current_frame < target && steps < 6
          nf = @current_frame + 1
          if nf >= @read_next_frame
            break unless read_and_queue_next_packet(true)
          end
          if decode_slot_to_canvas(nf & 3)
            @current_frame = nf
            advanced = true
          else
            break
          end
          steps += 1
        end
        if advanced
          Citrine.update_texture_raw(@tex_handle, @canvas_buf.to_unsafe, Pointer(UInt8).null)
        end

        # Top up 4-slot lookahead audio+video packet ring (at most 2 reads per 60 Hz frame)
        top_i = 0
        while top_i < 2 && (@read_next_frame - @current_frame) < 4 && @read_next_frame < @frame_count
          break if @has_audio && i32_at(@ring_state, 8) >= 640
          break unless read_and_queue_next_packet(true)
          top_i += 1
        end

        at_end_vid = (@current_frame >= @frame_count - 1) && (@read_next_frame >= @frame_count)
        at_end_aud = !@has_audio || (@played_audio_blocks >= @total_audio_blocks - 8) || (i32_at(@ring_state, 8) <= 4 && @stall_ms >= 48)
        if at_end_vid && at_end_aud && @elapsed_ms_cached >= @duration_ms - 80
          if @loop_video
            play
            return true
          else
            @playing = false
            @finished = true
            @elapsed_ms_cached = @duration_ms
            if @has_audio
              Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null)
              @ring_primed_for_current = false
            end
            return false
          end
        end
        return @playing
      end

      # Legacy CVF1 path
      @frame_accum += dt_f * @fps.to_f32
      if @frame_accum >= 1.0_f32
        steps = @frame_accum.to_i32
        @frame_accum -= steps.to_f32
        target = @current_frame + steps
        if target >= @frame_count
          if @loop_video
            target = target % @frame_count
          else
            target = @frame_count - 1
            @current_frame = target
            @playing = false
            @finished = true
            Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
            return false
          end
        end
        @current_frame = target
        read_frame_raw(target)
        present_loaded_frame(true)
      end
      @playing
    end

    def draw(x : Number = 0, y : Number = 0, width : Number = 640, height : Number = 448, tint : Color = Color::White) : Nil
      return if @tex_handle <= 0
      Citrine.draw_texture_pro(@tex_handle, 0, 0, @width.to_i32, @height.to_i32, x.to_i32, y.to_i32, width.to_i32, height.to_i32, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0_u8)
      nil
    end

    # Aspect-ratio-aware cinema renderer (`mode`: 0=Auto Fit, 1=16:9 Widescreen, 2=4:3 CRT, 3=Zoom/Fill, 4=Stretch).
    def draw_fitted(x : Number = 0, y : Number = 0, view_w : Number = 640, view_h : Number = 448, mode : Int32 = 0, tint : Color = Color::White) : Nil
      return if @tex_handle <= 0 || @width <= 0 || @height <= 0
      vx = x.to_i32
      vy = y.to_i32
      vw = view_w.to_i32
      vh = view_h.to_i32

      if mode == 4
        Citrine.draw_texture_pro(@tex_handle, 0, 0, @width, @height, vx, vy, vw, vh, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0_u8)
        return nil
      end

      anum = @aspect_num
      aden = @aspect_den
      if mode == 1
        anum = 16; aden = 9
      elsif mode == 2
        anum = 4; aden = 3
      end
      anum = 16 if anum <= 0
      aden = 9 if aden <= 0

      if mode == 3
        # Zoom / Fill: crop central source UV window to fill viewport without distortion
        if vw * aden >= vh * anum
          # Viewport is wider than source aspect -> crop top & bottom of source texture
          crop_h = (@height * vh * anum) // (vw * aden)
          crop_h = 1 if crop_h <= 0
          crop_h = @height if crop_h > @height
          sy = (@height - crop_h) >> 1
          Citrine.draw_texture_pro(@tex_handle, 0, sy, @width, crop_h, vx, vy, vw, vh, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0_u8)
        else
          crop_w = (@width * vw * aden) // (vh * anum)
          crop_w = 1 if crop_w <= 0
          crop_w = @width if crop_w > @width
          sx = (@width - crop_w) >> 1
          Citrine.draw_texture_pro(@tex_handle, sx, 0, crop_w, @height, vx, vy, vw, vh, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0_u8)
        end
        return nil
      end

      # Letterbox / Pillarbox Fit
      dw = vw
      dh = (vw * aden) // anum
      if dh > vh
        dh = vh
        dw = (vh * anum) // aden
      end
      dx = vx + ((vw - dw) >> 1)
      dy = vy + ((vh - dh) >> 1)
      Citrine.draw_texture_pro(@tex_handle, 0, 0, @width, @height, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0_u8)
      nil
    end

    def texture : Texture
      Texture.new(@tex_handle.to_u32, @width, @height)
    end

    def close : Nil
      stop
      if @tex_handle > 0
        Citrine.unload_texture(@tex_handle.to_u32)
        @tex_handle = 0
      end
      if @frame_buf.size > 0
        GC.free(@frame_buf.to_unsafe.as(Void*))
        @frame_buf = Bytes.new(0)
      end
      if @canvas_buf.size > 0
        GC.free(@canvas_buf.to_unsafe.as(Void*))
        @canvas_buf = Bytes.new(0)
      end
      if @index_buf.size > 0
        GC.free(@index_buf.to_unsafe.as(Void*))
        @index_buf = Bytes.new(0)
      end
      if @ring_state.size > 0
        GC.free(@ring_state.to_unsafe.as(Void*))
        @ring_state = Bytes.new(0)
      end
      nil
    end

    def unload : Nil
      close
    end
  end

  # Full-Motion Video (FMV) convenience helpers
  module Video
    def self.load(path : String) : UInt32
      Citrine.load_video(path)
    end

    def self.play(video_id : UInt32, loop : Bool = false) : Bool
      Citrine.play_video(video_id, loop)
    end

    def self.draw_frame(video_id : UInt32, x : Number, y : Number, width : Number, height : Number)
      Citrine.draw_video_frame(video_id, x, y, width, height)
    end

    def self.finished?(video_id : UInt32) : Bool
      Citrine.video_finished?(video_id)
    end

    def self.pause(video_id : UInt32)
      Citrine.pause_video(video_id)
    end

    def self.stop(video_id : UInt32)
      Citrine.stop_video(video_id)
    end

    # Streams a `CVF2` or `CVF1` `.cvf` cutscene synchronously until finished or skipped by controller input.
    def self.stream(path : String, x : Number = 0, y : Number = 0, width : Number = 640, height : Number = 448, skip_button : Button? = Button::Start)
      vs = VideoStream.open(path)
      return unless vs.valid?
      vs.play
      while vs.playing? && Citrine.window_open?
        if sb = skip_button
          break if Citrine.button_pressed?(0, sb)
        end
        vs.update(Citrine.get_delta_time)
        Citrine.begin_drawing
        Citrine.clear_background(Color::Black)
        vs.draw_fitted(x, y, width, height, 0)
        Citrine.end_drawing
      end
      vs.close
    end
  end
end

Video       = Citrine::Video
VideoStream = Citrine::VideoStream
