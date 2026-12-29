require "digest/sha1"
require "../importers/mesh_importer"
require "../importers/fbx_importer"
require "../importers/collada_stl_importer"
require "../importers/collision_baker"
require "../importers/texture_conditioner"
require "./context"

module Citrine
  module Tools
    # Compile-time 3D Model & Collision Importer for Citrine Tools (`require "citrine/tools"`).
    # Converts `.glb`, `.gltf` (+ `.bin`), `.obj` (+ `.mtl`), `.fbx`, `.dae` (Collada), and `.stl`
    # 3D models into DMA-aligned `CBM2` (`.cbm`) models, conditions embedded/referenced material
    # textures into POT-stretched `.cbt` files without letterboxing, and exposes `.ccol` collision baking.
    module ModelImporter
      MODEL_EXTENSIONS = {".glb", ".gltf", ".fbx", ".obj", ".dae", ".stl"}

      def self.supported_extension?(ext : String) : Bool
        MODEL_EXTENSIONS.includes?(ext.downcase)
      end

      def self.load_source_model(input_path : String, name : String? = nil) : Importers::Model
        ext = File.extname(input_path).downcase
        stem = name || File.basename(input_path, ext)
        base_dir = File.dirname(File.expand_path(input_path))

        case ext
        when ".glb"
          Importers::MeshImporter.import_glb(File.read(input_path).to_slice, stem, base_dir: base_dir)
        when ".gltf"
          Importers::MeshImporter.import_gltf_model(File.read(input_path), nil, stem, base_dir: base_dir)
        when ".fbx"
          Importers::FbxImporter.import(File.read(input_path).to_slice, stem)
        when ".dae"
          Importers::ColladaImporter.import(File.read(input_path), stem)
        when ".stl"
          Importers::StlImporter.import(File.read(input_path).to_slice, stem)
        when ".cbm"
          Importers::MeshImporter.import_cbm(File.read(input_path).to_slice, stem)
        else
          Importers::MeshImporter.import_obj_model(File.read(input_path), stem, base_dir: base_dir, flip_v: true)
        end
      end

      # Resolves an external texture reference from `.gltf` / `.mtl` / `.fbx` / `.dae` across common asset pack layouts.
      def self.resolve_material_texture(raw_tex_path : String, model_input_path : String) : String?
        clean = raw_tex_path.strip.gsub('\\', '/')
        return nil if clean.empty?
        model_dir = File.dirname(File.expand_path(model_input_path))
        bname = File.basename(clean)

        candidates = [
          File.expand_path(clean, model_dir),
          File.join(model_dir, bname),
          File.join(model_dir, "textures", bname),
          File.join(model_dir, "Textures", bname),
          File.expand_path(File.join("..", "textures", bname), model_dir),
          File.expand_path(File.join("..", "Textures", bname), model_dir),
          File.expand_path(File.join("..", bname), model_dir),
        ]
        candidates.find { |c| File.file?(c) }
      end

      def self.import_cbm(
        input_path : String,
        output_path : String,
        texture_out_dir : String? = nil,
        texture_rel_prefix : String = "",
        max_tex_dim : Int32 = 256,
        subdivide_edge : Float32 = 0.0_f32,
        simplify_grid : Int32 = 0,
        force_nearest : Bool = false,
        texture_name_prefix : String? = nil,
      ) : Tuple(Importers::Model, Array(String))
        ext = File.extname(input_path).downcase
        stem = File.basename(input_path, ext)
        sha1_naming = (texture_name_prefix == ":sha1")
        tex_prefix = sha1_naming ? stem : (texture_name_prefix || stem)
        model = load_source_model(input_path, stem)

        tex_dir = texture_out_dir || File.dirname(output_path)
        Dir.mkdir_p(tex_dir)
        emitted_cbts = [] of String
        dedup_tex = Hash(String, Tuple(String, String)).new # key -> {cbt_abs, rel_disc_path}

        model.materials.each_with_index do |mat, idx|
          use_nearest = force_nearest || mat.nearest_filter
          use_cutout = mat.alpha_mask

          if embedded = mat.embedded_image_bytes
            emb_sha = Digest::SHA1.hexdigest(embedded)[0, 12]
            hash_key = "emb:#{emb_sha}:#{max_tex_dim}:#{use_nearest}:#{use_cutout}"
            if cached = dedup_tex[hash_key]?
              mat.texture_path = cached[1]
            else
              img_ext = mat.embedded_image_mime == "image/jpeg" ? ".jpg" : ".png"
              tmp_img = File.join(tex_dir, ".tmp_#{tex_prefix}_m#{idx}#{img_ext}")
              cbt_name = sha1_naming ? "emb_#{emb_sha[0, 10]}.cbt" : "#{tex_prefix}_m#{idx}.cbt"
              cbt_abs = File.join(tex_dir, cbt_name)
              begin
                File.write(tmp_img, embedded)
                Importers::TextureConditioner.condition_to_cbt(
                  tmp_img,
                  cbt_abs,
                  max_dim: max_tex_dim,
                  fit_mode: Importers::TextureConditioner::FitMode::Stretch,
                  alpha_cutout: use_cutout,
                  nearest_scale: use_nearest
                )
                rel_p = texture_rel_prefix.empty? ? cbt_name : "#{texture_rel_prefix.rstrip('/')}/#{cbt_name}"
                mat.texture_path = rel_p
                dedup_tex[hash_key] = {cbt_abs, rel_p}
                emitted_cbts << cbt_abs
              ensure
                File.delete(tmp_img) if File.exists?(tmp_img)
              end
            end
          elsif !mat.texture_path.empty? && !mat.texture_path.downcase.ends_with?(".cbt")
            if src_tex = resolve_material_texture(mat.texture_path, input_path)
              norm_src = File.expand_path(src_tex).gsub('\\', '/').downcase
              src_key = "ext:#{norm_src}:#{max_tex_dim}:#{use_nearest}:#{use_cutout}"
              if cached = dedup_tex[src_key]?
                mat.texture_path = cached[1]
              else
                raw_tstem = File.basename(src_tex, File.extname(src_tex)).gsub(/[^A-Za-z0-9_.-]/, "_")
                cbt_name = if sha1_naming
                             t_sha = Digest::SHA1.hexdigest(File.read(src_tex).to_slice)[0, 8]
                             "#{raw_tstem[0, ::Math.min(raw_tstem.size, 24)]}_#{t_sha}.cbt"
                           elsif texture_name_prefix
                             "#{tex_prefix}_#{raw_tstem}.cbt"
                           else
                             "#{raw_tstem}.cbt"
                           end
                cbt_abs = File.join(tex_dir, cbt_name)
                Importers::TextureConditioner.condition_to_cbt(
                  src_tex,
                  cbt_abs,
                  max_dim: max_tex_dim,
                  fit_mode: Importers::TextureConditioner::FitMode::Stretch,
                  alpha_cutout: use_cutout,
                  nearest_scale: use_nearest
                )
                rel_p = texture_rel_prefix.empty? ? cbt_name : "#{texture_rel_prefix.rstrip('/')}/#{cbt_name}"
                mat.texture_path = rel_p
                dedup_tex[src_key] = {cbt_abs, rel_p}
                emitted_cbts << cbt_abs
              end
            else
              # Clear unresolved external texture path so runtime uses material diffuse color cleanly
              mat.texture_path = ""
            end
          end
        end

        if simplify_grid > 0
          model.meshes.each do |m|
            Importers::MeshImporter.simplify_vertex_grid!(m, grid_divisions: simplify_grid)
          end
          model.recalculate_bounds
        end

        if subdivide_edge > 0.0_f32
          model.meshes.each do |m|
            Importers::MeshImporter.subdivide_large_triangles!(m, max_edge: subdivide_edge, max_passes: 3)
          end
          model.recalculate_bounds
        end

        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, Importers::MeshImporter.export_cbm2(model))
        {model, emitted_cbts}
      end

      def self.new_collision_baker : Importers::CollisionBaker
        Importers::CollisionBaker.new
      end
    end
  end
end
