# citrine:release
require "citrine/tools"
require "json"
require "digest/sha1"

# ==============================================================================
# 10_cd_player Compile-Time Music Collection & Asset Packer (`citrine tools`)
# ==============================================================================
# Invoked automatically at compile time via `src/music_macros.cr` (`add_album`,
# `add_tracks`, `add_collection`, `build_music_disc!`).
#
# Also supports overriding/building any folder or list of folders via environment:
#   CITRINE_MUSIC_DIRS="Y:/Music/Album1;Y:/Music/Album2"
#   CITRINE_MUSIC_LIST="my_folders.txt"  (or `examples/10_cd_player/collection.txt`)
#   CITRINE_MUSIC_MAX_MB=4320            (DVD budget cap in MiB, max ~4340 MiB for DVD-5)
#   CITRINE_MUSIC_RATE=24000             (SPU2 ADPCM sample rate: 16000..48000 Hz)
#   CITRINE_MUSIC_SEED=1337              (Shuffle seed when packing a massive library)
#   CITRINE_MUSIC_LIMIT=80               (Optional max album count cap)
# ==============================================================================

module MusicPackTool
  COVER_IMAGE_EXTS      = {".jpg", ".jpeg", ".png", ".bmp", ".webp"}
  PREFERRED_COVER_STEMS = ["cover", "folder", "front", "album", "artwork", "art", "jacket"]

  struct QueuedEntry
    include JSON::Serializable

    property kind : String # "album" | "tracks" | "collection"
    property path : String = ""
    property title : String = ""
    property artist : String = ""
    property tracks : Array(String) = [] of String
    property sample_rate : Int32 = 0
    property max_disc_mb : Int32 = 4320
    property limit : Int32 = 0
    property shuffle_seed : Int32 = 0
    property is_default_placeholder : Bool = false

    def initialize(
      @kind : String,
      @path : String = "",
      @title : String = "",
      @artist : String = "",
      @tracks : Array(String) = [] of String,
      @sample_rate : Int32 = 0,
      @max_disc_mb : Int32 = 4320,
      @limit : Int32 = 0,
      @shuffle_seed : Int32 = 0,
      @is_default_placeholder : Bool = false,
    )
    end
  end

  class SessionQueue
    include JSON::Serializable

    property entries : Array(QueuedEntry) = [] of QueuedEntry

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

  class ResolvedTrack
    property source_path : String
    property title : String
    property artist : String
    property track_number : Int32
    property disc_number : Int32
    property duration_seconds : Float64
    property sample_rate : Int32
    property channels : Int32
    property cas_cache_path : String = ""
    property cas_vfs_path : String = ""
    property estimated_cas_bytes : UInt64 = 0_u64

    def initialize(
      @source_path : String,
      @title : String,
      @artist : String,
      @track_number : Int32,
      @disc_number : Int32,
      @duration_seconds : Float64,
      @sample_rate : Int32,
      @channels : Int32 = 2,
    )
      frames_per_bank = @channels == 2 ? 14_336.0 : 28_672.0
      est_frames = ::Math.max(1.0, @duration_seconds) * @sample_rate.to_f64
      banks = ::Math.max(1_u64, (est_frames / frames_per_bank).ceil.to_u64)
      @estimated_cas_bytes = 2048_u64 + banks * 16_384_u64
    end
  end

  class ResolvedAlbum
    property title : String
    property artist : String
    property source_dir : String
    property cover_source : String?
    property tracks : Array(ResolvedTrack)
    property sample_rate : Int32
    property palette : CachedPalette = CachedPalette.new(26_u8, 30_u8, 44_u8, 12_u8, 12_u8, 16_u8, 30_u8, 215_u8, 96_u8)
    property cover_vfs_path : String = ""
    property thumb_page : UInt16 = 0_u16
    property thumb_cell : UInt16 = 0_u16

    def initialize(
      @title : String,
      @artist : String,
      @source_dir : String,
      @cover_source : String?,
      @tracks : Array(ResolvedTrack),
      @sample_rate : Int32,
    )
    end

    def estimated_disc_bytes : UInt64
      # 1 MB PSMCT32 hero cover (~1,050,624 B) + sum of track .cas streams
      1_052_672_u64 + @tracks.sum(0_u64, &.estimated_cas_bytes)
    end

    def total_duration_sec : UInt32
      @tracks.sum(0.0_f64, &.duration_seconds).round.clamp(0.0, UInt32::MAX.to_f64).to_u32
    end
  end

  def self.ctx : Citrine::Tools::Context
    Citrine::Tools.context
  end

  def self.session_file : String
    safe_sess = ctx.build_session.gsub(/[^A-Za-z0-9_\-]/, "_")
    ctx.cache_path("sessions/music_queue_#{safe_sess}.json")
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

  def self.external_override_paths : Array(String)
    paths = [] of String
    if raw_dirs = ENV["CITRINE_MUSIC_DIRS"]?.presence
      raw_dirs.split(/[;\r\n]+/).each do |part|
        clean = part.strip.strip('"')
        paths << clean unless clean.empty?
      end
    end
    if list_file = ENV["CITRINE_MUSIC_LIST"]?.presence
      resolved_list = ctx.resolve_path(list_file)
      if File.file?(resolved_list)
        File.each_line(resolved_list) do |line|
          clean = line.strip
          next if clean.empty? || clean.starts_with?("#")
          paths << clean
        end
      end
    end
    default_col_txt = File.join(ctx.project_dir, "collection.txt")
    if paths.empty? && File.file?(default_col_txt)
      File.each_line(default_col_txt) do |line|
        clean = line.strip
        next if clean.empty? || clean.starts_with?("#")
        paths << clean
      end
    end
    paths
  end

  def self.run_cli(argv : Array(String)) : Nil
    cmd = argv[0]? || "finalize"
    case cmd
    when "encode_worker"
      src = argv[1]
      dst = argv[2]
      sr = argv[3].to_i
      ch = argv[4].to_i
      ok = Citrine::Importers::CasEncoder.encode_from_ffmpeg(src, dst, sample_rate: sr, channels: ch, loop_audio: false)
      exit(ok ? 0 : 1)
    when "probe_worker"
      src = argv[1]
      fidx = (argv[2]? || "1").to_i
      pr = Citrine::Tools::MusicImporter.probe(src, fallback_index: fidx)
      STDOUT.puts(pr.to_json)
      exit(0)
    when "add_album"
      raw_path = argv[1]? || "album"
      title = argv[2]? || ""
      artist = argv[3]? || ""
      rate = (argv[4]? || "0").to_i? || 0
      is_def = (raw_path == "album" || raw_path == "album/" || raw_path == "./album") && title.empty? && artist.empty?
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "album",
        path: raw_path,
        title: title,
        artist: artist,
        sample_rate: rate,
        is_default_placeholder: is_def
      )
      save_queue(q)
    when "add_tracks"
      title = argv[1]? || "Custom Mix"
      artist = argv[2]? || "Various Artists"
      tpaths = argv.size > 3 ? argv[3..] : ([] of String)
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "tracks",
        title: title,
        artist: artist,
        tracks: tpaths
      )
      save_queue(q)
    when "add_collection"
      root_p = argv[1]? || ""
      max_mb = (argv[2]? || "4320").to_i? || 4320
      rate = (argv[3]? || "24000").to_i? || 24_000
      lim = (argv[4]? || "0").to_i? || 0
      seed = (argv[5]? || "0").to_i? || 0
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "collection",
        path: root_p,
        sample_rate: rate,
        max_disc_mb: max_mb,
        limit: lim,
        shuffle_seed: seed
      )
      save_queue(q)
    when "finalize"
      finalize_disc!
    else
      raise "Unknown pack_music command: #{cmd}"
    end
  end

  private def self.worker_concurrency : Int32
    env_j = ENV["CITRINE_TOOL_JOBS"]?.try(&.to_i?)
    return env_j.clamp(1, 32) if env_j && env_j > 0
    cpus = System.cpu_count.to_i
    (cpus > 4 ? (cpus * 3 // 4) : 4).clamp(4, 14)
  end

  private def self.find_cover_in_dir(dir : String) : String?
    return nil unless Dir.exists?(dir)
    images = [] of String
    Dir.children(dir).sort!.each do |child|
      full = File.join(dir, child)
      next unless File.file?(full)
      ext = File.extname(child).downcase
      images << full if COVER_IMAGE_EXTS.includes?(ext)
    end
    return nil if images.empty?

    PREFERRED_COVER_STEMS.each do |pref|
      if exact = images.find { |p| File.basename(p, File.extname(p)).downcase == pref }
        return exact
      end
      if partial = images.find { |p| File.basename(p, File.extname(p)).downcase.includes?(pref) }
        return partial
      end
    end
    images.first
  end

  private def self.direct_audio_files(dir : String) : Array(String)
    return [] of String unless Dir.exists?(dir)
    out = [] of String
    Dir.children(dir).sort!.each do |child|
      full = File.join(dir, child)
      next unless File.file?(full)
      out << full if Citrine::Tools::MusicImporter.audio_file?(full)
    end
    out
  end

  # Recursively discovers leaf/album directories containing at least one audio file.
  private def self.discover_album_dirs(root : String) : Array(String)
    abs_root = ctx.resolve_path(root)
    if File.file?(abs_root) && Citrine::Tools::MusicImporter.audio_file?(abs_root)
      return [File.dirname(abs_root)]
    end
    return [] of String unless Dir.exists?(abs_root)

    found = [] of String
    stack = [abs_root]
    while !stack.empty?
      cur = stack.pop
      has_audio = false
      subdirs = [] of String
      entries = Dir.children(cur) rescue ([] of String)
      entries.sort!.each do |entry|
        next if entry.starts_with?(".")
        full = File.join(cur, entry)
        if Dir.exists?(full)
          subdirs << full
        elsif File.file?(full) && Citrine::Tools::MusicImporter.audio_file?(full)
          has_audio = true
        end
      end
      found << cur if has_audio
      # Push in reverse order so stack pops alphabetically
      subdirs.reverse_each { |sd| stack << sd }
    end
    found
  end

  # Parallelizes `ffprobe` metadata extraction across `worker_concurrency` child processes with persistent JSON caching!
  private def self.probe_tracks_cached(audio_files : Array(String)) : Array(Citrine::Tools::MusicImporter::TrackProbe)
    results = Array(Citrine::Tools::MusicImporter::TrackProbe?).new(audio_files.size, nil)
    uncached = [] of Tuple(Int32, String, String) # {idx, audio_path, cache_json_path}

    audio_files.each_with_index do |apath, idx|
      info = File.info(apath)
      key_raw = "probe_v1|#{apath}|#{info.size}|#{info.modification_time.to_unix_ms}"
      key_hex = Digest::SHA1.hexdigest(key_raw)[0, 20]
      cjson = ctx.cache_path("probes/#{key_hex}.json")
      if File.exists?(cjson) && File.size(cjson) > 8
        if parsed = (Citrine::Tools::MusicImporter::TrackProbe.from_json(File.read(cjson)) rescue nil)
          results[idx] = parsed
          next
        end
      end
      uncached << {idx, apath, cjson}
    end

    unless uncached.empty?
      self_exe = Process.executable_path
      jobs = ::Math.min(worker_concurrency, uncached.size)
      cursor = 0
      active = [] of Tuple(Int32, String, String, Process, IO::Memory)

      while cursor < uncached.size || !active.empty?
        while cursor < uncached.size && active.size < jobs
          idx, apath, cjson = uncached[cursor]
          cursor += 1
          if self_exe && File.exists?(self_exe)
            mem = IO::Memory.new
            proc = Process.new(
              self_exe,
              ["probe_worker", apath, (idx + 1).to_s],
              input: Process::Redirect::Close,
              output: Process::Redirect::Pipe,
              error: Process::Redirect::Close
            )
            spawn do
              IO.copy(proc.output, mem)
            rescue
            end
            active << {idx, apath, cjson, proc, mem}
          else
            pr = Citrine::Tools::MusicImporter.probe(apath, fallback_index: idx + 1)
            Dir.mkdir_p(File.dirname(cjson))
            File.write(cjson, pr.to_json)
            results[idx] = pr
          end
        end

        unless active.empty?
          idx, apath, cjson, proc, mem = active.shift
          st = proc.wait
          Fiber.yield
          pr = if st.success?
                 Citrine::Tools::MusicImporter::TrackProbe.from_json(mem.to_s.strip) rescue nil
               else
                 nil
               end
          pr ||= Citrine::Tools::MusicImporter.probe(apath, fallback_index: idx + 1)
          Dir.mkdir_p(File.dirname(cjson))
          File.write(cjson, pr.to_json)
          results[idx] = pr
        end
      end
    end

    results.map_with_index do |item, i|
      item || Citrine::Tools::MusicImporter.probe(audio_files[i], fallback_index: i + 1)
    end
  end

  private def self.nfc_str(s : String) : String
    return s if s.empty?
    s.unicode_normalize(:nfc)
  rescue
    s
  end

  private def self.build_resolved_album_from_files(
    audio_files : Array(String),
    source_dir : String,
    explicit_title : String,
    explicit_artist : String,
    sample_rate : Int32,
  ) : ResolvedAlbum?
    return nil if audio_files.empty?
    probes = probe_tracks_cached(audio_files)

    # Sort tracks naturally by (disc_number, track_number, source filename)
    indexed = probes.map_with_index { |pr, idx| {pr, audio_files[idx]} }
    indexed.sort_by! { |(pr, fpath)| {pr.disc_number, pr.track_number, File.basename(fpath).downcase} }

    first_pr = indexed.first[0]
    alb_title = nfc_str(!explicit_title.strip.empty? ? explicit_title.strip : first_pr.album)
    alb_artist = nfc_str(!explicit_artist.strip.empty? ? explicit_artist.strip : (!first_pr.album_artist.empty? ? first_pr.album_artist : first_pr.artist))

    cover_src = find_cover_in_dir(source_dir)
    if cover_src.nil?
      # Check parent folder (e.g. multi-disc `Album/Disc 1/` where `cover.jpg` sits in `Album/`)
      parent_d = File.dirname(source_dir)
      if File.basename(source_dir) =~ /\A(disc|cd)\s*\d+/i
        cover_src = find_cover_in_dir(parent_d)
      end
    end
    if cover_src.nil?
      if art_pr = indexed.find { |(pr, _)| pr.has_embedded_art }
        art_audio = art_pr[1]
        info = File.info(art_audio)
        art_hash = Digest::SHA1.hexdigest("emb_art|#{art_audio}|#{info.size}")[0, 16]
        extracted_png = ctx.cache_path("extracted_covers/#{art_hash}.png")
        if File.exists?(extracted_png) || Citrine::Tools::MusicImporter.extract_embedded_cover(art_audio, extracted_png)
          cover_src = extracted_png
        end
      end
    end

    tracks = indexed.map_with_index do |(pr, fpath), tidx|
      dur = pr.duration_seconds > 0.05 ? pr.duration_seconds : 1.0
      t_num = pr.track_number > 0 ? pr.track_number : (tidx + 1)
      ResolvedTrack.new(
        source_path: fpath,
        title: nfc_str(pr.title),
        artist: nfc_str(pr.artist),
        track_number: t_num,
        disc_number: pr.disc_number,
        duration_seconds: dur,
        sample_rate: sample_rate,
        channels: 2
      )
    end

    ResolvedAlbum.new(
      title: alb_title,
      artist: alb_artist,
      source_dir: source_dir,
      cover_source: cover_src,
      tracks: tracks,
      sample_rate: sample_rate
    )
  end

  private def self.deterministic_shuffle!(arr : Array(String), seed : Int32) : Nil
    state = seed.to_u64 ^ 0x9E3779B97F4A7C15_u64
    state = 0xD1B54A32D192ED03_u64 if state == 0_u64
    i = arr.size - 1
    while i > 0
      state ^= (state << 13)
      state ^= (state >> 7)
      state ^= (state << 17)
      j = (state % (i + 1).to_u64).to_i
      arr[i], arr[j] = arr[j], arr[i]
      i -= 1
    end
  end

  private def self.finalize_disc! : Nil
    q = load_queue
    # Clear session file immediately so a subsequent rebuild starts fresh even if session ID were reused
    File.delete(session_file) if File.exists?(session_file)

    ext_paths = external_override_paths
    env_max_mb = (ENV["CITRINE_MUSIC_MAX_MB"]?.try(&.to_i?) || 4320).clamp(64, 4345)
    env_rate = ENV["CITRINE_MUSIC_RATE"]?.try(&.to_i?)
    env_limit = ENV["CITRINE_MUSIC_LIMIT"]?.try(&.to_i?) || 0
    env_seed = ENV["CITRINE_MUSIC_SEED"]?.try(&.to_i?) || 0
    replace_def = (ENV["CITRINE_MUSIC_REPLACE_DEFAULT"]? || "1") != "0"

    entries = q.entries.dup
    if !ext_paths.empty?
      entries.reject!(&.is_default_placeholder) if replace_def
      ext_paths.each do |ep|
        resolved = ctx.resolve_path(ep)
        if !direct_audio_files(resolved).empty?
          entries << QueuedEntry.new(
            kind: "album",
            path: resolved,
            sample_rate: env_rate || 0,
            max_disc_mb: env_max_mb
          )
        else
          entries << QueuedEntry.new(
            kind: "collection",
            path: resolved,
            sample_rate: env_rate || 24_000,
            max_disc_mb: env_max_mb,
            limit: env_limit,
            shuffle_seed: env_seed
          )
        end
      end
    end

    if entries.empty?
      entries << QueuedEntry.new(kind: "album", path: "album", is_default_placeholder: true)
    end

    # Reserve ~36 MB for CITRINE.ELF, GAME.CBC, S.IRX, CIO.IRX, DISC.TOC, CBF2 fonts, thumbnail sheets, & ISO9660 padding
    max_budget_bytes = env_max_mb.to_u64 * 1024_u64 * 1024_u64
    used_bytes = 36_u64 * 1024_u64 * 1024_u64
    albums = [] of ResolvedAlbum
    seen_dirs = Set(String).new

    # Decide smart default sample rate for single/few albums (32 kHz Stereo) vs huge collections (24 kHz Stereo)
    has_collection = entries.any? { |e| e.kind == "collection" }
    default_album_sr = env_rate || (has_collection || entries.size > 8 ? 24_000 : 32_000)

    entries.each do |entry|
      case entry.kind
      when "album"
        adir = ctx.resolve_path(entry.path)
        files = if File.file?(adir) && Citrine::Tools::MusicImporter.audio_file?(adir)
                  [adir]
                else
                  direct_audio_files(adir)
                end
        if files.empty? && Dir.exists?(adir)
          # Folder contains nested album folders (e.g. `add_album "Artist/"`) -> expand all nested albums!
          sub_dirs = discover_album_dirs(adir)
          sr = entry.sample_rate > 0 ? entry.sample_rate : (sub_dirs.size > 8 ? 24_000 : default_album_sr)
          sub_dirs.each do |sd|
            norm_sd = File.expand_path(sd).downcase
            next if seen_dirs.includes?(norm_sd)
            sfiles = direct_audio_files(sd)
            next if sfiles.empty?
            if alb = build_resolved_album_from_files(sfiles, sd, "", "", sr)
              est = alb.estimated_disc_bytes
              if albums.empty? || (used_bytes + est <= max_budget_bytes)
                seen_dirs << norm_sd
                used_bytes += est
                albums << alb
              end
            end
          end
        elsif !files.empty?
          src_d = File.file?(adir) ? File.dirname(adir) : adir
          norm_d = File.expand_path(src_d).downcase
          sr = entry.sample_rate > 0 ? entry.sample_rate : default_album_sr
          if alb = build_resolved_album_from_files(files, src_d, entry.title, entry.artist, sr)
            est = alb.estimated_disc_bytes
            if albums.empty? || (used_bytes + est <= max_budget_bytes)
              seen_dirs << norm_d
              used_bytes += est
              albums << alb
            else
              ctx.log("[pack_music] Skipping '#{alb.title}' (#{est // (1024 * 1024)} MiB) — exceeds DVD budget.")
            end
          end
        else
          ctx.log("[pack_music] WARNING: No audio files found in '#{adir}'")
        end
      when "tracks"
        resolved_files = entry.tracks.map { |tp| ctx.resolve_path(tp) }.select { |tp| File.file?(tp) && Citrine::Tools::MusicImporter.audio_file?(tp) }
        unless resolved_files.empty?
          sr = entry.sample_rate > 0 ? entry.sample_rate : default_album_sr
          src_d = File.dirname(resolved_files.first)
          if alb = build_resolved_album_from_files(resolved_files, src_d, entry.title, entry.artist, sr)
            est = alb.estimated_disc_bytes
            if albums.empty? || (used_bytes + est <= max_budget_bytes)
              used_bytes += est
              albums << alb
            end
          end
        end
      when "collection"
        col_budget = entry.max_disc_mb.clamp(64, 4345).to_u64 * 1024_u64 * 1024_u64
        max_budget_bytes = col_budget if col_budget < max_budget_bytes || env_max_mb == 4320
        sr = env_rate || (entry.sample_rate > 0 ? entry.sample_rate : 24_000)
        lim = env_limit > 0 ? env_limit : entry.limit
        seed = env_seed != 0 ? env_seed : entry.shuffle_seed

        cand_dirs = [] of String
        entry.path.split(/[;\r\n]+/).each do |part|
          clean = part.strip
          next if clean.empty?
          discover_album_dirs(clean).each { |d| cand_dirs << d }
        end
        deterministic_shuffle!(cand_dirs, seed) if seed != 0

        ctx.log("[pack_music] Scanning collection (#{cand_dirs.size} candidate album folders, target #{max_budget_bytes // (1024 * 1024)} MiB @ #{sr} Hz Stereo)...")

        cand_dirs.each do |cdir|
          break if lim > 0 && albums.size >= lim
          # Stop probing once remaining DVD headroom is < 6 MiB
          break if used_bytes + 6_u64 * 1024_u64 * 1024_u64 >= max_budget_bytes && !albums.empty?

          norm_d = File.expand_path(cdir).downcase
          next if seen_dirs.includes?(norm_d)
          files = direct_audio_files(cdir)
          next if files.empty?

          if alb = build_resolved_album_from_files(files, cdir, "", "", sr)
            est = alb.estimated_disc_bytes
            if used_bytes + est <= max_budget_bytes || albums.empty?
              seen_dirs << norm_d
              used_bytes += est
              albums << alb
            end
          end
        end
      end
    end

    raise "pack_music: Zero playable tracks discovered across configured music sources!" if albums.empty?

    ctx.set_media(:dvd)
    total_tracks = albums.sum(&.tracks.size)
    ctx.log("[pack_music] Packing #{albums.size} album(s), #{total_tracks} track(s) (~#{used_bytes // (1024 * 1024)} MiB estimated on DVD)...")

    # 1. Bake 1.00 MB (512x512 PSMCT32 32-bit truecolor) Hero Cover Art + Ambient ThemePalette per album
    albums.each_with_index do |alb, aidx|
      aid_str = sprintf("a%03d", aidx)
      alb.cover_vfs_path = "albums/#{aid_str}/cover.cbt"

      cov_inputs = alb.cover_source ? [alb.cover_source.not_nil!] : ([] of String)
      cov_sig_key = Digest::SHA1.hexdigest("cov32_v1|#{alb.source_dir}|#{alb.cover_source || "fallback"}|#{alb.title}")[0, 16]
      pal_json_path = ctx.cache_path("covers/#{cov_sig_key}_palette.json")

      cov_cbt_abs = ctx.cached_artifact(
        "covers/#{cov_sig_key}_512_rgba32.cbt",
        inputs: cov_inputs,
        config_tag: "512x512_PSMCT32_v1_#{alb.title}"
      ) do |out_cbt|
        fallback_seed = Digest::SHA1.hexdigest(alb.title + alb.artist)[0, 8].to_u32(16)
        _vram, theme = Citrine::Tools::TextureImporter.import_cbt(
          alb.cover_source,
          out_cbt,
          width: 512,
          height: 512,
          format: Citrine::Importers::GSColorFormat::PSMCT32,
          crop_square: true,
          fallback_seed: fallback_seed
        )
        cpal = CachedPalette.new(
          theme.bg_top[0], theme.bg_top[1], theme.bg_top[2],
          theme.bg_bottom[0], theme.bg_bottom[1], theme.bg_bottom[2],
          theme.accent[0], theme.accent[1], theme.accent[2]
        )
        File.write(pal_json_path, cpal.to_json)
      end

      if File.exists?(pal_json_path)
        if loaded_pal = (CachedPalette.from_json(File.read(pal_json_path)) rescue nil)
          alb.palette = loaded_pal
        end
      end

      # Store 1 MB PSMCT32 cover textures as sector-aligned loose extents so switching albums reads 1 contiguous extent
      ctx.emit_disc_file(cov_cbt_abs, alb.cover_vfs_path, loose: true)
    end

    # 2. Bake 4x4 (16 albums/sheet) 256x256 PSMT8 Thumbnail Atlas Sheets ONLY when albums.size > 1
    thumb_sheet_count = 0
    if albums.size > 1
      thumb_sheet_count = (albums.size + 15) // 16
      thumb_sheet_count.times do |p_idx|
        start_a = p_idx * 16
        end_a = ::Math.min(start_a + 16, albums.size)
        slice_albums = albums[start_a...end_a]
        slice_albums.each_with_index do |salb, cell_i|
          salb.thumb_page = p_idx.to_u16
          salb.thumb_cell = cell_i.to_u16
        end

        img_paths = slice_albums.map(&.cover_source)
        valid_inputs = img_paths.compact
        tag_str = String.build do |sio|
          sio << "thumbs_256_4x4_v1|"
          slice_albums.each { |sa| sio << sa.title << '|' << (sa.cover_source || "nil") << '|' }
        end
        sheet_key = Digest::SHA1.hexdigest(tag_str)[0, 16]
        sheet_abs = ctx.cached_artifact(
          "thumbs/sheet_p#{sprintf("%02d", p_idx)}_#{sheet_key}.cbt",
          inputs: valid_inputs,
          config_tag: tag_str
        ) do |out_sheet|
          Citrine::Tools::TextureImporter.pack_thumbnail_sheet(
            img_paths,
            out_sheet,
            cols: 4,
            rows: 4,
            sheet_width: 256,
            sheet_height: 256
          )
        end

        sheet_vfs = sprintf("albums/thumbs_p%02d.cbt", p_idx)
        ctx.emit_disc_file(sheet_abs, sheet_vfs, loose: true)
      end
    end

    # 3. Transcode all uncached audio tracks to True Stereo SPU2 ADPCM `.cas` across parallel worker processes!
    encode_queue = [] of Tuple(ResolvedTrack, String, String) # {track, out_cas_abs, stamp_abs}
    albums.each_with_index do |alb, aidx|
      aid_str = sprintf("a%03d", aidx)
      alb.tracks.each_with_index do |trk, tidx|
        trk.cas_vfs_path = sprintf("albums/%s/t%03d.cas", aid_str, tidx)
        info = File.info(trk.source_path)
        sig = "cas_v2|#{trk.source_path}|#{info.size}|#{info.modification_time.to_unix_ms}|sr=#{trk.sample_rate}|ch=#{trk.channels}"
        cas_hash = Digest::SHA1.hexdigest(sig)[0, 20]
        cas_abs = ctx.cache_path("streams/#{cas_hash}.cas")
        stamp_abs = "#{cas_abs}.stamp"
        trk.cas_cache_path = cas_abs

        cached_ok = File.exists?(cas_abs) && File.size(cas_abs) >= (2048 + 16384) &&
                    File.exists?(stamp_abs) && ((File.read(stamp_abs).strip rescue "") == sig)
        unless cached_ok
          encode_queue << {trk, cas_abs, sig}
        end
      end
    end

    unless encode_queue.empty?
      jobs = ::Math.min(worker_concurrency, encode_queue.size)
      ctx.log("[pack_music] Transcoding #{encode_queue.size} audio stream(s) to SPU2 Stereo ADPCM (.cas) across #{jobs} workers...")
      self_exe = Process.executable_path
      cursor = 0
      completed = 0
      active_procs = [] of Tuple(ResolvedTrack, String, String, Process)

      while cursor < encode_queue.size || !active_procs.empty?
        while cursor < encode_queue.size && active_procs.size < jobs
          trk, cas_abs, sig = encode_queue[cursor]
          cursor += 1
          Dir.mkdir_p(File.dirname(cas_abs))
          if self_exe && File.exists?(self_exe)
            proc = Process.new(
              self_exe,
              ["encode_worker", trk.source_path, cas_abs, trk.sample_rate.to_s, trk.channels.to_s],
              input: Process::Redirect::Close,
              output: Process::Redirect::Close,
              error: Process::Redirect::Close
            )
            active_procs << {trk, cas_abs, sig, proc}
          else
            ok = Citrine::Importers::CasEncoder.encode_from_ffmpeg(
              trk.source_path,
              cas_abs,
              sample_rate: trk.sample_rate,
              channels: trk.channels,
              loop_audio: false
            )
            raise "FFmpeg -> CAS encode failed for '#{trk.source_path}'" unless ok
            File.write("#{cas_abs}.stamp", sig)
            completed += 1
          end
        end

        unless active_procs.empty?
          trk, cas_abs, sig, proc = active_procs.shift
          st = proc.wait
          unless st.success? && File.exists?(cas_abs) && File.size(cas_abs) >= (2048 + 16384)
            # Retry once in-process to capture diagnostic if transient failure occurred
            ok = Citrine::Importers::CasEncoder.encode_from_ffmpeg(
              trk.source_path,
              cas_abs,
              sample_rate: trk.sample_rate,
              channels: trk.channels,
              loop_audio: false
            )
            raise "FFmpeg -> CAS encode failed for '#{trk.source_path}'" unless ok
          end
          File.write("#{cas_abs}.stamp", sig)
          completed += 1
          if completed == 1 || completed == encode_queue.size || (completed % 20 == 0)
            ctx.log("[pack_music]   [#{completed}/#{encode_queue.size}] #{trk.artist} - #{trk.title} (#{File.size(cas_abs) // 1024} KB)")
          end
        end
      end
    end

    # Read exact finalized durations from `.cas` headers & emit every `.cas` stream as a loose DVD extent
    actual_disc_bytes = 36_u64 * 1024_u64 * 1024_u64
    albums.each do |alb|
      actual_disc_bytes += 1_052_672_u64
      alb.tracks.each do |trk|
        File.open(trk.cas_cache_path, "rb") do |f|
          hdr = Citrine::Importers::CasHeader.read(f)
          if hdr.duration_ms > 0_u32
            trk.duration_seconds = hdr.duration_ms.to_f64 / 1000.0
          end
        end
        actual_disc_bytes += File.size(trk.cas_cache_path).to_u64
        ctx.emit_disc_file(trk.cas_cache_path, trk.cas_vfs_path, loose: true)
      end
    end

    # 4. Harvest full UTF-8 NFC Unicode glyph corpus across every Artist, Album, Track Title, & UI label
    #    and bake the 3-tier 1:1 pixel-grid CBF2 typography stack (`ui_micro.cbf`, `ui_font.cbf`, `ui_title.cbf`)!
    corpus_text = nfc_str(String.build do |cio|
      cio << "NOW PLAYING YOUR LIBRARY ALBUMS TRACKS SONGS SONG SHUFFLE REPEAT ALL ONE OFF PAUSED PLAYING VOL ZEN SHOWCASE\n"
      cio << "STEREO MONO KHZ BIT ART PAGE ALBUM BACK PLAY NAVIGATE SCRUB COVER TIME TITLE\n"
      cio << "0123456789:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'×÷—–…•±▲■●✕♪♫★☆\n"
      albums.each do |alb|
        cio << alb.title << '\n' << alb.artist << '\n'
        alb.tracks.each do |trk|
          cio << trk.title << '\n' << trk.artist << '\n'
        end
      end
    end)

    fonts_dir = File.join(ctx.project_dir, "assets", "fonts")
    m3x6_ttf = File.join(fonts_dir, "m3x6.ttf")
    m6x11_ttf = File.join(fonts_dir, "m6x11.ttf")
    boutique_ttf = File.join(fonts_dir, "BoutiqueBitmap9x9.ttf")
    ark_latin_ttf = File.join(fonts_dir, "ark-pixel-10px-monospaced-latin.ttf")
    vonwaon_ttf = File.join(fonts_dir, "VonwaonBitmap-16px.ttf")
    seven_fifteen_ttf = File.join(fonts_dir, "SevenFifteenMonoRounded-Regular.ttf")

    win_sys_fallbacks = [] of String
    ["C:/Windows/Fonts/msgothic.ttc", "C:/Windows/Fonts/meiryo.ttc", "C:/Windows/Fonts/malgun.ttf"].each do |wfp|
      win_sys_fallbacks << wfp if File.file?(wfp)
    end

    corpus_hash = Digest::SHA1.hexdigest(corpus_text)[0, 16]

    # Tier A: `ui_micro.cbf` — `m3x6.ttf` (native 1x @ pt=16 -> 3x5 caps, 4px adv) + `ark-pixel-10px-latin` symbol fallback
    micro_primary = File.file?(m3x6_ttf) ? m3x6_ttf : (File.file?(boutique_ttf) ? boutique_ttf : vonwaon_ttf)
    micro_pt = (micro_primary == m3x6_ttf) ? 16 : 10
    micro_fb_configs = [] of Citrine::Tools::FallbackFontConfig
    if File.file?(ark_latin_ttf) && ark_latin_ttf != micro_primary
      micro_fb_configs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true)
    end
    if File.file?(seven_fifteen_ttf)
      micro_fb_configs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 10, pixel_snap: false)
    end
    micro_inputs = [micro_primary] + micro_fb_configs.map(&.path)
    micro_cbf_abs = ctx.cached_artifact(
      "fonts/ui_micro_m3x6_v3.cbf",
      inputs: micro_inputs,
      config_tag: "cbf2_m3x6_micro_v3|pt=#{micro_pt}"
    ) do |out_cbf|
      bmp_micro = Citrine::Tools::FontImporter.import_unicode(
        micro_primary,
        out_cbf,
        point_size: micro_pt,
        fallback_configs: micro_fb_configs,
        presets: [:ascii, :punctuation, :symbols],
        corpus: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'•±▲■●✕—–…",
        pixel_snap: true,
        normalize_pixel_metrics: true,
        max_page_dim: 256
      )
      ctx.log("[pack_music] Baked Micro UI font (m3x6 1x): #{bmp_micro.glyphs.size} glyphs (line_height=#{bmp_micro.line_height}px).")
    end
    ctx.emit_disc_file(micro_cbf_abs, "albums/ui_micro.cbf", loose: false)

    # Tier B: `ui_font.cbf` — `BoutiqueBitmap9x9.ttf` (native 1x @ pt=10 -> 5x7 Lat / 9x9 CJK)
    #         + `ark-pixel-10px-latin` (pt=10) + `SevenFifteenMonoRounded` (pt=14 pan-Unicode Hangul/VN/Cyrillic)
    body_primary = File.file?(boutique_ttf) ? boutique_ttf : vonwaon_ttf
    body_pt = (body_primary == boutique_ttf) ? 10 : 16
    body_fb_configs = [] of Citrine::Tools::FallbackFontConfig
    if File.file?(ark_latin_ttf) && ark_latin_ttf != body_primary
      body_fb_configs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true)
    end
    if File.file?(seven_fifteen_ttf) && seven_fifteen_ttf != body_primary
      body_fb_configs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 14, pixel_snap: false)
    end
    if File.file?(vonwaon_ttf) && vonwaon_ttf != body_primary
      body_fb_configs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true)
    end
    body_inputs = [body_primary] + body_fb_configs.map(&.path)
    font_cbf_abs = ctx.cached_artifact(
      "fonts/ui_body10_#{corpus_hash}.cbf",
      inputs: body_inputs,
      config_tag: "cbf2_boutique10_ark10_715_v3|pt=#{body_pt}|#{corpus_hash}"
    ) do |out_cbf|
      bmp_font = Citrine::Tools::FontImporter.import_unicode(
        body_primary,
        out_cbf,
        point_size: body_pt,
        fallback_font_paths: win_sys_fallbacks,
        fallback_configs: body_fb_configs,
        presets: [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols],
        corpus: corpus_text,
        pixel_snap: true,
        contrast_gamma: 0.85,
        normalize_pixel_metrics: true,
        max_page_dim: 512
      )
      ctx.log("[pack_music] Baked Body Unicode CBF2 font (10px 1x): #{bmp_font.glyphs.size} glyphs across #{bmp_font.page_count} PSMT8 page(s).")
    end
    ctx.emit_disc_file(font_cbf_abs, "albums/ui_font.cbf", loose: false)

    # Tier C: `ui_title.cbf` — `m6x11.ttf` (native 1x @ pt=16 -> 6x11 Lat) + `VonwaonBitmap-16px` (pt=16 CJK)
    #         + `SevenFifteenMonoRounded` (pt=16 pan-Unicode Hangul/VN/Latin-Ext)
    title_primary = File.file?(m6x11_ttf) ? m6x11_ttf : (File.file?(vonwaon_ttf) ? vonwaon_ttf : body_primary)
    title_fb_configs = [] of Citrine::Tools::FallbackFontConfig
    if File.file?(vonwaon_ttf) && vonwaon_ttf != title_primary
      title_fb_configs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true)
    end
    if File.file?(seven_fifteen_ttf) && seven_fifteen_ttf != title_primary
      title_fb_configs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 16, pixel_snap: false)
    end
    title_inputs = [title_primary] + title_fb_configs.map(&.path)
    title_cbf_abs = ctx.cached_artifact(
      "fonts/ui_title16_#{corpus_hash}.cbf",
      inputs: title_inputs,
      config_tag: "cbf2_m6x11_vonwaon16_715_v3|#{corpus_hash}"
    ) do |out_cbf|
      bmp_title = Citrine::Tools::FontImporter.import_unicode(
        title_primary,
        out_cbf,
        point_size: 16,
        fallback_font_paths: win_sys_fallbacks,
        fallback_configs: title_fb_configs,
        presets: [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols],
        corpus: corpus_text,
        pixel_snap: true,
        contrast_gamma: 0.85,
        normalize_pixel_metrics: true,
        max_page_dim: 512
      )
      ctx.log("[pack_music] Baked Title Unicode CBF2 font (16px 1x): #{bmp_title.glyphs.size} glyphs across #{bmp_title.page_count} PSMT8 page(s).")
    end
    ctx.emit_disc_file(title_cbf_abs, "albums/ui_title.cbf", loose: false)

    # 5. Serialize compact binary `albums/library.bin` (`CLIB` v1) so runtime boots in <20 ms & <32 SPRAM registers!
    lib_bytes = build_library_binary(albums, total_tracks, thumb_sheet_count)
    lib_hash = Digest::SHA1.hexdigest(lib_bytes)[0, 16]
    lib_bin_abs = ctx.cache_path("catalog/library_#{lib_hash}.bin")
    File.write(lib_bin_abs, lib_bytes) unless File.exists?(lib_bin_abs) && File.size(lib_bin_abs) == lib_bytes.size
    ctx.emit_disc_file(lib_bin_abs, "albums/library.bin", loose: false)

    ctx.log("[pack_music] Ready: #{albums.size} album(s), #{total_tracks} track(s), ~#{actual_disc_bytes // (1024 * 1024)} MiB total.")

    # 6. Emit compile-time constants to STDOUT (spliced directly into `main.cr` AST!)
    STDOUT.puts "ALBUM_COUNT = #{albums.size}"
    STDOUT.puts "TOTAL_TRACK_COUNT = #{total_tracks}"
    STDOUT.puts "THUMB_SHEET_COUNT = #{thumb_sheet_count}"
    STDOUT.puts %(LIBRARY_BIN_PATH = "albums/library.bin")
    STDOUT.puts %(UI_MICRO_FONT_PATH = "albums/ui_micro.cbf")
    STDOUT.puts %(UI_FONT_PATH = "albums/ui_font.cbf")
    STDOUT.puts %(UI_TITLE_FONT_PATH = "albums/ui_title.cbf")
  end

  private def self.write_lp_string(io : IO, s : String) : Nil
    slice = s.to_slice
    len = ::Math.min(slice.size, 65_535)
    io.write_bytes(len.to_u16, IO::ByteFormat::LittleEndian)
    io.write(slice[0, len]) if len > 0
  end

  private def self.build_library_binary(
    albums : Array(ResolvedAlbum),
    total_tracks : Int32,
    thumb_sheet_count : Int32,
  ) : Bytes
    io = IO::Memory.new(256 + total_tracks * 96)
    io.write("CLIB".to_slice)
    io.write_bytes(1_u16, IO::ByteFormat::LittleEndian) # version = 1
    io.write_bytes(albums.size.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(total_tracks.to_u32, IO::ByteFormat::LittleEndian)
    io.write_bytes(thumb_sheet_count.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes((albums.size > 1 ? 1_u16 : 0_u16), IO::ByteFormat::LittleEndian)

    albums.each do |alb|
      io.write_bytes(alb.tracks.size.to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(alb.thumb_page, IO::ByteFormat::LittleEndian)
      io.write_bytes(alb.thumb_cell, IO::ByteFormat::LittleEndian)
      pal = alb.palette
      io.write_byte(pal.top_r); io.write_byte(pal.top_g); io.write_byte(pal.top_b)
      io.write_byte(pal.bot_r); io.write_byte(pal.bot_g); io.write_byte(pal.bot_b)
      io.write_byte(pal.acc_r); io.write_byte(pal.acc_g); io.write_byte(pal.acc_b)
      io.write_byte(0_u8) # align pad
      io.write_bytes(alb.total_duration_sec, IO::ByteFormat::LittleEndian)
      write_lp_string(io, alb.title)
      write_lp_string(io, alb.artist)
      write_lp_string(io, alb.cover_vfs_path)

      alb.tracks.each do |trk|
        io.write_bytes(trk.track_number.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
        io.write_byte(trk.channels.to_u8)
        io.write_byte(trk.channels == 2 ? 2_u8 : 0_u8)
        io.write_bytes(trk.sample_rate.to_u32, IO::ByteFormat::LittleEndian)
        dur_sec = ::Math.max(1, trk.duration_seconds.round.to_i).to_u32
        io.write_bytes(dur_sec, IO::ByteFormat::LittleEndian)
        write_lp_string(io, trk.title)
        write_lp_string(io, trk.artist)
        write_lp_string(io, trk.cas_path_or_vfs)
      end
    end

    io.to_slice
  end
end

class MusicPackTool::ResolvedTrack
  def cas_path_or_vfs : String
    @cas_vfs_path
  end
end

MusicPackTool.run_cli(ARGV)
