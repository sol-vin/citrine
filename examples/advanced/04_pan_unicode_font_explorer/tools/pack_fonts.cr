# citrine:release
require "citrine/tools"
require "json"
require "digest/sha1"
require "random/secure"

# ==============================================================================
# 24_font_explorer Multi-Format Vector, Bitmap & Pan-Unicode Disc Packer
# ==============================================================================
# Invoked automatically at compile time via `src/font_macros.cr` (`add_font`,
# `add_font_dir`, `add_font_collection`, `build_font_disc!`).
#
# Supported font formats:
#   - `.ttf`, `.ttc` (TrueType `glyf` outlines & collections, native pixel-grid auto-detect)
#   - `.otf`, `.otc` (OpenType `glyf` AND PostScript `CFF ` Type 2 cubic-Bézier outlines)
#   - `.woff`        (WOFF 1.0 zlib-compressed SFNT wrapping `glyf` or `CFF `)
#   - `.fnt`         (AngelCode BMFont Text, XML, and Binary v3 `"BMF\x03"` + `.png`/`.bmp` pages)
#   - `.bdf`, `.hex` (Adobe/X11 BDF & GNU Unifont HEX bitmap fonts)
#   - `.json`        (BitFontMaker2 decimal-codepoint & row-bitmask JSON bitmap fonts)
#   - `.png`, `.bmp` (Grid tile-sheet bitmap fonts: GB Studio `16x14` + `#FF00FF` var-width, Monogram `16x8`, CP437 `16x16`)
#
# Environment overrides for packing entire external font libraries (e.g. `F:/Game Dev`):
#   CITRINE_FONT_CATALOG="F:/Game Dev/asset_catalog.json"
#   CITRINE_FONT_DIRS="F:/Game Dev/fonts;F:/Game Dev/unknown_license/fonts"
#   CITRINE_FONT_FILES="path1.ttf;path2.otf"
#   CITRINE_FONT_DEDUP_SIBLINGS=1   (1 = dedup identical TTF/OTF/WOFF web exports w/ format round-robin)
#   CITRINE_FONT_LICENSE=all        ("all" or "permissive")
#   CITRINE_FONT_LIMIT=0            (Optional max font cap; 0 = unlimited)
#   CITRINE_FONT_MAX_MB=4320        (DVD-5 budget cap in MiB)
#   CITRINE_FONT_SOAK_TOUR=0        (1 = boot directly into automated Hands-Free Soak Tour)
# ==============================================================================

