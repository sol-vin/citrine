# citrine:release
require "citrine/tools"
require "json"
require "digest/sha1"
require "random/secure"

# ==============================================================================
# 23_model_viewer High-Scale Compile-Time 3D Model & Material Disc Packer
# ==============================================================================
# Invoked automatically at compile time via `src/model_macros.cr` (`add_model`,
# `add_model_dir`, `add_model_collection`, `build_model_disc!`).
#
# Supports packing massive multi-thousand-model stress-test DVDs via ENV:
#   CITRINE_MODEL_CATALOG="F:/Game Dev/asset_catalog.json"
#   CITRINE_MODEL_DEDUP_SIBLINGS=1       (1 = dedup sibling format exports w/ 6-format round-robin)
#   CITRINE_MODEL_LICENSE=all            ("all" or "cc0")
#   CITRINE_MODEL_FILES="path1.glb;path2.obj"
#   CITRINE_MODEL_DIRS="F:/Game Dev/meshes/..."
#   CITRINE_MODEL_MAX_MB=4320            (DVD-5 budget cap in MiB)
#   CITRINE_MODEL_LIMIT=0                (Optional max model count cap; 0 = unlimited)
#   CITRINE_MODEL_TEX_DIM=256            (Max POT .cbt texture dimension)
#   CITRINE_MODEL_MAX_TRIS=18000         (Auto vertex-grid decimation ceiling for PS2 EE)
#   CITRINE_MODEL_SEED=0                 (Optional deterministic shuffle seed)
#   CITRINE_MODEL_STRESS_TOUR=0          (1 = boot directly into automated Stress-Soak Tour)
# ==============================================================================

