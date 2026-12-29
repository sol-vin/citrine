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
      ffprobe = Fluorite.config.ffprobe_path
      args = [
        "-v", "quiet",
        "-print_format", "json",
        "-show_format",
        "-show_streams",
        "-show_chapters",
        target,
      ]

      stdout = IO::Memory.new
      stderr = IO::Memory.new

      status = Process.run(ffprobe, args, input: Process::Redirect::Close, output: stdout, error: stderr)
      unless status.success?
        raise FFprobeError.new("ffprobe failed on '#{target}': #{stderr.to_s}")
      end

      json_str = stdout.to_s.strip
      if json_str.empty?
        raise FFprobeError.new("ffprobe returned empty output for '#{target}'")
      end

      ProbeResult.from_json(json_str)
    rescue ex : JSON::ParseException
      raise FFprobeError.new("Failed to parse ffprobe JSON output: #{ex.message}")
    end
  end

  module Runner
    class ProcessRunner
      def run_async : self
        ffmpeg = Fluorite.config.ffmpeg_path
        actual_args = ["-nostdin", "-progress", "pipe:1", "-nostats"] + @args
        @on_start_handlers.each(&.call(command_string))

        proc = Process.new(
          ffmpeg,
          actual_args,
          input: Process::Redirect::Close,
          output: Process::Redirect::Pipe,
          error: Process::Redirect::Pipe
        )
        @process = proc
        @running = true

        spawn do
          parse_progress_stream(proc.output)
        rescue
        end

        spawn do
          parse_stderr_stream(proc.error)
        rescue
        end

        self
      end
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
        Process.find_executable("ffmpeg") != nil
      end

      def self.probe(target_path : String) : Fluorite::Probe::ProbeResult
        Fluorite.probe(target_path)
      end

      # Converts any media video input into PS2 IPU-compatible MPEG-2 Program Stream (.pss / .mpg)
      # Defaults to 15 FPS downsampling to fit within PS2 4x DVD transfer limits (5.28 MB/s)
      # and IOP DMA buffer limits.
      def self.convert_video(
        input_path : String,
        output_path : String,
        config : VideoConfig = VideoConfig.new,
        &progress_block : Fluorite::Runner::Progress -> Nil
      ) : Tuple(Process::Status, DvdTrackMetadata?)
        raise "FFmpeg is not installed or not in PATH." unless ffmpeg_installed?

        cmd = Fluorite.build do
          overwrite!
          input(input_path)

          output(output_path) do |outp|
            # Force MPEG-2 video stream for PS2 IPU
            outp.video_codec("mpeg2video")
            outp.video_bitrate(config.bitrate)
            outp.fps(config.fps)
            outp.scale(config.width, config.height)

            # Standard GOP size for fast seek and IPU macroblock decoding
            outp.option("-g", config.fps.to_s)
            outp.option("-bf", "0") # Disable B-frames for low latency PS2 decoding

            if config.dvd_track
              # DVD Video Track Trick: sector-aligned MPEG-2 Program Stream (2048-byte sectors)
              outp.format("dvd")
              outp.option("-packetsize", "2048")
              outp.option("-muxrate", config.bitrate)
            else
              outp.format("mpeg")
            end
          end
        end

        status = cmd.run(&progress_block)

        metadata : DvdTrackMetadata? = nil
        if status.success? && config.dvd_track && File.exists?(output_path)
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

          # Write sector layout track descriptor file (.track_info)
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
        raise "FFmpeg is not installed or not in PATH." unless ffmpeg_installed?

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

        temp_raw = "#{output_path}.tmp_cvf_frames.rgba"
        temp_wav = "#{output_path}.tmp_cvf_audio.wav"
        frame_bytes = width * height * 4

        vf_filter = "fps=#{fps},scale=#{width}:#{height}:force_original_aspect_ratio=decrease,pad=#{width}:#{height}:(ow-iw)/2:(oh-ih)/2:color=0x000000FF"
        v_args = ["-nostdin", "-y", "-i", input_path, "-vf", vf_filter, "-f", "rawvideo", "-pix_fmt", "rgba", temp_raw]
        v_status = Process.run("ffmpeg", v_args, input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close)
        return false unless v_status.success? && File.exists?(temp_raw)

        a_args = ["-nostdin", "-y", "-i", input_path, "-vn", "-acodec", "pcm_s16le", "-ar", audio_rate.to_s, "-ac", "1", temp_wav]
        a_status = Process.run("ffmpeg", a_args, input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close)

        begin
          raw_video = File.read(temp_raw).to_slice
          num_frames = raw_video.size // frame_bytes
          return false if num_frames <= 0

          frames = Array(TextureAsset).new(num_frames)
          num_frames.times do |fi|
            slice = raw_video[fi * frame_bytes, frame_bytes]
            frames << ImageImporter.to_psmt8(TextureAsset.new(width, height, GSColorFormat::PSMCT32, slice))
          end

          snd : SoundAsset? = nil
          if a_status.success? && File.exists?(temp_wav) && File.size(temp_wav) > 44
            snd = SoundImporter.import_wav(File.read(temp_wav).to_slice)
          end

          cvf_bytes = CvfEncoder.encode(frames, fps: fps, sound: snd, loop_video: loop_video)
          File.write(output_path, cvf_bytes)
          true
        ensure
          File.delete(temp_raw) if File.exists?(temp_raw)
          File.delete(temp_wav) if File.exists?(temp_wav)
        end
      end

      # Converts any audio or video stream into PlayStation 2 Sony SPU2 4-bit ADPCM (.vag)
      def self.convert_audio(
        input_path : String,
        output_path : String,
        config : AudioConfig = AudioConfig.new,
      ) : Bool
        raise "FFmpeg is not installed or not in PATH." unless ffmpeg_installed?

        temp_wav = "#{output_path}.tmp_pcm.wav"

        # Step 1: Decode/resample source to 16-bit PCM WAV using Fluorite
        cmd = Fluorite.build do
          overwrite!
          input(input_path)

          output(temp_wav) do |outp|
            outp.no_video
            outp.audio_codec("pcm_s16le")
            outp.sample_rate(config.sample_rate)
            outp.channels(config.channels)
            if dur = config.duration_seconds
              outp.option("-t", dur.to_s)
            end
          end
        end

        status = cmd.run
        return false unless status.success? && File.exists?(temp_wav)

        begin
          # Step 2: Read PCM WAV and encode into 4-bit SPU2 ADPCM blocks
          wav_bytes = File.read(temp_wav).to_slice
          sound_asset = SoundImporter.import_wav(wav_bytes)

          vag_name = File.basename(output_path, File.extname(output_path))[0...16]
          vag_bytes = SoundImporter.to_vag(sound_asset, vag_name, loop_audio: config.loop_audio)

          File.write(output_path, vag_bytes)
          true
        ensure
          File.delete(temp_wav) if File.exists?(temp_wav)
        end
      end

      # Converts any audio or video stream into PlayStation 2 Citrine Audio Stream (.cas)
      # using constant-memory chunked FFmpeg -> SPU2 ADPCM bank streaming.
      def self.convert_to_cas(
        input_path : String,
        output_path : String,
        bitrate : Int32 = 96_000,
        channels : Int32 = 1,
        loop_audio : Bool = true,
        sample_rate : Int32? = nil,
      ) : Bool
        raise "FFmpeg is not installed or not in PATH." unless ffmpeg_installed?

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
        raise "FFmpeg is not installed or not in PATH." unless ffmpeg_installed?

        temp_raw = "#{output_path}.tmp_cdda.raw"

        cmd = Fluorite.build do
          overwrite!
          input(input_path)

          output(temp_raw) do |outp|
            outp.no_video
            outp.audio_codec("pcm_s16le")
            outp.sample_rate(config.sample_rate)
            outp.channels(config.channels)
            outp.format("s16le")
            if dur = config.duration_seconds
              outp.option("-t", dur.to_s)
            end
          end
        end

        status = cmd.run
        return false unless status.success? && File.exists?(temp_raw)

        begin
          raw_size = File.size(temp_raw)
          pad_bytes = (config.sector_size - (raw_size % config.sector_size)) % config.sector_size
          File.open(output_path, "wb") do |out_f|
            File.open(temp_raw, "rb") do |in_f|
              IO.copy(in_f, out_f)
            end
            pad_bytes.times { out_f.write_byte(0_u8) }
          end
          true
        ensure
          File.delete(temp_raw) if File.exists?(temp_raw)
        end
      end

      # Converts any image format (PNG, JPG, BMP, etc.) into PS2 GS Paletted Texture (.cbt)
      # CLUT8 (8-bit paletted, 256 colors) saves 75% GS VRAM.
      # CLUT4 (4-bit paletted, 16 colors) saves 87.5% GS VRAM.
      def self.convert_texture(
        input_path : String,
        output_path : String,
        config : TextureConfig = TextureConfig.new,
      ) : Bool
        raise "FFmpeg is not installed or not in PATH." unless ffmpeg_installed?

        temp_raw = "#{output_path}.tmp_conv.raw"
        w = config.width || 128
        h = config.height || 128

        # Maintain aspect ratio and pad to exact target dimensions with transparent pixels
        vf_filter = "scale=#{w}:#{h}:force_original_aspect_ratio=decrease,pad=#{w}:#{h}:(ow-iw)/2:(oh-ih)/2:color=0x00000000"
        args = ["-nostdin", "-y", "-i", input_path, "-vf", vf_filter, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", temp_raw]
        status = Process.run("ffmpeg", args, input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close)
        return false unless status.success? && File.exists?(temp_raw)

        begin
          raw_bytes = File.read(temp_raw).to_slice
          tex = TextureAsset.new(w, h, GSColorFormat::PSMCT32, raw_bytes)

          # Palettize if 8-bit or 4-bit requested
          tex_asset = if config.clut_bits == 8
                        ImageImporter.to_paletted_8bit(tex)
                      else
                        tex
                      end

          cbt_bytes = ImageImporter.export_cbt(tex_asset)
          File.write(output_path, cbt_bytes)
          true
        ensure
          File.delete(temp_raw) if File.exists?(temp_raw)
        end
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

      # Checks if ffprobe executable is installed and available in PATH
      def self.ffprobe_installed? : Bool
        Process.find_executable("ffprobe") != nil
      end

      # Extracts audio track metadata (track number, title, artist, album, duration) using ffprobe
      def self.extract_audio_metadata(input_path : String) : AudioTrackMetadata
        filename = File.basename(input_path)
        default_title = File.basename(input_path, File.extname(input_path))
        default_track = 1
        default_artist = "Unknown Artist"
        default_album = "Unknown Album"
        default_duration = 0.0_f64

        # Clean title heuristic if filename has track prefix like "01 Overture" or "Artist - Album - 01 Title"
        if md = filename.match(/(?:^|\b|[-_])0*(\d{1,2})\s*[-_.]?\s*(.*?)\.[^.]+$/i)
          default_track = md[1].to_i
          clean_title = md[2].strip
          default_title = clean_title unless clean_title.empty?
        end

        if ffprobe_installed?
          io = IO::Memory.new
          err_io = IO::Memory.new
          proc = Process.new(
            "ffprobe",
            ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", input_path],
            input: Process::Redirect::Close,
            output: io,
            error: err_io
          )
          if proc.wait.success?
            begin
              parsed = JSON.parse(io.to_s)

              # Duration
              if dur_val = parsed.dig?("format", "duration")
                default_duration = dur_val.as_s.to_f64 rescue 0.0_f64
              elsif dur_val = parsed.dig?("streams", 0, "duration")
                default_duration = dur_val.as_s.to_f64 rescue 0.0_f64
              end

              # Tags (case-insensitive search across format and audio streams)
              tags_hash = Hash(String, String).new
              if fmt_tags = parsed.dig?("format", "tags").try(&.as_h?)
                fmt_tags.each { |k, v| tags_hash[k.to_s.downcase] = v.to_s }
              end
              if strm_tags = parsed.dig?("streams", 0, "tags").try(&.as_h?)
                strm_tags.each { |k, v| tags_hash[k.to_s.downcase] = v.to_s }
              end

              # Track Number
              if trk_str = tags_hash["track"]?
                if md = trk_str.match(/^(\d+)/)
                  default_track = md[1].to_i
                end
              end

              # Title
              if t = tags_hash["title"]?
                default_title = t unless t.strip.empty?
              end

              # Artist
              if a = tags_hash["artist"]? || tags_hash["album_artist"]?
                default_artist = a unless a.strip.empty?
              end

              # Album
              if alb = tags_hash["album"]?
                default_album = alb unless alb.strip.empty?
              end
            rescue
              # Ignore JSON parse errors and use filename defaults
            end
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
