# Citrine Streaming Video Subsystem (`CVF1` GS + SPU2 Interleaved Video & Legacy IPU Helpers)
# Modular engine abstraction - require "citrine/video"

require "../citrine"

module Citrine
  # Sector-interleaved Full-Motion Video (`CVF1` `.cvf`) streaming player for PlayStation 2.
  # Streams fixed-stride 2,048B-aligned frames directly into a single reusable EE staging buffer,
  # uploads `PSMT8` + CSM1 CLUT frames via `DMA2 GIF IMAGE` (`Citrine.update_texture_raw`),
  # and plays interleaved 4-bit ADPCM audio via SPU2 ping-pong buffers (`0x20000` / `0x22000`) on Voice 22.
  class VideoStream
    getter path : String
    getter width : Int32
    getter height : Int32
    getter fps : Int32
    getter frame_count : Int32
    getter current_frame : Int32
    getter tex_handle : Int32
    property loop_video : Bool

    @psm : Int32
    @sectors_per_frame : Int32
    @frame_stride : Int32
    @audio_pitch : Int32
    @audio_slot_bytes : Int32
    @pixel_bytes : Int32
    @clut_bytes : Int32
    @has_audio : Bool
    @playing : Bool
    @paused : Bool
    @finished : Bool
    @base_lba : Int32
    @ping_pong : Int32
    @frame_accum : Float32
    @frame_buf : Bytes

    def self.open(path : String, loop : Bool = false) : VideoStream
      VideoStream.new(path, loop)
    end

    def self.load(path : String, loop : Bool = false) : VideoStream
      VideoStream.new(path, loop)
    end

    def initialize(raw_path : String, loop_opt : Bool = false)
      eff = raw_path
      if !File.exists?(eff)
        if eff.ends_with?(".mp4") || eff.ends_with?(".mpg") || eff.ends_with?(".pss") || eff.ends_with?(".avi")
          eff = eff[0, eff.bytesize - 4] + ".cvf"
        end
      end
      @path = eff
      @width = 0
      @height = 0
      @fps = 15
      @psm = 0x13
      @frame_count = 0
      @current_frame = 0
      @tex_handle = 0
      @sectors_per_frame = 1
      @frame_stride = 2048
      @audio_pitch = 0
      @audio_slot_bytes = 0
      @pixel_bytes = 0
      @clut_bytes = 0
      @has_audio = false
      @loop_video = loop_opt
      @playing = false
      @paused = false
      @finished = true
      @base_lba = 0
      @ping_pong = 0
      @frame_accum = 0.0_f32
      @frame_buf = Bytes.new(16)

      hdr = Bytes.new(64)
      got = File.read_at(@path, 0, hdr, 64)
      return if got < 36
      return unless hdr[0] == 67_u8 && hdr[1] == 86_u8 && hdr[2] == 70_u8 && hdr[3] == 49_u8

      flags = hdr[6].to_i32 | (hdr[7].to_i32 << 8)
      @width = hdr[8].to_i32 | (hdr[9].to_i32 << 8)
      @height = hdr[10].to_i32 | (hdr[11].to_i32 << 8)
      @fps = hdr[12].to_i32 | (hdr[13].to_i32 << 8)
      @fps = 15 if @fps <= 0
      @psm = hdr[14].to_i32
      @frame_count = hdr[16].to_i32 | (hdr[17].to_i32 << 8) | (hdr[18].to_i32 << 16) | (hdr[19].to_i32 << 24)
      @sectors_per_frame = hdr[20].to_i32 | (hdr[21].to_i32 << 8)
      @sectors_per_frame = 1 if @sectors_per_frame <= 0
      @frame_stride = @sectors_per_frame * 2048
      @audio_pitch = hdr[22].to_i32 | (hdr[23].to_i32 << 8)
      @audio_slot_bytes = hdr[24].to_i32 | (hdr[25].to_i32 << 8) | (hdr[26].to_i32 << 16) | (hdr[27].to_i32 << 24)
      @pixel_bytes = hdr[28].to_i32 | (hdr[29].to_i32 << 8) | (hdr[30].to_i32 << 16) | (hdr[31].to_i32 << 24)
      @clut_bytes = hdr[32].to_i32 | (hdr[33].to_i32 << 8) | (hdr[34].to_i32 << 16) | (hdr[35].to_i32 << 24)
      @has_audio = (flags & 1) != 0 && @audio_slot_bytes > 0
      @loop_video = loop_opt || ((flags & 2) != 0)
      @finished = @frame_count <= 0
      GC.free(hdr.to_unsafe.as(Void*))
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
      @tex_handle = Citrine.upload_texture_raw(@width, @height, @psm, pix_ptr, clut_ptr, 1)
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
        aud_len = @frame_buf[8].to_i32 | (@frame_buf[9].to_i32 << 8) | (@frame_buf[10].to_i32 << 16) | (@frame_buf[11].to_i32 << 24)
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
      @current_frame = 0
      @frame_accum = 0.0_f32
      read_frame_raw(0)
      present_loaded_frame(true)
      true
    end

    def pause : Nil
      @paused = true
      Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
      nil
    end

    def resume : Nil
      @paused = false if @playing && !@finished
      nil
    end

    def stop : Nil
      @playing = false
      @paused = false
      @current_frame = 0
      @frame_accum = 0.0_f32
      Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
      nil
    end

    def seek_frame(idx : Int32) : Bool
      return false if @tex_handle <= 0 || @frame_count <= 0
      clamped = idx < 0 ? 0 : (idx >= @frame_count ? (@frame_count - 1) : idx)
      @current_frame = clamped
      @frame_accum = 0.0_f32
      @finished = false
      read_frame_raw(clamped)
      present_loaded_frame(false)
      true
    end

    def seek(seconds : Number) : Bool
      seek_frame((seconds.to_f32 * @fps.to_f32).to_i32)
    end

    def update(dt : Number = 0.016667_f32) : Bool
      return false unless @playing && !@paused && !@finished && @frame_count > 0 && @tex_handle > 0
      @frame_accum += dt.to_f32 * @fps.to_f32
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

    def texture : Texture
      Texture.new(@tex_handle.to_u32, @width, @height)
    end

    def close : Nil
      stop
      if @tex_handle > 0
        Citrine.unload_texture(@tex_handle.to_u32)
        @tex_handle = 0
      end
      if @frame_buf.size > 16
        GC.free(@frame_buf.to_unsafe.as(Void*))
        @frame_buf = Bytes.new(0)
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

    # Streams a `CVF1` `.cvf` cutscene synchronously until finished or skipped by controller input.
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
        vs.draw(x, y, width, height)
        Citrine.end_drawing
      end
      vs.close
    end
  end
end

Video       = Citrine::Video
VideoStream = Citrine::VideoStream
