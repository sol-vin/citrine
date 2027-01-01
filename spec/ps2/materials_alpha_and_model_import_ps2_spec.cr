require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/runner/runner"

describe "3D Materials, UV Tiling, Alpha Transparency & CC0 Model Importing (PS2 Hardware)" do
  it "synchronizes multi-material procedural models, scales UVs, resolves .png/.jpg/.obj/.glb assets, and renders cutout/glass/additive passes with zero faults" do
    ex_dir = File.expand_path("../../examples/advanced/11_procedural_3d_meshes_and_materials", __DIR__)
    ex_main = File.join(ex_dir, "main.cr")
    tmp_iso = File.join(Dir.tempdir, "citrine_ex11_spec_check.iso")
    begin
      Citrine::Runner.new.build_iso(ex_main, tmp_iso)
      File.exists?(tmp_iso).should be_true
      (File.size(tmp_iso) > 64 * 2048).should be_true
    ensure
      File.delete(tmp_iso) if File.exists?(tmp_iso)
    end

    cache_root = File.join(ex_dir, ".citrine", "cache").gsub('\\', '/').rstrip('/')
    tc = Citrine::Spec::Ps2TestCase.new("materials_uv_alpha_and_model_import_spec")
    tc.auto_test_harness = true
    tc.enable_r2_elf_audit
    Dir.glob("#{cache_root}/**/*.{cbt,cbm}").sort!.each do |f|
      norm = f.gsub('\\', '/')
      rel = norm[(cache_root.size + 1)..-1]
      tc.add_iso_file("assets/#{rel}", File.read(f).to_slice)
    end

    tc.source(<<-CR
      require "citrine"
      require "citrine/gl"

      Citrine.init_window(640, 448, "3D Materials & Model Import Spec")

      # 1. Verify Mesh#scale_uvs!, Mesh#translate! (with negative Float32 offsets) & BoundingBox#min/#max
      plane = Mesh.gen_plane(4.0_f32, 4.0_f32, 1, 1)
      plane.scale_uvs!(4.0_f32, 2.0_f32)
      plane.translate!(-1.5_f32, 0.75_f32, -0.5_f32)
      b_min = plane.bounds.min
      b_max = plane.bounds.max
      Test.assert(b_min.x > -3.6_f32 && b_min.x < -3.4_f32, "translate_neg_float_min_x")
      Test.assert(b_max.y > 0.7_f32 && b_max.y < 0.8_f32, "translate_pos_float_max_y")
      max_u = 0.0_f32
      max_v = 0.0_f32
      ti = 0
      while ti + 1 < plane.texcoords.size
        u = plane.texcoords[ti]
        v = plane.texcoords[ti + 1]
        max_u = u if u > max_u
        max_v = v if v > max_v
        ti += 2
      end
      Test.assert(max_u > 3.9_f32 && max_u < 4.1_f32, "uv_scale_u_4x")
      Test.assert(max_v > 1.9_f32 && max_v < 2.1_f32, "uv_scale_v_2x")

      # 2. Verify Model#initialize multi-material mesh.material_index synchronization
      m0 = Mesh.gen_cube(1.0_f32, 1.0_f32, 1.0_f32)
      m1 = Mesh.gen_cylinder(0.5_f32, 1.0_f32, 8)
      m2 = Mesh.gen_cone(0.6_f32, 0.8_f32, 8)
      mat0 = Material.from_color(Color::Red)
      mat1 = Material.from_color(Color::Green)
      mat2 = Material.from_color(Color::Blue)
      comp = Model.new("composite", [m0, m1, m2], [mat0, mat1, mat2], [0, 1, 2])
      Test.assert_equal(comp.meshes[0].material_index, 0, "multi_mat_slot_0")
      Test.assert_equal(comp.meshes[1].material_index, 1, "multi_mat_slot_1")
      Test.assert_equal(comp.meshes[2].material_index, 2, "multi_mat_slot_2")

      # 3. Verify Texture.load (.png & .jpg/.jpeg -> .cbt fallback) + Texture.create_rgba32
      tex_bricks = Texture.load("assets/textures/stone_bricks.png")
      tex_fence  = Texture.load("assets/textures/iron_fence_cutout.png")
      tex_jpg_fb = Texture.load("assets/textures/ornate_tile.jpg")
      tex_jpeg_fb = Texture.load("assets/textures/crystal_gem.jpeg")
      Test.assert(tex_bricks.valid? && tex_bricks.width == 128, "tex_bricks_png_loaded")
      Test.assert(tex_fence.valid? && tex_fence.width == 128, "tex_fence_cutout_loaded")
      Test.assert(tex_jpg_fb.valid? && tex_jpg_fb.width == 128, "tex_jpg_fallback_loaded")
      Test.assert(tex_jpeg_fb.valid? && tex_jpeg_fb.width == 128, "tex_jpeg_fallback_loaded")

      rgba_words = Array(UInt32).new(16 * 16, 0x48FFAA40_u32)
      tex_glass = Texture.create_rgba32(16, 16, rgba_words.to_unsafe, true)
      Test.assert(tex_glass.valid? && tex_glass.width == 16, "tex_rgba32_created")

      # 4. Verify Model.load (.obj + .mtl atlas & .glb models)
      mdl_chest  = Model.load("assets/models/chest_gold.obj")
      mdl_knight = Model.load("assets/models/knight.glb")
      mdl_sofa   = Model.load("assets/models/new_sofa.glb")
      Test.assert(mdl_chest.meshes.size >= 1 && mdl_chest.materials.size >= 1, "obj_chest_geometry_loaded")
      chest_tex = mdl_chest.materials[0].texture
      Test.assert(!chest_tex.nil? && chest_tex.not_nil!.valid?, "obj_chest_atlas_texture_bound")
      Test.assert(mdl_knight.meshes.size >= 1 && mdl_knight.materials.size >= 1, "glb_knight_loaded")
      knight_tex = mdl_knight.materials[0].texture
      Test.assert(!knight_tex.nil? && knight_tex.not_nil!.valid?, "glb_knight_embedded_texture_bound")
      Test.assert(mdl_sofa.meshes.size >= 1 && mdl_sofa.materials.size >= 1, "glb_sofa_loaded")

      # 5. Render Cutout + Translucent Glass + Additive passes across 12 frames with zero faults
      cut_mat = Material.new(texture: tex_fence, cull_mode: CullMode::None, blend_mode: BlendMode3D::Opaque, alpha_cutoff: 112)
      gls_mat = Material.new(texture: tex_glass, color: Color.new(120, 230, 255, 140), cull_mode: CullMode::Back, blend_mode: BlendMode3D::Alpha)
      add_mat = Material.new(texture: tex_bricks, color: Color.new(90, 200, 255, 160), cull_mode: CullMode::None, blend_mode: BlendMode3D::Additive, unlit: true)

      mdl_cut = Model.new("cut", [Mesh.gen_cube(1.5_f32, 1.5_f32, 1.5_f32)], [cut_mat], [0])
      mdl_gls = Model.new("gls", [Mesh.gen_sphere(1.0_f32, 10, 12)], [gls_mat], [0])
      mdl_add = Model.new("add", [Mesh.gen_torus(0.9_f32, 0.2_f32, 12, 10)], [add_mat], [0])

      cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 2.5_f32, 6.5_f32),
        target: Vector3.new(0.0_f32, 0.8_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 50.0_f32
      )
      pos_a = Vector3.new(-2.0_f32, 0.8_f32, 0.0_f32)
      pos_b = Vector3.new(0.0_f32, 0.8_f32, 0.0_f32)
      pos_c = Vector3.new(2.0_f32, 0.8_f32, 0.0_f32)

      f = 0
      while f < 12
        Citrine.begin_drawing
        Citrine.clear_background(Color.new(16, 22, 34, 255))
        Citrine.begin_mode_3d(cam)
        Citrine.draw_model(mdl_chest, pos_a, 0.5_f32, Color::White)
        Citrine.draw_model(mdl_cut, pos_a, 1.0_f32, Color::White)
        gls_mat.cull_mode = CullMode::Front
        Citrine.draw_model(mdl_gls, pos_b, 1.0_f32, Color::White)
        gls_mat.cull_mode = CullMode::Back
        Citrine.draw_model(mdl_gls, pos_b, 1.0_f32, Color::White)
        Citrine.draw_model(mdl_add, pos_c, 1.0_f32, Color::White)
        Citrine.end_mode_3d
        Citrine.end_drawing
        f += 1
      end
      Test.pass("all_3d_transparency_and_imported_model_passes_rendered")
    CR
    )

    res = tc.run_and_verify(timeout: 20.seconds)
    res.should_not_have_memory_faults
  end

  it "boots examples/advanced/11_procedural_3d_meshes_and_materials/main.cr cleanly on PS2 hardware across all 4 labs" do
    ex_dir = File.expand_path("../../examples/advanced/11_procedural_3d_meshes_and_materials", __DIR__)
    ex_main = File.join(ex_dir, "main.cr")
    cache_root = File.join(ex_dir, ".citrine", "cache").gsub('\\', '/').rstrip('/')

    tc = Citrine::Spec::Ps2TestCase.new("example_11_full_4_labs_boot")
    tc.target(ex_main)
    tc.enable_r2_elf_audit
    Dir.glob("#{cache_root}/**/*.{cbt,cbm}").sort!.each do |f|
      norm = f.gsub('\\', '/')
      rel = norm[(cache_root.size + 1)..-1]
      tc.add_iso_file("assets/#{rel}", File.read(f).to_slice)
    end

    res = tc.boot_pcsx2(timeout: 8.seconds)
    (tc.max_registers < 250_u8).should be_true
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults
  end
end
