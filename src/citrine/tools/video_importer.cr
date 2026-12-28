require "json"
require "../importers/cvf_encoder"
require "../importers/image_importer"
require "./texture_importer"
require "./context"

module Citrine
  module Tools
    # Compile-time Video, DVD Chapter & Subtitle Importer for Citrine Tools (`require "citrine/tools"`).
    # Provides:
    # - Full `ffprobe` video/audio/chapter/subtitle stream inspection (rational `fps_num/fps_den` & DAR)
    # - Smart PS2 resolution & DVD-5 bitrate budgeting (short cutscenes up to 3-hour+ feature films)
    # - Embedded & sidecar SubRip/ASS/WebVTT subtitle extraction into binary `.csub` (`CSUB` v1) tables
    # - Representative poster frame `.cbt` + `ThemePalette` extraction
    # - Parallel multi-core `CVF2` transcoding with accuracy verification
    module VideoImporter
      VIDEO_EXTENSIONS    = {".mp4", ".mkv", ".webm", ".mov", ".avi", ".m4v", ".mpg", ".mpeg", ".ts", ".flv", ".ogv"}
      SUBTITLE_CODEC_TEXT = {"subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text", "microdvd"}

      ISO_LANGUAGE_NAMES = {
        "eng" => "English",
        "en"  => "English",
        "fre" => "Français",
        "fra" => "Français",
        "fr"  => "Français",
        "spa" => "Español",
        "es"  => "Español",
        "ger" => "Deutsch",
        "deu" => "Deutsch",
        "de"  => "Deutsch",
        "ita" => "Italiano",
        "it"  => "Italiano",
        "por" => "Português",
        "pt"  => "Português",
        "jpn" => "日本語",
        "ja"  => "日本語",
        "kor" => "한국어",
        "ko"  => "한국어",
        "zho" => "中文",
        "chi" => "中文",
        "zh"  => "中文",
        "rus" => "Русский",
        "ru"  => "Русский",
      }

      GENERIC_HANDLER_TITLES = {
        "subtitlehandler",
        "core media subtitle",
        "sbtl",
        "subtitles",
      }

      struct SubtitleStreamInfo
        include JSON::Serializable

        property stream_index : Int32
        property sub_ordinal : Int32
        property codec_name : String
        property language : String
        property title : String
        property forced : Bool
        property hearing_impaired : Bool
        property sidecar_path : String

        def initialize(
          @stream_index : Int32,
          @sub_ordinal : Int32,
          @codec_name : String,
          @language : String = "und",
          @title : String = "",
          @forced : Bool = false,
          @hearing_impaired : Bool = false,
          @sidecar_path : String = "",
        )
        end

        def display_label : String
          trimmed = @title.strip
          return trimmed unless trimmed.empty?

          code_low = @language.strip.downcase
          base_name = ISO_LANGUAGE_NAMES[code_low]? || (code_low.empty? || code_low == "und" ? "Track #{@sub_ordinal + 1}" : @language.upcase)
          if @hearing_impaired
            "#{base_name} [SDH]"
          elsif @forced
            "#{base_name} [Forced]"
          else
            base_name
          end
        end
      end

      struct ChapterInfo
        include JSON::Serializable

        property index : Int32
        property start_ms : UInt32
        property end_ms : UInt32
        property title : String

        def initialize(@index : Int32, @start_ms : UInt32, @end_ms : UInt32, @title : String)
        end
      end

      struct SubtitleCue
        include JSON::Serializable

        property start_ms : UInt32
        property end_ms : UInt32
        property text : String

        def initialize(@start_ms : UInt32, @end_ms : UInt32, @text : String)
        end
      end

      struct VideoProbe
        include JSON::Serializable

        property title : String
        property duration_seconds : Float64
        property width : Int32
        property height : Int32
        property fps_num : Int32
        property fps_den : Int32
        property aspect_num : Int32
        property aspect_den : Int32
        property video_codec : String
        property has_audio : Bool
        property audio_stream_index : Int32
        property audio_sample_rate : Int32
        property audio_channels : Int32
        property audio_codec : String
        property audio_language : String
        property audio_title : String
        property subtitles : Array(SubtitleStreamInfo)
        property chapters : Array(ChapterInfo)
        property source_path : String

        def initialize(
          @title : String,
          @duration_seconds : Float64 = 1.0,
          @width : Int32 = 640,
          @height : Int32 = 360,
          @fps_num : Int32 = 24,
          @fps_den : Int32 = 1,
          @aspect_num : Int32 = 16,
          @aspect_den : Int32 = 9,
          @video_codec : String = "unknown",
          @has_audio : Bool = false,
          @audio_stream_index : Int32 = -1,
          @audio_sample_rate : Int32 = 44_100,
          @audio_channels : Int32 = 2,
          @audio_codec : String = "",
          @audio_language : String = "eng",
          @audio_title : String = "",
          @subtitles : Array(SubtitleStreamInfo) = [] of SubtitleStreamInfo,
          @chapters : Array(ChapterInfo) = [] of ChapterInfo,
          @source_path : String = "",
        )
        end

        def fps : Float64
          @fps_den > 0 ? (@fps_num.to_f64 / @fps_den.to_f64) : 24.0
        end

        def display_aspect : Float64
          @aspect_den > 0 ? (@aspect_num.to_f64 / @aspect_den.to_f64) : (16.0 / 9.0)
        end
      end

      def self.video_file?(path : String) : Bool
        VIDEO_EXTENSIONS.includes?(File.extname(path).downcase)
      end

      # Probes full video, audio, subtitle, and chapter metadata via `ffprobe`.
      def self.probe(input_path : String) : VideoProbe
        stem = File.basename(input_path, File.extname(input_path))
        clean_title = stem.gsub('_', ' ').strip
        clean_title = stem if clean_title.empty?

        dur = 0.0_f64
        w = 640
        h = 360
        fnum = 24
        fden = 1
        anum = 16
        aden = 9
        vcodec = "unknown"
        has_aud = false
        aud_idx = -1
        aud_sr = 44_100
        aud_ch = 2
        aud_codec = ""
        aud_lang = "eng"
        aud_title = ""
        subs = [] of SubtitleStreamInfo
        chaps = [] of ChapterInfo

        if Process.find_executable("ffprobe")
          out_io = IO::Memory.new
          st = Process.run(
            "ffprobe",
            ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", input_path],
            input: Process::Redirect::Close,
            output: out_io,
            error: Process::Redirect::Close
          ) rescue nil

          if st && st.success?
            begin
              doc = JSON.parse(out_io.to_s)
              if d_s = doc.dig?("format", "duration").try(&.as_s?)
                dur = d_s.to_f64? || 0.0_f64
              end
              if ftags = doc.dig?("format", "tags").try(&.as_h?)
                ftags.each do |k, v|
                  if k.to_s.downcase == "title"
                    t = (v.as_s? || v.to_s).strip
                    clean_title = t unless t.empty?
                  end
                end
              end

              sub_ord = 0
              got_vid = false
              if streams = doc["streams"]?.try(&.as_a?)
                streams.each do |s|
                  ctype = s["codec_type"]?.try(&.as_s?) || ""
                  sidx = s["index"]?.try(&.as_i?) || 0
                  cname = (s["codec_name"]?.try(&.as_s?) || "").downcase

                  case ctype
                  when "video"
                    disp_pic = s.dig?("disposition", "attached_pic").try(&.as_i?) || 0
                    next if disp_pic != 0 || got_vid
                    got_vid = true
                    vcodec = cname
                    w = s["width"]?.try(&.as_i?) || w
                    h = s["height"]?.try(&.as_i?) || h

                    if dur <= 0.0 && (sd = s["duration"]?.try(&.as_s?))
                      dur = sd.to_f64? || 0.0_f64
                    end

                    rate_s = s["avg_frame_rate"]?.try(&.as_s?) || s["r_frame_rate"]?.try(&.as_s?) || "24/1"
                    fnum, fden = parse_rational_fps(rate_s, fallback_num: 24, fallback_den: 1)

                    dar_s = s["display_aspect_ratio"]?.try(&.as_s?) || ""
                    anum, aden = parse_aspect_ratio(dar_s, w, h)
                  when "audio"
                    # Prefer default or first audio stream
                    is_def = (s.dig?("disposition", "default").try(&.as_i?) || 0) != 0
                    if !has_aud || is_def
                      has_aud = true
                      aud_idx = sidx
                      aud_codec = cname
                      if sr_s = s["sample_rate"]?.try(&.as_s?)
                        aud_sr = sr_s.to_i? || aud_sr
                      end
                      aud_ch = s["channels"]?.try(&.as_i?) || aud_ch
                      if stags = s["tags"]?.try(&.as_h?)
                        stags.each do |tk, tv|
                          k_low = tk.to_s.downcase
                          val_s = (tv.as_s? || tv.to_s).strip
                          aud_lang = val_s if k_low == "language" && !val_s.empty?
                          aud_title = val_s if (k_low == "title" || k_low == "name") && !val_s.empty?
                        end
                      end
                    end
                  when "subtitle"
                    if SUBTITLE_CODEC_TEXT.includes?(cname)
                      slang = "und"
                      stitle = ""
                      fallback_handler = ""
                      if stags = s["tags"]?.try(&.as_h?)
                        stags.each do |tk, tv|
                          k_low = tk.to_s.downcase
                          val_s = (tv.as_s? || tv.to_s).strip
                          next if val_s.empty?
                          if k_low == "language"
                            slang = val_s
                          elsif k_low == "title" || k_low == "name" || k_low.starts_with?("title-")
                            stitle = val_s if stitle.empty? || k_low == "title"
                          elsif k_low == "handler_name" && !GENERIC_HANDLER_TITLES.includes?(val_s.downcase)
                            fallback_handler = val_s
                          end
                        end
                      end
                      stitle = fallback_handler if stitle.empty? && !fallback_handler.empty?
                      forced = (s.dig?("disposition", "forced").try(&.as_i?) || 0) != 0
                      sdh = (s.dig?("disposition", "hearing_impaired").try(&.as_i?) || 0) != 0
                      subs << SubtitleStreamInfo.new(sidx, sub_ord, cname, slang, stitle, forced, sdh)
                    end
                    sub_ord += 1
                  end
                end
              end

              if jchaps = doc["chapters"]?.try(&.as_a?)
                jchaps.each_with_index do |ch, ci|
                  st_s = (ch["start_time"]?.try(&.as_s?) || "0").to_f64? || 0.0
                  en_s = (ch["end_time"]?.try(&.as_s?) || st_s.to_s).to_f64? || st_s
                  ctitle = "Chapter #{ci + 1}"
                  if ctags = ch["tags"]?.try(&.as_h?)
                    ctags.each do |tk, tv|
                      if tk.to_s.downcase == "title"
                        ts = (tv.as_s? || tv.to_s).strip
                        ctitle = ts unless ts.empty?
                      end
                    end
                  end
                  chaps << ChapterInfo.new(
                    ci + 1,
                    (st_s * 1000.0).round.clamp(0.0, UInt32::MAX.to_f64).to_u32,
                    (en_s * 1000.0).round.clamp(0.0, UInt32::MAX.to_f64).to_u32,
                    ctitle
                  )
                end
              end
            rescue
            end
          end
        end

        dur = 1.0 if dur <= 0.05

        # Auto-generate clean DVD chapters when none are embedded in the container
        if chaps.empty?
          total_ms = (dur * 1000.0).round.clamp(1000.0, UInt32::MAX.to_f64).to_u32
          if dur >= 600.0
            # Feature-length / long video: 10-minute chapters (or ~12-20 chapters across a movie)
            step_sec = dur >= 3600.0 ? 600.0 : 180.0
            num_c = ::Math.max(2, (dur / step_sec).ceil.to_i)
            num_c.times do |ci|
              s_ms = ((ci.to_f64 * step_sec) * 1000.0).round.clamp(0.0, total_ms.to_f64).to_u32
              e_ms = (((ci + 1).to_f64 * step_sec) * 1000.0).round.clamp(s_ms.to_f64, total_ms.to_f64).to_u32
              chaps << ChapterInfo.new(ci + 1, s_ms, e_ms, "Scene #{sprintf("%02d", ci + 1)}")
            end
          else
            chaps << ChapterInfo.new(1, 0_u32, total_ms, clean_title)
          end
        end

        # Discover any sidecar `.srt` files next to the video (`<stem>.srt` or `<stem>.<track_name>.srt`)
        dir = File.dirname(input_path)
        if Dir.exists?(dir)
          stem_low = stem.downcase
          Dir.children(dir).sort.each do |entry|
            next unless entry.downcase.ends_with?(".srt")
            base_no_srt = entry[0, entry.size - 4]
            if base_no_srt.downcase == stem_low
              full_srt = File.join(dir, entry)
              subs << SubtitleStreamInfo.new(-1, subs.size, "srt", "und", "Subtitles", false, false, full_srt)
            elsif base_no_srt.downcase.starts_with?(stem_low + ".")
              suffix = base_no_srt[(stem.size + 1)..].strip
              full_srt = File.join(dir, entry)
              code_low = suffix.downcase
              lang_code = ISO_LANGUAGE_NAMES.has_key?(code_low) ? code_low : "und"
              track_title = ISO_LANGUAGE_NAMES[code_low]? || suffix.gsub('_', ' ')
              subs << SubtitleStreamInfo.new(-1, subs.size, "srt", lang_code, track_title, false, false, full_srt)
            end
          end
        end

        VideoProbe.new(
          title: clean_title,
          duration_seconds: dur,
          width: w,
          height: h,
          fps_num: fnum,
          fps_den: fden,
          aspect_num: anum,
          aspect_den: aden,
          video_codec: vcodec,
          has_audio: has_aud,
          audio_stream_index: aud_idx,
          audio_sample_rate: aud_sr,
          audio_channels: aud_ch,
          audio_codec: aud_codec,
          audio_language: aud_lang,
          audio_title: aud_title,
          subtitles: subs,
          chapters: chaps,
          source_path: input_path
        )
      end

      # Chooses optimal PS2 16px-aligned encoding resolution & rational FPS for a probed video and byte budget.
      def self.recommend_ps2_geometry(
        pr : VideoProbe,
        target_max_bytes : UInt64 = 3_950_000_000_u64,
        max_width : Int32 = 448,
        max_height : Int32 = 320,
        max_fps : Float64 = 25.0,
      ) : Tuple(Int32, Int32, Int32, Int32)
        fnum = pr.fps_num
        fden = pr.fps_den
        src_fps = pr.fps
        if src_fps > max_fps + 0.5
          # Halve high-framerate 50/59.94/60fps sources cleanly to 25/29.97/30fps (or clamp to 24/1)
          if src_fps <= max_fps * 2.1
            fden *= 2
          else
            fnum = max_fps.round.to_i
            fden = 1
          end
        end

        eff_fps = fnum.to_f64 / ::Math.max(1, fden).to_f64
        est_frames = ::Math.max(1.0, pr.duration_seconds * eff_fps)
        bytes_per_sec = target_max_bytes.to_f64 / ::Math.max(1.0, pr.duration_seconds)

        # Adapt max canvas dimension to disc bitrate density so 3-hour films stay sharp without blockiness
        cap_w, cap_h = if bytes_per_sec >= 800_000.0
                         {::Math.min(512, max_width), ::Math.min(352, max_height)}
                       elsif bytes_per_sec >= 340_000.0
                         {::Math.min(384, max_width), ::Math.min(288, max_height)}
                       else
                         {::Math.min(320, max_width), ::Math.min(240, max_height)}
                       end

        dar = pr.display_aspect.clamp(0.5, 3.0)
        cand_w = cap_w
        cand_h = (cand_w.to_f64 / dar).round.to_i
        if cand_h > cap_h
          cand_h = cap_h
          cand_w = (cand_h.to_f64 * dar).round.to_i
        end

        out_w = Importers::CvfEncoder.align16_dim(cand_w, 64, 512)
        out_h = Importers::CvfEncoder.align16_dim(cand_h, 64, 448)
        _ = est_frames
        {out_w, out_h, fnum, fden}
      end

      # Extracts a subtitle track described by `SubtitleStreamInfo` (either sidecar `.srt` or embedded stream).
      def self.extract_subtitles(input_path : String, sub_info : SubtitleStreamInfo) : Array(SubtitleCue)
        if !sub_info.sidecar_path.empty? && File.exists?(sub_info.sidecar_path)
          extract_subtitles(sub_info.sidecar_path, -1)
        else
          extract_subtitles(input_path, sub_info.stream_index)
        end
      end

      # Extracts an embedded subtitle stream (or reads a `.srt` file directly) into parsed `Array(SubtitleCue)`.
      def self.extract_subtitles(input_path : String, stream_index : Int32 = -1) : Array(SubtitleCue)
        srt_text = if input_path.downcase.ends_with?(".srt") && File.exists?(input_path)
                     File.read(input_path)
                   elsif Process.find_executable("ffmpeg")
                     out_io = IO::Memory.new
                     args = ["-nostdin", "-v", "error", "-i", input_path]
                     if stream_index >= 0
                       args << "-map" << "0:#{stream_index}"
                     end
                     args += ["-f", "srt", "pipe:1"]
                     st = Process.run("ffmpeg", args, input: Process::Redirect::Close, output: out_io, error: Process::Redirect::Close) rescue nil
                     (st && st.success?) ? out_io.to_s : ""
                   else
                     ""
                   end
        parse_srt(srt_text)
      end

      # Parses SubRip (`.srt`) text into sorted, tag-cleaned UTF-8 `SubtitleCue` records.
      def self.parse_srt(srt_text : String) : Array(SubtitleCue)
        cues = [] of SubtitleCue
        return cues if srt_text.empty?

        norm = srt_text.lstrip('\uFEFF').gsub("\r\n", "\n").gsub('\r', '\n')
        norm.split(/\n{2,}/).each do |block|
          lines = block.split('\n').map(&.strip).reject(&.empty?)
          next if lines.empty?

          ts_idx = lines.index { |ln| ln.includes?("-->") }
          next unless ts_idx
          ts_line = lines[ts_idx]
          next unless md = ts_line.match(/(\d{1,2}):(\d{2}):(\d{2})[,\.](\d{1,3})\s*-->\s*(\d{1,2}):(\d{2}):(\d{2})[,\.](\d{1,3})/)

          s_ms = parse_hms_ms(md[1], md[2], md[3], md[4])
          e_ms = parse_hms_ms(md[5], md[6], md[7], md[8])
          next if e_ms <= s_ms || ts_idx + 1 >= lines.size

          raw_lines = lines[(ts_idx + 1)..]
          cleaned_lines = raw_lines.compact_map do |rl|
            # Strip HTML (`<i>`, `<font ...>`) and ASS override (`{\an8}`) tags
            c = rl.gsub(/<[^>]*>/, "").gsub(/\{\\[^}]*\}/, "").strip
            c.empty? ? nil : c
          end
          next if cleaned_lines.empty?

          # Limit to at most 2 concise display lines so PS2 cinema bottom overlay stays clean
          joined = if cleaned_lines.size <= 2
                     cleaned_lines.join("\n")
                   else
                     "#{cleaned_lines[0]}\n#{cleaned_lines[1..].join(" ")}"
                   end
          cues << SubtitleCue.new(s_ms, e_ms, joined)
        end

        cues.sort_by!(&.start_ms)
        cues
      end

      # Serializes `SubtitleCue` records + track metadata title into a compact O(log N) binary `.csub` (`CSUB` v1) file:
      #   Header (16B): "CSUB" + ver(u16=1) + title_len(u16) + cue_count(u32) + lang4(u8[4])
      #   Index  (16B * cue_count): start_ms(u32), end_ms(u32), text_off(u32), text_len(u16), pad(u16)
      #   UTF-8 String Pool: track_title(title_len bytes) + concatenated UTF-8 cue strings (text_off relative to pool start)
      def self.encode_csub(cues : Array(SubtitleCue), language : String = "eng", title : String = "") : Bytes
        pool = IO::Memory.new
        title_sl = title.strip.to_slice
        title_take = ::Math.min(title_sl.size, 1024)
        pool.write(title_sl[0, title_take]) if title_take > 0

        entries = Array(Tuple(UInt32, UInt32, UInt32, UInt16)).new(cues.size)

        cues.each do |c|
          sl = c.text.to_slice
          take = ::Math.min(sl.size, 65_535)
          off = pool.pos.to_u32
          pool.write(sl[0, take]) if take > 0
          entries << {c.start_ms, c.end_ms, off, take.to_u16}
        end

        pool_bytes = pool.to_slice
        io = IO::Memory.new(16 + entries.size * 16 + pool_bytes.size)
        io.write("CSUB".to_slice)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(title_take.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(entries.size.to_u32, IO::ByteFormat::LittleEndian)

        lang_b = Bytes.new(4, 0_u8)
        lraw = language.downcase.to_slice
        lang_b[0, ::Math.min(4, lraw.size)].copy_from(lraw[0, ::Math.min(4, lraw.size)])
        io.write(lang_b)

        entries.each do |(s_ms, e_ms, toff, tlen)|
          io.write_bytes(s_ms, IO::ByteFormat::LittleEndian)
          io.write_bytes(e_ms, IO::ByteFormat::LittleEndian)
          io.write_bytes(toff, IO::ByteFormat::LittleEndian)
          io.write_bytes(tlen, IO::ByteFormat::LittleEndian)
          io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
        end
        io.write(pool_bytes)
        io.to_slice
      end

      # Reads the embedded UTF-8 subtitle track title metadata from a `CSUB` binary buffer.
      def self.read_csub_title(csub : Bytes) : String
        return "" if csub.size < 16 || csub[0, 4] != "CSUB".to_slice
        tlen = IO::ByteFormat::LittleEndian.decode(UInt16, csub[6, 2]).to_i32
        cnt = IO::ByteFormat::LittleEndian.decode(UInt32, csub[8, 4]).to_i32
        pool_base = 16 + cnt * 16
        if tlen > 0 && pool_base + tlen <= csub.size
          return String.new(csub[pool_base, tlen])
        end
        lang_slice = csub[12, 4]
        end_i = lang_slice.index(0_u8) || 4
        code = end_i > 0 ? String.new(lang_slice[0, end_i]) : ""
        ISO_LANGUAGE_NAMES[code.downcase]? || code.upcase
      end

      # Binary-searches a `CSUB` binary buffer for the active subtitle cue text at `time_ms` (host & spec helper).
      def self.lookup_csub_at(csub : Bytes, time_ms : UInt32) : String?
        return nil if csub.size < 16 || csub[0, 4] != "CSUB".to_slice
        cnt = IO::ByteFormat::LittleEndian.decode(UInt32, csub[8, 4]).to_i32
        return nil if cnt <= 0 || csub.size < 16 + cnt * 16
        pool_base = 16 + cnt * 16

        # Find rightmost cue with start_ms <= time_ms
        lo = 0
        hi = cnt - 1
        cand = -1
        while lo <= hi
          mid = (lo + hi) >> 1
          s_ms = IO::ByteFormat::LittleEndian.decode(UInt32, csub[16 + mid * 16, 4])
          if s_ms <= time_ms
            cand = mid
            lo = mid + 1
          else
            hi = mid - 1
          end
        end
        return nil if cand < 0

        # Scan cand (and up to 2 prior overlapping cues)
        idx = cand
        while idx >= 0 && idx >= cand - 2
          e_off = 16 + idx * 16
          s_ms = IO::ByteFormat::LittleEndian.decode(UInt32, csub[e_off, 4])
          e_ms = IO::ByteFormat::LittleEndian.decode(UInt32, csub[e_off + 4, 4])
          if time_ms >= s_ms && time_ms <= e_ms
            toff = IO::ByteFormat::LittleEndian.decode(UInt32, csub[e_off + 8, 4]).to_i32
            tlen = IO::ByteFormat::LittleEndian.decode(UInt16, csub[e_off + 12, 2]).to_i32
            if pool_base + toff + tlen <= csub.size
              return String.new(csub[pool_base + toff, tlen])
            end
          end
          idx -= 1
        end
        nil
      end

      # Samples a representative non-black video frame (at ~15% or 3.5s) and bakes a `CBT1` poster texture + `ThemePalette`.
      def self.extract_poster_cbt(
        video_path : String,
        output_cbt_path : String,
        duration_seconds : Float64,
        width : Int32 = 256,
        height : Int32 = 128,
        format : Importers::GSColorFormat = Importers::GSColorFormat::PSMCT16,
      ) : Tuple(Int32, TextureImporter::ThemePalette)
        sample_t = if duration_seconds > 30.0
                     ::Math.min(duration_seconds * 0.15, 90.0)
                   else
                     ::Math.min(duration_seconds * 0.35, ::Math.max(0.0, duration_seconds - 0.2))
                   end

        tmp_png = "#{output_cbt_path}.poster_#{Process.pid}_#{Random::Secure.hex(3)}.png"
        begin
          if Process.find_executable("ffmpeg")
            Process.run(
              "ffmpeg",
              ["-nostdin", "-y", "-v", "error", "-ss", sprintf("%.3f", sample_t), "-i", video_path, "-frames:v", "1", tmp_png],
              input: Process::Redirect::Close,
              output: Process::Redirect::Close,
              error: Process::Redirect::Close
            ) rescue nil
          end
          src_img = (File.exists?(tmp_png) && File.size(tmp_png) > 64) ? tmp_png : nil
          TextureImporter.import_cbt(
            src_img,
            output_cbt_path,
            width: width,
            height: height,
            format: format,
            crop_square: false
          )
        ensure
          File.delete(tmp_png) if File.exists?(tmp_png)
        end
      end

      # High-level video -> `CVF2` importer using `recommend_ps2_geometry` when `width`/`height`/`fps` are omitted.
      def self.import_cvf(
        input_path : String,
        output_path : String,
        probe_info : VideoProbe? = nil,
        width : Int32? = nil,
        height : Int32? = nil,
        fps_num : Int32? = nil,
        fps_den : Int32? = nil,
        audio_rate : Int32 = 24_000,
        stereo : Bool = true,
        loop_video : Bool = false,
        target_max_bytes : UInt64 = 3_950_000_000_u64,
        quality : Symbol = :auto,
        workers : Int32 = 1,
        worker_exe : String? = nil,
        duration_sec : Float64? = nil,
      ) : Importers::CvfEncoder::Cvf2Header?
        pr = probe_info || probe(input_path)
        rec_w, rec_h, rec_fnum, rec_fden = recommend_ps2_geometry(pr, target_max_bytes: target_max_bytes)

        eff_w = width ? Importers::CvfEncoder.align16_dim(width) : rec_w
        eff_h = height ? Importers::CvfEncoder.align16_dim(height) : rec_h
        eff_fnum = fps_num || rec_fnum
        eff_fden = fps_den || rec_fden
        eff_fps = (eff_fnum.to_f64 / ::Math.max(1, eff_fden).to_f64).round.to_i.clamp(8, 60)

        aud_ch = if !pr.has_audio
                   0
                 elsif stereo
                   2
                 else
                   1
                 end

        cfg = Importers::CvfEncoder::Cvf2EncodeConfig.new(
          width: eff_w,
          height: eff_h,
          fps_num: eff_fnum,
          fps_den: eff_fden,
          audio_rate: audio_rate,
          audio_channels: aud_ch,
          audio_stream_index: pr.audio_stream_index,
          loop_video: loop_video,
          dither: true,
          gop_frames: eff_fps, # 1.0s GOP keyframe cadence for instant DVD scrubbing
          quality: quality,
          target_max_bytes: target_max_bytes,
          aspect_num: pr.aspect_num.clamp(1, 255).to_u8,
          aspect_den: pr.aspect_den.clamp(1, 255).to_u8,
          workers: workers,
          worker_exe: worker_exe,
          duration_sec: duration_sec
        )

        Importers::CvfEncoder.encode_cvf2_from_ffmpeg(input_path, output_path, cfg)
      end

      private def self.parse_rational_fps(raw : String, fallback_num : Int32 = 24, fallback_den : Int32 = 1) : Tuple(Int32, Int32)
        if raw.includes?('/')
          parts = raw.split('/')
          n = parts[0].to_i? || 0
          d = parts[1].to_i? || 0
          if n > 0 && d > 0
            fps_v = n.to_f64 / d.to_f64
            if fps_v >= 1.0 && fps_v <= 240.0
              g = n.gcd(d)
              return {n // g, d // g}
            end
          end
        elsif (fv = raw.to_f64?) && fv >= 1.0 && fv <= 240.0
          return {(fv * 1000.0).round.to_i, 1000}
        end
        {fallback_num, fallback_den}
      end

      private def self.parse_aspect_ratio(dar_s : String, w : Int32, h : Int32) : Tuple(Int32, Int32)
        if dar_s.includes?(':')
          parts = dar_s.split(':')
          an = parts[0].to_i? || 0
          ad = parts[1].to_i? || 0
          if an > 0 && ad > 0
            g = an.gcd(ad)
            rn = an // g
            rd = ad // g
            if rn <= 255 && rd <= 255
              return {rn, rd}
            end
          end
        end
        if w > 0 && h > 0
          g = w.gcd(h)
          rn = w // g
          rd = h // g
          while rn > 255 || rd > 255
            rn = ::Math.max(1, (rn + 1) >> 1)
            rd = ::Math.max(1, (rd + 1) >> 1)
          end
          return {rn, rd}
        end
        {16, 9}
      end

      private def self.parse_hms_ms(hh : String, mm : String, ss : String, frac : String) : UInt32
        h = hh.to_u64? || 0_u64
        m = mm.to_u64? || 0_u64
        s = ss.to_u64? || 0_u64
        ms_str = frac.ljust(3, '0')[0, 3]
        ms = ms_str.to_u64? || 0_u64
        (((h * 3600_u64 + m * 60_u64 + s) * 1000_u64) + ms).clamp(0_u64, UInt32::MAX.to_u64).to_u32
      end
    end
  end
end
