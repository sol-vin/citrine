require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/runner/runner"

describe "Hardware GS 3D Fog Modes, R5900 Real-Time Raytracer & 64-Light Subsystem (PS2 Hardware)" do
  it "masters bootable ISOs for Showcases 28, 29, and 30 and verifies 6 GS fog modes, Fresnel raytracing, and 64-light dynamic + baked shadow shading on live PS2 EE" do
    ["28_hardware_3d_fog_showcase", "29_ps2_realtime_raytracer", "30_realtime_and_baked_lighting_lab"].each do |folder|
      ex_dir = File.expand_path("../../examples/advanced/#{folder}", __DIR__)
      ex_main = File.join(ex_dir, "main.cr")
      tmp_iso = File.join(Dir.tempdir, "citrine_#{folder}_spec.iso")
      begin
        Citrine::Runner.new.build_iso(ex_main, tmp_iso)
        File.exists?(tmp_iso).should be_true
        (File.size(tmp_iso) >= 32 * 2048).should be_true
      ensure
        File.delete(tmp_iso) if File.exists?(tmp_iso)
      end
    end

    tc = Citrine::Spec::Ps2TestCase.new("fog_raytracer_and_64_lighting_ps2_spec")
    tc.auto_test_harness = true
    tc.enable_r2_elf_audit

    tc.source(<<-CR
      require "citrine"
      require "citrine/draw3d"
      require "citrine/gl"
      require "citrine/raytracer"
      require "citrine/lighting"

      include Citrine

      Citrine.init_window(640, 448, "Fog, Raytracer & 64-Light Hardware Spec")

      cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 2.5_f32, 6.0_f32),
        target: Vector3.new(0.0_f32, 0.8_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 50.0_f32
      )

      # ------------------------------------------------------------------------
      # 1. Verify all 6 Hardware GS 3D Fog Modes (`GL_STATE_BSS_BASE = 0x002BE000`)
      # ------------------------------------------------------------------------
      fog_state_ptr = Pointer(Int32).new(0x002BE000_u64)
      fog_cube = Model.new("fog_cube", [Mesh.gen_cube(1.2_f32, 1.2_f32, 1.2_f32)], [Material.from_color(Color::White)], [0])

      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.begin_mode_3d(cam)

      GL.fog(true, Color.new(180, 190, 205, 255), 2.0_f32, 22.0_f32)
      Test.assert_equal(fog_state_ptr[22], 1, "gs_fog_enabled_radial")  # +0x58
      Test.assert_equal(fog_state_ptr[28], 0, "gs_fog_mode_0_radial")   # +0x70
      Citrine.draw_model(fog_cube, Vector3.new(0.0_f32, 0.6_f32, -4.0_f32), 1.0_f32, Color::White)

      GL.z_fog(true, Color.new(160, 180, 200, 255), 3.0_f32, 24.0_f32)
      Test.assert_equal(fog_state_ptr[28], 2, "gs_fog_mode_2_planar_z")
      Citrine.draw_model(fog_cube, Vector3.new(-1.5_f32, 0.6_f32, -6.0_f32), 1.0_f32, Color::White)

      GL.exp_fog(true, Color.new(150, 175, 195, 255), 0.075_f32)
      Test.assert_equal(fog_state_ptr[28], 3, "gs_fog_mode_3_exp")
      Citrine.draw_model(fog_cube, Vector3.new(1.5_f32, 0.6_f32, -8.0_f32), 1.0_f32, Color::White)

      GL.exp2_fog(true, Color.new(140, 170, 190, 255), 0.065_f32)
      Test.assert_equal(fog_state_ptr[28], 4, "gs_fog_mode_4_exp2")
      Citrine.draw_model(fog_cube, Vector3.new(0.0_f32, 0.6_f32, -10.0_f32), 1.0_f32, Color::White)

      GL.height_fog(true, Color.new(130, 190, 165, 255), 1.8_f32, -1.2_f32)
      Test.assert_equal(fog_state_ptr[28], 1, "gs_fog_mode_1_world_y")
      Citrine.draw_model(fog_cube, Vector3.new(0.0_f32, -0.4_f32, -5.0_f32), 1.0_f32, Color::White)

      GL.layered_fog(true, Color.new(175, 190, 210, 255), 3.0_f32, 26.0_f32, 1.5_f32, -1.5_f32)
      Test.assert_equal(fog_state_ptr[28], 5, "gs_fog_mode_5_layered")
      Citrine.draw_model(fog_cube, Vector3.new(0.0_f32, 0.2_f32, -7.0_f32), 1.0_f32, Color::White)

      Citrine.end_mode_3d
      # EndMode3D must automatically clear fog_enabled so 2D HUD draws unfogged!
      Test.assert_equal(fog_state_ptr[22], 0, "end_mode_3d_resets_fog_enabled")
      Citrine.end_drawing

      # ------------------------------------------------------------------------
      # 2. Verify Bare-Metal R5900 Real-Time Raytracer (`Citrine::Raytracer`)
      # ------------------------------------------------------------------------
      rt = Raytracer::Engine.new(96, 72, bilinear: true)
      rt.max_bounces = 2
      rt.shadow_mode = Raytracer::ShadowMode::Hard
      rt.set_sky(Color.new(18, 36, 82, 255), Color.new(165, 205, 245, 255))
      rt.set_floor(0.0_f32, 0.35_f32, Color.new(230, 225, 215, 255), Raytracer::FloorStyle::MarbleCheck)
      rt.add_sphere(Vector3.new(0.0_f32, 1.1_f32, 0.5_f32), 0.85_f32, Color.new(220, 245, 255, 255), 0.15_f32, Raytracer::MaterialKind::Glass, 1.52_f32)
      rt.add_sphere(Vector3.new(-1.4_f32, 1.0_f32, -1.5_f32), 0.95_f32, Color.new(245, 248, 255, 255), 0.88_f32, Raytracer::MaterialKind::Metallic)
      rt.add_box(Vector3.new(1.1_f32, 0.0_f32, -1.8_f32), Vector3.new(2.1_f32, 2.2_f32, -0.8_f32), Color.new(225, 80, 90, 255), 0.25_f32, Raytracer::MaterialKind::Diffuse)
      rt.add_directional_light(Vector3.new(0.45_f32, 0.82_f32, 0.35_f32), Color::White, 0.85_f32)
      rt.add_point_light(Vector3.new(2.0_f32, 2.8_f32, 2.2_f32), Color.new(255, 200, 110, 255), 1.35_f32, 16.0_f32)

      rays_full = rt.render!(cam, false)
      # 96 * 72 = 6912 primary rays + bounce & shadow rays > 10000
      Test.assert(rays_full > 9000, "raytracer_traces_primary_bounce_and_shadow_rays")
      center_px = rt.pixel_at(48, 36)
      sky_px = rt.pixel_at(48, 4)
      Test.assert((center_px & 0xFF000000_u32) == 0x80000000_u32, "raytracer_ps2_gs_0x80_alpha")
      Test.assert((center_px & 0x00FFFFFF_u32) != 0_u32, "raytracer_center_glass_non_black")
      Test.assert(center_px != sky_px, "raytracer_glass_differs_from_sky")

      rt.recon_mode = Raytracer::ReconMode::Checkerboard2x
      rays_cb = rt.render!(cam, true)
      Test.assert(rays_cb > 4000 && rays_cb < rays_full, "raytracer_checkerboard_halves_ray_load")

      # ------------------------------------------------------------------------
      # 3. Verify `Citrine::Lighting` 64-Light Engine, Culling & Shadow Baking
      # ------------------------------------------------------------------------
      floor_m = Lighting.gen_subdivided_plane(12.0_f32, 12.0_f32, 12, 12, 4.0_f32, 4.0_f32)
      floor_mdl = Model.new("lit_floor", [floor_m], [Material.from_color(Color::White)], [0])
      floor_tgt = Lighting::LitTarget.new(floor_mdl, Vector3.zero, 0.0_f32, 1.0_f32)

      pillar_m = Mesh.gen_cube(1.0_f32, 3.0_f32, 1.0_f32).translate!(0.0_f32, 1.5_f32, 0.0_f32)
      pillar_mdl = Model.new("lit_pillar", [pillar_m], [Material.from_color(Color::White)], [0])
      pillar_tgt = Lighting::LitTarget.new(pillar_mdl, Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 0.0_f32, 1.0_f32)

      targets = [floor_tgt, pillar_tgt]
      occs = [Lighting::Occluder.box(Vector3.new(-0.6_f32, 0.0_f32, -0.6_f32), Vector3.new(0.6_f32, 3.0_f32, 0.6_f32))]

      rig = Lighting::Rig.new
      rig.set_hemisphere(Color.new(25, 30, 45, 255), Color.new(12, 12, 18, 255))

      # Light 0: Static point light at (+2.5, 2.0, 0.0) casting a shadow across (-1.5, 0.0, 0.0) behind the central pillar!
      rig.add_point(Vector3.new(2.5_f32, 2.0_f32, 0.0_f32), Color.new(255, 220, 160, 255), 1.8_f32, 10.0_f32, static: true)

      # Fill remaining 63 custom colored lights up to MAX_LIGHTS = 64 (putting several far away at X = 45.0 to test AABB culling!)
      li = 1
      while li < 64
        if li < 16
          rig.add_spot(
            Vector3.new((li % 4).to_f32 * 2.0_f32 - 3.0_f32, 3.5_f32, -2.0_f32),
            Vector3.new(0.0_f32, -1.0_f32, 0.1_f32),
            Color.new(100, 210, 255, 255),
            1.1_f32, 8.0_f32, 14.0_f32, 26.0_f32, static: false
          )
        elsif li < 48
          rig.add_point(
            Vector3.new(((li % 8) - 4).to_f32 * 1.2_f32, 1.4_f32, ((li // 8) - 3).to_f32 * 1.2_f32),
            Color.new(255, 110, 190, 255),
            0.85_f32, 3.5_f32, static: false
          )
        else
          # Distant out-of-bounds lights that MUST be AABB-culled!
          rig.add_point(Vector3.new(45.0_f32, 2.0_f32, 45.0_f32), Color::Green, 1.0_f32, 2.5_f32, static: false)
        end
        li += 1
      end
      Test.assert_equal(rig.light_count, 64, "lighting_rig_holds_64_lights")
      Test.assert_equal(rig.active_light_count, 64, "lighting_rig_64_active")

      # Bake static Light 0 + central pillar occluder shadow onto subdivided floor!
      rig.bake!(targets, occs)
      bak = floor_tgt.submeshes[0].baked_rgb
      fverts = floor_m.vertices
      lit_side_luma = 0.0_f32
      shadow_side_luma = 999.0_f32
      vi = 0
      vc = floor_tgt.submeshes[0].vertex_count
      while vi < vc
        vx = fverts[vi * 3 + 0]
        vz = fverts[vi * 3 + 2]
        luma = bak[vi * 3 + 0] + bak[vi * 3 + 1] + bak[vi * 3 + 2]
        if vx > 1.2_f32 && vx < 2.6_f32 && vz.abs < 0.6_f32
          lit_side_luma = luma if luma > lit_side_luma
        elsif vx < -0.9_f32 && vx > -2.2_f32 && vz.abs < 0.35_f32
          shadow_side_luma = luma if luma < shadow_side_luma
        end
        vi += 1
      end
      Test.assert(lit_side_luma > shadow_side_luma * 2.2_f32, "baked_occluder_casts_dark_shadow")

      # Verify Realtime mode culls distant lights (`evaluated_pairs < total_pairs`)
      rig.mode = Lighting::ShadingMode::Realtime
      rig.apply!(targets, cam.position)
      Test.assert(rig.last_evaluated_pairs > 0 && rig.last_evaluated_pairs < rig.last_total_pairs, "aabb_light_culling_active")

      # Verify Baked mode takes 0 us steady-state after initial upload!
      rig.mode = Lighting::ShadingMode::Baked
      rig.apply!(targets, cam.position)
      rig.apply!(targets, cam.position)
      Test.assert_equal(rig.last_shade_us, 0, "baked_mode_zero_steady_state_cpu")

      # Verify Hybrid, CelToon, and Heatmap modes execute cleanly with zero steady-state heap churn!
      rig.mode = Lighting::ShadingMode::Hybrid
      rig.apply!(targets, cam.position)
      rig.mode = Lighting::ShadingMode::CelToon
      rig.apply!(targets, cam.position)
      rig.mode = Lighting::ShadingMode::Heatmap
      rig.apply!(targets, cam.position)

      rig.mode = Lighting::ShadingMode::Realtime
      GC.collect
      heap_before = Citrine.memory_stats
      iter = 0
      while iter < 8
        rt.render!(cam, true)
        rig.apply!(targets, cam.position)
        Citrine.begin_drawing
        rt.present(0, 0, 640, 448)
        Citrine.begin_mode_3d(cam)
        floor_tgt.draw
        pillar_tgt.draw
        Citrine.end_mode_3d
        Citrine.end_drawing
        iter += 1
      end
      heap_after = Citrine.memory_stats
      Test.assert_equal(heap_after, heap_before, "zero_steady_state_heap_churn")
    CR
    )

    result = tc.run_and_verify(timeout: 20.seconds)
    result.should_preserve_spram
    result.should_not_have_memory_faults
    result.should_verify_memory_map
  end

  it "boots Showcase 30 (64-Light Real-Time & Baked Lighting Lab) cleanly on live PS2 EE" do
    ex_dir = File.expand_path("../../examples/advanced/30_realtime_and_baked_lighting_lab", __DIR__)
    ex_main = File.join(ex_dir, "main.cr")
    cache_root = File.join(ex_dir, ".citrine", "cache").gsub('\\', '/').rstrip('/')

    tc = Citrine::Spec::Ps2TestCase.new("example_30_lighting_lab_boot")
    tc.target(ex_main)
    tc.enable_r2_elf_audit
    tc.enable_pine_telemetry
    Dir.glob("#{cache_root}/**/*.{cbt,cbm}").sort!.each do |f|
      norm = f.gsub('\\', '/')
      rel = norm[(cache_root.size + 1)..-1]
      tc.add_iso_file("assets/#{rel}", File.read(f).to_slice)
    end

    res = tc.boot_pcsx2(timeout: 8.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults
    res.should_advance_frames(3_u32)
  end
end
