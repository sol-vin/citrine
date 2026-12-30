require "json"
require "libffmpeg"

module Citrine
  module Importers
    alias LibCitrineMedia = LibFFmpeg

    # Zero-CLI in-process FFmpeg 7.1.1 media engine backed by `sol-vin/libffmpeg`
    # across Windows (MSVC), Linux, macOS, and WebAssembly (Emscripten).
    module EmbeddedMedia
      enum ScaleAlgo
        Point    = 0
        Bilinear = 1
        Bicubic  = 2
        Area     = 3
        Lanczos  = 4

        def to_ffmpeg : FFmpeg::ScaleAlgo
          FFmpeg::ScaleAlgo.from_value(value)
        end
      end

      def self.available? : Bool
        FFmpeg.available?
      end

      def self.version : String
        FFmpeg.version
      end

      def self.probe_json(path : String) : String?
        FFmpeg.probe_json(path)
      end

      def self.probe_doc(path : String) : JSON::Any?
        FFmpeg.probe_doc(path)
      end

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
        FFmpeg::Image.decode_rgba(
          path,
          target_w: target_w,
          target_h: target_h,
          scale: scale.to_ffmpeg,
          crop_x: crop_x,
          crop_y: crop_y,
          crop_w: crop_w,
          crop_h: crop_h,
          crop_square: crop_square,
          prefer_attached_pic: prefer_attached_pic,
          seek_sec: seek_sec
        )
      end

      def self.decode_image_memory_rgba(
        bytes : Bytes,
        target_w : Int32 = 0,
        target_h : Int32 = 0,
        scale : ScaleAlgo = ScaleAlgo::Lanczos,
      ) : Tuple(Bytes, Int32, Int32)?
        FFmpeg::Image.decode_memory_rgba(bytes, target_w: target_w, target_h: target_h, scale: scale.to_ffmpeg)
      end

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
        FFmpeg::Image.contain_pad_rgba(
          path,
          out_w: out_w,
          out_h: out_h,
          scale: scale.to_ffmpeg,
          crop_x: crop_x,
          crop_y: crop_y,
          crop_w: crop_w,
          crop_h: crop_h,
          pad_rgba: pad_rgba
        )
      end

      def self.encode_png_file(output_path : String, rgba : Bytes, width : Int32, height : Int32) : Bool
        FFmpeg::Image.encode_png(output_path, rgba, width, height)
      end

      def self.extract_embedded_cover_png(audio_path : String, output_png_path : String) : Bool
        FFmpeg::Image.extract_cover_png(audio_path, output_png_path)
      end

      def self.detect_opaque_crop(path : String, alpha_threshold : UInt8 = 16_u8) : NamedTuple(x: Int32, y: Int32, width: Int32, height: Int32, src_width: Int32, src_height: Int32)?
        cb = FFmpeg::Image.detect_opaque_crop(path, alpha_threshold)
        return nil unless cb
        {x: cb.x, y: cb.y, width: cb.width, height: cb.height, src_width: cb.src_width, src_height: cb.src_height}
      end

      def self.extract_subtitles_srt(path : String, stream_index : Int32 = -1) : String
        FFmpeg::Subtitle.extract_srt(path, stream_index)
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
        FFmpeg::Video.transcode_mpeg2_m2v(
          input_path,
          output_m2v_path,
          width,
          height,
          fps_num,
          fps_den,
          bitrate_kbps,
          duration_sec
        )
      end

      alias PcmStreamIO = FFmpeg::Audio::Stream

      def self.decode_audio_samples(
        path : String,
        sample_rate : Int32 = 22_050,
        channels : Int32 = 1,
        duration_sec : Float64? = nil,
        gain : Float32 = 1.0_f32,
      ) : Slice(Int16)?
        FFmpeg::Audio.decode_s16le(
          path,
          sample_rate: sample_rate,
          channels: channels,
          duration_sec: duration_sec,
          gain: gain
        )
      end

      class VideoFrameStream
        @inner : FFmpeg::Video::FrameStream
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
          dur = duration_sec > 0.0 ? duration_sec : nil
          st = FFmpeg::Video::FrameStream.open(
            path,
            width: width,
            height: height,
            fps_num: fps_num,
            fps_den: fps_den,
            rgba: rgba,
            letterbox: letterbox,
            scale: scale.to_ffmpeg,
            start_sec: start_sec,
            duration_sec: dur
          )
          st ? new(st) : nil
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

        def initialize(@inner : FFmpeg::Video::FrameStream)
          @width = @inner.width
          @height = @inner.height
          @bytes_per_pixel = @inner.bytes_per_pixel
        end

        def read_frame(dst : Bytes) : Bool
          @inner.read_frame(dst)
        end

        def close : Nil
          @inner.close
        end
      end
    end
  end
end
