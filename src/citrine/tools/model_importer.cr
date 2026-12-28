require "../importers/mesh_importer"
require "../importers/fbx_importer"
require "../importers/collision_baker"
require "../importers/texture_conditioner"
require "./context"

module Citrine
  module Tools
    # Compile-time 3D Model & Collision Importer for Citrine Tools (`require "citrine/tools"`).
    # Converts `.glb`, `.gltf`, `.obj`, and `.fbx` 3D models into DMA-aligned `CBM2` (`.cbm`) meshes,
    # conditions embedded/referenced material textures into `.cbt` files, and exposes 3D `.ccol` collision baking.
    module ModelImporter
      def self.import_cbm(
        input_path : String,
        output_path : String,
        texture_out_dir : String? = nil,
        texture_rel_prefix : String = "",
        max_tex_dim : Int32 = 256,
        subdivide_edge : Float32 = 0.0_f32,
      ) : Tuple(Importers::Model, Array(String))
        ext = File.extname(input_path).downcase
        stem = File.basename(input_path, ext)
        model = case ext
                when ".glb"
                  Importers::MeshImporter.import_glb(File.read(input_path).to_slice, stem)
                when ".gltf"
                  Importers::MeshImporter.import_gltf_model(File.read(input_path), nil, stem)
                when ".fbx"
                  Importers::FbxImporter.import(File.read(input_path).to_slice, stem)
                else
                  Importers::MeshImporter.import_obj_model(File.read(input_path), stem)
                end

        tex_dir = texture_out_dir || File.dirname(output_path)
        Dir.mkdir_p(tex_dir)
        emitted_cbts = [] of String

        model.materials.each_with_index do |mat, idx|
          if embedded = mat.embedded_image_bytes
            img_ext = mat.embedded_image_mime == "image/jpeg" ? ".jpg" : ".png"
            tmp_img = File.join(tex_dir, ".tmp_#{stem}_m#{idx}#{img_ext}")
            cbt_name = "#{stem}_m#{idx}.cbt"
            cbt_abs = File.join(tex_dir, cbt_name)
            begin
              File.write(tmp_img, embedded)
              Importers::TextureConditioner.condition_to_cbt(tmp_img, cbt_abs, max_dim: max_tex_dim)
              mat.texture_path = texture_rel_prefix.empty? ? cbt_name : "#{texture_rel_prefix.rstrip('/')}/#{cbt_name}"
              emitted_cbts << cbt_abs
            ensure
              File.delete(tmp_img) if File.exists?(tmp_img)
            end
          elsif !mat.texture_path.empty? && !mat.texture_path.downcase.ends_with?(".cbt")
            src_tex = File.expand_path(mat.texture_path, File.dirname(input_path))
            if File.file?(src_tex)
              cbt_name = File.basename(src_tex, File.extname(src_tex)) + ".cbt"
              cbt_abs = File.join(tex_dir, cbt_name)
              Importers::TextureConditioner.condition_to_cbt(src_tex, cbt_abs, max_dim: max_tex_dim)
              mat.texture_path = texture_rel_prefix.empty? ? cbt_name : "#{texture_rel_prefix.rstrip('/')}/#{cbt_name}"
              emitted_cbts << cbt_abs
            end
          end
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
