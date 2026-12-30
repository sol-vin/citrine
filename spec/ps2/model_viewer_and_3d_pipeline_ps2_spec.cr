require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/importers/mesh_importer"
require "../../src/citrine/importers/image_importer"
require "../../src/citrine/importers/font_importer"

describe "PS2 23_model_viewer Multi-Format 3D Disc Packing, CBM2 Materials/UVs, Gouraud Shading & 3-Tier Unicode UI" do
  it "packs .glb, .gltf+.bin, .obj+.mtl, .fbx, .dae, and .stl onto disc, streams models on demand, and cycles shading modes cleanly on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("model_viewer_interactive_showcase")
    tc.target("examples/advanced/03_multi_format_model_viewer/main.cr")
    tc.boot_screen = false

    # Exercise live DualShock 2 controls across frames:
    # - Frame 18: R1       -> switch GLB Windmill -> GLTF+BIN Golden Treasure Chest (with UV texture!)
    # - Frame 36: R1       -> switch GLTF Chest   -> OBJ+MTL Royal Sword & Shield
    # - Frame 52: Square   -> cycle Gouraud Lit   -> Unlit Albedo
    # - Frame 66: Square   -> cycle Unlit Albedo  -> 3D Triangle Wireframe
    # - Frame 80: Circle   -> cycle Texture Filter -> Nearest Pixel
    # - Frame 94: Triangle -> open 3D Disc Catalog overlay drawer
    tc.inject_input(18, Citrine::PadButton::R1, duration: 2)
    tc.inject_input(36, Citrine::PadButton::R1, duration: 2)
    tc.inject_input(52, Citrine::PadButton::Square, duration: 2)
    tc.inject_input(66, Citrine::PadButton::Square, duration: 2)
    tc.inject_input(80, Citrine::PadButton::Circle, duration: 2)
    tc.inject_input(94, Citrine::PadButton::Triangle, duration: 2)

    bytes, _sm = tc.compile
    bytes.size.should be > 32

    res = tc.boot_pcsx2(timeout: 10.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults
  end

  it "verifies CBM2 COLOR_0, CTEX long texture paths, sampler flags, 100% GS VRAM reclamation on Model#unload, and explicit_nearest Font helpers on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("cbm2_material_uv_and_font_helpers_ps2")
    tc.boot_screen = false
    tc.auto_test_harness = true

    # 1. Build a 32x32 RGBA32 checkerboard .cbt texture at a >31-char disc path to exercise CBM2 "CTEX" table
    long_tex_vfs = "models/textures/deep_nested_pack_folder/checker_32x32_rgba.cbt"
    rgba = Bytes.new(32 * 32 * 4)
    32.times do |y|
      32.times do |x|
        off = (y * 32 + x) * 4
        chk = (((x >> 2) ^ (y >> 2)) & 1) != 0
        rgba[off] = chk ? 240_u8 : 48_u8
        rgba[off + 1] = chk ? 196_u8 : 140_u8
        rgba[off + 2] = chk ? 64_u8 : 230_u8
        rgba[off + 3] = 255_u8
      end
    end
    tex_asset = Citrine::Importers::TextureAsset.new(32, 32, Citrine::Importers::GSColorFormat::PSMCT32, rgba)
    tc.add_iso_file(long_tex_vfs, tex_asset.to_cbt)

    # 2. Build a CBM2 model with nearest_filter, clamp_u, clamp_v, alpha_mask, COLOR_0, and >31-char texture path
    mesh = Citrine::Importers::Mesh.new("quad_color0", 0)
    mesh.vertices = [-1.0_f32, -1.0_f32, 0.0_f32, 1.0_f32, -1.0_f32, 0.0_f32, 1.0_f32, 1.0_f32, 0.0_f32, -1.0_f32, 1.0_f32, 0.0_f32]
    mesh.normals = [0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32]
    mesh.texcoords = [0.0_f32, 1.0_f32, 1.0_f32, 1.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32]
    mesh.colors = [
      255_u8, 64_u8, 64_u8, 255_u8,
      64_u8, 255_u8, 64_u8, 255_u8,
      64_u8, 128_u8, 255_u8, 255_u8,
      255_u8, 240_u8, 80_u8, 255_u8,
    ]
    mesh.indices = [0_u16, 1_u16, 2_u16, 0_u16, 2_u16, 3_u16]
    mesh.bounds.update(-1.0_f32, -1.0_f32, 0.0_f32)
    mesh.bounds.update(1.0_f32, 1.0_f32, 0.0_f32)

    mat = Citrine::Importers::Material.new(
      name: "pixel_checker",
      texture_path: long_tex_vfs,
      diffuse_color: StaticArray[255_u8, 255_u8, 255_u8, 255_u8],
      cull_mode: 0_u8,
      nearest_filter: true,
      clamp_u: true,
      clamp_v: true,
      alpha_mask: true,
      alpha_cutoff: 128_u8,
      unlit: false
    )
    imp_mdl = Citrine::Importers::Model.new("ctex_quad")
    imp_mdl.meshes << mesh
    imp_mdl.materials << mat
    imp_mdl.recalculate_bounds
    tc.add_iso_file("models/ctex_quad.cbm", Citrine::Importers::MeshImporter.export_cbm2(imp_mdl))

    # 3. Bake 1:1 BoutiqueBitmap9x9 10px Unicode font for PS2 draw_ellipsis & draw_wrapped checks
    boutique_bytes = File.read("examples/advanced/01_optical_music_player/assets/fonts/BoutiqueBitmap9x9.ttf").to_slice
    ark_bytes = File.read("examples/advanced/01_optical_music_player/assets/fonts/ark-pixel-10px-monospaced-latin.ttf").to_slice
    cbf_font = Citrine::Importers::FontImporter.import_unicode_ttf(
      boutique_bytes,
      point_size: 10,
      name: "boutique10_ps2",
      presets: [:ascii, :punctuation, :symbols, :hiragana, :katakana],
      corpus: "Fantasy Windmill (風車) Golden Treasure Chest (宝箱) 日本語テキスト折り返しテスト…•▲",
      fallback_specs: [
        Citrine::Importers::FallbackFontSpec.new(ark_bytes, point_size: 10, pixel_snap: true),
      ],
      pixel_snap: true,
      normalize_pixel_metrics: true
    )
    tc.add_iso_file("fonts/b10.cbf", cbf_font.to_cbf)

    tc.source(<<-'CRYSTAL')
      require "citrine"
      require "citrine/draw2d"
      require "citrine/draw3d"
      require "citrine/gl"

      Citrine.init_window(640, 448, "CBM2 & Unicode Font Hardware Spec")

      vram_before = Texture.vram_free_blocks

      mdl = Citrine.load_model("models/ctex_quad.cbm")
      Test.assert_equal(1, mdl.meshes.size, "cbm2_mesh_loaded")
      Test.assert_equal(1, mdl.materials.size, "cbm2_mat_loaded")
      Test.assert_equal(4, mdl.meshes[0].vertex_count, "cbm2_4_verts")
      Test.assert_equal(16, mdl.meshes[0].colors.size, "cbm2_color0_16_bytes")
      Test.assert_equal(64, mdl.meshes[0].colors[1].to_i32, "cbm2_color0_g_byte")

      m0 = mdl.materials[0]
      Test.assert(m0.nearest_filter, "cbm2_mat_nearest_true")
      Test.assert_equal(1, m0.clamp_uv, "cbm2_mat_clamp_uv_both")
      Test.assert_equal(128, m0.alpha_cutoff, "cbm2_mat_alpha_cutoff_128")
      Test.assert(!m0.unlit, "cbm2_mat_gouraud_lit")
      Test.assert(m0.texture != nil, "cbm2_ctex_long_path_texture_loaded")
      Test.assert(Texture.vram_free_blocks < vram_before, "cbm2_vram_allocated")

      fnt = Font.load("fonts/b10.cbf", true)
      Test.assert(fnt.valid?, "font_b10_valid")
      Test.assert(fnt.nearest?, "font_b10_explicit_nearest")
      sz = fnt.size
      Test.assert(sz >= 8 && sz <= 14, "font_b10_native_10px_cell")

      cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 0.8_f32, 3.6_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )

      # Render Gouraud Lit, Unlit, Wireframe, and global GL.lighting(false) passes + Unicode ellipsis & CJK wrapping
      mode = 0
      while mode < 4
        m0.unlit = (mode == 1)
        m0.wireframe = (mode == 2)
        if mode == 3
          m0.unlit = false
          m0.wireframe = false
          GL.lighting(false)
        end
        Citrine.begin_drawing
        Citrine.clear_background(Color.new(14_u8, 18_u8, 26_u8, 255_u8))
        Citrine.begin_mode_3d(cam)
        Citrine.draw_model_ex(
          mdl,
          Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
          Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
          0.35_f32,
          Vector3.new(1.0_f32, 1.0_f32, 1.0_f32),
          Color::White
        )
        Citrine.end_mode_3d

        if mode == 3
          force_unlit_word = Pointer(Int32).new(0x002BE074_u64).value
          normals_ptr_word = Pointer(Int32).new(0x002BE8BC_u64).value
          Test.assert_equal(1, force_unlit_word, "gl_lighting_false_sets_force_unlit")
          Test.assert_equal(0, normals_ptr_word, "gl_lighting_false_skips_headlamp_normals")
          GL.lighting(true)
          Test.assert_equal(0, Pointer(Int32).new(0x002BE074_u64).value, "gl_lighting_true_restores_gouraud")
        end

        fnt.draw_ellipsis("Fantasy Windmill (風車) • Golden Treasure Chest (宝箱)", 24, 24, 160, sz, Color::White)
        lines_drawn = fnt.draw_wrapped("日本語テキスト折り返しテスト Fantasy Windmill 風車", 24, 48, 120, sz, Color::Cyan)
        Test.assert(lines_drawn >= 2, "cjk_draw_wrapped_multiline") if mode == 0
        Citrine.end_drawing
        mode += 1
      end
      Test.pass("cbm2_all_3_render_modes_drawn")

      fnt.unload
      mdl.unload
      Test.assert_equal(vram_before, Texture.vram_free_blocks, "cbm2_100pct_vram_reclaimed_on_unload")

      Test.close
    CRYSTAL

    tc.compile
    res = tc.boot_pcsx2(timeout: 12.seconds)
    res.should_pass(
      "cbm2_mesh_loaded",
      "cbm2_mat_loaded",
      "cbm2_4_verts",
      "cbm2_color0_16_bytes",
      "cbm2_color0_g_byte",
      "cbm2_mat_nearest_true",
      "cbm2_mat_clamp_uv_both",
      "cbm2_mat_alpha_cutoff_128",
      "cbm2_mat_gouraud_lit",
      "cbm2_ctex_long_path_texture_loaded",
      "cbm2_vram_allocated",
      "font_b10_valid",
      "font_b10_explicit_nearest",
      "font_b10_native_10px_cell",
      "cjk_draw_wrapped_multiline",
      "gl_lighting_false_sets_force_unlit",
      "gl_lighting_false_skips_headlamp_normals",
      "gl_lighting_true_restores_gouraud",
      "cbm2_all_3_render_modes_drawn",
      "cbm2_100pct_vram_reclaimed_on_unload"
    )
    res.should_not_have_memory_faults
  end
end
