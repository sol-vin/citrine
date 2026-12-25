require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/importers/image_importer"
require "../../src/citrine/importers/mesh_importer"
require "../../src/citrine/importers/font_importer"
require "../../src/citrine/importers/sound_importer"
require "../../src/citrine/importers/cas_encoder"
require "../../src/citrine/importers/cvf_encoder"

describe "PS2 Hardware Execution: GS VRAM Textures, CBM2 3D Models, CBF1 Fonts, SPU2 .VAG/.CAS, & CVF1 VideoStream" do
  it "streams .cbt textures, multi-mesh textured .cbm models, .cbf fonts, .vag SFX, .cas music, and .cvf video on PS2 hardware" do
    # 1. Build genuine 64x64 PSMT8 .cbt textures (`hero.cbt` and `crate.cbt`)
    pal = Bytes.new(1024, 0_u8)
    256.times do |i|
      pal[i * 4] = (i & 0xFF).to_u8
      pal[i * 4 + 1] = ((255 - i) & 0xFF).to_u8
      pal[i * 4 + 2] = ((i * 5) & 0xFF).to_u8
      pal[i * 4 + 3] = i == 0 ? 0_u8 : 255_u8
    end
    pix_hero = Bytes.new(64 * 64) { |i| ((i % 255) + 1).to_u8 }
    hero_tex_asset = Citrine::Importers::TextureAsset.new(64, 64, Citrine::Importers::GSColorFormat::PSMT8, pix_hero, pal)
    hero_cbt = Citrine::Importers::ImageImporter.export_cbt(hero_tex_asset)

    pix_crate = Bytes.new(32 * 32) { |i| (((i * 3) % 255) + 1).to_u8 }
    crate_tex_asset = Citrine::Importers::TextureAsset.new(32, 32, Citrine::Importers::GSColorFormat::PSMT8, pix_crate, pal)
    crate_cbt = Citrine::Importers::ImageImporter.export_cbt(crate_tex_asset)

    # 2. Build genuine 2-mesh textured CBM2 3D model (`models/building.cbm`) referencing `textures/crate.cbt`
    imp_model = Citrine::Importers::Model.new("building")
    imp_model.materials << Citrine::Importers::Material.new(
      name: "crate_mat",
      texture_path: "textures/crate.cbt",
      diffuse_color: StaticArray[255_u8, 240_u8, 220_u8, 255_u8]
    )
    imp_model.materials << Citrine::Importers::Material.new(
      name: "roof_mat",
      texture_path: "",
      diffuse_color: StaticArray[220_u8, 60_u8, 60_u8, 255_u8]
    )

    m0 = Citrine::Importers::Mesh.new("walls", 0)
    [
      {-1.0_f32, -1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32},
      {1.0_f32, -1.0_f32, 0.0_f32, 1.0_f32, 1.0_f32},
      {1.0_f32, 1.0_f32, 0.0_f32, 1.0_f32, 0.0_f32},
      {-1.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32},
    ].each do |(vx, vy, vz, u, v)|
      m0.vertices << vx << vy << vz
      m0.normals << 0.0_f32 << 0.0_f32 << 1.0_f32
      m0.texcoords << u << v
      m0.bounds.update(vx, vy, vz)
    end
    m0.indices << 0_u16 << 1_u16 << 2_u16 << 0_u16 << 2_u16 << 3_u16

    m1 = Citrine::Importers::Mesh.new("roof", 1)
    [
      {-1.2_f32, 1.0_f32, 0.0_f32},
      {1.2_f32, 1.0_f32, 0.0_f32},
      {0.0_f32, 2.0_f32, 0.0_f32},
    ].each do |(vx, vy, vz)|
      m1.vertices << vx << vy << vz
      m1.normals << 0.0_f32 << 1.0_f32 << 0.0_f32
      m1.texcoords << 0.5_f32 << 0.5_f32
      m1.bounds.update(vx, vy, vz)
    end
    m1.indices << 0_u16 << 1_u16 << 2_u16

    imp_model.meshes << m0 << m1
    imp_model.recalculate_bounds
    building_cbm = Citrine::Importers::MeshImporter.export_cbm2(imp_model)

    # 3. Build genuine CBF1 256x256 bitmap font (`fonts/hud.cbf`)
    bf = Citrine::Importers::BitmapFont.new("hud", 16, 256, 256)
    (32..90).each_with_index do |code, idx|
      gx = (idx % 16) * 16
      gy = (idx // 16) * 16
      bf.glyphs[code] = Citrine::Importers::GlyphMetric.new(
        char_code: code,
        u0: gx.to_f32 / 256.0_f32,
        v0: gy.to_f32 / 256.0_f32,
        u1: (gx + 12).to_f32 / 256.0_f32,
        v1: (gy + 16).to_f32 / 256.0_f32,
        width: 12,
        height: 16,
        x_offset: 0,
        y_offset: 0,
        x_advance: 10
      )
      16.times do |py|
        12.times do |px|
          bf.atlas_pixels[(gy + py) * 256 + gx + px] = 220_u8
        end
      end
    end
    hud_cbf = Citrine::Importers::FontImporter.export_cbf(bf)

    # 4. Build genuine SPU2 .vag SFX (`sfx/laser.vag`) and .cas music stream (`music/theme.cas`)
    pcm_sfx = Array(Int16).new(4410) { |i| (((i * 97) % 20000) - 10000).to_i16 }
    sfx_asset = Citrine::Importers::SoundAsset.new(22050, 1, 16, pcm_sfx)
    laser_vag = Citrine::Importers::SoundImporter.to_vag(sfx_asset, "laser", loop_audio: false)

    pcm_mus = Array(Int16).new(24000) { |i| (((i * 43) % 14000) - 7000).to_i16 }
    mus_asset = Citrine::Importers::SoundAsset.new(24000, 1, 16, pcm_mus)
    theme_cas = Citrine::Importers::CasEncoder.encode(mus_asset)

    # 5. Build genuine 8-frame 64x64 CVF1 video + ADPCM soundtrack (`fmv/intro.cvf`)
    cvf_frames = Array(Citrine::Importers::TextureAsset).new
    8.times do |fi|
      f_pix = Bytes.new(64 * 64) { |pi| (((pi + fi * 19) % 255) + 1).to_u8 }
      cvf_frames << Citrine::Importers::TextureAsset.new(64, 64, Citrine::Importers::GSColorFormat::PSMT8, f_pix, pal)
    end
    intro_cvf = Citrine::Importers::CvfEncoder.encode(cvf_frames, fps: 15, sound: sfx_asset, loop_video: false)

    tc = Citrine::Spec::Ps2TestCase.new("disc_assets_and_video")
    tc.auto_test_harness = true
    tc.pack_extra = true
    tc.add_iso_file("textures/hero.cbt", hero_cbt)
    tc.add_iso_file("textures/crate.cbt", crate_cbt)
    tc.add_iso_file("models/building.cbm", building_cbm)
    tc.add_iso_file("fonts/hud.cbf", hud_cbf)
    tc.add_iso_file("sfx/laser.vag", laser_vag)
    tc.add_iso_file("music/theme.cas", theme_cas)
    tc.add_iso_file("fmv/intro.cvf", intro_cvf)

    tc.source <<-CR
      require "citrine/assets"

      Citrine.init_window(640, 448, "Asset & Video Stream Hardware Spec")

      # 1. GS VRAM Texture Pool (`TBP 8960..16383`) upload, query, draw, and full VRAM reclamation!
      free_initial = Texture.vram_free_blocks
      Test.assert_equal(7424, free_initial, "gs_vram_pool_initial_7424_blocks")

      hero = Texture.load("textures/hero.cbt")
      Test.assert(hero.valid?, "hero_cbt_loaded_valid")
      Test.assert_equal(64, hero.width, "hero_cbt_width_64")
      Test.assert_equal(64, hero.height, "hero_cbt_height_64")
      Test.assert(hero.tbp0 >= 8960, "hero_cbt_tbp0_in_pool")
      Test.assert(hero.cbp > hero.tbp0, "hero_cbt_clut_cbp_allocated")
      Test.assert(Texture.vram_free_blocks < free_initial, "gs_vram_blocks_allocated")

      # 2. Multi-mesh CBM2 3D Model + auto-loaded `textures/crate.cbt` material!
      free_before_mdl = Texture.vram_free_blocks
      bldg = Model.load("models/building.cbm")
      Test.assert_equal(2, bldg.meshes.size, "cbm2_two_submeshes_loaded")
      Test.assert_equal(2, bldg.materials.size, "cbm2_two_materials_loaded")
      Test.assert_equal(4, bldg.meshes[0].vertex_count, "cbm2_mesh0_4_verts")
      Test.assert_equal(2, bldg.meshes[0].triangle_count, "cbm2_mesh0_2_tris")
      Test.assert_equal(1, bldg.meshes[1].triangle_count, "cbm2_mesh1_1_tri")
      Test.assert(Texture.vram_free_blocks < free_before_mdl, "cbm2_material_texture_uploaded")

      # 3. CBF1 Runtime Bitmap Font (`fonts/hud.cbf`)
      hud_font = Font.load("fonts/hud.cbf")
      Test.assert(hud_font.valid?, "cbf1_font_loaded_valid")
      Test.assert_equal(256, hud_font.atlas_width, "cbf1_atlas_256w")
      Test.assert(hud_font.measure("CITRINE", 16) > 40, "cbf1_measure_positive")

      # Render a full frame exercising 2D textured sprites, rotated sprites, CBF1 font quads, and 3D textured CBM2 model!
      cam = Camera3D.new(Vector3.new(0.0_f32, 2.0_f32, 6.0_f32), Vector3.new(0.0_f32, 0.5_f32, 0.0_f32))
      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.begin_mode_3d(cam)
      bldg.draw(Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Color::White)
      bldg.draw_ex(Vector3.new(2.0_f32, 0.0_f32, 0.0_f32), Vector3.new(0.0_f32, 1.0_f32, 0.0_f32), 45.0_f32, Vector3.new(1.0_f32, 1.0_f32, 1.0_f32), Color::White)
      Citrine.end_mode_3d
      hero.draw(32, 32, Color::White)
      Citrine.draw_texture_pro(hero.handle, 0, 0, 64, 64, 140, 60, 64, 64, 30.0_f32, 32.0_f32, 32.0_f32, Color::White, 0_u8)
      hud_font.draw("CITRINE PS2", 20, 20, 16, Color::Yellow)
      Citrine.end_drawing
      Test.pass("gs_2d_3d_font_frame_rendered")

      hud_font.unload
      bldg.unload
      hero.unload
      Test.assert_equal(free_initial, Texture.vram_free_blocks, "gs_vram_100pct_reclaimed_after_unload")

      # 4. Dynamic SPU2 `.vag` SFX upload + SPU2 RAM accounting + path-based `.cas` stream!
      spu_free_init = Citrine.free_memory
      Test.assert_equal(1_949_696, spu_free_init, "spu2_pool_initial_1949696_bytes")

      laser = Audio::Sound.load("sfx/laser.vag")
      Test.assert(laser.valid?, "spu2_vag_loaded_valid")
      Test.assert(Citrine.free_memory < spu_free_init, "spu2_vag_allocated_sound_ram")
      laser.play
      laser.stop
      laser.unload
      Test.assert_equal(spu_free_init, Citrine.free_memory, "spu2_pool_reclaimed_on_unload")

      Citrine.play_sound("music/theme.cas")
      Citrine.stop_cdda
      Test.pass("cas_arbitrary_path_stream_triggered")

      # 5. Scoped `Citrine::Assets` cache lifecycle
      scoped_tex = Assets.texture("textures/hero.cbt", :zone_alpha)
      Test.assert(scoped_tex.valid?, "assets_scoped_texture_loaded")
      Test.assert_equal(1, Assets.unload_scope(:zone_alpha), "assets_unload_scope_count_1")
      Test.assert_equal(free_initial, Texture.vram_free_blocks, "assets_unload_scope_freed_vram")

      # 6. `Citrine::VideoStream` (`CVF1` `.cvf`) playback, seeking, & zero-leak frame streaming!
      vid = VideoStream.open("fmv/intro.cvf")
      Test.assert(vid.valid?, "cvf1_video_opened_valid")
      Test.assert_equal(64, vid.width, "cvf1_video_width_64")
      Test.assert_equal(64, vid.height, "cvf1_video_height_64")
      Test.assert_equal(8, vid.frame_count, "cvf1_video_8_frames")
      Test.assert(vid.play, "cvf1_video_play_started")

      GC.collect
      heap_before_stream = GC.stats.heap_size

      step_i = 0
      while step_i < 10
        vid.update(0.08_f32)
        Citrine.begin_drawing
        vid.draw(0, 0, 640, 448)
        Citrine.end_drawing
        step_i += 1
      end
      Test.assert(vid.finished?, "cvf1_video_reached_eof")
      Test.assert_equal(7, vid.current_frame, "cvf1_video_last_frame_7")

      Test.assert(vid.seek_frame(3), "cvf1_seek_frame_3")
      Test.assert_equal(3, vid.current_frame, "cvf1_current_frame_is_3")

      GC.collect
      heap_after_stream = GC.stats.heap_size
      Test.assert(heap_after_stream <= heap_before_stream + 256, "cvf1_zero_per_frame_heap_growth")

      vid.close
      Test.assert_equal(free_initial, Texture.vram_free_blocks, "cvf1_close_reclaimed_gs_vram")
    CR

    tc.run_and_verify(timeout: 30.seconds)
  end
end
