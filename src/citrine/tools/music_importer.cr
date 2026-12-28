require "json"
require "../importers/cas_encoder"
require "../importers/fluorite_media"
require "./context"

module Citrine
  module Tools
    # Compile-time Music & Audio Importer for Citrine Tools (`require "citrine/tools"`).
    # Provides UTF-8-safe `ffprobe` tag/duration inspection, embedded album-art extraction,
    # constant-memory streaming `ffmpeg` -> `.cas` optical SPU2 ADPCM encoding (Mono & True Stereo, 6h+ safe),
    # and `.vag` SPU2 SFX encoding.
    module MusicImporter
      AUDIO_EXTENSIONS = {".mp3", ".ogg", ".flac", ".wav", ".m4a", ".aac", ".opus", ".wma"}

      struct TrackProbe
        include JSON::Serializable

        property title : String
        property artist : String
        property album : String
        property album_artist : String
        property track_number : Int32
        property disc_number : Int32
        property duration_seconds : Float64
        property sample_rate : Int32
        property channels : Int32
        property has_embedded_art : Bool
        property source_path : String

        def initialize(
          @title : String,
          @artist : String,
          @album : String,
          @album_artist : String = "",
          @track_number : Int32 = 1,
          @disc_number : Int32 = 1,
          @duration_seconds : Float64 = 0.0,
          @sample_rate : Int32 = 44_100,
          @channels : Int32 = 2,
          @has_embedded_art : Bool = false,
          @source_path : String = "",
        )
        end
      end

      def self.audio_file?(path : String) : Bool
        AUDIO_EXTENSIONS.includes?(File.extname(path).downcase)
      end

      # Extracts full UTF-8 metadata, duration, and embedded cover-art presence from an audio file via `ffprobe`.
      def self.probe(input_path : String, fallback_index : Int32 = 1) : TrackProbe
        stem = File.basename(input_path, File.extname(input_path))
        parent_dir = File.basename(File.dirname(input_path))
        grandparent_dir = File.basename(File.dirname(File.dirname(input_path)))

        def_track = fallback_index
        def_disc = 1
        def_title = stem
        def_album = (parent_dir.empty? || parent_dir == ".") ? "Unknown Album" : parent_dir
        def_artist = (grandparent_dir.empty? || grandparent_dir == "." || grandparent_dir.downcase == "music") ? "Unknown Artist" : grandparent_dir

        # Parse common filename prefixes: "1-03 Song", "03 - Song", "Artist - Album - 03 Song"
        if md = stem.match(/\A(\d{1,2})-(\d{1,3})\s*[\.\-_]?\s*(.+)\z/)
          def_disc = md[1].to_i
          def_track = md[2].to_i
          def_title = md[3].strip
        elsif md = stem.match(/\A0*(\d{1,3})\s*[\.\-_]\s*(.+)\z/)
          def_track = md[1].to_i
          def_title = md[2].strip
        elsif md = stem.match(/\A0*(\d{1,3})\s+(.+)\z/)
          def_track = md[1].to_i
          def_title = md[2].strip
        elsif md = stem.match(/\A.+?\s+-\s+.+?\s+-\s+0*(\d{1,3})\s+(.+)\z/)
          def_track = md[1].to_i
          def_title = md[2].strip
        end

        dur = 0.0_f64
        sr = 44_100
        ch = 2
        has_art = false
        alb_artist = ""

        if Process.find_executable("ffprobe")
          out_io = IO::Memory.new
          status = Process.run(
            "ffprobe",
            ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", input_path],
            input: Process::Redirect::Close,
            output: out_io,
            error: Process::Redirect::Close
          ) rescue nil

          if status && status.success?
            begin
              doc = JSON.parse(out_io.to_s)
              if d_s = doc.dig?("format", "duration").try(&.as_s?)
                dur = d_s.to_f64? || 0.0_f64
              end

              tags = Hash(String, String).new
              if ftags = doc.dig?("format", "tags").try(&.as_h?)
                ftags.each { |k, v| tags[k.to_s.downcase] = v.as_s? || v.to_s }
              end

              if streams = doc["streams"]?.try(&.as_a?)
                streams.each do |st|
                  ctype = st["codec_type"]?.try(&.as_s?) || ""
                  if ctype == "audio"
                    if dur <= 0.0 && (sd = st["duration"]?.try(&.as_s?))
                      dur = sd.to_f64? || 0.0_f64
                    end
                    if s_sr = st["sample_rate"]?.try(&.as_s?)
                      sr = s_sr.to_i? || sr
                    end
                    if s_ch = st["channels"]?.try(&.as_i?)
                      ch = s_ch
                    end
                    if stags = st["tags"]?.try(&.as_h?)
                      stags.each { |k, v| tags[k.to_s.downcase] ||= (v.as_s? || v.to_s) }
                    end
                  elsif ctype == "video"
                    has_art = true
                  end
                end
              end

              if t = tags["title"]?.try(&.strip)
                def_title = t unless t.empty?
              end
              if aa = (tags["album_artist"]? || tags["albumartist"]?).try(&.strip)
                alb_artist = aa unless aa.empty?
              end
              if a = tags["artist"]?.try(&.strip)
                def_artist = a unless a.empty?
              elsif !alb_artist.empty?
                def_artist = alb_artist
              end
              if alb = tags["album"]?.try(&.strip)
                def_album = alb unless alb.empty?
              end
              if trk = (tags["track"]? || tags["tracknumber"]?).try(&.strip)
                if md = trk.match(/\A0*(\d+)/)
                  parsed_t = md[1].to_i? || def_track
                  def_track = parsed_t if parsed_t > 0
                end
              end
              if dsc = (tags["disc"]? || tags["discnumber"]?).try(&.strip)
                if md = dsc.match(/\A0*(\d+)/)
                  parsed_d = md[1].to_i? || def_disc
                  def_disc = parsed_d if parsed_d > 0
                end
              end
            rescue
            end
          end
        end

        alb_artist = def_artist if alb_artist.empty?

        TrackProbe.new(
          title: def_title,
          artist: def_artist,
          album: def_album,
          album_artist: alb_artist,
          track_number: def_track,
          disc_number: def_disc,
          duration_seconds: dur,
          sample_rate: sr,
          channels: ch,
          has_embedded_art: has_art,
          source_path: input_path
        )
      end

      # Extracts embedded cover art (ID3 APIC / FLAC picture / Vorbis METADATA_BLOCK_PICTURE) to `output_image_path`.
      def self.extract_embedded_cover(audio_path : String, output_image_path : String) : Bool
        return false unless Process.find_executable("ffmpeg")
        Dir.mkdir_p(File.dirname(output_image_path))
        status = Process.run(
          "ffmpeg",
          ["-nostdin", "-y", "-v", "error", "-i", audio_path, "-an", "-vcodec", "png", "-frames:v", "1", output_image_path],
          input: Process::Redirect::Close,
          output: Process::Redirect::Close,
          error: Process::Redirect::Close
        ) rescue nil
        (status.try(&.success?) == true) && File.exists?(output_image_path) && File.size(output_image_path) > 64
      end

      # Streams audio directly from `ffmpeg` into a constant-memory PlayStation 2 `.cas` SPU2 ADPCM stream file.
      # Safe for 6-hour+ tracks and multi-GB collections (uses < 1 MB host RAM).
      def self.import_stream(
        input_path : String,
        output_path : String,
        sample_rate : Int32 = 24_000,
        stereo : Bool = true,
        loop_audio : Bool = false,
        gain : Float32 = 1.0_f32,
      ) : Importers::CasHeader?
        channels = stereo ? 2 : 1
        return nil unless Importers::CasEncoder.encode_from_ffmpeg(
                            input_path,
                            output_path,
                            sample_rate: sample_rate,
                            channels: channels,
                            loop_audio: loop_audio,
                            gain: gain
                          )
        File.open(output_path, "rb") { |f| Importers::CasHeader.read(f) }
      end

      # Imports a short sound effect into Sony SPU2 `.vag` format.
      def self.import_sfx(
        input_path : String,
        output_path : String,
        sample_rate : Int32 = 22_050,
        loop_audio : Bool = false,
        duration_seconds : Float64? = nil,
      ) : Bool
        Dir.mkdir_p(File.dirname(output_path))
        Importers::FluoriteMedia.convert_audio(
          input_path,
          output_path,
          Importers::FluoriteMedia::AudioConfig.new(
            sample_rate: sample_rate,
            channels: 1,
            loop_audio: loop_audio,
            duration_seconds: duration_seconds
          )
        )
      end
    end
  end
end
