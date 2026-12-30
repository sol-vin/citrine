require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine::FPS Callback-Driven Controller, Multi-Port & Hardware GS Split-Screen Suite" do
  it "executes Proc/&block callbacks, ceiling-checked crouch/sprint, per-player trigger isolation, GS sub-viewports, and 0-byte heap churn on PCSX2" do
    tc = Citrine::Spec::Ps2TestCase.new("fps_callbacks_and_splitscreen_ps2")
    tc.auto_test_harness = true
    tc.enable_pine_telemetry
    tc.source(<<-CR
      require "citrine"
      require "citrine/fps"

      Citrine.boot_screen(false)
      Citrine.init_window(640, 448, "FPS Callbacks & Split-Screen Spec")

      # Freeze post-init Tier-1 Scratch watermark
      Citrine.begin_drawing
      Citrine.clear_background(Color::BLACK)
      Citrine.end_drawing

      world = Citrine::Collision3D::CollisionWorld3D.new(32, 0)
      # Floor at y <= 0, wall at z = -4.0, low ceiling tunnel at x in [5..9], y in [1.35..2.0]
      world.add_aabb(Vector3.new(0.0_f32, -0.5_f32, 0.0_f32), Vector3.new(25.0_f32, 0.5_f32, 25.0_f32))
      world.add_aabb(Vector3.new(0.0_f32, 1.5_f32, -4.0_f32), Vector3.new(3.0_f32, 2.0_f32, 0.4_f32))
      world.add_aabb(Vector3.new(7.0_f32, 1.68_f32, 0.0_f32), Vector3.new(2.0_f32, 0.32_f32, 2.0_f32))

      # Two distinct triggers (ID 101 at (-6, 1, 0), ID 102 at (+12, 1, 0)) + one interact target (ID 55 at (0, 1.6, -1.5))
      world.add_aabb(Vector3.new(-6.0_f32, 1.0_f32, 0.0_f32), Vector3.new(1.5_f32, 1.5_f32, 1.5_f32), is_trigger: true, user_id: 101)
      world.add_aabb(Vector3.new(12.0_f32, 1.0_f32, 0.0_f32), Vector3.new(1.5_f32, 1.5_f32, 1.5_f32), is_trigger: true, user_id: 102)
      world.add_aabb(
        Vector3.new(0.0_f32, 1.6_f32, -1.5_f32),
        Vector3.new(0.5_f32, 0.5_f32, 0.5_f32),
        layer: Citrine::Collision3D::LAYER_INTERACT,
        is_trigger: false,
        user_id: 55
      )

      rig = Citrine::FPS::SplitScreenRig.new(Citrine::FPS::SplitLayout::Quad4P, 640, 448)
      p0 = rig.add_player(Vector3.new(0.0_f32, 0.92_f32, 0.0_f32), 0.0_f32, 0.0_f32, port: 0, use_keyboard_mouse: false)
      p1 = rig.add_player(Vector3.new(-6.0_f32, 0.92_f32, 0.0_f32), 0.0_f32, 0.0_f32, port: 1, use_keyboard_mouse: false)
      p2 = rig.add_player(Vector3.new(12.0_f32, 0.92_f32, 0.0_f32), 0.0_f32, 0.0_f32, port: 2, use_keyboard_mouse: false)
      p3 = rig.add_player(Vector3.new(0.0_f32, 0.92_f32, 6.0_f32), 0.0_f32, 0.0_f32, port: -2, use_keyboard_mouse: false)
      rig.enable_player_collision!(world)

      # Verify 4P Quad viewport partition
      Test.assert_equal(0, p0.viewport.x, "p0_vp_x")
      Test.assert_equal(0, p0.viewport.y, "p0_vp_y")
      Test.assert_equal(320, p0.viewport.width, "p0_vp_w")
      Test.assert_equal(224, p0.viewport.height, "p0_vp_h")
      Test.assert_equal(320, p3.viewport.x, "p3_vp_x")
      Test.assert_equal(224, p3.viewport.y, "p3_vp_y")

      jump_fires = 0
      land_fires = 0
      step_fires = 0
      wall_fires = 0
      crouch_changes = 0
      sprint_changes = 0
      focus_enters = 0
      primary_hits = 0
      p1_trig_entered = 0
      p2_trig_entered = 0
      cam_mod_calls = 0

      p0.jump_enabled = true
      p0.sprint_enabled = true
      p0.crouch_enabled = true
      p0.footstep_interval = 0.05_f32

      script_phase = 0
      p0.input_provider do |_c, _dt|
        if script_phase == 0
          # Frame 0: grounded settle + gaze at ID 55 + primary interact
          Citrine::FPS::FPSInputSample.new(primary_pressed: true)
        elsif script_phase == 1
          # Frame 1: sprint forward into wall & trigger footstep
          Citrine::FPS::FPSInputSample.new(move_fwd: 1.0_f32, sprint_down: true)
        elsif script_phase == 2
          # Frame 2: jump!
          Citrine::FPS::FPSInputSample.new(jump_pressed: true, jump_down: true)
        elsif script_phase == 3
          # Frame 3: crouch held
          Citrine::FPS::FPSInputSample.new(crouch_down: true, crouch_pressed: true)
        else
          Citrine::FPS::FPSInputSample.new
        end
      end

      # Also verify property getter & Proc assignment coexist with `&block` syntax!
      Test.assert(!p0.input_provider.nil?, "input_provider_getter_works")

      p0.on_jump { |_c| jump_fires += 1 }
      p0.on_land { |_c, _spd| land_fires += 1 }
      p0.on_footstep { |_c, _foot| step_fires += 1 }
      p0.on_wall_hit { |_c, _n, _spd| wall_fires += 1 }
      p0.on_crouch_change { |_c, _state| crouch_changes += 1 }
      p0.on_sprint_change { |_c, _state| sprint_changes += 1 }
      p0.on_focus_enter { |_c, hit| focus_enters += 1 if hit.user_id == 55 }
      p0.on_primary_interact { |_c, hit| primary_hits += 1 if hit.hit && hit.user_id == 55 }
      p0.camera_modifier do |_c, cam|
        cam_mod_calls += 1
        Camera3D.new(Vector3.new(cam.position.x, cam.position.y + 0.05_f32, cam.position.z), cam.target, cam.up, cam.fovy)
      end

      p1.on_trigger_enter { |_c, uid, _ci| p1_trig_entered = uid }
      p2.on_trigger_enter { |_c, uid, _ci| p2_trig_entered = uid }

      # Step 0: settle on floor, focus ID 55, fire primary interact, and isolate P1 (101) vs P2 (102) triggers!
      script_phase = 0
      rig.step(world, 0.016667_f32)
      Test.assert(p0.on_floor, "p0_settled_on_floor")
      Test.assert_equal(55, p0.focused_user_id, "p0_focused_target_55")
      Test.assert_equal(1, focus_enters, "on_focus_enter_fired")
      Test.assert_equal(1, primary_hits, "on_primary_interact_fired")
      Test.assert_equal(101, p1_trig_entered, "p1_isolated_trigger_101")
      Test.assert_equal(102, p2_trig_entered, "p2_isolated_trigger_102")
      Test.assert(p1.trigger_active?(101) && !p1.trigger_active?(102), "p1_trigger_bitset_isolated")
      Test.assert(p2.trigger_active?(102) && !p2.trigger_active?(101), "p2_trigger_bitset_isolated")

      # Step 1: sprint forward across floor into wall at z = -4.0 & trigger footstep + wall hit
      p0.position = Vector3.new(0.0_f32, 0.915_f32, -1.80_f32)
      script_phase = 1
      12.times { rig.step(world, 0.03_f32) }
      Test.assert(sprint_changes >= 1, "on_sprint_change_fired")
      Test.assert(step_fires >= 1, "on_footstep_fired")
      Test.assert(wall_fires >= 1, "on_wall_hit_fired")

      # Step 2: jump & land
      script_phase = 2
      rig.step(world, 0.016667_f32)
      Test.assert_equal(1, jump_fires, "on_jump_fired")
      script_phase = 4
      45.times { rig.step(world, 0.025_f32) }
      Test.assert(p0.on_floor, "p0_landed_back_on_floor")
      Test.assert(land_fires >= 1, "on_land_fired")

      # Step 3: crouch under low tunnel at (7, y, 0) -> releasing crouch stays crouched until clear!
      p0.position = Vector3.new(7.0_f32, 0.915_f32, 0.0_f32)
      script_phase = 3
      rig.step(world, 0.016667_f32)
      Test.assert(p0.crouching, "p0_entered_crouch")
      script_phase = 4
      rig.step(world, 0.016667_f32)
      Test.assert(p0.crouching, "p0_stays_crouched_under_low_ceiling")
      p0.position = Vector3.new(0.0_f32, 0.53_f32, 2.0_f32)
      rig.step(world, 0.016667_f32)
      Test.assert(!p0.crouching, "p0_stands_up_once_ceiling_clears")
      Test.assert_equal(2, crouch_changes, "crouch_enter_and_exit_callbacks")

      # Step 4: Verify hardware GS SetViewport SPRAM state & SplitScreenRig rendering
      rig.on_render_scene_3d do |_viewer, _cam, _vp|
        Citrine.draw_cube(0.0_f32, 0.5_f32, -2.0_f32, 1.0_f32, 1.0_f32, 1.0_f32, Color::ORANGE)
      end
      rig.on_render_player_hud do |viewer, vp|
        Citrine.draw_rectangle(vp.x + 2, vp.y + 2, 16, 8, Color::CYAN)
        _ = viewer.player_index
      end

      Citrine.begin_drawing
      Citrine.clear_background(Color::BLACK)
      Citrine.set_viewport(320, 224, 320, 224)
      Test.assert_equal(1_u32, Pointer(UInt32).new(0x70000160)[0], "vp_active_flag_set")
      Test.assert_equal(480_u32, Pointer(UInt32).new(0x70000174)[0], "vp_cx_480")
      Test.assert_equal(336_u32, Pointer(UInt32).new(0x70000178)[0], "vp_cy_336")
      rig.render
      Test.assert_equal(0_u32, Pointer(UInt32).new(0x70000160)[0], "rig_render_resets_viewport_after")
      Citrine.end_drawing
      Test.assert(cam_mod_calls >= 1, "camera_modifier_called_on_render")

      # Step 5: Verify ZERO Managed Heap allocations per frame across 10 full 4-player SplitScreenRig steps!
      GC.collect
      alloc_before = Pointer(UInt32).new(0x70000060)[0] # SPRAM_GC_ALLOC_SINCE
      m = 0
      while m < 10
        rig.step(world, 0.016667_f32)
        _c0 = p0.camera
        _c1 = p1.camera
        _c2 = p2.camera
        _c3 = p3.camera
        m += 1
      end
      alloc_after = Pointer(UInt32).new(0x70000060)[0]
      Test.assert_equal(alloc_before, alloc_after, "zero_heap_bytes_across_4p_splitscreen_callback_steps")

      world.free!
    CR
    )

    res = tc.run_and_verify(timeout: 20.seconds)
    res.should_not_have_memory_faults
  end
end
