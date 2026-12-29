# citrine:release
require "citrine/tools"
require "json"
require "digest/sha1"

# ==============================================================================
# 23_model_viewer Compile-Time 3D Model & Material Disc Packer (`citrine tools`)
# ==============================================================================
# Invoked automatically at compile time via `src/model_macros.cr` (`add_model`,
# `add_model_dir`, `add_model_collection`, `build_model_disc!`).
#
# Supports overriding or packing any 3D asset folder onto a PS2 CD/DVD via ENV:
#   CITRINE_MODEL_FILES="F:/Game Dev/meshes/model1.glb;F:/Game Dev/meshes/model2.obj"
#   CITRINE_MODEL_DIRS="F:/Game Dev/meshes/KayKit_Dungeon_Pack_1.1_FREE/Assets/gltf"
#   CITRINE_MODEL_MAX_MB=4320            (DVD budget cap in MiB, max ~4340 MiB)
#   CITRINE_MODEL_LIMIT=120              (Optional max model count cap)
#   CITRINE_MODEL_TEX_DIM=256            (Max conditioned POT .cbt texture dimension)
#   CITRINE_MODEL_SEED=0                 (Optional deterministic shuffle seed)
# ==============================================================================

module ModelPackTool
  struct QueuedEntry
    include JSON::Serializable

    property kind : String # "model" | "dir" | "collection"
    property path : String = ""
    property title : String = ""
    property category : String = ""
    property author : String = ""
    property max_tex_dim : Int32 = 256
    property max_disc_mb : Int32 = 4320
    property limit : Int32 = 0
    property shuffle_seed : Int32 = 0
    property is_default_placeholder : Bool = false

    def initialize(
      @kind : String,
      @path : String = "",
      @title : String = "",
      @category : String = "",
      @author : String = "",
      @max_tex_dim : Int32 = 256,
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

  struct CachedModelMeta
    include JSON::Serializable

    property mesh_count : Int32
    property material_count : Int32
    property texture_count : Int32
    property feat_flags : Int32
    property vertex_count : Int32
    property triangle_count : Int32
    property cbm_bytes : Int32
    property vram_blocks : Int32
    property min_x : Float32
    property min_y : Float32
    property min_z : Float32
    property max_x : Float32
    property max_y : Float32
    property max_z : Float32
    property center_x : Float32
    property center_y : Float32
    property center_z : Float32
    property norm_scale : Float32
    property acc_r : UInt8
    property acc_g : UInt8
    property acc_b : UInt8
    property swatches : Array(Array(UInt8))
    property dims_label : String
    property materials_label : String
    property emitted_cbts : Array(String)

    def initialize(
      @mesh_count : Int32,
      @material_count : Int32,
      @texture_count : Int32,
      @feat_flags : Int32,
      @vertex_count : Int32,
      @triangle_count : Int32,
      @cbm_bytes : Int32,
      @vram_blocks : Int32,
      @min_x : Float32,
      @min_y : Float32,
      @min_z : Float32,
      @max_x : Float32,
      @max_y : Float32,
      @max_z : Float32,
      @center_x : Float32,
      @center_y : Float32,
      @center_z : Float32,
      @norm_scale : Float32,
      @acc_r : UInt8,
      @acc_g : UInt8,
      @acc_b : UInt8,
      @swatches : Array(Array(UInt8)),
      @dims_label : String,
      @materials_label : String,
      @emitted_cbts : Array(String),
    )
    end
  end

  class ResolvedModel
    property source_path : String
    property title : String
    property category : String
    property author : String
    property format_tag : String
    property max_tex_dim : Int32
    property cbm_vfs_path : String = ""
    property cbm_cache_path : String = ""
    property meta : CachedModelMeta? = nil

    def initialize(
      @source_path : String,
      @title : String,
      @category : String,
      @author : String,
      @format_tag : String,
      @max_tex_dim : Int32,
    )
    end
  end

  def self.ctx : Citrine::Tools::Context
    Citrine::Tools.context
  end

  def self.session_file : String
    safe_sess = ctx.build_session.gsub(/[^A-Za-z0-9_\-]/, "_")
    ctx.cache_path("sessions/model_queue_#{safe_sess}.json")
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
    when "add_model"
      raw_path = argv[1]? || ""
      title = argv[2]? || ""
      cat = argv[3]? || ""
      auth = argv[4]? || ""
      tdim = (argv[5]? || "256").to_i? || 256
      is_def = raw_path.starts_with?("assets/models/")
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "model",
        path: raw_path,
        title: title,
        category: cat,
        author: auth,
        max_tex_dim: tdim.clamp(32, 512),
        is_default_placeholder: is_def
      )
      save_queue(q)
    when "add_dir"
      raw_dir = argv[1]? || "assets/models"
      cat = argv[2]? || ""
      tdim = (argv[3]? || "256").to_i? || 256
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "dir",
        path: raw_dir,
        category: cat,
        max_tex_dim: tdim.clamp(32, 512)
      )
      save_queue(q)
    when "add_collection"
      root_p = argv[1]? || ""
      max_mb = (argv[2]? || "4320").to_i? || 4320
      lim = (argv[3]? || "0").to_i? || 0
      tdim = (argv[4]? || "256").to_i? || 256
      seed = (argv[5]? || "0").to_i? || 0
      q = load_queue
      q.entries << QueuedEntry.new(
        kind: "collection",
        path: root_p,
        max_disc_mb: max_mb,
        limit: lim,
        max_tex_dim: tdim.clamp(32, 512),
        shuffle_seed: seed
      )
      save_queue(q)
    when "finalize"
      finalize_disc!
    else
      raise "Unknown pack_models command: #{cmd}"
    end
  end

  private def self.discover_models_in_dir(root : String) : Array(String)
    abs_root = ctx.resolve_path(root)
    if File.file?(abs_root) && Citrine::Tools::ModelImporter.supported_extension?(File.extname(abs_root))
      return [abs_root]
    end
    return [] of String unless Dir.exists?(abs_root)

    found = [] of String
    stack = [abs_root]
    while !stack.empty?
      cur = stack.pop
      children = (Dir.children(cur) rescue [] of String).sort
      subdirs = [] of String
      children.each do |c|
        next if c.starts_with?(".")
        full = File.join(cur, c)
        if Dir.exists?(full)
          subdirs << full
        elsif File.file?(full) && Citrine::Tools::ModelImporter.supported_extension?(File.extname(c))
          found << full
        end
      end
      subdirs.reverse_each { |sd| stack << sd }
    end
    found
  end

  private def self.prettify_stem(path : String) : String
    ext = File.extname(path)
    stem = File.basename(path, ext)
    # Handle double extensions like `archeryrange.gltf.glb`
    stem = File.basename(stem, ".gltf") if stem.downcase.ends_with?(".gltf")
    words = stem.gsub(/[_\-]+/, " ").gsub(/([a-z])([A-Z])/, "\\1 \\2").strip.split(/\s+/)
    words.map { |w| w.size > 0 ? (w[0].upcase.to_s + (w.size > 1 ? w[1..] : "")) : w }.join(" ")
  end

  private def self.infer_category(path : String) : String
    parent = File.basename(File.dirname(path))
    if {"glb", "gltf", "obj", "fbx", "dae", "stl", "models", "assets", "gltf format", "obj format", "dae format", "stl format", "fbx format"}.includes?(parent.downcase)
      gp = File.basename(File.dirname(File.dirname(path)))
      return prettify_stem(gp) unless {"models", "assets", "23_model_viewer"}.includes?(gp.downcase)
    end
    prettify_stem(parent)
  end

  private def self.format_tag_for(path : String) : String
    case File.extname(path).downcase
    when ".glb"  then "GLB"
    when ".gltf" then "GLTF"
    when ".obj"  then "OBJ"
    when ".fbx"  then "FBX"
    when ".dae"  then "DAE"
    when ".stl"  then "STL"
    else              "3D"
    end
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

  private def self.external_override_sources : Array(Tuple(String, String))
    out = [] of Tuple(String, String)
    if raw_files = ENV["CITRINE_MODEL_FILES"]?.presence
      raw_files.split(/[;\r\n]+/).map { |s| s.strip.strip('"') }.reject(&.empty?).each do |p|
        abs = ctx.resolve_path(p)
        if File.file?(abs) && Citrine::Tools::ModelImporter.supported_extension?(File.extname(abs))
          out << {abs, ""}
        elsif Dir.exists?(abs)
          discover_models_in_dir(abs).each { |mp| out << {mp, ""} }
        end
      end
    end
    if raw_dirs = ENV["CITRINE_MODEL_DIRS"]?.presence
      raw_dirs.split(/[;\r\n]+/).map { |s| s.strip.strip('"') }.reject(&.empty?).each do |d|
        discover_models_in_dir(d).each { |mp| out << {mp, ""} }
      end
    end
    if list_file = ENV["CITRINE_MODEL_LIST"]?.presence
      resolved_list = ctx.resolve_path(list_file)
      if File.file?(resolved_list)
        File.each_line(resolved_list) do |line|
          clean = line.strip
          next if clean.empty? || clean.starts_with?("#")
          discover_models_in_dir(clean).each { |mp| out << {mp, ""} }
        end
      end
    end
    out
  end

  # Estimates GS VRAM blocks (256 B/block) for a conditioned `.cbt` texture file.
  private def self.estimate_cbt_vram_blocks(cbt_path : String) : Int32
    return 0 unless File.file?(cbt_path) && File.size(cbt_path) >= 16
    hdr = Bytes.new(16)
    File.open(cbt_path, "rb") { |f| f.read_fully(hdr) }
    return 0 unless hdr[0, 4] == "CBT1".to_slice
    w = IO::ByteFormat::LittleEndian.decode(UInt16, hdr[6, 2]).to_i32
    h = IO::ByteFormat::LittleEndian.decode(UInt16, hdr[8, 2]).to_i32
    psm = hdr[10]
    has_clut = (hdr[11] & 1_u8) != 0
    bpp_bytes_num = case psm
                    when 0x00_u8 then 4 # PSMCT32
                    when 0x02_u8 then 2 # PSMCT16
                    when 0x13_u8 then 1 # PSMT8
                    when 0x14_u8 then 1 # PSMT4 (conservative)
                    else              4
                    end
    raw_bytes = if psm == 0x14_u8
                  (w * h + 1) // 2
                else
                  w * h * bpp_bytes_num
                end
    blocks = (raw_bytes + 255) // 256
    blocks += 4 if has_clut
    blocks
  rescue
    0
  end

  # Extracts a vibrant dominant RGB swatch from a `.cbt` file (CLUT or RGBA pixels) for UI theme accents.
  private def self.sample_cbt_accent(cbt_path : String) : Tuple(UInt8, UInt8, UInt8)?
    return nil unless File.file?(cbt_path) && File.size(cbt_path) >= 32
    bytes = File.read(cbt_path).to_slice
    return nil unless bytes[0, 4] == "CBT1".to_slice
    psm = bytes[10]
    has_clut = (bytes[11] & 1_u8) != 0
    best_score = -1
    best_rgb = {96_u8, 178_u8, 255_u8}

    if has_clut
      clut_bytes = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[12, 4]).to_i32
      pix_bytes = bytes.size - 16 - clut_bytes
      if pix_bytes >= 0 && clut_bytes >= 64
        clut_off = 16 + pix_bytes
        entries = clut_bytes // 4
        entries.times do |i|
          off = clut_off + i * 4
          break if off + 3 >= bytes.size
          r = bytes[off].to_i32
          g = bytes[off + 1].to_i32
          b = bytes[off + 2].to_i32
          a = bytes[off + 3].to_i32
          next if a < 40
          mx = ::Math.max(r, ::Math.max(g, b))
          mn = ::Math.min(r, ::Math.min(g, b))
          sat = mx - mn
          lum = (r + g + b) // 3
          next if lum < 38 || lum > 242
          score = sat * 3 + lum
          if score > best_score
            best_score = score
            best_rgb = {r.to_u8, g.to_u8, b.to_u8}
          end
        end
      end
    elsif psm == 0x00_u8
      step = ::Math.max(4, ((bytes.size - 16) // 4 // 64) * 4)
      off = 16
      while off + 3 < bytes.size
        r = bytes[off].to_i32
        g = bytes[off + 1].to_i32
        b = bytes[off + 2].to_i32
        a = bytes[off + 3].to_i32
        if a >= 40
          mx = ::Math.max(r, ::Math.max(g, b))
          mn = ::Math.min(r, ::Math.min(g, b))
          sat = mx - mn
          lum = (r + g + b) // 3
          if lum >= 38 && lum <= 242
            score = sat * 3 + lum
            if score > best_score
              best_score = score
              best_rgb = {r.to_u8, g.to_u8, b.to_u8}
            end
          end
        end
        off += step
      end
    end

    best_score >= 0 ? best_rgb : nil
  rescue
    nil
  end

  private def self.finalize_disc! : Nil
    q = load_queue
    File.delete(session_file) if File.exists?(session_file)

    env_max_mb = (ENV["CITRINE_MODEL_MAX_MB"]?.try(&.to_i?) || 4320).clamp(64, 4345)
    env_limit = ENV["CITRINE_MODEL_LIMIT"]?.try(&.to_i?) || 0
    env_tdim = (ENV["CITRINE_MODEL_TEX_DIM"]?.try(&.to_i?) || 256).clamp(32, 512)
    env_seed = ENV["CITRINE_MODEL_SEED"]?.try(&.to_i?) || 0
    replace_def = (ENV["CITRINE_MODEL_REPLACE_DEFAULT"]? || "1") != "0"

    ext_sources = external_override_sources
    entries = q.entries.dup
    if !ext_sources.empty?
      entries.reject!(&.is_default_placeholder) if replace_def
      ext_sources.each do |(abs_p, custom_t)|
        entries << QueuedEntry.new(
          kind: "model",
          path: abs_p,
          title: custom_t,
          max_tex_dim: env_tdim,
          max_disc_mb: env_max_mb
        )
      end
    end

    if entries.empty?
      entries << QueuedEntry.new(kind: "dir", path: "assets/models", max_tex_dim: env_tdim)
    end

    max_budget_bytes = env_max_mb.to_u64 * 1024_u64 * 1024_u64
    used_bytes = 24_u64 * 1024_u64 * 1024_u64
    models = [] of ResolvedModel
    seen_paths = Set(String).new

    add_candidate = ->(abs_path : String, title : String, cat : String, auth : String, tdim : Int32, lim : Int32) : Bool {
      return false if lim > 0 && models.size >= lim
      return false unless File.file?(abs_path)
      ext = File.extname(abs_path).downcase
      return false unless Citrine::Tools::ModelImporter.supported_extension?(ext)
      norm = File.expand_path(abs_path).gsub('\\', '/').downcase
      return false if seen_paths.includes?(norm)
      seen_paths << norm

      eff_title = nfc_str(title.strip.empty? ? prettify_stem(abs_path) : title.strip)
      eff_cat = nfc_str(cat.strip.empty? ? infer_category(abs_path) : cat.strip)
      eff_auth = nfc_str(auth.strip.empty? ? "3D Asset Archive" : auth.strip)
      models << ResolvedModel.new(
        source_path: abs_path,
        title: eff_title,
        category: eff_cat,
        author: eff_auth,
        format_tag: format_tag_for(abs_path),
        max_tex_dim: tdim
      )
      true
    }

    entries.each do |entry|
      case entry.kind
      when "model"
        abs = ctx.resolve_path(entry.path)
        add_candidate.call(abs, entry.title, entry.category, entry.author, entry.max_tex_dim, env_limit)
      when "dir"
        discover_models_in_dir(entry.path).each do |mp|
          add_candidate.call(mp, "", entry.category, entry.author, entry.max_tex_dim, env_limit)
        end
      when "collection"
        col_budget = entry.max_disc_mb.clamp(64, 4345).to_u64 * 1024_u64 * 1024_u64
        max_budget_bytes = col_budget if col_budget < max_budget_bytes || env_max_mb == 4320
        lim = env_limit > 0 ? env_limit : entry.limit
        seed = env_seed != 0 ? env_seed : entry.shuffle_seed
        cand = [] of String
        entry.path.split(/[;\r\n]+/).each do |part|
          clean = part.strip
          next if clean.empty?
          discover_models_in_dir(clean).each { |mp| cand << mp }
        end
        deterministic_shuffle!(cand, seed) if seed != 0
        cand.each do |mp|
          break if lim > 0 && models.size >= lim
          add_candidate.call(mp, "", "", "", entry.max_tex_dim, lim)
        end
      end
    end

    raise "pack_models: Zero supported 3D models (.glb, .gltf, .obj, .fbx, .dae, .stl) discovered!" if models.empty?

    ctx.log("[pack_models] Conditioning #{models.size} 3D model(s) + POT .cbt textures for PS2 CBM2 disc...")

    packed_models = [] of ResolvedModel
    emitted_tex_vfs = Set(String).new

    models.each_with_index do |mdl, midx|
      mtag = sprintf("m%03d", midx)
      info = File.info(mdl.source_path)
      src_sig = "cbm2_v5_sha|#{mdl.source_path}|#{info.size}|#{info.modification_time.to_unix_ms}|tdim=#{mdl.max_tex_dim}"
      sig_hash = Digest::SHA1.hexdigest(src_sig)[0, 18]

      cache_dir = ctx.cache_path("models/#{sig_hash}")
      cbm_abs = File.join(cache_dir, "#{mtag}.cbm")
      tex_out_dir = File.join(cache_dir, "tex")
      meta_json = File.join(cache_dir, "meta.json")

      meta : CachedModelMeta? = nil
      if File.exists?(cbm_abs) && File.size(cbm_abs) >= 40 && File.exists?(meta_json)
        loaded_meta = CachedModelMeta.from_json(File.read(meta_json)) rescue nil
        if loaded_meta && loaded_meta.emitted_cbts.all? { |cp| File.exists?(cp) }
          meta = loaded_meta
        end
      end

      unless meta
        Dir.mkdir_p(tex_out_dir)
        imp_model, cbt_files = Citrine::Tools::ModelImporter.import_cbm(
          mdl.source_path,
          cbm_abs,
          texture_out_dir: tex_out_dir,
          texture_rel_prefix: "tex",
          max_tex_dim: mdl.max_tex_dim,
          texture_name_prefix: ":sha1"
        )

        next if imp_model.meshes.empty?

        verts = imp_model.meshes.sum(&.vertex_count)
        tris = imp_model.meshes.sum(&.triangle_count)
        next if verts <= 0 || tris <= 0

        b = imp_model.bounds
        dx = (b.max_x - b.min_x).abs
        dy = (b.max_y - b.min_y).abs
        dz = (b.max_z - b.min_z).abs
        max_span = ::Math.max(dx, ::Math.max(dy, dz))
        max_span = 1.0_f32 if max_span < 0.0001_f32
        norm_scale = (3.1_f32 / max_span).clamp(0.0001_f32, 10_000.0_f32)

        cx = (b.min_x + b.max_x) * 0.5_f32
        cy = (b.min_y + b.max_y) * 0.5_f32
        cz = (b.min_z + b.max_z) * 0.5_f32

        feat_flags = 0
        feat_flags |= 0x01 unless cbt_files.empty?
        feat_flags |= 0x02 if imp_model.meshes.any?(&.has_vertex_colors?)
        feat_flags |= 0x04 if imp_model.materials.any? { |mt| mt.alpha_mask || mt.blend_mode != 0_u8 }
        feat_flags |= 0x08 if imp_model.materials.any?(&.nearest_filter)
        feat_flags |= 0x10 if imp_model.materials.any? { |mt| mt.cull_mode == 0_u8 }
        feat_flags |= 0x20 if imp_model.materials.any?(&.unlit)

        vram_blks = cbt_files.sum(0) { |cp| estimate_cbt_vram_blocks(cp) }
        cbm_sz = File.size(cbm_abs).to_i32

        swatches = [] of Array(UInt8)
        mat_names = [] of String
        imp_model.materials.each do |mt|
          mname = mt.name.strip
          if !mt.texture_path.empty?
            tbase = File.basename(mt.texture_path, ".cbt").sub(/_[0-9a-f]{8}\z/, "").sub(/\Am\d+_/, "")
            mat_names << (mname.empty? || mname == "default" ? tbase : "#{mname} (#{tbase})")
          elsif !mname.empty?
            mat_names << mname
          end

          dc = mt.diffuse_color
          rgb = [dc[0], dc[1], dc[2]]
          if swatches.size < 4 && !swatches.includes?(rgb)
            swatches << rgb
          end
        end

        # Sample texture accent color when material diffuse color is pure white (255,255,255)
        acc_rgb = {76_u8, 184_u8, 255_u8}
        if first_cbt = cbt_files.first?
          if sampled = sample_cbt_accent(first_cbt)
            acc_rgb = sampled
            s_arr = [sampled[0], sampled[1], sampled[2]]
            if swatches.empty? || (swatches.size == 1 && swatches[0] == [255_u8, 255_u8, 255_u8])
              swatches = [s_arr]
            elsif swatches.size < 4 && !swatches.includes?(s_arr)
              swatches.unshift(s_arr)
              swatches.pop if swatches.size > 4
            end
          end
        elsif first_sw = swatches.find { |sw| !(sw[0] > 235 && sw[1] > 235 && sw[2] > 235) }
          acc_rgb = {first_sw[0], first_sw[1], first_sw[2]}
        end

        # Ensure accent stays bright and legible against dark PS2 studio chrome
        ar = ::Math.max(72, acc_rgb[0].to_i32).clamp(72, 255).to_u8
        ag = ::Math.max(72, acc_rgb[1].to_i32).clamp(72, 255).to_u8
        ab = ::Math.max(88, acc_rgb[2].to_i32).clamp(88, 255).to_u8

        dims_lbl = sprintf("%.2f x %.2f x %.2f", dx, dy, dz)
        mats_lbl = mat_names.empty? ? "Default Material" : mat_names.uniq.first(3).join(" • ")

        meta = CachedModelMeta.new(
          mesh_count: imp_model.meshes.size,
          material_count: imp_model.materials.size,
          texture_count: cbt_files.size,
          feat_flags: feat_flags,
          vertex_count: verts,
          triangle_count: tris,
          cbm_bytes: cbm_sz,
          vram_blocks: vram_blks,
          min_x: b.min_x,
          min_y: b.min_y,
          min_z: b.min_z,
          max_x: b.max_x,
          max_y: b.max_y,
          max_z: b.max_z,
          center_x: cx,
          center_y: cy,
          center_z: cz,
          norm_scale: norm_scale,
          acc_r: ar,
          acc_g: ag,
          acc_b: ab,
          swatches: swatches,
          dims_label: dims_lbl,
          materials_label: nfc_str(mats_lbl),
          emitted_cbts: cbt_files
        )
        File.write(meta_json, meta.to_json)
      end

      m_meta = meta.not_nil!
      payload_bytes = m_meta.cbm_bytes.to_u64 + m_meta.emitted_cbts.sum(0_u64) { |cp| File.size(cp).to_u64 }
      if !packed_models.empty? && (used_bytes + payload_bytes > max_budget_bytes)
        ctx.log("[pack_models] Reached disc budget (#{used_bytes // (1024 * 1024)} MiB); stopping at #{packed_models.size} models.")
        break
      end

      used_bytes += payload_bytes
      mdl.cbm_vfs_path = "models/#{mtag}.cbm"
      mdl.cbm_cache_path = cbm_abs
      mdl.meta = m_meta

      ctx.emit_disc_file(cbm_abs, mdl.cbm_vfs_path, loose: payload_bytes >= 524_288_u64)
      m_meta.emitted_cbts.each do |cbt_abs|
        tvfs = "models/tex/#{File.basename(cbt_abs)}"
        unless emitted_tex_vfs.includes?(tvfs)
          emitted_tex_vfs << tvfs
          ctx.emit_disc_file(cbt_abs, tvfs, loose: File.size(cbt_abs) >= 524_288)
        end
      end

      packed_models << mdl
      ctx.log("[pack_models]   [#{packed_models.size}] #{mdl.format_tag.ljust(4)} #{mdl.title} — #{m_meta.triangle_count} tris, #{m_meta.mesh_count} mesh(es), #{m_meta.texture_count} tex (#{m_meta.cbm_bytes // 1024} KB)")
    end

    raise "pack_models: Zero valid non-empty 3D meshes could be packed!" if packed_models.empty?

    if used_bytes > 620_u64 * 1024_u64 * 1024_u64
      ctx.set_media(:dvd)
    end

    # Bake 3-tier `1:1` pan-Unicode `CBF2` UI font stack covering all model titles, categories, authors, & material names!
    corpus_text = nfc_str(String.build do |cio|
      cio << "CITRINE PS2 3D MODEL VIEWER STUDIO INSPECTOR BROWSER CATALOG DISC FORMATS MATERIALS GEOMETRY\n"
      cio << "GLB GLTF OBJ FBX DAE STL GOURAUD LIT UNLIT ALBEDO WIREFRAME CLAY NORMALS FILTER AUTO NEAREST BILINEAR\n"
      cio << "TRIS VERTS MESHES MATS TEX VRAM FREE KB BOUNDS GRID SPIN PAUSED ORBIT ZOOM RESET CLOSE SELECT PAGE\n"
      cio << "0123456789:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'×÷—–…•±▲■●✕\n"
      packed_models.each do |pm|
        mm = pm.meta.not_nil!
        cio << pm.title << '\n' << pm.category << '\n' << pm.author << '\n' << mm.materials_label << '\n'
      end
    end)

    local_fonts = File.join(ctx.project_dir, "assets", "fonts")
    shared_fonts = File.expand_path("../10_cd_player/assets/fonts", ctx.project_dir)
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
    seven_fifteen_ttf = resolve_font.call("SevenFifteenMonoRounded-Regular.ttf")

    win_sys_fallbacks = [] of String
    ["C:/Windows/Fonts/msgothic.ttc", "C:/Windows/Fonts/meiryo.ttc", "C:/Windows/Fonts/malgun.ttf"].each do |wfp|
      win_sys_fallbacks << wfp if File.file?(wfp)
    end

    corpus_hash = Digest::SHA1.hexdigest(corpus_text)[0, 16]

    # Tier A: `models/ui_micro.cbf` (`m3x6` 1:1 micro telemetry & button chrome)
    micro_primary = File.file?(m3x6_ttf) ? m3x6_ttf : boutique_ttf
    micro_pt = (micro_primary == m3x6_ttf) ? 16 : 10
    micro_fbs = [] of Citrine::Tools::FallbackFontConfig
    micro_fbs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true) if File.file?(ark_latin_ttf)
    micro_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 10, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    micro_cbf_abs = ctx.cached_artifact(
      "fonts/mv_micro_v1.cbf",
      inputs: [micro_primary] + micro_fbs.map(&.path),
      config_tag: "mv_m3x6_micro_v1|pt=#{micro_pt}"
    ) do |out_cbf|
      Citrine::Tools::FontImporter.import_unicode(
        micro_primary,
        out_cbf,
        point_size: micro_pt,
        fallback_configs: micro_fbs,
        presets: [:ascii, :punctuation, :symbols],
        corpus: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz:;.,!?-+*/=()[]{}<>@#$%^&~_|\\\"'•±▲■●✕—–…",
        pixel_snap: true,
        normalize_pixel_metrics: true,
        max_page_dim: 256
      )
    end
    ctx.emit_disc_file(micro_cbf_abs, "models/ui_micro.cbf", loose: false)

    # Tier B: `models/ui_font.cbf` (`BoutiqueBitmap9x9` 10px 1x + `Ark` 10px + `SevenFifteen` 14px)
    body_primary = File.file?(boutique_ttf) ? boutique_ttf : vonwaon_ttf
    body_pt = (body_primary == boutique_ttf) ? 10 : 16
    body_fbs = [] of Citrine::Tools::FallbackFontConfig
    body_fbs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true) if File.file?(ark_latin_ttf) && ark_latin_ttf != body_primary
    body_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 14, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    body_fbs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true) if File.file?(vonwaon_ttf) && vonwaon_ttf != body_primary
    body_cbf_abs = ctx.cached_artifact(
      "fonts/mv_body10_#{corpus_hash}.cbf",
      inputs: [body_primary] + body_fbs.map(&.path),
      config_tag: "mv_body10_v1|pt=#{body_pt}|#{corpus_hash}"
    ) do |out_cbf|
      Citrine::Tools::FontImporter.import_unicode(
        body_primary,
        out_cbf,
        point_size: body_pt,
        fallback_font_paths: win_sys_fallbacks,
        fallback_configs: body_fbs,
        presets: [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols],
        corpus: corpus_text,
        pixel_snap: true,
        contrast_gamma: 0.85,
        normalize_pixel_metrics: true,
        max_page_dim: 512
      )
    end
    ctx.emit_disc_file(body_cbf_abs, "models/ui_font.cbf", loose: false)

    # Tier C: `models/ui_title.cbf` (`m6x11` 16px 1x + `VonwaonBitmap-16px` + `SevenFifteen` 16px)
    title_primary = File.file?(m6x11_ttf) ? m6x11_ttf : (File.file?(vonwaon_ttf) ? vonwaon_ttf : body_primary)
    title_fbs = [] of Citrine::Tools::FallbackFontConfig
    title_fbs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true) if File.file?(vonwaon_ttf) && vonwaon_ttf != title_primary
    title_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 16, pixel_snap: false) if File.file?(seven_fifteen_ttf) && seven_fifteen_ttf != title_primary
    title_cbf_abs = ctx.cached_artifact(
      "fonts/mv_title16_#{corpus_hash}.cbf",
      inputs: [title_primary] + title_fbs.map(&.path),
      config_tag: "mv_title16_v1|#{corpus_hash}"
    ) do |out_cbf|
      Citrine::Tools::FontImporter.import_unicode(
        title_primary,
        out_cbf,
        point_size: 16,
        fallback_font_paths: win_sys_fallbacks,
        fallback_configs: title_fbs,
        presets: [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols],
        corpus: corpus_text,
        pixel_snap: true,
        contrast_gamma: 0.85,
        normalize_pixel_metrics: true,
        max_page_dim: 512
      )
    end
    ctx.emit_disc_file(title_cbf_abs, "models/ui_title.cbf", loose: false)

    # Serialize compact binary `models/catalog.bin` (`CMDL` v1)
    cat_bytes = build_catalog_binary(packed_models, emitted_tex_vfs.size)
    cat_hash = Digest::SHA1.hexdigest(cat_bytes)[0, 16]
    cat_abs = ctx.cache_path("catalog/models_#{cat_hash}.bin")
    Dir.mkdir_p(File.dirname(cat_abs))
    File.write(cat_abs, cat_bytes) unless File.exists?(cat_abs) && File.size(cat_abs) == cat_bytes.size
    ctx.emit_disc_file(cat_abs, "models/catalog.bin", loose: false)

    tot_tris = packed_models.sum { |pm| pm.meta.not_nil!.triangle_count }
    ctx.log("[pack_models] Disc Ready: #{packed_models.size} 3D model(s), #{emitted_tex_vfs.size} texture(s), #{tot_tris} total triangles.")

    STDOUT.puts "MODEL_COUNT = #{packed_models.size}"
    STDOUT.puts "TOTAL_TEXTURE_COUNT = #{emitted_tex_vfs.size}"
    STDOUT.puts %(CATALOG_BIN_PATH = "models/catalog.bin")
    STDOUT.puts %(UI_MICRO_FONT_PATH = "models/ui_micro.cbf")
    STDOUT.puts %(UI_FONT_PATH = "models/ui_font.cbf")
    STDOUT.puts %(UI_TITLE_FONT_PATH = "models/ui_title.cbf")
  end

  private def self.write_lp_string(io : IO, s : String) : Nil
    sl = s.to_slice
    len = ::Math.min(sl.size, 65_535)
    io.write_bytes(len.to_u16, IO::ByteFormat::LittleEndian)
    io.write(sl[0, len]) if len > 0
  end

  private def self.build_catalog_binary(models : Array(ResolvedModel), total_textures : Int32) : Bytes
    io = IO::Memory.new(256 + models.size * 160)
    io.write("CMDL".to_slice)
    io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(models.size.to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(total_textures.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)

    models.each do |pm|
      mm = pm.meta.not_nil!
      io.write_bytes(mm.mesh_count.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.material_count.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.texture_count.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.feat_flags.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.vertex_count, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.triangle_count, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.cbm_bytes, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.vram_blocks, IO::ByteFormat::LittleEndian)

      io.write_bytes(mm.min_x, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.min_y, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.min_z, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.max_x, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.max_y, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.max_z, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.center_x, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.center_y, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.center_z, IO::ByteFormat::LittleEndian)
      io.write_bytes(mm.norm_scale, IO::ByteFormat::LittleEndian)

      sw_cnt = ::Math.min(mm.swatches.size, 4)
      io.write_byte(mm.acc_r)
      io.write_byte(mm.acc_g)
      io.write_byte(mm.acc_b)
      io.write_byte(sw_cnt.to_u8)

      4.times do |si|
        if si < sw_cnt
          sw = mm.swatches[si]
          io.write_byte(sw[0])
          io.write_byte(sw[1])
          io.write_byte(sw[2])
        else
          io.write_byte(180_u8)
          io.write_byte(184_u8)
          io.write_byte(196_u8)
        end
      end

      write_lp_string(io, pm.title)
      write_lp_string(io, pm.category)
      write_lp_string(io, pm.author)
      write_lp_string(io, pm.format_tag)
      write_lp_string(io, mm.dims_label)
      write_lp_string(io, mm.materials_label)
      write_lp_string(io, pm.cbm_vfs_path)
    end

    io.to_slice
  end
end

ModelPackTool.run_cli(ARGV)