module FontPackTool
  SFNT_ROTATION         = [".ttf", ".otf", ".woff"]
  PAK_SHARD_TARGET_SIZE = 67_108_864_u64 # 64 MiB per sharded CPA1 .PAK zone

  FORMAT_DIR_TAGS = {
    "ttf", "otf", "woff", "woff2", "fnt", "bdf", "bitmap", "fonts", "font",
    "truetype (.ttf)", "opentype (.otf)", "web open font format (.woff)",
    "bmfont (.fnt)", "webfont", "webfonts", "desktop", "assets",
  }

  # Curated multilingual specimen corpus baked into every font that natively covers those scripts
  SPECIMEN_LATIN_CORPUS = "THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG. Pack my box with five dozen liquor jugs! 0123456789 !@#$%^&*()_+-=[]{}|;':\",./<>?\n" \
                          "Voix ambiguë d'un cœur qui au zéphyr préfère les jattes de kiwis • El veloz murciélago hindú comía feliz cardillo y kiwi • Zwölf Boxkämpfer jagen Viktor quer über den großen Sylter Deich • Tiếng Việt ngữ điệu tuyệt vời!\n" \
                          "€ £ ¥ ¢ © ® ™ ° ± × ÷ — – … • ★ ☆ ♪ ♫ ← ↑ → ↓ ▲ ▼ ■ □ ● ○ ┌─┬─┐ │ │ └─┴─┘ █▓▒░"

  SPECIMEN_CYRILLIC_CORPUS = "Съешь ещё этих мягких французских булок, да выпей чаю! Эй, жлоб! Где туз? Прячь юных съёмщиц в шкаф. АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ абвгдеёжзийклмнопрстуфхцчшщъыьэюя"

  SPECIMEN_GREEK_CORPUS = "Ξεσκεπάζω την ψυχοφθόρα βδελυγμία • Τάχιστη αλώπηξ βαφής ψημένη γη, δρασκελίζει υπέρ νωθρού κυνός • ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ αβγδεζηθικλμνξοπρστυφχψω"

  SPECIMEN_CJK_CORPUS = "色は匂へど散りぬるを我が世誰ぞ常ならむ有為の奥山今日越えて浅き夢見じ酔ひもせず\n" \
                        "ネオ東京・幻想郷・冒険・魔法・装備・宝箱・風車・月光・星空・銀河・剣士・竜王・記録・設定・再生・音量・文字・書体・日本語・漢字・美しきフォントの世界！\n" \
                        "天地玄黄宇宙洪荒・日月盈昃辰宿列張・永字八法・遊戲字體預覽・PlayStation 2"

  SPECIMEN_HANGUL_CORPUS = "다람쥐 헌 쳇바퀴에 타고파 • 키스의 고유조건은 입술끼리 만나야 하고 특별한 기술은 필요치 않다 • 플레이스테이션 폰트 탐색기 • 한글 픽셀 타이포그래피 • 모험 시작 설정 저장 기록 음악 세계"

  struct QueuedEntry
    include JSON::Serializable

    property kind : String # "font" | "dir" | "collection"
    property path : String = ""
    property title : String = ""
    property category : String = ""
    property license : String = ""
    property point_size : Int32 = 0
    property max_disc_mb : Int32 = 4320
    property limit : Int32 = 0
    property is_default_placeholder : Bool = false

    def initialize(
      @kind : String,
      @path : String = "",
      @title : String = "",
      @category : String = "",
      @license : String = "",
      @point_size : Int32 = 0,
      @max_disc_mb : Int32 = 4320,
      @limit : Int32 = 0,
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

  struct CachedFontMeta
    include JSON::Serializable

    property title : String
    property subfamily : String
    property format_tag : String
    property baked_size : Int32
    property line_height : Int32
    property base_px : Int32
    property native_px : Int32
    property page_count : Int32
    property atlas_w : Int32
    property atlas_h : Int32
    property flags : Int32
    property baked_glyphs : Int32
    property source_chars : Int32
    property cbf_bytes : Int32
    property vram_blocks : Int32
    property acc_r : UInt8
    property acc_g : UInt8
    property acc_b : UInt8

    def initialize(
      @title : String,
      @subfamily : String,
      @format_tag : String,
      @baked_size : Int32,
      @line_height : Int32,
      @base_px : Int32,
      @native_px : Int32,
      @page_count : Int32,
      @atlas_w : Int32,
      @atlas_h : Int32,
      @flags : Int32,
      @baked_glyphs : Int32,
      @source_chars : Int32,
      @cbf_bytes : Int32,
      @vram_blocks : Int32,
      @acc_r : UInt8,
      @acc_g : UInt8,
      @acc_b : UInt8,
    )
    end
  end

  struct WorkerTask
    include JSON::Serializable

    property index : Int32
    property source_path : String
    property req_title : String
    property req_point_size : Int32
    property face_index : Int32
    property cbf_abs : String
    property meta_json : String

    def initialize(
      @index : Int32,
      @source_path : String,
      @req_title : String,
      @req_point_size : Int32,
      @face_index : Int32,
      @cbf_abs : String,
      @meta_json : String,
    )
    end
  end

  struct WorkerResult
    include JSON::Serializable

    property index : Int32
    property ok : Bool
    property skipped_reason : String = ""

    def initialize(@index : Int32, @ok : Bool, @skipped_reason : String = "")
    end
  end

  class ResolvedFont
    property source_path : String
    property req_title : String
    property category : String
    property license_tag : String
    property req_point_size : Int32
    property face_index : Int32
    property cbf_vfs_path : String = ""
    property cbf_cache_path : String = ""
    property meta_json_path : String = ""
    property meta : CachedFontMeta? = nil

    def initialize(
      @source_path : String,
      @req_title : String,
      @category : String,
      @license_tag : String,
      @req_point_size : Int32 = 0,
      @face_index : Int32 = 0,
    )
    end
  end

  def self.ctx : Citrine::Tools::Context
    Citrine::Tools.context
  end

  def self.worker_concurrency : Int32
    env_j = ENV["CITRINE_TOOL_JOBS"]?.try(&.to_i?)
    return env_j.clamp(1, 32) if env_j && env_j > 0
    cpus = System.cpu_count.to_i
    (cpus > 4 ? (cpus * 3 // 4) : 4).clamp(4, 14)
  end

  def self.session_file : String
    safe_sess = ctx.build_session.gsub(/[^A-Za-z0-9_\-]/, "_")
    ctx.cache_path("sessions/font_queue_#{safe_sess}.json")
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

  private def self.nfc_str(s : String) : String
    return s if s.empty?
    s.unicode_normalize(:nfc)
  rescue
    s
  end

  def self.run_cli(argv : Array(String)) : Nil
    cmd = argv[0]? || "finalize"
    case cmd
    when "batch_worker"
      run_batch_worker(argv[1], argv[2])
      exit(0)
    when "add_font"
      raw_path = argv[1]? || ""
      title = argv[2]? || ""
      cat = argv[3]? || ""
      lic = argv[4]? || ""
      pt = (argv[5]? || "0").to_i? || 0
      is_def = raw_path.starts_with?("fonts_src/") || raw_path.starts_with?("../01_optical_music_player/") || raw_path.starts_with?("assets/fonts/")
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "font",
        path: raw_path,
        title: title,
        category: cat,
        license: lic,
        point_size: pt,
        is_default_placeholder: is_def
      )
      save_queue(q)
    when "add_dir"
      raw_dir = argv[1]? || "fonts_src"
      cat = argv[2]? || ""
      q = load_queue
      q.entries << QueuedEntry.new(kind: "dir", path: raw_dir, category: cat)
      save_queue(q)
    when "add_collection"
      root_p = argv[1]? || ""
      max_mb = (argv[2]? || "4320").to_i? || 4320
      lim = (argv[3]? || "0").to_i? || 0
      q = load_queue
      q.entries << QueuedEntry.new(kind: "collection", path: root_p, max_disc_mb: max_mb, limit: lim)
      save_queue(q)
    when "finalize"
      finalize_disc!
    else
      raise "Unknown pack_fonts command: #{cmd}"
    end
  end

  private def self.run_batch_worker(tasks_json_path : String, results_json_path : String) : Nil
    tasks = Array(WorkerTask).from_json(File.read(tasks_json_path))
    results = Array(WorkerResult).new(tasks.size)
    tasks.each do |task|
      begin
        ok, reason = bake_single_font(task)
        results << WorkerResult.new(task.index, ok, reason)
      rescue ex
        results << WorkerResult.new(task.index, false, "#{ex.class}: #{ex.message}")
      end
    end
    Dir.mkdir_p(File.dirname(results_json_path))
    File.write(results_json_path, results.to_json)
  end

  private def self.humanize_name(raw : String) : String
    s = raw.gsub(/[_\-]+/, " ").gsub(/\s+/, " ").strip
    s.empty? ? "Untitled Font" : s
  end

  # Infers explicit pixel-font point sizes encoded in well-known CJK/pixel font filenames
  private def self.infer_named_pixel_size(path : String, family : String) : Int32?
    probe = "#{File.basename(path, File.extname(path))} #{family}".downcase
    if probe.includes?("m3x6") || probe.includes?("m5x7") || probe.includes?("m6x11")
      return 16
    elsif probe.includes?("silver") && File.basename(path).downcase.starts_with?("silver")
      return 19
    elsif md = probe.match(/boutiquebitmap\s*(7|9)x\1/)
      return md[1] == "7" ? 8 : 10
    elsif md = probe.match(/(?:pixelmplus|ark[\s\-]*pixel|vonwaonbitmap|jf[\s\-]*dot[^\d]*|k8x|unifont|fusion[\s\-]*pixel)[\s\-_]*(\d{1,2})(?:px)?/)
      v = md[1].to_i
      return v if v >= 8 && v <= 32
    elsif md = probe.match(/galmuri(\d{1,2})/)
      v = md[1].to_i
      return v + 1 if v == 7 || v == 9 || v == 11
      return v if v >= 8 && v <= 24
    elsif md = probe.match(/[\-_ ](\d{1,2})px\b/)
      v = md[1].to_i
      return v if v >= 6 && v <= 32
    end
    nil
  end

  private def self.accent_for_format(fmt : String, flags : Int32) : Tuple(UInt8, UInt8, UInt8)
    case fmt
    when "OTF-CFF" then {255_u8, 138_u8, 76_u8}  # Warm Amber-Coral
    when "WOFF"    then {168_u8, 126_u8, 255_u8} # Electric Violet
    when "FNT"     then {72_u8, 230_u8, 164_u8}  # Emerald Mint
    when "BDF"     then {255_u8, 210_u8, 76_u8}  # Retro Phosphor Gold
    when "HEX"     then {255_u8, 196_u8, 92_u8}
    when "JSON"    then {88_u8, 218_u8, 255_u8}  # Cyan Sky
    when "PNG"     then {148_u8, 238_u8, 96_u8}  # Game Boy DMG Lime
    when "TTC"     then {255_u8, 116_u8, 180_u8} # Rose CJK Collection
    else
      if (flags & 0x0380) != 0
        {255_u8, 120_u8, 192_u8} # CJK / Hangul Pan-Unicode Pink-Magenta
      elsif (flags & 0x0001) != 0
        {86_u8, 204_u8, 255_u8} # Crisp Pixel TTF Cyan
      else
        {126_u8, 168_u8, 255_u8} # Smooth Vector TTF Periwinkle
      end
    end
  end

  # Bakes a single vector or bitmap font task into `.cbf` + `CachedFontMeta` JSON.
  private def self.bake_single_font(task : WorkerTask) : Tuple(Bool, String)
    src = task.source_path
    return {false, "missing"} unless File.file?(src)
    ext = File.extname(src).downcase
    stem = File.basename(src, ext)

    is_bmp_fmt = Citrine::Importers::FontImporter.bitmap_format?(src)
    title = task.req_title.strip
    subfamily = ""
    fmt_tag = ext.lstrip('.').upcase
    flags = 0
    native_px = 0
    source_chars = 0

    fnt : Citrine::Importers::BitmapFont

    if is_bmp_fmt
      flags |= 0x0001 | 0x0002 # pixel_or_bitmap + true_bitmap
      presets = [:ascii, :latin_ext, :cyrillic, :greek, :punctuation, :symbols, :currency]
      corpus = "#{SPECIMEN_LATIN_CORPUS}\n#{SPECIMEN_CYRILLIC_CORPUS}\n#{SPECIMEN_GREEK_CORPUS}"
      fnt = Citrine::Importers::FontImporter.import_font_file(
        src,
        point_size: task.req_point_size,
        name: stem,
        unicode: true,
        presets: presets,
        corpus: corpus,
        max_page_dim: 512,
        max_pages: 3
      )
      return {false, "empty_bitmap_glyphs"} if fnt.glyphs.size < 8
      # Ensure actual ink exists on page 0
      has_ink = fnt.pages.any? { |pg| pg.any? { |b| b > 16_u8 } }
      return {false, "blank_bitmap_atlas"} unless has_ink

      native_px = fnt.size
      source_chars = fnt.glyphs.size
      # Detect script coverage across baked bitmap codepoints
      fnt.glyphs.each_key do |cp|
        flags |= 0x0010 if (cp >= 0x00A1 && cp <= 0x024F) || (cp >= 0x1E00 && cp <= 0x1EFF)
        flags |= 0x0020 if cp >= 0x0400 && cp <= 0x052F
        flags |= 0x0040 if cp >= 0x0370 && cp <= 0x03FF
        flags |= 0x0080 if cp >= 0x3041 && cp <= 0x30FF
        flags |= 0x0100 if cp >= 0x4E00 && cp <= 0x9FFF
        flags |= 0x0200 if cp >= 0xAC00 && cp <= 0xD7AF
        flags |= 0x0400 if cp >= 0x2190 && cp <= 0x27BF
      end

      if title.empty?
        title = humanize_name(fnt.name.empty? ? stem : fnt.name)
      end
      subfamily = case ext
                  when ".fnt"  then "BMFont Sheet"
                  when ".bdf"  then "X11 BDF Bitmap"
                  when ".hex"  then "Unifont HEX"
                  when ".json" then "BitFontMaker JSON"
                  when ".png", ".bmp"
                    src.downcase.includes?("var") ? "Tile Grid (Var-Width)" : "Tile Grid Sheet"
                  else
                    "Bitmap"
                  end
    else
      raw = File.read(src).to_slice
      return {false, "cff2_unsupported"} if Citrine::Importers::FontImporter.cff2_only?(raw, task.face_index)
      meta = Citrine::Importers::FontFormatsExt.probe_sfnt_metadata(raw, task.face_index)
      return {false, "invalid_sfnt"} unless meta
      return {false, "zero_cmap_chars"} if meta[:char_count] <= 0

      sflags = meta[:script_flags]
      flags |= 0x0004 if meta[:is_cff]
      flags |= 0x0008 if meta[:is_woff]
      flags |= 0x0010 if (sflags & 0x01) != 0
      flags |= 0x0020 if (sflags & 0x02) != 0
      flags |= 0x0040 if (sflags & 0x04) != 0
      flags |= 0x0080 if (sflags & 0x08) != 0
      flags |= 0x0100 if (sflags & 0x10) != 0
      flags |= 0x0200 if (sflags & 0x20) != 0
      flags |= 0x0400 if (sflags & 0x40) != 0

      fmt_tag = if meta[:is_woff]
                  "WOFF"
                elsif ext == ".ttc" || ext == ".otc"
                  ext.lstrip('.').upcase
                elsif ext == ".otf"
                  meta[:is_cff] ? "OTF-CFF" : "OTF"
                else
                  "TTF"
                end

      det_npt = Citrine::Importers::FontImporter.detect_native_pixel_size(raw, task.face_index)
      named_npt = infer_named_pixel_size(src, meta[:family])
      eff_npt = det_npt || named_npt

      # Heuristic check for pixel fonts whose names contain "pixel" / "bitmap" / "8bit" / "dot"
      name_low = "#{stem} #{meta[:family]}".downcase
      is_named_pixel = eff_npt != nil || name_low.includes?("pixel") || name_low.includes?("bitmap") || name_low.includes?("8bit") || name_low.includes?("arcade")

      eff_pt = if task.req_point_size > 0
                 task.req_point_size.clamp(6, 48)
               elsif n = eff_npt
                 n.clamp(6, 32)
               elsif is_named_pixel
                 16
               else
                 20
               end

      use_snap = (eff_npt != nil)
      if is_named_pixel
        flags |= 0x0001
        native_px = eff_npt || eff_pt
      end

      presets = [:ascii, :latin_ext, :punctuation, :symbols, :currency]
      corpus_io = IO::Memory.new
      corpus_io << SPECIMEN_LATIN_CORPUS << '\n'
      if (sflags & 0x02) != 0
        presets << :cyrillic
        corpus_io << SPECIMEN_CYRILLIC_CORPUS << '\n'
      end
      if (sflags & 0x04) != 0
        presets << :greek
        corpus_io << SPECIMEN_GREEK_CORPUS << '\n'
      end
      if (sflags & 0x08) != 0 || (sflags & 0x10) != 0
        presets << :hiragana << :katakana << :cjk_symbols
        corpus_io << SPECIMEN_CJK_CORPUS << '\n'
      end
      if (sflags & 0x20) != 0
        presets << :hangul_jamo
        corpus_io << SPECIMEN_HANGUL_CORPUS << '\n'
      end

      fnt = Citrine::Importers::FontImporter.import_unicode_ttf(
        raw,
        point_size: eff_pt,
        name: stem,
        presets: presets,
        corpus: corpus_io.to_s,
        pixel_snap: use_snap,
        contrast_gamma: use_snap ? 0.85 : 0.76,
        max_page_dim: 512,
        max_pages: 3,
        face_index: task.face_index,
        normalize_pixel_metrics: use_snap
      )

      has_ink = fnt.pages.any? { |pg| pg.any? { |b| b > 16_u8 } }
      return {false, "blank_sfnt_atlas"} if !has_ink || fnt.glyphs.size < 10

      source_chars = ::Math.max(fnt.glyphs.size, meta[:char_count])
      subfamily = meta[:subfamily].strip
      subfamily = "Regular" if subfamily.empty?

      if title.empty?
        fam = meta[:family].strip
        if fam.empty?
          title = humanize_name(stem)
        elsif subfamily.downcase != "regular" && !fam.downcase.includes?(subfamily.downcase)
          title = "#{fam} #{subfamily}"
        else
          title = fam
        end
      end
    end

    cbf_slice = fnt.to_cbf
    Dir.mkdir_p(File.dirname(task.cbf_abs))
    tmp_cbf = "#{task.cbf_abs}.tmp_#{Process.pid}"
    File.write(tmp_cbf, cbf_slice)
    File.rename(tmp_cbf, task.cbf_abs)

    # Compute exact GS VRAM blocks for 1..page_count PSMT8 pages (+ 4 blocks CSM1 CLUT per page)
    blocks_per_page = ((fnt.atlas_width * fnt.atlas_height + 255) // 256) + 4
    vram_blks = fnt.page_count * blocks_per_page
    ar, ag, ab = accent_for_format(fmt_tag, flags)

    cmeta = CachedFontMeta.new(
      title: nfc_str(title),
      subfamily: nfc_str(subfamily),
      format_tag: fmt_tag,
      baked_size: fnt.size,
      line_height: fnt.line_height,
      base_px: fnt.base,
      native_px: native_px,
      page_count: fnt.page_count,
      atlas_w: fnt.atlas_width,
      atlas_h: fnt.atlas_height,
      flags: flags,
      baked_glyphs: fnt.glyphs.size,
      source_chars: source_chars,
      cbf_bytes: cbf_slice.size,
      vram_blocks: vram_blks,
      acc_r: ar,
      acc_g: ag,
      acc_b: ab
    )
    Dir.mkdir_p(File.dirname(task.meta_json))
    tmp_meta = "#{task.meta_json}.tmp_#{Process.pid}"
    File.write(tmp_meta, cmeta.to_json)
    File.rename(tmp_meta, task.meta_json)

    {true, ""}
  end

  private def self.discover_from_catalog(
    catalog_json_path : String,
    dedup_siblings : Bool,
    permissive_only : Bool,
    limit : Int32,
  ) : Array(ResolvedFont)
    raise "Catalog file not found: #{catalog_json_path}" unless File.file?(catalog_json_path)
    cat_root = File.dirname(File.expand_path(catalog_json_path))
    parsed = JSON.parse(File.read(catalog_json_path))
    assets = parsed["assets"].as_a

    # Group SFNT sibling exports `(pack_name, normalized_stem) -> Array({ext, full_path, pack, lic})`
    sfnt_groups = Hash(String, Array(Tuple(String, String, String, String))).new
    group_order = [] of String
    direct_fonts = [] of ResolvedFont
    seen_full = Set(String).new

    assets.each do |entry|
      rel = entry["relative_path"]?.try(&.as_s?) || ""
      next if rel.empty? || rel.includes?("__MACOSX") || File.basename(rel).starts_with?("._")
      ext = (entry["ext"]?.try(&.as_s?) || File.extname(rel)).downcase
      next unless Citrine::Importers::FontImporter::SUPPORTED_EXTENSIONS.includes?(ext)

      low_rel = rel.downcase
      if ext == ".png" || ext == ".bmp" || ext == ".json"
        is_font_related = low_rel.starts_with?("fonts/") || low_rel.starts_with?("unknown_license/fonts/") ||
                          low_rel.includes?("gb-studio") || low_rel.includes?("gb_studio") ||
                          low_rel.includes?("monogram/bitmap") || low_rel.includes?("font")
        next unless is_font_related
      end

      lic = entry["license"]?.try(&.as_s?) || "Custom"
      if permissive_only
        l_low = lic.downcase
        next unless l_low.includes?("cc0") || l_low.includes?("ofl") || l_low.includes?("mit") || l_low.includes?("public") || l_low.includes?("apache")
      end

      full = File.join(cat_root, rel).gsub('\\', '/')
      next if seen_full.includes?(full.downcase)
      next unless Citrine::Importers::FontImporter.supported_font_file?(full)

      # Skip duplicate macOS `"* Mac.otf"` / `"* Mac.ttf"` when standard sibling exists in same folder
      stem_raw = File.basename(full, File.extname(full))
      if stem_raw.ends_with?(" Mac")
        clean_sib = File.join(File.dirname(full), "#{stem_raw[0, stem_raw.size - 4]}#{File.extname(full)}")
        next if File.file?(clean_sib)
      end

      seen_full << full.downcase
      pack_raw = entry["pack_name"]?.try(&.as_s?) || File.basename(File.dirname(full))
      pack_clean = humanize_name(pack_raw)

      if dedup_siblings && (ext == ".ttf" || ext == ".otf" || ext == ".woff")
        norm_stem = stem_raw.downcase.gsub(/[\s_\-]+/, "")
        gkey = "#{pack_raw.downcase}|#{norm_stem}"
        unless sfnt_groups.has_key?(gkey)
          sfnt_groups[gkey] = [] of Tuple(String, String, String, String)
          group_order << gkey
        end
        sfnt_groups[gkey] << {ext, full, pack_clean, lic}
      else
        direct_fonts << ResolvedFont.new(full, "", pack_clean, lic, 0, 0)
      end
    end

    resolved = [] of ResolvedFont
    rot_idx = 0
    group_order.each do |gkey|
      variants = sfnt_groups[gkey]
      if variants.size == 1
        _ext, full, pack_c, lic = variants[0]
        resolved << ResolvedFont.new(full, "", pack_c, lic, 0, 0)
      else
        want_ext = SFNT_ROTATION[rot_idx % SFNT_ROTATION.size]
        rot_idx += 1
        chosen = variants.find { |v| v[0] == want_ext } ||
                 variants.find { |v| v[0] == ".otf" } ||
                 variants.find { |v| v[0] == ".ttf" } ||
                 variants[0]
        resolved << ResolvedFont.new(chosen[1], "", chosen[2], chosen[3], 0, 0)
      end
    end

    resolved.concat(direct_fonts)
    resolved.sort_by! { |rf| {rf.category.downcase, File.basename(rf.source_path).downcase} }
    if limit > 0 && resolved.size > limit
      resolved = resolved[0, limit]
    end
    resolved
  end

  private def self.discover_from_dir(dir_path : String, default_category : String, dedup_siblings : Bool) : Array(ResolvedFont)
    return [] of ResolvedFont unless Dir.exists?(dir_path)
    abs_root = File.expand_path(dir_path).gsub('\\', '/').rstrip('/')
    files = Dir.glob("#{abs_root}/**/*").sort!

    sfnt_groups = Hash(String, Array(Tuple(String, String, String))).new
    group_order = [] of String
    direct_fonts = [] of ResolvedFont

    files.each do |f|
      next unless Citrine::Importers::FontImporter.supported_font_file?(f)
      next if f.includes?("__MACOSX") || File.basename(f).starts_with?("._")
      ext = File.extname(f).downcase
      stem_raw = File.basename(f, ext)
      if stem_raw.ends_with?(" Mac")
        clean_sib = File.join(File.dirname(f), "#{stem_raw[0, stem_raw.size - 4]}#{ext}")
        next if File.file?(clean_sib)
      end

      rel = f.gsub('\\', '/')[(abs_root.size + 1)..-1]? || File.basename(f)
      parts = rel.split('/')
      cat = if !default_category.empty?
              default_category
            elsif parts.size >= 2
              first_seg = parts[0]
              FORMAT_DIR_TAGS.includes?(first_seg.downcase) ? humanize_name(File.basename(abs_root)) : humanize_name(first_seg)
            else
              humanize_name(File.basename(abs_root))
            end

      if dedup_siblings && (ext == ".ttf" || ext == ".otf" || ext == ".woff")
        gkey = "#{cat.downcase}|#{stem_raw.downcase.gsub(/[\s_\-]+/, "")}"
        unless sfnt_groups.has_key?(gkey)
          sfnt_groups[gkey] = [] of Tuple(String, String, String)
          group_order << gkey
        end
        sfnt_groups[gkey] << {ext, f, cat}
      else
        direct_fonts << ResolvedFont.new(f, "", cat, "Library", 0, 0)
      end
    end

    out_list = [] of ResolvedFont
    rot = 0
    group_order.each do |gk|
      vars = sfnt_groups[gk]
      want = SFNT_ROTATION[rot % SFNT_ROTATION.size]
      rot += 1
      chosen = vars.find { |v| v[0] == want } || vars[0]
      out_list << ResolvedFont.new(chosen[1], "", chosen[2], "Library", 0, 0)
    end
    out_list.concat(direct_fonts)
    out_list.sort_by! { |rf| {rf.category.downcase, File.basename(rf.source_path).downcase} }
    out_list
  end

  def self.finalize_disc! : Nil
    q = load_queue
    env_catalog = ENV["CITRINE_FONT_CATALOG"]?.try(&.strip) || ""
    env_dirs = ENV["CITRINE_FONT_DIRS"]?.try(&.strip) || ""
    env_files = ENV["CITRINE_FONT_FILES"]?.try(&.strip) || ""
    dedup_siblings = (ENV["CITRINE_FONT_DEDUP_SIBLINGS"]? || "1") != "0"
    permissive_only = (ENV["CITRINE_FONT_LICENSE"]? || "all").downcase == "permissive"
    env_limit = (ENV["CITRINE_FONT_LIMIT"]? || "0").to_i? || 0
    max_disc_mb = (ENV["CITRINE_FONT_MAX_MB"]? || "4320").to_i? || 4320
    soak_tour_default = (ENV["CITRINE_FONT_SOAK_TOUR"]? || "0") == "1"

    has_external_override = !env_catalog.empty? || !env_dirs.empty? || !env_files.empty?
    candidates = [] of ResolvedFont

    if !env_catalog.empty?
      ctx.log("[pack_fonts] Scanning Game Dev font catalog '#{env_catalog}' (dedup_siblings=#{dedup_siblings})...")
      candidates.concat(discover_from_catalog(env_catalog, dedup_siblings, permissive_only, env_limit))
    end

    if !env_dirs.empty?
      env_dirs.split(';').each do |d|
        ds = d.strip
        next if ds.empty?
        candidates.concat(discover_from_dir(ds, "", dedup_siblings))
      end
    end

    if !env_files.empty?
      env_files.split(';').each do |fp|
        fs = fp.strip
        next if fs.empty? || !File.file?(fs)
        candidates << ResolvedFont.new(fs, "", "Custom Selection", "Custom", 0, 0)
      end
    end

    q.entries.each do |qe|
      next if has_external_override && qe.is_default_placeholder
      case qe.kind
      when "font"
        abs_p = File.expand_path(qe.path, ctx.project_dir)
        if File.file?(abs_p)
          cat = qe.category.empty? ? "Showcase Fonts" : qe.category
          lic = qe.license.empty? ? "Permissive" : qe.license
          candidates << ResolvedFont.new(abs_p, qe.title, cat, lic, qe.point_size, 0)
        end
      when "dir"
        abs_d = File.expand_path(qe.path, ctx.project_dir)
        candidates.concat(discover_from_dir(abs_d, qe.category, dedup_siblings))
      when "collection"
        abs_c = File.expand_path(qe.path, ctx.project_dir)
        if File.file?(abs_c) && abs_c.downcase.ends_with?(".json")
          candidates.concat(discover_from_catalog(abs_c, dedup_siblings, permissive_only, qe.limit))
        else
          candidates.concat(discover_from_dir(abs_c, "", dedup_siblings))
        end
        max_disc_mb = qe.max_disc_mb if qe.max_disc_mb > 0
      end
    end

    if env_limit > 0 && candidates.size > env_limit
      candidates = candidates[0, env_limit]
    end

    raise "pack_fonts: No font candidates discovered!" if candidates.empty?

    # Assign deterministic cache paths (`cbf_cache_path` + `meta_json_path`) keyed by file path, mtime, size, andbake params
    uncached_tasks = [] of WorkerTask
    candidates.each_with_index do |rf, idx|
      finfo = File.info(rf.source_path)
      norm_p = File.expand_path(rf.source_path).gsub('\\', '/')
      sig = "cfnt_v1|#{norm_p}|#{finfo.size}|#{finfo.modification_time.to_unix_ms}|#{rf.req_point_size}|#{rf.face_index}|#{rf.req_title}"
      digest = Digest::SHA1.hexdigest(sig)[0, 16]
      rf.cbf_cache_path = ctx.cache_path("fonts_baked/f_#{digest}.cbf")
      rf.meta_json_path = ctx.cache_path("fonts_baked/f_#{digest}.json")

      if File.exists?(rf.cbf_cache_path) && File.size(rf.cbf_cache_path) >= 16 && File.exists?(rf.meta_json_path)
        rf.meta = CachedFontMeta.from_json(File.read(rf.meta_json_path)) rescue nil
      end
      if rf.meta.nil?
        uncached_tasks << WorkerTask.new(
          index: idx,
          source_path: rf.source_path,
          req_title: rf.req_title,
          req_point_size: rf.req_point_size,
          face_index: rf.face_index,
          cbf_abs: rf.cbf_cache_path,
          meta_json: rf.meta_json_path
        )
      end
    end

    if !uncached_tasks.empty?
      t0 = Time.instant
      self_exe = Process.executable_path
      jobs = ::Math.min(worker_concurrency, uncached_tasks.size)
      skipped_count = 0

      if jobs <= 1 || uncached_tasks.size <= 3 || self_exe.nil? || !File.exists?(self_exe.not_nil!)
        ctx.log("[pack_fonts] Baking #{uncached_tasks.size} font(s) into PSMT8 CBF atlases...")
        uncached_tasks.each do |task|
          begin
            ok, reason = bake_single_font(task)
            if ok && File.exists?(task.meta_json)
              candidates[task.index].meta = CachedFontMeta.from_json(File.read(task.meta_json)) rescue nil
            else
              skipped_count += 1
              ctx.log("[pack_fonts]   Skipped '#{File.basename(task.source_path)}': #{reason}") if skipped_count <= 10
            end
          rescue ex
            skipped_count += 1
            ctx.log("[pack_fonts]   Error on '#{File.basename(task.source_path)}': #{ex.message}") if skipped_count <= 10
          end
        end
      else
        ctx.log("[pack_fonts] Baking #{uncached_tasks.size} font(s) across #{jobs} parallel workers...")
        worker_tmp_dir = ctx.cache_path("worker_batches/fnt_#{Process.pid}_#{Random::Secure.hex(4)}")
        Dir.mkdir_p(worker_tmp_dir)

        buckets = Array(Array(WorkerTask)).new(jobs) { [] of WorkerTask }
        uncached_tasks.each_with_index { |t, i| buckets[i % jobs] << t }

        procs = [] of Tuple(Int32, Process, String)
        buckets.each_with_index do |b_tasks, b_idx|
          next if b_tasks.empty?
          in_json = File.join(worker_tmp_dir, "in_#{b_idx}.json")
          out_json = File.join(worker_tmp_dir, "out_#{b_idx}.json")
          File.write(in_json, b_tasks.to_json)
          proc = Process.new(
            self_exe.not_nil!,
            ["batch_worker", in_json, out_json],
            input: Process::Redirect::Close,
            output: Process::Redirect::Close,
            error: Process::Redirect::Close
          )
          procs << {b_idx, proc, out_json}
        end

        sample_reasons = [] of String
        procs.each do |(_b_idx, proc, out_json)|
          proc.wait
          if File.exists?(out_json)
            w_results = Array(WorkerResult).from_json(File.read(out_json)) rescue ([] of WorkerResult)
            w_results.each do |wr|
              if wr.ok
                f_ref = candidates[wr.index]
                if File.exists?(f_ref.meta_json_path)
                  f_ref.meta = CachedFontMeta.from_json(File.read(f_ref.meta_json_path)) rescue nil
                end
              else
                skipped_count += 1
                if sample_reasons.size < 8 && !wr.skipped_reason.empty?
                  sample_reasons << "#{File.basename(candidates[wr.index].source_path)} (#{wr.skipped_reason})"
                end
              end
            end
          end
        end

        FileUtils.rm_rf(worker_tmp_dir) rescue nil
        dt_s = (Time.instant - t0).total_seconds
        ctx.log(sprintf("[pack_fonts] Parallel baking finished in %.1fs (%d succeeded, %d skipped).",
          dt_s, uncached_tasks.size - skipped_count, skipped_count))
        unless sample_reasons.empty?
          ctx.log("[pack_fonts]   Sample skipped files: #{sample_reasons.join(", ")}")
        end
      end
    end

    # Assemble valid baked fonts within DVD budget & emit into sharded `.PAK` zones
    budget_bytes = (max_disc_mb.to_u64 * 1024_u64 * 1024_u64)
    used_bytes = 4_u64 * 1024_u64 * 1024_u64
    packed_fonts = [] of ResolvedFont
    fmt_counts = Hash(String, Int32).new(0)
    use_sharded_paks = true
    shard_idx = 0
    shard_bytes = 0_u64

    ctx.batch_emit do
      candidates.each do |rf|
        fm = rf.meta
        next unless fm && File.exists?(rf.cbf_cache_path)
        payload_b = fm.cbf_bytes.to_u64
        break if used_bytes + payload_b > budget_bytes

        if use_sharded_paks && shard_bytes + payload_b > PAK_SHARD_TARGET_SIZE && shard_bytes > 0
          shard_idx += 1
          shard_bytes = 0_u64
        end
        zone_name = use_sharded_paks ? sprintf("fnt_z%02d", shard_idx) : nil

        seq = packed_fonts.size + 1
        rf.cbf_vfs_path = sprintf("fnt/f_%04d.cbf", seq)
        ctx.emit_disc_file(rf.cbf_cache_path, rf.cbf_vfs_path, loose: false, zone: zone_name)

        used_bytes &+= payload_b
        shard_bytes &+= payload_b
        fmt_counts[fm.format_tag] += 1
        packed_fonts << rf

        if packed_fonts.size <= 12 || (packed_fonts.size % 150 == 0)
          ctx.log("[pack_fonts]   [#{packed_fonts.size}] #{fm.format_tag.ljust(7)} #{fm.title} (#{rf.category}) — #{fm.baked_size}px, #{fm.baked_glyphs} glyphs, #{fm.atlas_w}x#{fm.atlas_h}x#{fm.page_count}")
        end
      end
    end

    raise "pack_fonts: Zero valid fonts could be packed!" if packed_fonts.empty?

    if used_bytes > 550_u64 * 1024_u64 * 1024_u64 || packed_fonts.size > 250
      ctx.set_media(:dvd)
    end

    # Bake 3-tier `1:1` pan-Unicode UI chrome font stack covering all font titles, packs, and multilingual UI labels!
    ui_corpus = nfc_str(String.build do |cio|
      cio << "CITRINE PS2 FONT EXPLORER TYPEFACE SPECIMEN UNICODE MULTILINGUAL CHARMAP LOUPE ATLAS PSMT8 CATALOG\n"
      cio << "TTF OTF-CFF OTF WOFF FNT BDF HEX JSON PNG TTC PIXEL GRID BITMAP VECTOR NEAREST BILINEAR AUTO\n"
      cio << "ASCII LATIN-EXT CYRILLIC GREEK KANA CJK HAN HANGUL SYMBOLS GLYPHS PAGES VRAM FREE KB PACK LICENSE\n"
      cio << "0123456789:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'×÷—–…•±▲▼■□●○★☆♪♫✕\n"
      packed_fonts.each do |pf|
        pm = pf.meta.not_nil!
        cio << pm.title << '\n' << pm.subfamily << '\n' << pf.category << '\n' << pf.license_tag << '\n'
      end
    end)

    local_fonts = File.join(ctx.project_dir, "assets", "fonts")
    shared_fonts = File.expand_path("../01_optical_music_player/assets/fonts", ctx.project_dir)
    resolve_font = ->(fname : String) : String {
      p1 = File.join(local_fonts, fname)
      return p1 if File.file?(p1)
      File.join(shared_fonts, fname)
    }
    m3x6_ttf = resolve_font.call("m3x6.ttf")
    m6x11_ttf = resolve_font.call("m6x11.ttf")
    boutique_ttf = resolve_font.call("BoutiqueBitmap9x9.ttf")
    ark_latin_ttf = resolve_font.call("ark-pixel-10px-monospaced-latin.ttf")
    vonwaon_ttf = resolve_font.call("VonwaonBitmap-16px.ttf")
    galmuri_ttf = resolve_font.call("galmuri11.ttf")
    seven_fifteen_ttf = resolve_font.call("SevenFifteenMonoRounded-Regular.ttf")

    corpus_hash = Digest::SHA1.hexdigest(ui_corpus)[0, 16]
    boot_zone = use_sharded_paks ? "fnt_boot" : nil

    micro_fbs = [] of Citrine::Tools::FallbackFontConfig
    micro_fbs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true) if File.file?(ark_latin_ttf)
    micro_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 10, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    micro_cbf_abs = ctx.cached_artifact(
      "fonts_ui/fe_micro_v1.cbf",
      inputs: [m3x6_ttf] + micro_fbs.map(&.path),
      config_tag: "fe_micro_v1"
    ) do |out_cbf|
      Citrine::Tools::FontImporter.import_unicode(
        m3x6_ttf,
        out_cbf,
        point_size: 16,
        fallback_configs: micro_fbs,
        presets: [:ascii, :punctuation, :symbols],
        corpus: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'•±▲▼■□●○★✕—–…",
        pixel_snap: true,
        normalize_pixel_metrics: true,
        max_page_dim: 256,
        max_pages: 1
      )
    end

    body_fbs = [] of Citrine::Tools::FallbackFontConfig
    body_fbs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true) if File.file?(ark_latin_ttf)
    body_fbs << Citrine::Tools::FallbackFontConfig.new(galmuri_ttf, point_size: 12, pixel_snap: true) if File.file?(galmuri_ttf)
    body_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 14, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    body_fbs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true) if File.file?(vonwaon_ttf)
    body_cbf_abs = ctx.cached_artifact(
      "fonts_ui/fe_body10_#{corpus_hash}.cbf",
      inputs: [boutique_ttf] + body_fbs.map(&.path),
      config_tag: "fe_body10_v1|#{corpus_hash}"
    ) do |out_cbf|
      Citrine::Tools::FontImporter.import_unicode(
        boutique_ttf,
        out_cbf,
        point_size: 10,
        fallback_configs: body_fbs,
        presets: [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols],
        corpus: ui_corpus,
        pixel_snap: true,
        contrast_gamma: 0.85,
        normalize_pixel_metrics: true,
        max_page_dim: 512,
        max_pages: 2
      )
    end

    title_primary = File.file?(m6x11_ttf) ? m6x11_ttf : vonwaon_ttf
    title_fbs = [] of Citrine::Tools::FallbackFontConfig
    title_fbs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true) if File.file?(vonwaon_ttf) && vonwaon_ttf != title_primary
    title_fbs << Citrine::Tools::FallbackFontConfig.new(galmuri_ttf, point_size: 12, pixel_snap: true) if File.file?(galmuri_ttf)
    title_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 16, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    title_cbf_abs = ctx.cached_artifact(
      "fonts_ui/fe_title16_#{corpus_hash}.cbf",
      inputs: [title_primary] + title_fbs.map(&.path),
      config_tag: "fe_title16_v1|#{corpus_hash}"
    ) do |out_cbf|
      Citrine::Tools::FontImporter.import_unicode(
        title_primary,
        out_cbf,
        point_size: 16,
        fallback_configs: title_fbs,
        presets: [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols],
        corpus: ui_corpus,
        pixel_snap: true,
        contrast_gamma: 0.85,
        normalize_pixel_metrics: true,
        max_page_dim: 512,
        max_pages: 1
      )
    end

    cat_bytes, pack_starts, uni_count, tot_glyphs = build_cfnt_catalog_v1(packed_fonts)
    cat_hash = Digest::SHA1.hexdigest(cat_bytes)[0, 16]
    cat_abs = ctx.cache_path("catalog/fonts_v1_#{cat_hash}.bin")
    Dir.mkdir_p(File.dirname(cat_abs))
    File.write(cat_abs, cat_bytes) unless File.exists?(cat_abs) && File.size(cat_abs) == cat_bytes.size

    ctx.batch_emit do
      ctx.emit_disc_file(micro_cbf_abs, "fonts/ui_micro.cbf", loose: false, zone: boot_zone)
      ctx.emit_disc_file(body_cbf_abs, "fonts/ui_font.cbf", loose: false, zone: boot_zone)
      ctx.emit_disc_file(title_cbf_abs, "fonts/ui_title.cbf", loose: false, zone: boot_zone)
      ctx.emit_disc_file(cat_abs, "fonts/catalog.bin", loose: false, zone: boot_zone)
    end

    fmt_summary = fmt_counts.keys.sort!.map { |k| "#{k}:#{fmt_counts[k]}" }.join(", ")
    ctx.log("[pack_fonts] Disc Ready: #{packed_fonts.size} font(s) across #{pack_starts.size} pack(s) [#{fmt_summary}], #{uni_count} Unicode/multilingual, #{tot_glyphs} baked glyphs (~#{used_bytes // (1024 * 1024)} MiB).")

    STDOUT.puts "FONT_COUNT = #{packed_fonts.size}"
    STDOUT.puts "PACK_COUNT = #{pack_starts.size}"
    STDOUT.puts "UNICODE_FONT_COUNT = #{uni_count}"
    STDOUT.puts "SOAK_TOUR_DEFAULT = #{soak_tour_default}"
    STDOUT.puts %(CATALOG_BIN_PATH = "fonts/catalog.bin")
    STDOUT.puts %(UI_MICRO_FONT_PATH = "fonts/ui_micro.cbf")
    STDOUT.puts %(UI_FONT_PATH = "fonts/ui_font.cbf")
    STDOUT.puts %(UI_TITLE_FONT_PATH = "fonts/ui_title.cbf")
  end

  private def self.write_lp_string(io : IO, s : String) : Nil
    sl = s.to_slice
    len = ::Math.min(sl.size, 65_535)
    io.write_bytes(len.to_u16, IO::ByteFormat::LittleEndian)
    io.write(sl[0, len]) if len > 0
  end

  private def self.build_cfnt_catalog_v1(
    fonts : Array(ResolvedFont),
  ) : Tuple(Bytes, Array(UInt16), Int32, Int64)
    pack_starts = [] of UInt16
    prev_cat = ""
    fonts.each_with_index do |pf, idx|
      if idx == 0 || pf.category != prev_cat
        pack_starts << idx.clamp(0, 65_535).to_u16
        prev_cat = pf.category
      end
    end

    rec_blobs = Array(Bytes).new(fonts.size)
    uni_cnt = 0
    tot_glyphs = 0_i64

    fonts.each do |pf|
      fm = pf.meta.not_nil!
      tot_glyphs += fm.baked_glyphs.to_i64
      uni_cnt += 1 if (fm.flags & 0x07F0) != 0

      rio = IO::Memory.new(128)
      rio.write_bytes(fm.baked_size.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.line_height.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.base_px.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.native_px.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.page_count.clamp(1, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.atlas_w.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.atlas_h.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.flags.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)

      rio.write_bytes(fm.baked_glyphs, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.source_chars, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.cbf_bytes, IO::ByteFormat::LittleEndian)
      rio.write_bytes(fm.vram_blocks, IO::ByteFormat::LittleEndian)

      rio.write_byte(fm.acc_r)
      rio.write_byte(fm.acc_g)
      rio.write_byte(fm.acc_b)
      rio.write_byte(0_u8)

      write_lp_string(rio, fm.title)
      write_lp_string(rio, fm.subfamily)
      write_lp_string(rio, nfc_str(pf.category))
      write_lp_string(rio, nfc_str(pf.license_tag))
      write_lp_string(rio, fm.format_tag)
      write_lp_string(rio, pf.cbf_vfs_path)

      while (rio.pos & 3) != 0
        rio.write_byte(0_u8)
      end
      rec_blobs << rio.to_slice
    end

    pack_table_bytes = pack_starts.size * 2
    pack_pad_bytes = (4 - (pack_table_bytes & 3)) & 3
    records_start = 16 + fonts.size * 4 + pack_table_bytes + pack_pad_bytes

    io = IO::Memory.new(records_start + rec_blobs.sum(&.size))
    io.write("CFNT".to_slice)
    io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(fonts.size.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(pack_starts.size.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(uni_cnt.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(tot_glyphs.clamp(0_i64, Int32::MAX.to_i64).to_i32, IO::ByteFormat::LittleEndian)

    cur_off = records_start.to_u32
    rec_blobs.each do |rb|
      io.write_bytes(cur_off, IO::ByteFormat::LittleEndian)
      cur_off &+= rb.size.to_u32
    end

    pack_starts.each do |ps|
      io.write_bytes(ps, IO::ByteFormat::LittleEndian)
    end
    pack_pad_bytes.times { io.write_byte(0_u8) }

    rec_blobs.each { |rb| io.write(rb) }
    {io.to_slice, pack_starts, uni_cnt, tot_glyphs}
  end
end

FontPackTool.run_cli(ARGV)
