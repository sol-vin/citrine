# citrine:release
require "citrine/tools"
require "json"
require "digest/sha1"

# ==============================================================================
# 22_video_player Compile-Time DVD Video, Subtitle & Chapter Packer
# ==============================================================================
# Invoked automatically at compile time via `src/video_macros.cr` (`add_video`,
# `add_video_folder`, `build_video_disc!`).
#
# Supports external overrides for packing any movie or collection onto a PS2 DVD:
#   CITRINE_VIDEO_FILES="y:/000 - NEEDS SORTING/movie.mkv"
#   CITRINE_VIDEO_DIRS="Y:/Movies"
#   CITRINE_VIDEO_TITLE="Optional Custom Display Title"
#   CITRINE_VIDEO_MAX_MB=3500            (Target DVD video budget in MiB, <= ~4150 MiB)
#   CITRINE_VIDEO_RATE=24000             (SPU2 Stereo ADPCM sample rate: 16000..48000 Hz)
#   CITRINE_VIDEO_DURATION=0             (Optional duration cap in seconds; 0 = full video)
# ==============================================================================

module VideoPackTool
  DEFAULT_REPO_VIDEO = "../09_open_world_zone_streaming/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm"

  struct QueuedVideoEntry
    include JSON::Serializable

    property kind : String # "video" | "folder"
    property path : String
    property title : String = ""
    property is_default_placeholder : Bool = false

    def initialize(@kind : String, @path : String, @title : String = "", @is_default_placeholder : Bool = false)
    end
  end

  class SessionQueue
    include JSON::Serializable

    property entries : Array(QueuedVideoEntry) = [] of QueuedVideoEntry

    def initialize
    end
  end

  struct CachedPalette
    include JSON::Serializable

    property top_r : UInt8
    property top_g : UInt8
    property top_b : UInt8
    property bot_r : UInt8
    property bot_g : UInt8
    property bot_b : UInt8
    property acc_r : UInt8
    property acc_g : UInt8
    property acc_b : UInt8

    def initialize(
      @top_r : UInt8, @top_g : UInt8, @top_b : UInt8,
      @bot_r : UInt8, @bot_g : UInt8, @bot_b : UInt8,
      @acc_r : UInt8, @acc_g : UInt8, @acc_b : UInt8,
    )
    end
  end

  struct PackedSubtitle
    property language : String
    property title : String
    property cue_count : Int32
    property vfs_path : String

    def initialize(@language : String, @title : String, @cue_count : Int32, @vfs_path : String)
    end
  end

  class ResolvedVideo
    property source_path : String
    property title : String
    property probe : Citrine::Tools::VideoImporter::VideoProbe
    property cvf_vfs_path : String = ""
    property cvf_cache_path : String = ""
    property poster_vfs_path : String = ""
    property palette : CachedPalette = CachedPalette.new(20_u8, 26_u8, 40_u8, 8_u8, 10_u8, 16_u8, 72_u8, 184_u8, 255_u8)
    property subtitles : Array(PackedSubtitle) = [] of PackedSubtitle
    property cvf_header : Citrine::Importers::CvfEncoder::Cvf2Header? = nil

    def initialize(@source_path : String, @title : String, @probe : Citrine::Tools::VideoImporter::VideoProbe)
    end
  end

  def self.ctx : Citrine::Tools::Context
    Citrine::Tools.context
  end

  def self.session_file : String
    safe_sess = ctx.build_session.gsub(/[^A-Za-z0-9_\-]/, "_")
    ctx.cache_path("sessions/video_queue_#{safe_sess}.json")
  end

  def self.load_queue : SessionQueue
    sf = session_file
    if File.exists?(sf) && File.size(sf) > 2
      SessionQueue.from_json(File.read(sf)) rescue SessionQueue.new
    else
      SessionQueue.new
    end
  end

  def self.save_queue(q : SessionQueue) : Nil
    sf = session_file
    Dir.mkdir_p(File.dirname(sf))
    File.write(sf, q.to_json)
  end

  def self.worker_concurrency : Int32
    {% if flag?(:wasm32) || flag?(:web) %}
      1
    {% else %}
      env_j = ENV["CITRINE_TOOL_JOBS"]?.try(&.to_i?)
      return env_j.clamp(1, 32) if env_j && env_j > 0
      cpus = System.cpu_count.to_i
      (cpus > 4 ? (cpus * 3 // 4) : cpus).clamp(2, 16)
    {% end %}
  end

  def self.run_cli(argv : Array(String)) : Nil
    cmd = argv[0]? || "finalize"
    case cmd
    when "cvf2_seg_worker"
      ok = Citrine::Importers::CvfEncoder.run_segment_worker_cli(argv[1..])
      exit(ok ? 0 : 1)
    when "add_video"
      raw_path = argv[1]? || DEFAULT_REPO_VIDEO
      title = argv[2]? || ""
      is_def = (raw_path == DEFAULT_REPO_VIDEO)
      q = load_queue
      q.entries << QueuedVideoEntry.new("video", raw_path, title, is_def)
      save_queue(q)
    when "add_folder"
      raw_dir = argv[1]? || "videos"
      q = load_queue
      q.entries << QueuedVideoEntry.new("folder", raw_dir)
      save_queue(q)
    when "finalize"
      def_mb = (argv[1]? || "3500").to_i? || 3500
      finalize_disc!(def_mb)
    else
      raise "Unknown pack_video command: #{cmd}"
    end
  end

  private def self.external_video_sources : Array(Tuple(String, String))
    out = [] of Tuple(String, String)
    override_title = ENV["CITRINE_VIDEO_TITLE"]?.try(&.strip) || ""

    if raw_files = ENV["CITRINE_VIDEO_FILES"]?.presence
      parts = raw_files.split(/[;\r\n]+/).map { |s| s.strip.strip('"') }.reject(&.empty?)
      parts.each_with_index do |p, idx|
        abs = ctx.resolve_path(p)
        if File.file?(abs)
          t = (parts.size == 1 && !override_title.empty?) ? override_title : ""
          out << {abs, t}
        elsif Dir.exists?(abs)
          discover_videos_in_dir(abs).each { |vp| out << {vp, ""} }
        else
          raise "pack_video: CITRINE_VIDEO_FILES target not found: '#{p}' (resolved '#{abs}')"
        end
        _ = idx
      end
    end

    if raw_dirs = ENV["CITRINE_VIDEO_DIRS"]?.presence
      raw_dirs.split(/[;\r\n]+/).map { |s| s.strip.strip('"') }.reject(&.empty?).each do |d|
        abs = ctx.resolve_path(d)
        if Dir.exists?(abs)
          discover_videos_in_dir(abs).each { |vp| out << {vp, ""} }
        elsif File.file?(abs) && Citrine::Tools::VideoImporter.video_file?(abs)
          out << {abs, ""}
        end
      end
    end

    out
  end

  private def self.discover_videos_in_dir(dir : String) : Array(String)
    found = [] of String
    return found unless Dir.exists?(dir)
    stack = [dir]
    while !stack.empty?
      cur = stack.pop
      children = (Dir.children(cur) rescue [] of String).sort
      subdirs = [] of String
      children.each do |c|
        full = File.join(cur, c)
        if File.directory?(full)
          subdirs << full
        elsif File.file?(full) && Citrine::Tools::VideoImporter.video_file?(full)
          found << full
        end
      end
      subdirs.reverse_each { |sd| stack << sd }
    end
    found
  end

  private def self.prettify_title(raw : String) : String
    t = raw.gsub('_', ' ').strip
    t = t[0, 84].rstrip + "..." if t.size > 87
    t
  end

  private def self.finalize_disc!(macro_max_mb : Int32) : Nil
    q = load_queue
    sf = session_file
    File.delete(sf) if File.exists?(sf)

    max_mb = (ENV["CITRINE_VIDEO_MAX_MB"]?.try(&.to_i?) || macro_max_mb).clamp(64, 4200)
    total_budget_bytes = max_mb.to_u64 * 1024_u64 * 1024_u64
    aud_rate = (ENV["CITRINE_VIDEO_RATE"]?.try(&.to_i?) || 24_000).clamp(16_000, 48_000)
    dur_cap_raw = ENV["CITRINE_VIDEO_DURATION"]?.try(&.to_f64?) || 0.0
    dur_cap : Float64? = dur_cap_raw > 0.1 ? dur_cap_raw : nil

    ext_sources = external_video_sources
    candidates = [] of Tuple(String, String)

    if !ext_sources.empty?
      candidates.concat(ext_sources)
      q.entries.each do |ent|
        next if ent.is_default_placeholder
        if ent.kind == "video"
          abs = ctx.resolve_path(ent.path)
          candidates << {abs, ent.title} if File.file?(abs)
        elsif ent.kind == "folder"
          discover_videos_in_dir(ctx.resolve_path(ent.path)).each { |vp| candidates << {vp, ""} }
        end
      end
    else
      q.entries.each do |ent|
        if ent.kind == "video"
          abs = ctx.resolve_path(ent.path)
          candidates << {abs, ent.title} if File.file?(abs)
        elsif ent.kind == "folder"
          discover_videos_in_dir(ctx.resolve_path(ent.path)).each { |vp| candidates << {vp, ""} }
        end
      end
    end

    if candidates.empty?
      fallback_abs = ctx.resolve_path(DEFAULT_REPO_VIDEO)
      candidates << {fallback_abs, "TV Broadcast Reflection"} if File.file?(fallback_abs)
    end

    seen = Set(String).new
    videos = [] of ResolvedVideo
    candidates.each do |(abs_p, custom_title)|
      norm = abs_p.gsub('\\', '/').downcase
      next if seen.includes?(norm)
      seen << norm
      pr = Citrine::Tools::VideoImporter.probe(abs_p)
      if dc = dur_cap
        if dc < pr.duration_seconds
          pr.duration_seconds = dc
        end
      end
      eff_title = custom_title.strip.empty? ? prettify_title(pr.title) : custom_title.strip
      videos << ResolvedVideo.new(abs_p, eff_title, pr)
    end

    raise "pack_video: No playable video files discovered!" if videos.empty?

    ctx.set_media(:dvd)
    total_dur = videos.sum(0.0_f64) { |v| ::Math.max(1.0, v.probe.duration_seconds) }
    ctx.log("[pack_video] Preparing DVD Video Disc: #{videos.size} title(s), total runtime #{sprintf("%.1f", total_dur / 60.0)} min (budget #{max_mb} MiB)...")

    subtitle_corpus = IO::Memory.new

    videos.each_with_index do |vid, vidx|
      vid_tag = sprintf("v%03d", vidx)
      vid.cvf_vfs_path = "videos/#{vid_tag}/stream.cvf"
      vid.poster_vfs_path = "videos/#{vid_tag}/poster.cbt"

      pr = vid.probe
      share = ::Math.max(1.0, pr.duration_seconds) / ::Math.max(1.0, total_dur)
      vid_budget = ((total_budget_bytes.to_f64 * share).round.to_u64).clamp(16_777_216_u64, total_budget_bytes)

      # 1. Poster thumbnail (`256x144` PSMCT32 = 144 KB) + ambient ThemePalette
      info = File.info(vid.source_path)
      src_sig = "#{vid.source_path}|#{info.size}|#{info.modification_time.to_unix_ms}"
      poster_key = Digest::SHA1.hexdigest("poster_v1|#{src_sig}")[0, 16]
      pal_json = ctx.cache_path("posters/#{poster_key}_pal.json")

      poster_abs = ctx.cached_artifact(
        "posters/#{poster_key}_256x144.cbt",
        inputs: [vid.source_path],
        config_tag: "poster_256x144_psmct32_v1"
      ) do |out_cbt|
        _blocks, theme = Citrine::Tools::VideoImporter.extract_poster_cbt(
          vid.source_path,
          out_cbt,
          duration_seconds: pr.duration_seconds,
          width: 256,
          height: 144,
          format: Citrine::Importers::GSColorFormat::PSMCT32
        )
        cpal = CachedPalette.new(
          theme.bg_top[0], theme.bg_top[1], theme.bg_top[2],
          theme.bg_bottom[0], theme.bg_bottom[1], theme.bg_bottom[2],
          theme.accent[0], theme.accent[1], theme.accent[2]
        )
        File.write(pal_json, cpal.to_json)
      end

      if File.exists?(pal_json)
        if lp = (CachedPalette.from_json(File.read(pal_json)) rescue nil)
          vid.palette = lp
        end
      end
      ctx.emit_disc_file(poster_abs, vid.poster_vfs_path, loose: true)

      # 2. Extract embedded & sidecar subtitle tracks -> `.csub` preserving actual track `title` metadata!
      pr.subtitles.each_with_index do |sub_info, sidx|
        track_name = sub_info.display_label
        sub_key = Digest::SHA1.hexdigest("csub_v2|#{src_sig}|idx=#{sub_info.stream_index}|side=#{sub_info.sidecar_path}|title=#{track_name}")[0, 16]
        csub_abs = ctx.cache_path("subtitles/#{sub_key}.csub")
        csub_stamp = "#{csub_abs}.stamp"

        unless File.exists?(csub_abs) && File.exists?(csub_stamp) && ((File.read(csub_stamp).strip rescue "") == sub_key)
          cues = Citrine::Tools::VideoImporter.extract_subtitles(vid.source_path, sub_info)
          unless cues.empty?
            Dir.mkdir_p(File.dirname(csub_abs))
            File.write(csub_abs, Citrine::Tools::VideoImporter.encode_csub(cues, language: sub_info.language, title: track_name))
            File.write(csub_stamp, sub_key)
          end
        end

        if File.exists?(csub_abs) && File.size(csub_abs) > 16
          csub_bytes = File.read(csub_abs).to_slice
          cue_cnt = IO::ByteFormat::LittleEndian.decode(UInt32, csub_bytes[8, 4]).to_i32
          if cue_cnt > 0
            # Feed all UTF-8 subtitle text + track title into the Unicode font corpus!
            subtitle_corpus << track_name << '\n'
            pool_off = 16 + cue_cnt * 16
            if pool_off < csub_bytes.size
              subtitle_corpus.write(csub_bytes[pool_off, csub_bytes.size - pool_off])
              subtitle_corpus << '\n'
            end
            sub_vfs = sprintf("videos/%s/sub%02d.csub", vid_tag, vid.subtitles.size)
            ctx.emit_disc_file(csub_abs, sub_vfs, loose: false)
            vid.subtitles << PackedSubtitle.new(sub_info.language, track_name, cue_cnt, sub_vfs)
            ctx.log("[pack_video]   + Subtitle Track ##{vid.subtitles.size}: \"#{track_name}\" (#{sub_info.language}, #{cue_cnt} cues)")
          end
        end
        _ = sidx
      end

      # 3. Transcode video + True Stereo SPU2 ADPCM soundtrack to cached `CVF2` loose DVD extent!
      dur_tag = dur_cap ? sprintf("%.2f", dur_cap.not_nil!) : "full"
      # Quantize budget tag to 32 MiB buckets so minor sibling metadata changes don't invalidate multi-GB caches
      budget_mb_bucket = ((vid_budget // (1024_u64 * 1024_u64)) // 32_u64) * 32_u64
      cvf_sig = "cvf2_v2|#{src_sig}|b=#{budget_mb_bucket}M|sr=#{aud_rate}|dur=#{dur_tag}"
      cvf_hash = Digest::SHA1.hexdigest(cvf_sig)[0, 20]
      cvf_abs = ctx.cache_path("streams/#{cvf_hash}.cvf")
      cvf_stamp = "#{cvf_abs}.stamp"

      cached_ok = File.exists?(cvf_abs) && File.size(cvf_abs) >= 4096 &&
                  File.exists?(cvf_stamp) && ((File.read(cvf_stamp).strip rescue "") == cvf_sig)

      unless cached_ok
        rec_w, rec_h, rec_fn, rec_fd = Citrine::Tools::VideoImporter.recommend_ps2_geometry(pr, target_max_bytes: vid_budget)
        jobs = pr.duration_seconds >= 30.0 ? worker_concurrency : 1
        ctx.log("[pack_video]   Transcoding \"#{vid.title}\" (#{rec_w}x#{rec_h} @ #{rec_fn}/#{rec_fd} fps, #{aud_rate} Hz Stereo, #{jobs} worker(s))...")
        t0 = Time.instant
        w_exe = {% if flag?(:wasm32) || flag?(:web) %} nil {% else %} Process.executable_path {% end %}
        hdr_enc = Citrine::Tools::VideoImporter.import_cvf(
          vid.source_path,
          cvf_abs,
          probe_info: pr,
          audio_rate: aud_rate,
          stereo: true,
          loop_video: false,
          target_max_bytes: vid_budget,
          quality: :auto,
          workers: jobs,
          worker_exe: w_exe,
          duration_sec: dur_cap
        )
        raise "pack_video: CVF2 transcode failed for '#{vid.source_path}'" unless hdr_enc && File.exists?(cvf_abs)
        File.write(cvf_stamp, cvf_sig)
        dt_s = (Time.instant - t0).total_seconds
        mb_sz = File.size(cvf_abs).to_f64 / (1024.0 * 1024.0)
        ctx.log(sprintf("[pack_video]   Finished \"%s\" -> %.2f MiB (%d sectors, %d keyframes) in %.1fs",
          vid.title, mb_sz, hdr_enc.total_sectors, hdr_enc.index_entry_count, dt_s))
      end

      hdr = Citrine::Importers::CvfEncoder.read_cvf2_header_from_file(cvf_abs)
      vid.cvf_cache_path = cvf_abs
      vid.cvf_header = hdr
      ctx.emit_disc_file(cvf_abs, vid.cvf_vfs_path, loose: true)
    end

    # 4. Bake custom multi-page `CBF2` Unicode font covering all UI, chapter, & UTF-8 subtitle glyphs!
    corpus_text = String.build do |cio|
      cio << "CITRINE DVD CINEMA PLAYER CHAPTERS TITLES SUBTITLES ASPECT AUTO FIT WIDESCREEN CRT ZOOM STRETCH\n"
      cio << "PLAYING PAUSED ENDED SCRUBBING VOLUME OFF STEREO MONO KHZ FPS PSMCT16 SCENE SELECT BACK PLAY\n"
      cio << "0123456789:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'×÷—–…•±▲●■✕▶❚«»\n"
      videos.each do |v|
        cio << v.title << '\n' << v.probe.audio_title << '\n' << v.probe.audio_language << '\n'
        v.probe.chapters.each { |ch| cio << ch.title << '\n' }
        v.subtitles.each { |st| cio << st.title << '\n' << st.language << '\n' }
      end
      cio << subtitle_corpus.to_s
    end

    font_candidates = [
      File.join(ctx.project_dir, "assets", "fonts", "BoutiqueBitmap9x9.ttf"),
      File.expand_path("../01_optical_music_player/assets/fonts/BoutiqueBitmap9x9.ttf", ctx.project_dir),
      File.join(ctx.project_dir, "assets", "fonts", "VonwaonBitmap-16px.ttf"),
      File.expand_path("../01_optical_music_player/assets/fonts/VonwaonBitmap-16px.ttf", ctx.project_dir),
    ]
    primary_ttf = font_candidates.find { |fp| File.file?(fp) } || raise "pack_video: No TTF font found!"
    fallbacks = [] of String
    [
      File.join(ctx.project_dir, "assets", "fonts", "VonwaonBitmap-16px.ttf"),
      File.expand_path("../01_optical_music_player/assets/fonts/VonwaonBitmap-16px.ttf", ctx.project_dir),
    ].each do |fb|
      fallbacks << fb if File.file?(fb) && fb != primary_ttf && !fallbacks.includes?(fb)
    end

    corpus_hash = Digest::SHA1.hexdigest(corpus_text)[0, 16]
    font_cbf_abs = ctx.cached_artifact(
      "fonts/dvd_unicode_#{corpus_hash}.cbf",
      inputs: [primary_ttf],
      config_tag: "cbf2_dvd_cinema_v1|#{corpus_hash}"
    ) do |out_cbf|
      bmp_font = Citrine::Tools::FontImporter.import_unicode(
        primary_ttf,
        out_cbf,
        point_size: 16,
        fallback_font_paths: fallbacks,
        presets: [:ascii, :latin_ext, :punctuation],
        corpus: corpus_text,
        pixel_snap: true,
        contrast_gamma: 0.85,
        max_page_dim: 512
      )
      ctx.log("[pack_video] Baked Unicode CBF2 cinema font: #{bmp_font.glyphs.size} glyphs across #{bmp_font.page_count} PSMT8 page(s).")
    end
    ctx.emit_disc_file(font_cbf_abs, "videos/ui_font.cbf", loose: false)

    # 5. Serialize compact binary `videos/catalog.bin` (`CVID` v1)
    cat_bytes = build_catalog_binary(videos)
    cat_hash = Digest::SHA1.hexdigest(cat_bytes)[0, 16]
    cat_abs = ctx.cache_path("catalog/video_catalog_#{cat_hash}.bin")
    File.write(cat_abs, cat_bytes) unless File.exists?(cat_abs) && File.size(cat_abs) == cat_bytes.size
    ctx.emit_disc_file(cat_abs, "videos/catalog.bin", loose: false)

    total_subs = videos.sum(&.subtitles.size)
    total_chaps = videos.sum(&.probe.chapters.size)
    total_disc_mb = videos.sum(0_u64) { |v| File.size(v.cvf_cache_path).to_u64 } // (1024_u64 * 1024_u64)
    ctx.log("[pack_video] DVD Ready: #{videos.size} title(s), #{total_chaps} chapter(s), #{total_subs} subtitle track(s), #{total_disc_mb} MiB video payload.")

    STDOUT.puts "VIDEO_COUNT = #{videos.size}"
    STDOUT.puts "TOTAL_SUBTITLE_TRACKS = #{total_subs}"
    STDOUT.puts "TOTAL_CHAPTER_COUNT = #{total_chaps}"
    STDOUT.puts %(CATALOG_BIN_PATH = "videos/catalog.bin")
    STDOUT.puts %(UI_FONT_PATH = "videos/ui_font.cbf")
  end

  private def self.write_lp_string(io : IO, s : String) : Nil
    sl = s.to_slice
    take = ::Math.min(sl.size, 65_535)
    io.write_bytes(take.to_u16, IO::ByteFormat::LittleEndian)
    io.write(sl[0, take]) if take > 0
  end

  private def self.build_catalog_binary(videos : Array(ResolvedVideo)) : Bytes
    io = IO::Memory.new(512)
    io.write("CVID".to_slice)
    io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(videos.size.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)

    videos.each do |v|
      hdr = v.cvf_header.not_nil!
      pr = v.probe

      fps_f = hdr.fps_f64
      fps_str = (fps_f - fps_f.round).abs < 0.01 ? "#{fps_f.round.to_i} FPS" : sprintf("%.2f FPS", fps_f)
      aud_str = if hdr.has_audio?
                  khz = hdr.audio_sample_rate // 1000
                  ch_s = hdr.stereo? ? "STEREO" : "MONO"
                  a_lbl = pr.audio_title.strip.empty? ? pr.audio_language.upcase : pr.audio_title.strip
                  a_lbl.empty? ? "#{khz}kHz #{ch_s}" : "#{a_lbl} #{khz}kHz #{ch_s}"
                else
                  "SILENT"
                end
      tech_badge = "#{hdr.width}x#{hdr.height} • #{hdr.aspect_num}:#{hdr.aspect_den} • #{fps_str} • #{aud_str}"

      # Clamp chapters to actual encoded duration_ms
      max_ms = hdr.duration_ms
      valid_chaps = pr.chapters.select { |c| c.start_ms < max_ms }
      if valid_chaps.empty?
        valid_chaps = [Citrine::Tools::VideoImporter::ChapterInfo.new(1, 0_u32, max_ms, v.title)]
      end

      io.write_bytes(hdr.width, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.height, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.fps_num, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.fps_den, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.frame_count, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.total_sectors, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.duration_ms, IO::ByteFormat::LittleEndian)
      io.write_byte(hdr.aspect_num)
      io.write_byte(hdr.aspect_den)
      io.write_byte(hdr.audio_channels.to_u8)
      io.write_byte(v.subtitles.size.clamp(0, 255).to_u8)
      io.write_bytes(hdr.audio_sample_rate, IO::ByteFormat::LittleEndian)
      io.write_bytes(valid_chaps.size.clamp(1, 65535).to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(hdr.index_entry_count, IO::ByteFormat::LittleEndian)

      pal = v.palette
      io.write_byte(pal.top_r); io.write_byte(pal.top_g); io.write_byte(pal.top_b)
      io.write_byte(pal.bot_r); io.write_byte(pal.bot_g); io.write_byte(pal.bot_b)
      io.write_byte(pal.acc_r); io.write_byte(pal.acc_g); io.write_byte(pal.acc_b)
      io.write_byte(0_u8)

      write_lp_string(io, v.title)
      write_lp_string(io, tech_badge)
      write_lp_string(io, aud_str)
      write_lp_string(io, v.cvf_vfs_path)
      write_lp_string(io, v.poster_vfs_path)

      valid_chaps.each do |ch|
        e_ms = ch.end_ms > max_ms ? max_ms : ch.end_ms
        io.write_bytes(ch.start_ms, IO::ByteFormat::LittleEndian)
        io.write_bytes(e_ms, IO::ByteFormat::LittleEndian)
        write_lp_string(io, ch.title)
      end

      v.subtitles.each do |st|
        io.write_bytes(st.cue_count.to_u32, IO::ByteFormat::LittleEndian)
        write_lp_string(io, st.language)
        write_lp_string(io, st.title)
        write_lp_string(io, st.vfs_path)
      end
    end

    io.to_slice
  end
end

begin
  VideoPackTool.run_cli(ARGV)
rescue ex
  STDERR.puts "[pack_video ERROR] #{ex.class.name}: #{ex.message}"
  STDERR.flush
  exit(1)
end
