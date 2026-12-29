require "json"

module Citrine
  module Importers
    # In-process C FFmpeg (`libavformat`, `libavcodec`, `libswscale`, `libswresample`, `libavutil`)
    # media engine statically linked directly into the Citrine executable (Desktop & WebAssembly).
    # Eliminates all external `ffmpeg` / `ffprobe` CLI subprocess dependencies.
    {% if flag?(:win32) %}
      @[Link(ldflags: "\"#{__DIR__}/../../../c_src/lib/windows-x86_64/citrine_media.lib\" bcrypt.lib")]
    {% elsif flag?(:linux) %}
      @[Link(ldflags: "\"#{__DIR__}/../../../c_src/lib/linux-x86_64/libcitrine_media.a\" -lz -lm -lpthread")]
    {% elsif flag?(:darwin) %}
      @[Link(ldflags: "\"#{__DIR__}/../../../c_src/lib/macos/libcitrine_media.a\" -lz -lm -lpthread -liconv")]
    {% end %}
    lib LibCitrineMedia
      type AudioStream = Void*
      type VideoStream = Void*

      SCALE_POINT    = 0
      SCALE_BILINEAR = 1
      SCALE_BICUBIC  = 2
      SCALE_AREA     = 3
      SCALE_LANCZOS  = 4

      fun citrine_media_version : LibC::Char*
      fun citrine_media_free(ptr : Void*) : Void

      fun citrine_media_probe_json(
        path : LibC::Char*,
        out_json : LibC::Char**,
        out_len : LibC::SizeT*,
      ) : LibC::Int

      fun citrine_media_decode_image_rgba(
        path : LibC::Char*,
        target_w : LibC::Int,
        target_h : LibC::Int,
        scale_algo : LibC::Int,
        crop_x : LibC::Int,
        crop_y : LibC::Int,
        crop_w : LibC::Int,
        crop_h : LibC::Int,
        crop_square : LibC::Int,
        prefer_attached_pic : LibC::Int,
        seek_sec : LibC::Double,
        out_rgba : UInt8**,
        out_w : LibC::Int*,
        out_h : LibC::Int*,
      ) : LibC::Int

      fun citrine_media_decode_image_memory_rgba(
        data : UInt8*,
        data_len : LibC::SizeT,
        target_w : LibC::Int,
        target_h : LibC::Int,
        scale_algo : LibC::Int,
        out_rgba : UInt8**,
        out_w : LibC::Int*,
        out_h : LibC::Int*,
      ) : LibC::Int

      fun citrine_media_encode_png_file(
        output_path : LibC::Char*,
        rgba : UInt8*,
        width : LibC::Int,
        height : LibC::Int,
      ) : LibC::Int

      fun citrine_media_detect_opaque_crop(
        path : LibC::Char*,
        alpha_threshold : LibC::Int,
        out_x : LibC::Int*,
        out_y : LibC::Int*,
        out_w : LibC::Int*,
        out_h : LibC::Int*,
        out_src_w : LibC::Int*,
        out_src_h : LibC::Int*,
      ) : LibC::Int

      fun citrine_media_audio_open(
        path : LibC::Char*,
        stream_index : LibC::Int,
        out_sample_rate : LibC::Int,
        out_channels : LibC::Int,
        start_sec : LibC::Double,
        duration_sec : LibC::Double,
        gain : LibC::Float,
      ) : AudioStream

      fun citrine_media_audio_read_s16le(
        st : AudioStream,
        dst_samples : Int16*,
        max_frames : LibC::Int,
      ) : LibC::Int

      fun citrine_media_audio_close(st : AudioStream) : Void

      fun citrine_media_video_open(
        path : LibC::Char*,
        out_w : LibC::Int,
        out_h : LibC::Int,
        fps_num : LibC::Int,
        fps_den : LibC::Int,
        pix_mode : LibC::Int,
        letterbox : LibC::Int,
        scale_algo : LibC::Int,
        start_sec : LibC::Double,
        duration_sec : LibC::Double,
      ) : VideoStream

      fun citrine_media_video_read_frame(
        st : VideoStream,
        dst_pixels : UInt8*,
      ) : LibC::Int

      fun citrine_media_video_close(st : VideoStream) : Void

      fun citrine_media_extract_subtitles_srt(
        path : LibC::Char*,
        stream_index : LibC::Int,
        out_srt : LibC::Char**,
        out_len : LibC::SizeT*,
      ) : LibC::Int

      fun citrine_media_transcode_mpeg2_m2v(
        input_path : LibC::Char*,
        output_m2v_path : LibC::Char*,
        width : LibC::Int,
        height : LibC::Int,
        fps_num : LibC::Int,
        fps_den : LibC::Int,
        bitrate_kbps : LibC::Int,
        duration_sec : LibC::Double,
      ) : LibC::Int
    end

    module EmbeddedMedia
      enum ScaleAlgo
        Point    = 0
        Bilinear = 1
        Bicubic  = 2
        Area     = 3
        Lanczos  = 4
      end

      def self.available? : Bool
        !version.empty?
      end

      def self.version : String
        ptr = LibCitrineMedia.citrine_media_version
        ptr.null? ? "" : String.new(ptr)
      end

      # Returns `ffprobe`-compatible JSON string for any container or media file.
      def self.probe_json(path : String) : String?
        return nil unless File.exists?(path)
        json_ptr = Pointer(LibC::Char).null
        json_len = LibC::SizeT.new(0)
        rc = LibCitrineMedia.citrine_media_probe_json(path, pointerof(json_ptr), pointerof(json_len))
        return nil if rc != 0 || json_ptr.null?
        begin
          String.new(json_ptr.as(UInt8*), json_len.to_i)
        ensure
          LibCitrineMedia.citrine_media_free(json_ptr.as(Void*))
        end
      end

      def self.probe_doc(path : String) : JSON::Any?
        raw = probe_json(path)
        return nil unless raw && !raw.empty?
        JSON.parse(raw) rescue nil
      end

      # Decodes an image file (or embedded cover art / video timestamp frame) to tight RGBA8888 bytes.
      def self.decode_image_rgba(
        path : String,
        target_w : Int32 = 0,
        target_h : Int32 = 0,
        scale : ScaleAlgo = ScaleAlgo::Lanczos,
        crop_x : Int32 = 0,
        crop_y : Int32 = 0,
        crop_w : Int32 = 0,
        crop_h : Int32 = 0,
        crop_square : Bool = false,
        prefer_attached_pic : Bool = false,
        seek_sec : Float64 = -1.0,
      ) : Tuple(Bytes, Int32, Int32)?
        return nil unless File.exists?(path)
        rgba_ptr = Pointer(UInt8).null
        out_w = 0
        out_h = 0
        rc = LibCitrineMedia.citrine_media_decode_image_rgba(
          path,
          target_w,
          target_h,
          scale.value,
          crop_x,
          crop_y,
          crop_w,
          crop_h,
          crop_square ? 1 : 0,
          prefer_attached_pic ? 1 : 0,
          seek_sec,
          pointerof(rgba_ptr),
          pointerof(out_w),
          pointerof(out_h)
        )
        return nil if rc != 0 || rgba_ptr.null? || out_w <= 0 || out_h <= 0
        begin
          byte_count = out_w * out_h * 4
          copy = Bytes.new(byte_count)
          copy.copy_from(Slice.new(rgba_ptr, byte_count))
          {copy, out_w, out_h}
        ensure
          LibCitrineMedia.citrine_media_free(rgba_ptr.as(Void*))
        end
      end

      # Decodes an image from in-memory bytes (PNG, JPEG, WebP, TGA, BMP, GIF) to RGBA8888.
      def self.decode_image_memory_rgba(
        bytes : Bytes,
        target_w : Int32 = 0,
        target_h : Int32 = 0,
        scale : ScaleAlgo = ScaleAlgo::Lanczos,
      ) : Tuple(Bytes, Int32, Int32)?
        return nil if bytes.empty?
        rgba_ptr = Pointer(UInt8).null
        out_w = 0
        out_h = 0
        rc = LibCitrineMedia.citrine_media_decode_image_memory_rgba(
          bytes.to_unsafe,
          LibC::SizeT.new(bytes.size),
          target_w,
          target_h,
          scale.value,
          pointerof(rgba_ptr),
          pointerof(out_w),
          pointerof(out_h)
        )
        return nil if rc != 0 || rgba_ptr.null? || out_w <= 0 || out_h <= 0
        begin
          byte_count = out_w * out_h * 4
          copy = Bytes.new(byte_count)
          copy.copy_from(Slice.new(rgba_ptr, byte_count))
          {copy, out_w, out_h}
        ensure
          LibCitrineMedia.citrine_media_free(rgba_ptr.as(Void*))
        end
      end

      # Decodes an image and contain-pads it onto an `(out_w, out_h)` RGBA8888 canvas with `pad_rgba` background.
      def self.decode_image_contain_pad_rgba(
        path : String,
        out_w : Int32,
        out_h : Int32,
        scale : ScaleAlgo = ScaleAlgo::Lanczos,
        crop_x : Int32 = 0,
        crop_y : Int32 = 0,
        crop_w : Int32 = 0,
        crop_h : Int32 = 0,
        pad_rgba : StaticArray(UInt8, 4) = StaticArray[0_u8, 0_u8, 0_u8, 0_u8],
      ) : Bytes?
        raw_tup = decode_image_rgba(
          path,
          target_w: 0,
          target_h: 0,
          scale: ScaleAlgo::Point,
          crop_x: crop_x,
          crop_y: crop_y,
          crop_w: crop_w,
          crop_h: crop_h
        )
        return nil unless raw_tup
        _, src_w, src_h = raw_tup
        return nil if src_w <= 0 || src_h <= 0

        ratio = ::Math.min(out_w.to_f64 / src_w.to_f64, out_h.to_f64 / src_h.to_f64)
        inner_w = (src_w.to_f64 * ratio).round.to_i.clamp(1, out_w)
        inner_h = (src_h.to_f64 * ratio).round.to_i.clamp(1, out_h)

        scaled_tup = decode_image_rgba(
          path,
          target_w: inner_w,
          target_h: inner_h,
          scale: scale,
          crop_x: crop_x,
          crop_y: crop_y,
          crop_w: crop_w,
          crop_h: crop_h
        )
        return nil unless scaled_tup
        inner_rgba, iw, ih = scaled_tup

        if iw == out_w && ih == out_h
          return inner_rgba
        end

        canvas = Bytes.new(out_w * out_h * 4)
        if pad_rgba[0] != 0_u8 || pad_rgba[1] != 0_u8 || pad_rgba[2] != 0_u8 || pad_rgba[3] != 0_u8
          (out_w * out_h).times do |i|
            o = i << 2
            canvas[o] = pad_rgba[0]
            canvas[o + 1] = pad_rgba[1]
            canvas[o + 2] = pad_rgba[2]
            canvas[o + 3] = pad_rgba[3]
          end
        end

        ox = (out_w - iw) // 2
        oy = (out_h - ih) // 2
        ih.times do |y|
          src_off = y * iw * 4
          dst_off = ((oy + y) * out_w + ox) * 4
          canvas[dst_off, iw * 4].copy_from(inner_rgba[src_off, iw * 4])
        end
        canvas
      end

      def self.encode_png_file(output_path : String, rgba : Bytes, width : Int32, height : Int32) : Bool
        return false if width <= 0 || height <= 0 || rgba.size < width * height * 4
        Dir.mkdir_p(File.dirname(output_path))
        LibCitrineMedia.citrine_media_encode_png_file(output_path, rgba.to_unsafe, width, height) == 0
      end

      def self.extract_embedded_cover_png(audio_path : String, output_png_path : String) : Bool
        tup = decode_image_rgba(audio_path, prefer_attached_pic: true)
        return false unless tup
        rgba, w, h = tup
        encode_png_file(output_png_path, rgba, w, h)
      end

      def self.detect_opaque_crop(path : String, alpha_threshold : UInt8 = 16_u8) : NamedTuple(x: Int32, y: Int32, width: Int32, height: Int32, src_width: Int32, src_height: Int32)?
        return nil unless File.exists?(path)
        cx = 0; cy = 0; cw = 0; ch = 0; sw = 0; sh = 0
        rc = LibCitrineMedia.citrine_media_detect_opaque_crop(
          path,
          alpha_threshold.to_i32,
          pointerof(cx),
          pointerof(cy),
          pointerof(cw),
          pointerof(ch),
          pointerof(sw),
          pointerof(sh)
        )
        return nil if rc != 0 || cw <= 0 || ch <= 0
        {x: cx, y: cy, width: cw, height: ch, src_width: sw, src_height: sh}
      end

      def self.extract_subtitles_srt(path : String, stream_index : Int32 = -1) : String
        return "" unless File.exists?(path)
        srt_ptr = Pointer(LibC::Char).null
        srt_len = LibC::SizeT.new(0)
        rc = LibCitrineMedia.citrine_media_extract_subtitles_srt(path, stream_index, pointerof(srt_ptr), pointerof(srt_len))
        return "" if rc != 0 || srt_ptr.null?
        begin
          String.new(srt_ptr.as(UInt8*), srt_len.to_i)
        ensure
          LibCitrineMedia.citrine_media_free(srt_ptr.as(Void*))
        end
      end

      def self.transcode_mpeg2_m2v(
        input_path : String,
        output_m2v_path : String,
        width : Int32,
        height : Int32,
        fps_num : Int32,
        fps_den : Int32 = 1,
        bitrate_kbps : Int32 = 2000,
        duration_sec : Float64 = 0.0,
      ) : Bool
        return false unless File.exists?(input_path)
        Dir.mkdir_p(File.dirname(output_m2v_path))
        rc = LibCitrineMedia.citrine_media_transcode_mpeg2_m2v(
          input_path,
          output_m2v_path,
          width,
          height,
          fps_num,
          fps_den,
          bitrate_kbps,
          duration_sec
        )
        rc == 0 && File.exists?(output_m2v_path) && File.size(output_m2v_path) > 0
      end

      # Constant-memory `IO` stream reading interleaved `s16le` PCM directly from `LibCitrineMedia::AudioStream`.
      class PcmStreamIO < IO
        getter channels : Int32
        getter sample_rate : Int32
        @handle : LibCitrineMedia::AudioStream
        @closed : Bool = false
        @rem_bytes : Bytes = Bytes.empty

        def self.open(
          path : String,
          sample_rate : Int32 = 24_000,
          channels : Int32 = 2,
          stream_index : Int32 = -1,
          start_sec : Float64 = 0.0,
          duration_sec : Float64? = nil,
          gain : Float32 = 1.0_f32,
        ) : PcmStreamIO?
          return nil unless File.exists?(path)
          ch = channels.clamp(1, 2)
          sr = sample_rate.clamp(4_000, 48_000)
          dur = duration_sec || 0.0
          h = LibCitrineMedia.citrine_media_audio_open(path, stream_index, sr, ch, start_sec, dur, gain)
          return nil if h.null?
          new(h, sr, ch)
        end

        def self.open(
          path : String,
          sample_rate : Int32 = 24_000,
          channels : Int32 = 2,
          stream_index : Int32 = -1,
          start_sec : Float64 = 0.0,
          duration_sec : Float64? = nil,
          gain : Float32 = 1.0_f32,
          &block : PcmStreamIO -> T
        ) : T? forall T
          st = open(path, sample_rate, channels, stream_index, start_sec, duration_sec, gain)
          return nil unless st
          begin
            yield st
          ensure
            st.close
          end
        end

        def initialize(@handle : LibCitrineMedia::AudioStream, @sample_rate : Int32, @channels : Int32)
        end

        def read(slice : Bytes) : Int32
          return 0 if @closed || slice.empty?
          copied = 0

          if !@rem_bytes.empty?
            take = ::Math.min(slice.size, @rem_bytes.size)
            slice[0, take].copy_from(@rem_bytes[0, take])
            copied += take
            @rem_bytes = (take < @rem_bytes.size) ? @rem_bytes[take..] : Bytes.empty
            return copied if copied >= slice.size
          end

          frame_bytes = @channels * 2
          rem_len = slice.size - copied
          full_frames = rem_len // frame_bytes

          if full_frames > 0
            dst_i16 = (slice.to_unsafe + copied).as(Int16*)
            got_frames = LibCitrineMedia.citrine_media_audio_read_s16le(@handle, dst_i16, full_frames)
            if got_frames > 0
              copied += got_frames * frame_bytes
            else
              return copied
            end
          end

          tail = slice.size - copied
          if tail > 0 && tail < frame_bytes
            tmp_frame = Bytes.new(frame_bytes)
            got = LibCitrineMedia.citrine_media_audio_read_s16le(@handle, tmp_frame.to_unsafe.as(Int16*), 1)
            if got > 0
              slice[copied, tail].copy_from(tmp_frame[0, tail])
              copied += tail
              @rem_bytes = tmp_frame[tail..]
            end
          end

          copied
        end

        def write(slice : Bytes) : NoReturn
          raise IO::Error.new("PcmStreamIO is read-only")
        end

        def close : Nil
          return if @closed
          @closed = true
          LibCitrineMedia.citrine_media_audio_close(@handle) unless @handle.null?
        end
      end

      # Decodes an entire audio track to an in-memory `Slice(Int16)` + `(sample_rate, channels)` for `.vag` SoundAsset creation.
      def self.decode_audio_samples(
        path : String,
        sample_rate : Int32 = 22_050,
        channels : Int32 = 1,
        duration_sec : Float64? = nil,
        gain : Float32 = 1.0_f32,
      ) : Slice(Int16)?
        ch = channels.clamp(1, 2)
        PcmStreamIO.open(path, sample_rate: sample_rate, channels: ch, duration_sec: duration_sec, gain: gain) do |pcm_io|
          mem = IO::Memory.new
          buf = Bytes.new(32_768)
          while (n = pcm_io.read(buf)) > 0
            mem.write(buf[0, n])
          end
          raw = mem.to_slice
          count = raw.size // 2
          return nil if count <= 0
          out = Slice(Int16).new(count)
          count.times do |i|
            out[i] = IO::ByteFormat::LittleEndian.decode(Int16, raw[i * 2, 2])
          end
          out
        end
      end

      # Constant-memory CFR-paced video frame reader (`RGB24` or `RGBA32`).
      class VideoFrameStream
        @handle : LibCitrineMedia::VideoStream
        @closed : Bool = false
        getter width : Int32
        getter height : Int32
        getter bytes_per_pixel : Int32

        def self.open(
          path : String,
          width : Int32,
          height : Int32,
          fps_num : Int32,
          fps_den : Int32 = 1,
          rgba : Bool = false,
          letterbox : Bool = true,
          scale : ScaleAlgo = ScaleAlgo::Bicubic,
          start_sec : Float64 = 0.0,
          duration_sec : Float64 = 0.0,
        ) : VideoFrameStream?
          return nil unless File.exists?(path)
          h = LibCitrineMedia.citrine_media_video_open(
            path,
            width,
            height,
            ::Math.max(1, fps_num),
            ::Math.max(1, fps_den),
            rgba ? 1 : 0,
            letterbox ? 1 : 0,
            scale.value,
            start_sec,
            duration_sec
          )
          return nil if h.null?
          new(h, width, height, rgba ? 4 : 3)
        end

        def self.open(
          path : String,
          width : Int32,
          height : Int32,
          fps_num : Int32,
          fps_den : Int32 = 1,
          rgba : Bool = false,
          letterbox : Bool = true,
          scale : ScaleAlgo = ScaleAlgo::Bicubic,
          start_sec : Float64 = 0.0,
          duration_sec : Float64 = 0.0,
          &block : VideoFrameStream -> T
        ) : T? forall T
          st = open(path, width, height, fps_num, fps_den, rgba, letterbox, scale, start_sec, duration_sec)
          return nil unless st
          begin
            yield st
          ensure
            st.close
          end
        end

        def initialize(@handle : LibCitrineMedia::VideoStream, @width : Int32, @height : Int32, @bytes_per_pixel : Int32)
        end

        def read_frame(dst : Bytes) : Bool
          return false if @closed
          need = @width * @height * @bytes_per_pixel
          return false if dst.size < need
          LibCitrineMedia.citrine_media_video_read_frame(@handle, dst.to_unsafe) > 0
        end

        def close : Nil
          return if @closed
          @closed = true
          LibCitrineMedia.citrine_media_video_close(@handle) unless @handle.null?
        end
      end
    end
  end
end
