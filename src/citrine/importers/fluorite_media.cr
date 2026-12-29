require "fluorite/version"
require "fluorite/error"
require "fluorite/config"
require "fluorite/probe/models"
require "fluorite/probe/runner"
require "fluorite/dsl/input"
require "fluorite/dsl/output"
require "fluorite/dsl/filter_graph"
require "fluorite/dsl/command"
require "fluorite/dsl/builder"
require "fluorite/runner/progress"
require "fluorite/runner/process_runner"
require "json"
require "./embedded_media"
require "./sound_importer"
require "./image_importer"
require "./cas_encoder"
require "./cvf_encoder"
require "./audio_dsp"
require "./texture_conditioner"
require "./fbx_importer"
require "./collada_stl_importer"
require "./collision_baker"
require "./tscn_importer"

module Fluorite
  module Probe
    def self.run(target : String) : ProbeResult
      json_str = Citrine::Importers::EmbeddedMedia.probe_json(target)
      if json_str.nil? || json_str.strip.empty?
        raise FFprobeError.new("Embedded media probe failed on '#{target}'")
      end
      ProbeResult.from_json(json_str)
    rescue ex : JSON::ParseException
      raise FFprobeError.new("Failed to parse media probe JSON output: #{ex.message}")
    end
  end

  def self.probe(target : String) : Probe::ProbeResult
    Probe.run(target)
  end

  def self.build(&)
    builder = DSL::Builder.new
    with builder yield builder
    builder.command
  end
end