module ModelPackTool
  FORMAT_ROTATION = [".glb", ".gltf", ".obj", ".fbx", ".dae", ".stl"]
  FORMAT_DIR_TAGS = {
    "glb", "gltf", "obj", "fbx", "fbx(unity)", "fbx(unreal)", "dae", "stl",
    "gltf format", "obj format", "fbx format", "dae format", "stl format",
    "glb format", "glb (godot-unreal)", "unreal-godot", "unity", "exports", "models", "assets",
  }

  MAX_PS2_VERTS         =         24_000
  MAX_TEX_PER_MODEL     =             16
  PAK_SHARD_TARGET_SIZE = 67_108_864_u64 # 64 MiB per sharded CPA1 .PAK zone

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

  struct WorkerTask
    include JSON::Serializable

    property index : Int32
    property source_path : String
    property cbm_abs : String
    property meta_json : String
    property shared_tex_dir : String
    property max_tex_dim : Int32
    property max_tris : Int32

    def initialize(
      @index : Int32,
      @source_path : String,
      @cbm_abs : String,
      @meta_json : String,
      @shared_tex_dir : String,
      @max_tex_dim : Int32,
      @max_tris : Int32,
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

  class ResolvedModel
    property source_path : String
    property title : String
    property category : String
    property author : String
    property format_tag : String
    property max_tex_dim : Int32
    property cbm_vfs_path : String = ""
    property cbm_cache_path : String = ""
    property meta_json_path : String = ""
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

  def self.worker_concurrency : Int32
    env_j = ENV["CITRINE_TOOL_JOBS"]?.try(&.to_i?)
    return env_j.clamp(1, 32) if env_j && env_j > 0
    cpus = System.cpu_count.to_i
    (cpus > 4 ? (cpus * 3 // 4) : 4).clamp(4, 14)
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
    when "batch_worker"
      tasks_json = argv[1]
      results_json = argv[2]
      run_batch_worker(tasks_json, results_json)
      exit(0)
    when "add_model"
      raw_path = argv[1]? || ""
      title = argv[2]? || ""
      cat = argv[3]? || ""
      auth = argv[4]? || ""
      tdim = (argv[5]? || "256").to_i? || 256
      is_def = raw_path.starts_with?("models_src/") || raw_path.starts_with?("assets/models/")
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
      raw_dir = argv[1]? || "models_src"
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

  private def self.run_batch_worker(tasks_json_path : String, results_json_path : String) : Nil
    tasks = Array(WorkerTask).from_json(File.read(tasks_json_path))
    tex_mem_cache = Hash(String, Tuple(String, String)).new
    results = Array(WorkerResult).new(tasks.size)

    tasks.each do |task|
      begin
        ok, reason = condition_single_model(task, tex_mem_cache)
        results << WorkerResult.new(task.index, ok, reason)
      rescue ex
        results << WorkerResult.new(task.index, false, "#{ex.class}: #{ex.message}")
      end
    end

    Dir.mkdir_p(File.dirname(results_json_path))
    File.write(results_json_path, results.to_json)
  end

  # Merges sub-meshes that share the same `(material_index, has_vertex_colors?)` within 16-bit index limits
  # so multi-node scenes (e.g. 150 modular building blocks sharing 1 atlas) collapse into 1 DMA-friendly sub-mesh.
  private def self.merge_submeshes_by_material!(model : Citrine::Importers::Model) : Nil
    return if model.meshes.size <= 1
    grouped = Hash(Tuple(Int32, Bool), Array(Citrine::Importers::Mesh)).new
    order = [] of Tuple(Int32, Bool)

    model.meshes.each do |m|
      next if m.vertex_count <= 0 || m.indices.empty?
      vc = m.vertex_count
      if m.normals.size < vc * 3
        (vc * 3 - m.normals.size).times { |k| m.normals << (k % 3 == 1 ? 1.0_f32 : 0.0_f32) }
      end
      if m.texcoords.size < vc * 2
        (vc * 2 - m.texcoords.size).times { m.texcoords << 0.0_f32 }
      end
      has_c = m.has_vertex_colors?
      key = {m.material_index, has_c}
      unless grouped.has_key?(key)
        grouped[key] = [] of Citrine::Importers::Mesh
        order << key
      end
      grouped[key] << m
    end

    merged_list = [] of Citrine::Importers::Mesh
    order.each do |key|
      mat_idx, has_c = key
      group = grouped[key]
      if group.size == 1
        merged_list << group[0]
        next
      end

      acc = Citrine::Importers::Mesh.new(group[0].name, mat_idx)
      chunk_n = 0
      group.each do |m|
        mvc = m.vertex_count
        if acc.vertex_count > 0 && (acc.vertex_count + mvc > 65_000)
          merged_list << acc
          chunk_n += 1
          acc = Citrine::Importers::Mesh.new("#{group[0].name}_c#{chunk_n}", mat_idx)
        end

        base_v = acc.vertex_count
        acc.vertices.concat(m.vertices[0, mvc * 3])
        acc.normals.concat(m.normals[0, mvc * 3])
        acc.texcoords.concat(m.texcoords[0, mvc * 2])
        if has_c
          acc.colors.concat(m.colors[0, mvc * 4])
        end
        acc.bounds.update(m.bounds)
        m.indices.each do |idx|
          nv = base_v + idx.to_i32
          acc.indices << nv.clamp(0, 65_535).to_u16
        end
      end
      merged_list << acc if acc.vertex_count > 0 && !acc.indices.empty?
    end

    model.meshes = merged_list
    model.recalculate_bounds
  end

  private def self.condition_single_model(
    task : WorkerTask,
    tex_mem_cache : Hash(String, Tuple(String, String)),
  ) : Tuple(Bool, String)
    ext = File.extname(task.source_path).downcase
    stem = File.basename(task.source_path, ext)
    imp_model = Citrine::Tools::ModelImporter.load_source_model(task.source_path, stem)

    imp_model.meshes.select! { |m| m.vertex_count > 0 && m.triangle_count > 0 }
    return {false, "no_geometry"} if imp_model.meshes.empty?

    merge_submeshes_by_material!(imp_model)

    # Enforce PS2 EE 32 MB RDRAM & COP1 interactive polygon ceiling via progressive vertex-grid decimation
    verts = imp_model.meshes.sum(&.vertex_count)
    tris = imp_model.meshes.sum(&.triangle_count)
    if tris > task.max_tris || verts > MAX_PS2_VERTS
      [84, 60, 44, 32, 24, 16].each do |grid_div|
        imp_model.meshes.each do |m|
          if m.triangle_count > 400
            Citrine::Importers::MeshImporter.simplify_vertex_grid!(m, grid_divisions: grid_div)
          end
        end
        imp_model.meshes.select! { |m| m.vertex_count > 0 && m.triangle_count > 0 }
        imp_model.recalculate_bounds
        verts = imp_model.meshes.sum(&.vertex_count)
        tris = imp_model.meshes.sum(&.triangle_count)
        break if tris <= task.max_tris && verts <= MAX_PS2_VERTS
      end
    end

    return {false, "empty_after_simplify"} if imp_model.meshes.empty? || tris <= 0 || verts <= 0
    return {false, "exceeds_ps2_heap_cap(#{verts}v/#{tris}t)"} if verts > 52_000 || tris > 42_000

    # Count distinct material textures to select an adaptive POT dimension guaranteed to fit in GS VRAM
    distinct_tex_keys = Set(String).new
    imp_model.materials.each do |mt|
      if emb = mt.embedded_image_bytes
        distinct_tex_keys << "emb:#{emb.size}:#{emb[0]?}:#{emb[emb.size // 2]?}"
      elsif !mt.texture_path.empty?
        if resolved = Citrine::Tools::ModelImporter.resolve_material_texture(mt.texture_path, task.source_path)
          distinct_tex_keys << File.expand_path(resolved).gsub('\\', '/').downcase
        end
      end
    end

    d_cnt = ::Math.min(distinct_tex_keys.size, MAX_TEX_PER_MODEL)
    eff_tex_dim = if d_cnt <= 2
                    ::Math.min(task.max_tex_dim, 256)
                  elsif d_cnt <= 6
                    ::Math.min(task.max_tex_dim, 128)
                  else
                    64
                  end

    Dir.mkdir_p(task.shared_tex_dir)
    cbt_files = [] of String
    seen_cbt_abs = Set(String).new
    raw_tex_names = [] of String

    imp_model.materials.each_with_index do |mat, midx|
      use_nearest = mat.nearest_filter
      use_cutout = mat.alpha_mask

      if embedded = mat.embedded_image_bytes
        if seen_cbt_abs.size >= MAX_TEX_PER_MODEL
          mat.texture_path = ""
          next
        end
        emb_hash = Digest::SHA1.hexdigest(embedded)[0, 10]
        flag_hex = sprintf("%02x", ((eff_tex_dim >> 4) & 0x3F) ^ (use_nearest ? 0x40 : 0) ^ (use_cutout ? 0x80 : 0))
        tex_id = "#{emb_hash}#{flag_hex}"
        cbt_name = "t_#{tex_id}.cbt"
        cbt_abs = File.join(task.shared_tex_dir, cbt_name)
        rel_p = "tex/#{cbt_name}"

        unless File.exists?(cbt_abs) && File.size(cbt_abs) >= 16
          img_ext = mat.embedded_image_mime == "image/jpeg" ? ".jpg" : ".png"
          rnd = "#{Process.pid}_#{Random::Secure.hex(4)}_#{midx}"
          tmp_img = File.join(task.shared_tex_dir, ".tmp_img_#{rnd}#{img_ext}")
          tmp_cbt = File.join(task.shared_tex_dir, ".tmp_cbt_#{rnd}.cbt")
          begin
            File.write(tmp_img, embedded)
            Citrine::Importers::TextureConditioner.condition_to_cbt(
              tmp_img,
              tmp_cbt,
              max_dim: eff_tex_dim,
              fit_mode: Citrine::Importers::TextureConditioner::FitMode::Stretch,
              alpha_cutout: use_cutout,
              nearest_scale: use_nearest
            )
            if File.exists?(tmp_cbt) && File.size(tmp_cbt) >= 16
              File.rename(tmp_cbt, cbt_abs) rescue nil
            end
          ensure
            File.delete(tmp_img) if File.exists?(tmp_img)
            File.delete(tmp_cbt) if File.exists?(tmp_cbt)
          end
        end

        if File.exists?(cbt_abs) && File.size(cbt_abs) >= 16
          mat.texture_path = rel_p
          unless seen_cbt_abs.includes?(cbt_abs)
            seen_cbt_abs << cbt_abs
            cbt_files << cbt_abs
          end
          raw_tex_names << "embedded_tex"
        else
          mat.texture_path = ""
        end
      elsif !mat.texture_path.empty? && !mat.texture_path.downcase.ends_with?(".cbt")
        if src_tex = Citrine::Tools::ModelImporter.resolve_material_texture(mat.texture_path, task.source_path)
          tstem = File.basename(src_tex, File.extname(src_tex))
          norm_src = File.expand_path(src_tex).gsub('\\', '/').downcase
          mkey = "#{norm_src}|#{eff_tex_dim}|#{use_nearest}|#{use_cutout}"

          if cached = tex_mem_cache[mkey]?
            cbt_abs, rel_p = cached
            if seen_cbt_abs.includes?(cbt_abs) || seen_cbt_abs.size < MAX_TEX_PER_MODEL
              mat.texture_path = rel_p
              unless seen_cbt_abs.includes?(cbt_abs)
                seen_cbt_abs << cbt_abs
                cbt_files << cbt_abs
              end
              raw_tex_names << tstem
            else
              mat.texture_path = ""
            end
          elsif seen_cbt_abs.size >= MAX_TEX_PER_MODEL
            mat.texture_path = ""
          else
            st_info = File.info(src_tex)
            sig = "ext2|#{norm_src}|#{st_info.size}|#{st_info.modification_time.to_unix_ms}|#{eff_tex_dim}|#{use_nearest}|#{use_cutout}"
            tex_id = Digest::SHA1.hexdigest(sig)[0, 12]
            cbt_name = "t_#{tex_id}.cbt"
            cbt_abs = File.join(task.shared_tex_dir, cbt_name)
            rel_p = "tex/#{cbt_name}"

            unless File.exists?(cbt_abs) && File.size(cbt_abs) >= 16
              rnd = "#{Process.pid}_#{Random::Secure.hex(4)}_#{midx}"
              tmp_cbt = File.join(task.shared_tex_dir, ".tmp_cbt_#{rnd}.cbt")
              begin
                Citrine::Importers::TextureConditioner.condition_to_cbt(
                  src_tex,
                  tmp_cbt,
                  max_dim: eff_tex_dim,
                  fit_mode: Citrine::Importers::TextureConditioner::FitMode::Stretch,
                  alpha_cutout: use_cutout,
                  nearest_scale: use_nearest
                )
                if File.exists?(tmp_cbt) && File.size(tmp_cbt) >= 16
                  File.rename(tmp_cbt, cbt_abs) rescue nil
                end
              ensure
                File.delete(tmp_cbt) if File.exists?(tmp_cbt)
              end
            end

            if File.exists?(cbt_abs) && File.size(cbt_abs) >= 16
              tex_mem_cache[mkey] = {cbt_abs, rel_p}
              mat.texture_path = rel_p
              unless seen_cbt_abs.includes?(cbt_abs)
                seen_cbt_abs << cbt_abs
                cbt_files << cbt_abs
              end
              raw_tex_names << tstem
            else
              mat.texture_path = ""
            end
          end
        else
          mat.texture_path = ""
        end
      end
    end

    Dir.mkdir_p(File.dirname(task.cbm_abs))
    File.write(task.cbm_abs, Citrine::Importers::MeshImporter.export_cbm2(imp_model))

    b = imp_model.bounds
    dx = (b.max_x - b.min_x).abs
    dy = (b.max_y - b.min_y).abs
    dz = (b.max_z - b.min_z).abs
    return {false, "invalid_nan_bounds"} unless dx.finite? && dy.finite? && dz.finite?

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
    cbm_sz = File.size(task.cbm_abs).to_i32

    swatches = [] of Array(UInt8)
    mat_names = [] of String
    imp_model.materials.each_with_index do |mt, idx|
      mname = mt.name.strip
      tlabel = raw_tex_names[idx]?
      if tlabel && !tlabel.empty?
        mat_names << (mname.empty? || mname == "default" ? tlabel : "#{mname} (#{tlabel})")
      elsif !mname.empty?
        mat_names << mname
      end

      dc = mt.diffuse_color
      rgb = [dc[0], dc[1], dc[2]]
      if swatches.size < 4 && !swatches.includes?(rgb)
        swatches << rgb
      end
    end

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
    File.write(task.meta_json, meta.to_json)
    {true, ""}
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
    stem = File.basename(stem, ".gltf") if stem.downcase.ends_with?(".gltf")
    words = stem.gsub(/[_\-]+/, " ").gsub(/([a-z])([A-Z])/, "\\1 \\2").strip.split(/\s+/)
    words.map { |w| w.size > 0 ? (w[0].upcase.to_s + (w.size > 1 ? w[1..] : "")) : w }.join(" ")
  end

  private def self.clean_pack_label(raw : String) : String
    s = raw.sub(/\[Standard\]/i, "").sub(/_FREE\z/i, "").sub(/_v?\d+(\.\d+)*\z/i, "")
    prettify_stem(s)
  end

  private def self.infer_category(path : String) : String
    parts = path.gsub('\\', '/').split('/').reject(&.empty?)
    # Walk upward from parent dir skipping pure format directories
    idx = parts.size - 2
    while idx >= 0
      seg = parts[idx]
      low = seg.downcase
      unless FORMAT_DIR_TAGS.includes?(low) || low == "meshes" || low == "unknown_license" || low == "3d assets" || low == "models_src" || low == "23_model_viewer"
        return clean_pack_label(seg)
      end
      idx -= 1
    end
    "3D Showcase"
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

  private def self.deterministic_shuffle!(arr : Array(T), seed : Int32) : Nil forall T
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

  # Fast discovery of all 3D models from `F:\Game Dev\asset_catalog.json` with sibling-format
  # deduplication and deterministic 6-format round-robin rotation.
  private def self.discover_from_asset_catalog(
    catalog_path : String,
    dedup_siblings : Bool,
    license_filter : String,
  ) : Array(Tuple(String, String, String, String))
    abs_cat = ctx.resolve_path(catalog_path)
    raise "pack_models: CITRINE_MODEL_CATALOG not found at '#{abs_cat}'" unless File.file?(abs_cat)

    raw = JSON.parse(File.read(abs_cat))
    repo_root = raw["repo_root"]?.try(&.as_s?) || File.dirname(abs_cat)
    repo_root = File.dirname(abs_cat) unless Dir.exists?(repo_root)
    assets = raw["assets"].as_a

    cc0_only = license_filter.downcase == "cc0"
    found_list = [] of Tuple(String, String, String, String) # {abs_path, title, category, author}

    if !dedup_siblings
      assets.each do |e|
        ext = (e["ext"]?.try(&.as_s?) || "").downcase
        next unless Citrine::Tools::ModelImporter.supported_extension?(ext)
        lic = e["license"]?.try(&.as_s?) || "Archive"
        next if cc0_only && !lic.upcase.includes?("CC0")
        rel = e["relative_path"]?.try(&.as_s?) || ""
        next if rel.empty?
        # Skip duplicate Unity-specific FBX re-exports
        next if rel.downcase.includes?("/fbx(unity)/") || rel.downcase.includes?("/fbx(unreal)/")
        abs = File.join(repo_root, rel)
        next unless File.file?(abs)
        pack = e["pack_name"]?.try(&.as_s?) || ""
        cat = infer_kit_category(rel, pack)
        auth = format_pack_author(pack, lic)
        found_list << {abs, "", cat, auth}
      end
      return found_list
    end

    # Group sibling format exports of the same logical asset within each kit/pack
    groups = Hash(String, Array(Tuple(String, String, String, String, String))).new
    group_order = [] of String

    assets.each do |e|
      ext = (e["ext"]?.try(&.as_s?) || "").downcase
      next unless Citrine::Tools::ModelImporter.supported_extension?(ext)
      lic = e["license"]?.try(&.as_s?) || "Archive"
      next if cc0_only && !lic.upcase.includes?("CC0")
      rel = e["relative_path"]?.try(&.as_s?) || ""
      next if rel.empty?
      low_rel = rel.gsub('\\', '/').downcase
      is_engine_dup = low_rel.includes?("/fbx(unity)/") || low_rel.includes?("/fbx(unreal)/")

      pack = e["pack_name"]?.try(&.as_s?) || "pack"
      dir_segs = File.dirname(rel).gsub('\\', '/').split('/').reject do |seg|
        s_low = seg.downcase
        s_low == "." || FORMAT_DIR_TAGS.includes?(s_low)
      end
      canon_stem = File.basename(rel, File.extname(rel)).sub(/\.gltf\z/i, "").downcase
      gkey = "#{pack.downcase}|#{dir_segs.join('/').downcase}|#{canon_stem}"

      unless groups.has_key?(gkey)
        groups[gkey] = [] of Tuple(String, String, String, String, String)
        group_order << gkey
      end
      # Tag engine duplicate FBX with ".fbx_dup" only as fallback if no standard format exists
      tag_ext = is_engine_dup ? ".fbx_dup" : ext
      groups[gkey] << {rel, tag_ext, pack, lic, canon_stem}
    end

    rot_cursor = 0
    group_order.each do |gkey|
      cands = groups[gkey]
      chosen : Tuple(String, String, String, String, String)? = nil

      # Rotate preferred format across all 6 formats so every importer pipeline gets balanced stress coverage
      6.times do |offset|
        want_ext = FORMAT_ROTATION[(rot_cursor + offset) % 6]
        if hit = cands.find { |c| c[1] == want_ext }
          chosen = hit
          break
        end
      end
      rot_cursor = (rot_cursor + 1) % 6 if cands.size > 1
      chosen ||= cands.first

      rel, _ext, pack, lic, _stem = chosen
      abs = File.join(repo_root, rel)
      next unless File.file?(abs)
      cat = infer_kit_category(rel, pack)
      auth = format_pack_author(pack, lic)
      found_list << {abs, "", cat, auth}
    end

    found_list
  end

  private def self.infer_kit_category(rel_path : String, pack_name : String) : String
    segs = rel_path.gsub('\\', '/').split('/')
    if pack_name.downcase.starts_with?("kenney_game_assets")
      # Extract sub-kit folder inside `3D assets/<SubKit>/...`
      if idx = segs.index { |s| s.downcase == "3d assets" }
        if kit = segs[idx + 1]?
          return clean_pack_label(kit)
        end
      end
    end
    clean_pack_label(pack_name.empty? ? infer_category(rel_path) : pack_name)
  end

  private def self.format_pack_author(pack_name : String, license : String) : String
    low = pack_name.downcase
    lic_short = if license.upcase.includes?("CC0")
                  "CC0"
                elsif license.downcase.includes?("unknown") || license.empty?
                  "GameDev Vault"
                else
                  license
                end
    creator = if low.includes?("kenney")
                "Kenney"
              elsif low.includes?("kaykit")
                "KayKit"
              elsif low.includes?("megakit") || low.includes?("[standard]") || low.includes?("quaternius")
                "Quaternius"
              elsif low.includes?("psx")
                "PSX LowPoly"
              else
                clean_pack_label(pack_name)[0, ::Math.min(18, clean_pack_label(pack_name).size)]
              end
    "#{creator} • #{lic_short}"
  end

  private def self.external_override_sources : Array(Tuple(String, String, String, String))
    out = [] of Tuple(String, String, String, String)

    if cat_file = ENV["CITRINE_MODEL_CATALOG"]?.presence
      dedup = (ENV["CITRINE_MODEL_DEDUP_SIBLINGS"]? || "1") != "0"
      lic = ENV["CITRINE_MODEL_LICENSE"]?.presence || "all"
      out.concat(discover_from_asset_catalog(cat_file, dedup, lic))
    end

    if raw_files = ENV["CITRINE_MODEL_FILES"]?.presence
      raw_files.split(/[;\r\n]+/).map { |s| s.strip.strip('"') }.reject(&.empty?).each do |p|
        abs = ctx.resolve_path(p)
        if File.file?(abs) && Citrine::Tools::ModelImporter.supported_extension?(File.extname(abs))
          out << {abs, "", "", ""}
        elsif Dir.exists?(abs)
          discover_models_in_dir(abs).each { |mp| out << {mp, "", "", ""} }
        end
      end
    end
    if raw_dirs = ENV["CITRINE_MODEL_DIRS"]?.presence
      raw_dirs.split(/[;\r\n]+/).map { |s| s.strip.strip('"') }.reject(&.empty?).each do |d|
        discover_models_in_dir(d).each { |mp| out << {mp, "", "", ""} }
      end
    end
    if list_file = ENV["CITRINE_MODEL_LIST"]?.presence
      resolved_list = ctx.resolve_path(list_file)
      if File.file?(resolved_list)
        File.each_line(resolved_list) do |line|
          clean = line.strip
          next if clean.empty? || clean.starts_with?("#")
          discover_models_in_dir(clean).each { |mp| out << {mp, "", "", ""} }
        end
      end
    end
    out
  end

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
                    when 0x00_u8 then 4
                    when 0x02_u8 then 2
                    when 0x13_u8 then 1
                    when 0x14_u8 then 1
                    else              4
                    end
    raw_bytes = psm == 0x14_u8 ? ((w * h + 1) // 2) : (w * h * bpp_bytes_num)
    blocks = (raw_bytes + 255) // 256
    blocks += 4 if has_clut
    blocks
  rescue
    0
  end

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
    env_max_tris = (ENV["CITRINE_MODEL_MAX_TRIS"]?.try(&.to_i?) || 18_000).clamp(1_000, 40_000)
    env_seed = ENV["CITRINE_MODEL_SEED"]?.try(&.to_i?) || 0
    stress_tour_default = (ENV["CITRINE_MODEL_STRESS_TOUR"]? || "0") == "1"
    replace_def = (ENV["CITRINE_MODEL_REPLACE_DEFAULT"]? || "1") != "0"

    ext_sources = external_override_sources
    entries = q.entries.dup
    if !ext_sources.empty?
      entries.reject!(&.is_default_placeholder) if replace_def
      ext_sources.each do |(abs_p, custom_t, custom_cat, custom_auth)|
        entries << QueuedEntry.new(
          kind: "model",
          path: abs_p,
          title: custom_t,
          category: custom_cat,
          author: custom_auth,
          max_tex_dim: env_tdim,
          max_disc_mb: env_max_mb
        )
      end
    end

    if entries.empty?
      entries << QueuedEntry.new(kind: "dir", path: "models_src", max_tex_dim: env_tdim)
    end

    max_budget_bytes = env_max_mb.to_u64 * 1024_u64 * 1024_u64
    used_bytes = 28_u64 * 1024_u64 * 1024_u64
    models = [] of ResolvedModel
    seen_paths = Set(String).new

    add_candidate = ->(abs_path : String, title : String, cat : String, auth : String, tdim : Int32, lim : Int32) : Bool {
      return false if lim > 0 && models.size >= lim
      return false if models.size >= 60_000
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

    deterministic_shuffle!(models, env_seed) if env_seed != 0 && !ext_sources.empty?

    raise "pack_models: Zero supported 3D models (.glb, .gltf, .obj, .fbx, .dae, .stl) discovered!" if models.empty?

    shared_tex_dir = ctx.cache_path("shared_tex_v2")
    Dir.mkdir_p(shared_tex_dir)

    # 1. Check persistent cache & build uncached worker task queue
    uncached_tasks = [] of WorkerTask
    models.each_with_index do |mdl, midx|
      info = File.info(mdl.source_path)
      src_sig = "cbm2_v6_guard|#{mdl.source_path}|#{info.size}|#{info.modification_time.to_unix_ms}|td=#{mdl.max_tex_dim}|mt=#{env_max_tris}"
      sig_hash = Digest::SHA1.hexdigest(src_sig)[0, 18]

      cache_dir = ctx.cache_path("models_v6/#{sig_hash[0, 2]}/#{sig_hash}")
      cbm_abs = File.join(cache_dir, "model.cbm")
      meta_json = File.join(cache_dir, "meta.json")
      mdl.cbm_cache_path = cbm_abs
      mdl.meta_json_path = meta_json

      if File.exists?(cbm_abs) && File.size(cbm_abs) >= 40 && File.exists?(meta_json)
        loaded_meta = CachedModelMeta.from_json(File.read(meta_json)) rescue nil
        if loaded_meta && loaded_meta.emitted_cbts.all? { |cp| File.exists?(cp) }
          mdl.meta = loaded_meta
          next
        end
      end

      uncached_tasks << WorkerTask.new(
        index: midx,
        source_path: mdl.source_path,
        cbm_abs: cbm_abs,
        meta_json: meta_json,
        shared_tex_dir: shared_tex_dir,
        max_tex_dim: mdl.max_tex_dim,
        max_tris: env_max_tris
      )
    end

    # 2. Condition uncached 3D models + POT .cbt textures across parallel `batch_worker` processes!
    skipped_count = 0
    unless uncached_tasks.empty?
      t0 = Time.instant
      self_exe = Process.executable_path
      jobs = ::Math.min(worker_concurrency, uncached_tasks.size)

      if jobs <= 1 || uncached_tasks.size <= 3 || self_exe.nil? || !File.exists?(self_exe.not_nil!)
        ctx.log("[pack_models] Conditioning #{uncached_tasks.size} model(s) in-process...")
        local_tex_cache = Hash(String, Tuple(String, String)).new
        uncached_tasks.each do |task|
          begin
            ok, _reason = condition_single_model(task, local_tex_cache)
            if ok && File.exists?(task.meta_json)
              models[task.index].meta = CachedModelMeta.from_json(File.read(task.meta_json)) rescue nil
            else
              skipped_count += 1
            end
          rescue ex
            skipped_count += 1
            ctx.log("[pack_models]   Skipped '#{File.basename(task.source_path)}': #{ex.message}") if skipped_count <= 12
          end
        end
      else
        ctx.log("[pack_models] Conditioning #{uncached_tasks.size} uncached 3D model(s) across #{jobs} parallel workers...")
        worker_tmp_dir = ctx.cache_path("worker_batches/run_#{Process.pid}_#{Random::Secure.hex(4)}")
        Dir.mkdir_p(worker_tmp_dir)

        # Interleave tasks modulo `jobs` so large/complex packs distribute evenly across all CPU cores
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
                m_ref = models[wr.index]
                if File.exists?(m_ref.meta_json_path)
                  m_ref.meta = CachedModelMeta.from_json(File.read(m_ref.meta_json_path)) rescue nil
                end
              else
                skipped_count += 1
                if sample_reasons.size < 8 && !wr.skipped_reason.empty?
                  sample_reasons << "#{File.basename(models[wr.index].source_path)} (#{wr.skipped_reason})"
                end
              end
            end
          end
        end

        FileUtils.rm_rf(worker_tmp_dir) rescue nil
        dt_s = (Time.instant - t0).total_seconds
        ctx.log(sprintf("[pack_models] Parallel conditioning finished in %.1fs (%d succeeded, %d skipped).",
          dt_s, uncached_tasks.size - skipped_count, skipped_count))
        unless sample_reasons.empty?
          ctx.log("[pack_models]   Sample skipped files: #{sample_reasons.join(", ")}")
        end
      end
    end

    # 3. Assemble valid models within disc budget & emit into sharded <=64 MiB `CPA1` `.PAK` zones via `ctx.batch_emit`
    packed_models = [] of ResolvedModel
    emitted_tex_map = Hash(String, String).new # tvfs -> cbt_abs
    fmt_counts = Hash(String, Int32).new(0)

    shard_idx = 0
    shard_bytes = 0_u64
    use_sharded_paks = models.size > 32

    ctx.batch_emit do
      models.each do |mdl|
        m_meta = mdl.meta
        next unless m_meta
        next unless File.exists?(mdl.cbm_cache_path)

        new_tex_bytes = 0_u64
        m_meta.emitted_cbts.each do |cbt_abs|
          tvfs = "models/tex/#{File.basename(cbt_abs)}"
          unless emitted_tex_map.has_key?(tvfs)
            new_tex_bytes &+= File.size(cbt_abs).to_u64
          end
        end

        payload_bytes = m_meta.cbm_bytes.to_u64 + new_tex_bytes
        if !packed_models.empty? && (used_bytes + payload_bytes > max_budget_bytes)
          ctx.log("[pack_models] Reached DVD budget (#{used_bytes // (1024 * 1024)} MiB); stopping at #{packed_models.size} models.")
          break
        end

        if use_sharded_paks && shard_bytes > 0_u64 && (shard_bytes + payload_bytes > PAK_SHARD_TARGET_SIZE)
          shard_idx += 1
          shard_bytes = 0_u64
        end
        z_name = use_sharded_paks ? sprintf("mdl_p%02d", shard_idx) : nil

        final_idx = packed_models.size
        mtag = final_idx < 1000 && models.size < 1000 ? sprintf("m%03d", final_idx) : sprintf("m%05d", final_idx)
        mdl.cbm_vfs_path = "models/#{mtag}.cbm"

        is_loose_cbm = m_meta.cbm_bytes >= 4_194_304
        ctx.emit_disc_file(mdl.cbm_cache_path, mdl.cbm_vfs_path, loose: is_loose_cbm, zone: is_loose_cbm ? nil : z_name)

        m_meta.emitted_cbts.each do |cbt_abs|
          tvfs = "models/tex/#{File.basename(cbt_abs)}"
          unless emitted_tex_map.has_key?(tvfs)
            emitted_tex_map[tvfs] = cbt_abs
            cbt_sz = File.size(cbt_abs)
            is_loose_tex = cbt_sz >= 4_194_304
            ctx.emit_disc_file(cbt_abs, tvfs, loose: is_loose_tex, zone: is_loose_tex ? nil : z_name)
          end
        end

        used_bytes &+= payload_bytes
        shard_bytes &+= payload_bytes
        fmt_counts[mdl.format_tag] += 1
        packed_models << mdl

        if packed_models.size <= 12 || (packed_models.size % 500 == 0)
          ctx.log("[pack_models]   [#{packed_models.size}] #{mdl.format_tag.ljust(4)} #{mdl.title} (#{mdl.category}) — #{m_meta.triangle_count} tris, #{m_meta.mesh_count} mesh, #{m_meta.texture_count} tex")
        end
      end
    end

    raise "pack_models: Zero valid non-empty 3D meshes could be packed!" if packed_models.empty?

    if used_bytes > 550_u64 * 1024_u64 * 1024_u64 || packed_models.size > 250
      ctx.set_media(:dvd)
    end

    # 4. Bake 3-tier `1:1` pan-Unicode `CBF2` UI font stack (capped to <=2 PSMT8 pages/tier so GS VRAM stays roomy!)
    corpus_text = nfc_str(String.build do |cio|
      cio << "CITRINE PS2 3D MODEL VIEWER STUDIO INSPECTOR BROWSER CATALOG DISC FORMATS MATERIALS GEOMETRY\n"
      cio << "GLB GLTF OBJ FBX DAE STL GOURAUD LIT UNLIT ALBEDO WIREFRAME CLAY NORMALS FILTER AUTO NEAREST BILINEAR\n"
      cio << "TRIS VERTS MESHES MATS TEX VRAM FREE KB BOUNDS GRID SPIN PAUSED ORBIT ZOOM RESET CLOSE SELECT PAGE PACK\n"
      cio << "STRESS SOAK TOUR STREAMED HEAP LIVE ACTIVE TURBO\n"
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
    boot_zone = use_sharded_paks ? "mdl_boot" : nil

    micro_primary = File.file?(m3x6_ttf) ? m3x6_ttf : boutique_ttf
    micro_pt = (micro_primary == m3x6_ttf) ? 16 : 10
    micro_fbs = [] of Citrine::Tools::FallbackFontConfig
    micro_fbs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true) if File.file?(ark_latin_ttf)
    micro_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 10, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    micro_cbf_abs = ctx.cached_artifact(
      "fonts/mv_micro_v2.cbf",
      inputs: [micro_primary] + micro_fbs.map(&.path),
      config_tag: "mv_m3x6_micro_v2|pt=#{micro_pt}"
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
        max_page_dim: 256,
        max_pages: 1
      )
    end

    body_primary = File.file?(boutique_ttf) ? boutique_ttf : vonwaon_ttf
    body_pt = (body_primary == boutique_ttf) ? 10 : 16
    body_fbs = [] of Citrine::Tools::FallbackFontConfig
    body_fbs << Citrine::Tools::FallbackFontConfig.new(ark_latin_ttf, point_size: 10, pixel_snap: true) if File.file?(ark_latin_ttf) && ark_latin_ttf != body_primary
    body_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 14, pixel_snap: false) if File.file?(seven_fifteen_ttf)
    body_fbs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true) if File.file?(vonwaon_ttf) && vonwaon_ttf != body_primary
    body_cbf_abs = ctx.cached_artifact(
      "fonts/mv_body10_v2_#{corpus_hash}.cbf",
      inputs: [body_primary] + body_fbs.map(&.path),
      config_tag: "mv_body10_v2|pt=#{body_pt}|#{corpus_hash}"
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
        max_page_dim: 512,
        max_pages: 2
      )
    end

    title_primary = File.file?(m6x11_ttf) ? m6x11_ttf : (File.file?(vonwaon_ttf) ? vonwaon_ttf : body_primary)
    title_fbs = [] of Citrine::Tools::FallbackFontConfig
    title_fbs << Citrine::Tools::FallbackFontConfig.new(vonwaon_ttf, point_size: 16, pixel_snap: true) if File.file?(vonwaon_ttf) && vonwaon_ttf != title_primary
    title_fbs << Citrine::Tools::FallbackFontConfig.new(seven_fifteen_ttf, point_size: 16, pixel_snap: false) if File.file?(seven_fifteen_ttf) && seven_fifteen_ttf != title_primary
    title_cbf_abs = ctx.cached_artifact(
      "fonts/mv_title16_v2_#{corpus_hash}.cbf",
      inputs: [title_primary] + title_fbs.map(&.path),
      config_tag: "mv_title16_v2|#{corpus_hash}"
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
        max_page_dim: 512,
        max_pages: 2
      )
    end

    # 5. Serialize compact 4-byte-aligned `CMDL` v2 binary `models/catalog.bin` with O(1) offset & pack-jump tables!
    cat_bytes, pack_starts = build_catalog_binary_v2(packed_models, emitted_tex_map.size)
    cat_hash = Digest::SHA1.hexdigest(cat_bytes)[0, 16]
    cat_abs = ctx.cache_path("catalog/models_v2_#{cat_hash}.bin")
    Dir.mkdir_p(File.dirname(cat_abs))
    File.write(cat_abs, cat_bytes) unless File.exists?(cat_abs) && File.size(cat_abs) == cat_bytes.size

    ctx.batch_emit do
      ctx.emit_disc_file(micro_cbf_abs, "models/ui_micro.cbf", loose: false, zone: boot_zone)
      ctx.emit_disc_file(body_cbf_abs, "models/ui_font.cbf", loose: false, zone: boot_zone)
      ctx.emit_disc_file(title_cbf_abs, "models/ui_title.cbf", loose: false, zone: boot_zone)
      ctx.emit_disc_file(cat_abs, "models/catalog.bin", loose: false, zone: boot_zone)
    end

    tot_tris = packed_models.sum(0_i64) { |pm| pm.meta.not_nil!.triangle_count.to_i64 }
    fmt_summary = ["GLB", "GLTF", "OBJ", "FBX", "DAE", "STL"].compact_map { |f| (c = fmt_counts[f]) > 0 ? "#{f}:#{c}" : nil }.join(", ")
    ctx.log("[pack_models] Disc Ready: #{packed_models.size} 3D model(s) across #{pack_starts.size} pack(s) [#{fmt_summary}], #{emitted_tex_map.size} shared .cbt texture(s), #{tot_tris} total triangles (~#{used_bytes // (1024 * 1024)} MiB).")

    STDOUT.puts "MODEL_COUNT = #{packed_models.size}"
    STDOUT.puts "PACK_COUNT = #{pack_starts.size}"
    STDOUT.puts "TOTAL_TEXTURE_COUNT = #{emitted_tex_map.size}"
    STDOUT.puts "STRESS_TOUR_DEFAULT = #{stress_tour_default}"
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

  # Builds 4-byte-aligned `CMDL` v2 binary catalog with embedded O(1) `u32` record offsets & `u16` pack-start indices.
  private def self.build_catalog_binary_v2(
    models : Array(ResolvedModel),
    total_textures : Int32,
  ) : Tuple(Bytes, Array(UInt16))
    pack_starts = [] of UInt16
    prev_cat = ""
    models.each_with_index do |pm, idx|
      if idx == 0 || pm.category != prev_cat
        pack_starts << idx.clamp(0, 65_535).to_u16
        prev_cat = pm.category
      end
    end

    rec_blobs = Array(Bytes).new(models.size)
    tot_tris_u32 = 0_u64

    models.each do |pm|
      mm = pm.meta.not_nil!
      tot_tris_u32 &+= mm.triangle_count.to_u64
      rio = IO::Memory.new(160)

      rio.write_bytes(mm.mesh_count.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.material_count.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.texture_count.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.feat_flags.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.vertex_count, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.triangle_count, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.cbm_bytes, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.vram_blocks, IO::ByteFormat::LittleEndian)

      rio.write_bytes(mm.min_x, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.min_y, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.min_z, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.max_x, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.max_y, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.max_z, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.center_x, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.center_y, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.center_z, IO::ByteFormat::LittleEndian)
      rio.write_bytes(mm.norm_scale, IO::ByteFormat::LittleEndian)

      sw_cnt = ::Math.min(mm.swatches.size, 4)
      rio.write_byte(mm.acc_r)
      rio.write_byte(mm.acc_g)
      rio.write_byte(mm.acc_b)
      rio.write_byte(sw_cnt.to_u8)

      4.times do |si|
        if si < sw_cnt
          sw = mm.swatches[si]
          rio.write_byte(sw[0])
          rio.write_byte(sw[1])
          rio.write_byte(sw[2])
        else
          rio.write_byte(180_u8)
          rio.write_byte(184_u8)
          rio.write_byte(196_u8)
        end
      end

      write_lp_string(rio, pm.title)
      write_lp_string(rio, pm.category)
      write_lp_string(rio, pm.author)
      write_lp_string(rio, pm.format_tag)
      write_lp_string(rio, mm.dims_label)
      write_lp_string(rio, mm.materials_label)
      write_lp_string(rio, pm.cbm_vfs_path)

      # Pad record to 4-byte boundary so every MIPS R5900 `lwc1`/`lw` float/int load is 4-byte aligned!
      while (rio.pos & 3) != 0
        rio.write_byte(0_u8)
      end
      rec_blobs << rio.to_slice
    end

    pack_table_bytes = pack_starts.size * 2
    pack_pad_bytes = (4 - (pack_table_bytes & 3)) & 3
    records_start = 16 + models.size * 4 + pack_table_bytes + pack_pad_bytes

    io = IO::Memory.new(records_start + rec_blobs.sum(&.size))
    io.write("CMDL".to_slice)
    io.write_bytes(2_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(models.size.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(total_textures.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(pack_starts.size.clamp(0, 65535).to_u16, IO::ByteFormat::LittleEndian)
    io.write_bytes(tot_tris_u32.clamp(0_u64, UInt32::MAX.to_u64).to_u32, IO::ByteFormat::LittleEndian)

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
    {io.to_slice, pack_starts}
  end
end

ModelPackTool.run_cli(ARGV)