module Citrine
  module Importers
    module FluoriteMedia
      # Metadata descriptor for an optical CD-DA audio track
      record AudioTrackMetadata,
        track_number : Int32,
        title : String,
        artist : String,
        album : String,
        duration_seconds : Float64,
        sector_count : UInt32,
        source_file : String,
        output_file : String do
        include JSON::Serializable
      end
      # Video presets optimized for PlayStation 2 Emotion Engine & IPU
      record VideoConfig,
        fps : Int32 = 15,
        width : Int32 = 512,
        height : Int32 = 448,
        bitrate : String = "2000k",
        dvd_track : Bool = false,
        loop_video : Bool = false

      # Audio presets optimized for PlayStation 2 SPU2 4-bit ADPCM
      record AudioConfig,
        sample_rate : Int32 = 22050,
        channels : Int32 = 1,
        loop_audio : Bool = false,
        duration_seconds : Float64? = nil

      # CD-DA presets compliant with Red Book Compact Disc Digital Audio (44.1 kHz, 16-bit signed stereo Linear PCM)
      record CddaConfig,
        sample_rate : Int32 = 44100,
        channels : Int32 = 2,
        sector_size : Int32 = 2352,
        duration_seconds : Float64? = nil

      # Texture presets optimized for PlayStation 2 Graphics Synthesizer CLUT
      record TextureConfig,
        clut_bits : Int32 = 8,
        width : Int32? = nil,
        height : Int32? = nil

      # DVD Track Layout for the "DVD Video Track Trick"
      # Hiding video data in raw interleaved DVD sectors outside ISO9660 filesystem
      record DvdTrackMetadata,
        path : String,
        sector_size : Int32,
        total_sectors : Int64,
        fps : Int32,
        width : Int32,
        height : Int32,
        bitrate : String,
        estimated_lba_start : Int64 = 0_i64

      def self.ffmpeg_installed? : Bool
        EmbeddedMedia.available?
      end

      def self.probe(target_path : String) : Fluorite::Probe::ProbeResult
        Fluorite.probe(target_path)
      end

      # Converts any media video input into PS2 IPU-compatible MPEG-2 Video Stream (.pss / .mpg)
      # using the statically embedded `libavcodec` MPEG-2 encoder (zero external CLI required).
      def self.convert_video(
        input_path : String,
        output_path : String,
        config : VideoConfig = VideoConfig.new,
        &progress_block : Fluorite::Runner::Progress -> Nil
      ) : Tuple(Process::Status, DvdTrackMetadata?)
        kbps = config.bitrate.downcase.rstrip('k').to_i? || 2000
        ok = EmbeddedMedia.transcode_mpeg2_m2v(
          input_path,
          output_path,
          config.width,
          config.height,
          config.fps,
          1,
          kbps
        )

        if ok && config.dvd_track && File.exists?(output_path)
          cur_sz = File.size(output_path)
          rem = (2048_i64 - (cur_sz % 2048_i64)) % 2048_i64
          if rem > 0
            File.open(output_path, "ab") { |f| f.write(Bytes.new(rem.to_i, 0_u8)) }
          end
        end

        status = Process::Status[ok ? 0 : 1]

        metadata : DvdTrackMetadata? = nil
        if ok && config.dvd_track && File.exists?(output_path)
          file_size = File.size(output_path)
          sector_count = (file_size + 2047) // 2048
          metadata = DvdTrackMetadata.new(
            path: output_path,
            sector_size: 2048,
            total_sectors: sector_count,
            fps: config.fps,
            width: config.width,
            height: config.height,
            bitrate: config.bitrate
          )

          track_file = "#{output_path}.track_info"
          File.open(track_file, "w") do |f|
            f.puts "# Citrine PS2 DVD Video Track Descriptor"
            f.puts "file=#{File.basename(output_path)}"
            f.puts "sector_size=2048"
            f.puts "total_sectors=#{sector_count}"
            f.puts "fps=#{config.fps}"
            f.puts "resolution=#{config.width}x#{config.height}"
            f.puts "bitrate=#{config.bitrate}"
          end
        end

        {status, metadata}
      end

      # Overload without progress block
      def self.convert_video(
        input_path : String,
        output_path : String,
        config : VideoConfig = VideoConfig.new,
      ) : Tuple(Process::Status, DvdTrackMetadata?)
        convert_video(input_path, output_path, config) { |_| }
      end

      # Converts any video file (MP4, MKV, AVI, MOV, WEBM) into a sector-interleaved
      # PlayStation 2 `CVF2` (or legacy `CVF1`) GS video + SPU2 ADPCM audio stream.
      def self.convert_to_cvf(
        input_path : String,
        output_path : String,
        fps : Int32 = 24,
        width : Int32 = 384,
        height : Int32 = 288,
        audio_rate : Int32 = 24000,
        loop_video : Bool = false,
        audio_channels : Int32 = 2,
        cvf_version : Int32 = 2,
        target_max_bytes : UInt64 = 3_950_000_000_u64,
        quality : Symbol = :auto,
      ) : Bool
        if cvf_version >= 2
          cfg = CvfEncoder::Cvf2EncodeConfig.new(
            width: CvfEncoder.align16_dim(width),
            height: CvfEncoder.align16_dim(height),
            fps_num: ::Math.max(1, fps),
            fps_den: 1,
            audio_rate: audio_rate,
            audio_channels: audio_channels.clamp(0, 2),
            loop_video: loop_video,
            dither: true,
            gop_frames: ::Math.max(8, fps),
            quality: quality,
            target_max_bytes: target_max_bytes
          )
          return CvfEncoder.encode_cvf2_from_ffmpeg(input_path, output_path, cfg) != nil
        end

        frame_bytes = width * height * 4
        frames = [] of TextureAsset
        EmbeddedMedia::VideoFrameStream.open(
          input_path,
          width: width,
          height: height,
          fps_num: ::Math.max(1, fps),
          fps_den: 1,
          rgba: true,
          letterbox: true
        ) do |vst|
          frame_buf = Bytes.new(frame_bytes)
          while vst.read_frame(frame_buf)
            copy_buf = Bytes.new(frame_bytes)
            copy_buf.copy_from(frame_buf)
            frames << ImageImporter.to_psmt8(TextureAsset.new(width, height, GSColorFormat::PSMCT32, copy_buf))
          end
        end
        return false if frames.empty?

        snd : SoundAsset? = nil
        if pcm_slice = EmbeddedMedia.decode_audio_samples(input_path, sample_rate: audio_rate, channels: 1)
          snd = SoundAsset.new(audio_rate, 1, 16, pcm_slice.to_a)
        end

        Dir.mkdir_p(File.dirname(output_path))
        cvf_bytes = CvfEncoder.encode(frames, fps: fps, sound: snd, loop_video: loop_video)
        File.write(output_path, cvf_bytes)
        true
      end

      # Converts any audio or video stream into PlayStation 2 Sony SPU2 4-bit ADPCM (.vag)
      def self.convert_audio(
        input_path : String,
        output_path : String,
        config : AudioConfig = AudioConfig.new,
      ) : Bool
        pcm_slice = EmbeddedMedia.decode_audio_samples(
          input_path,
          sample_rate: config.sample_rate,
          channels: config.channels,
          duration_sec: config.duration_seconds
        )
        return false unless pcm_slice && pcm_slice.size > 0

        sound_asset = SoundAsset.new(config.sample_rate, config.channels.clamp(1, 2), 16, pcm_slice.to_a)
        vag_name = File.basename(output_path, File.extname(output_path))[0...::Math.min(16, File.basename(output_path, File.extname(output_path)).size)]
        vag_bytes = SoundImporter.to_vag(sound_asset, vag_name, loop_audio: config.loop_audio)

        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, vag_bytes)
        true
      end

      # Converts any audio or video stream into PlayStation 2 Citrine Audio Stream (.cas)
      # using constant-memory chunked EmbeddedMedia -> SPU2 ADPCM bank streaming.
      def self.convert_to_cas(
        input_path : String,
        output_path : String,
        bitrate : Int32 = 96_000,
        channels : Int32 = 1,
        loop_audio : Bool = true,
        sample_rate : Int32? = nil,
      ) : Bool
        config = CasConfig.new(bitrate: bitrate, channels: channels, loop_audio: loop_audio, sample_rate: sample_rate)
        CasEncoder.encode_from_ffmpeg(
          input_path,
          output_path,
          sample_rate: config.sample_rate,
          channels: config.channels,
          loop_audio: config.loop_audio
        )
      end

      # Converts any audio or video stream into a Red Book CD-DA raw PCM sector stream (2,352 bytes/sector)
      def self.convert_cdda(
        input_path : String,
        output_path : String,
        config : CddaConfig = CddaConfig.new,
      ) : Bool
        Dir.mkdir_p(File.dirname(output_path))
        wrote = false
        EmbeddedMedia::PcmStreamIO.open(
          input_path,
          sample_rate: config.sample_rate,
          channels: config.channels,
          duration_sec: config.duration_seconds
        ) do |pcm_io|
          raw_size = 0_i64
          buf = Bytes.new(32_768)
          File.open(output_path, "wb") do |out_f|
            while (n = pcm_io.read(buf)) > 0
              out_f.write(buf[0, n])
              raw_size += n
            end
            if raw_size > 0
              pad_bytes = (config.sector_size.to_i64 - (raw_size % config.sector_size.to_i64)) % config.sector_size.to_i64
              out_f.write(Bytes.new(pad_bytes.to_i, 0_u8)) if pad_bytes > 0
              wrote = true
            end
          end
        end
        File.delete(output_path) if !wrote && File.exists?(output_path)
        wrote
      end

      # Converts any image format (PNG, JPG, BMP, WebP, TGA, GIF) into PS2 GS Paletted Texture (.cbt)
      def self.convert_texture(
        input_path : String,
        output_path : String,
        config : TextureConfig = TextureConfig.new,
      ) : Bool
        w = config.width || 128
        h = config.height || 128

        raw_bytes = EmbeddedMedia.decode_image_contain_pad_rgba(input_path, w, h)
        return false unless raw_bytes && raw_bytes.size >= w * h * 4

        tex = TextureAsset.new(w, h, GSColorFormat::PSMCT32, raw_bytes)
        tex_asset = if config.clut_bits == 8
                      ImageImporter.to_paletted_8bit(tex)
                    else
                      tex
                    end

        Dir.mkdir_p(File.dirname(output_path))
        cbt_bytes = ImageImporter.export_cbt(tex_asset)
        File.write(output_path, cbt_bytes)
        true
      end

      # Automatically inspects and converts all assets in a media folder
      def self.auto_import_directory(
        input_dir : String,
        output_dir : String,
        &logger : String -> Nil
      ) : Tuple(Int32, Int64, Int64)
        Dir.mkdir_p(output_dir) unless Dir.exists?(output_dir)

        converted_count = 0
        original_total_bytes = 0_i64
        optimized_total_bytes = 0_i64

        video_exts = [".mp4", ".mkv", ".avi", ".mov", ".webm", ".flv"]
        audio_exts = [".mp3", ".wav", ".ogg", ".flac", ".m4a", ".aac"]
        image_exts = [".png", ".jpg", ".jpeg", ".bmp", ".tga", ".webp"]
        model_exts = [".glb", ".gltf", ".obj", ".fbx", ".dae", ".stl"]
        font_exts = [".ttf", ".ttc", ".fnt"]

        # First convert 3D models & their referenced material textures so we track conditioned textures
        Dir.glob("#{input_dir.gsub('\\', '/')}/**/*") do |file|
          next unless File.file?(file)
          ext = File.extname(file).downcase
          basename = File.basename(file, ext)
          orig_size = File.size(file)

          if video_exts.includes?(ext)
            out_file = File.join(output_dir, "#{basename}.pss")
            logger.call("Converting video #{file} -> #{out_file} (15 FPS downsampling, MPEG-2 IPU)...")
            status, _ = convert_video(file, out_file, VideoConfig.new(fps: 15))
            if status.success?
              opt_size = File.size(out_file)
              converted_count += 1
              original_total_bytes += orig_size
              optimized_total_bytes += opt_size
            end
          elsif audio_exts.includes?(ext)
            out_file = File.join(output_dir, "#{basename}.vag")
            logger.call("Converting audio #{file} -> #{out_file} (SPU2 4-bit ADPCM, 22.05kHz)...")
            if convert_audio(file, out_file, AudioConfig.new(sample_rate: 22050))
              opt_size = File.size(out_file)
              converted_count += 1
              original_total_bytes += orig_size
              optimized_total_bytes += opt_size
            end
          elsif model_exts.includes?(ext)
            out_file = File.join(output_dir, "#{basename}.cbm")
            logger.call("Converting 3D model #{file} -> #{out_file} (CBM2 + POT .cbt material textures)...")
            begin
              base_dir = File.dirname(File.expand_path(file))
              mdl = case ext
                    when ".glb"  then MeshImporter.import_glb(File.read(file).to_slice, basename, base_dir: base_dir)
                    when ".gltf" then MeshImporter.import_gltf_model(File.read(file), nil, basename, base_dir: base_dir)
                    when ".fbx"  then FbxImporter.import(File.read(file).to_slice, basename)
                    when ".dae"  then ColladaImporter.import(File.read(file), basename)
                    when ".stl"  then StlImporter.import(File.read(file).to_slice, basename)
                    else              MeshImporter.import_obj_model(File.read(file), basename, base_dir: base_dir, flip_v: true)
                    end
              File.write(out_file, MeshImporter.export_cbm2(mdl))
              converted_count += 1
              original_total_bytes += orig_size
              optimized_total_bytes += File.size(out_file)
            rescue
            end
          elsif font_exts.includes?(ext)
            out_file = File.join(output_dir, "#{basename}.cbf")
            logger.call("Rasterizing font #{file} -> #{out_file} (PSMT8 .cbf)...")
            begin
              fnt = ext == ".fnt" ? FontImporter.import_fnt_file(file, basename) : FontImporter.import_ttf(File.read(file).to_slice, 16, basename)
              File.write(out_file, fnt.to_cbf)
              converted_count += 1
              original_total_bytes += orig_size
              optimized_total_bytes += File.size(out_file)
            rescue
            end
          elsif image_exts.includes?(ext)
            out_file = File.join(output_dir, "#{basename}.cbt")
            logger.call("Converting texture #{file} -> #{out_file} (GS CLUT8 256 colors)...")
            begin
              TextureConditioner.condition_to_cbt(file, out_file, max_dim: 256, fit_mode: TextureConditioner::FitMode::Stretch)
              opt_size = File.size(out_file)
              converted_count += 1
              original_total_bytes += orig_size
              optimized_total_bytes += opt_size
            rescue
            end
          end
        end

        {converted_count, original_total_bytes, optimized_total_bytes}
      end

      # Embedded libavformat probe is always available in-process
      def self.ffprobe_installed? : Bool
        EmbeddedMedia.available?
      end

      # Extracts audio track metadata (track number, title, artist, album, duration) via EmbeddedMedia
      def self.extract_audio_metadata(input_path : String) : AudioTrackMetadata
        filename = File.basename(input_path)
        default_title = File.basename(input_path, File.extname(input_path))
        default_track = 1
        default_artist = "Unknown Artist"
        default_album = "Unknown Album"
        default_duration = 0.0_f64

        if md = filename.match(/(?:^|\b|[-_])0*(\d{1,2})\s*[-_.]?\s*(.*?)\.[^.]+$/i)
          default_track = md[1].to_i
          clean_title = md[2].strip
          default_title = clean_title unless clean_title.empty?
        end

        if parsed = EmbeddedMedia.probe_doc(input_path)
          begin
            if dur_val = parsed.dig?("format", "duration")
              default_duration = dur_val.as_s.to_f64 rescue 0.0_f64
            elsif dur_val = parsed.dig?("streams", 0, "duration")
              default_duration = dur_val.as_s.to_f64 rescue 0.0_f64
            end

            tags_hash = Hash(String, String).new
            if fmt_tags = parsed.dig?("format", "tags").try(&.as_h?)
              fmt_tags.each { |k, v| tags_hash[k.to_s.downcase] = v.as_s? || v.to_s }
            end
            if strm_tags = parsed.dig?("streams", 0, "tags").try(&.as_h?)
              strm_tags.each { |k, v| tags_hash[k.to_s.downcase] ||= (v.as_s? || v.to_s) }
            end

            if trk_str = tags_hash["track"]?
              if md = trk_str.match(/^(\d+)/)
                default_track = md[1].to_i
              end
            end

            if t = tags_hash["title"]?
              default_title = t unless t.strip.empty?
            end

            if a = tags_hash["artist"]? || tags_hash["album_artist"]?
              default_artist = a unless a.strip.empty?
            end

            if alb = tags_hash["album"]?
              default_album = alb unless alb.strip.empty?
            end
          rescue
          end
        end

        sector_count = ((default_duration * 44100.0 * 4.0 + 2351.0) / 2352.0).to_u32

        AudioTrackMetadata.new(
          track_number: default_track,
          title: default_title,
          artist: default_artist,
          album: default_album,
          duration_seconds: default_duration,
          sector_count: sector_count,
          source_file: input_path,
          output_file: ""
        )
      end
    end
  end
end
