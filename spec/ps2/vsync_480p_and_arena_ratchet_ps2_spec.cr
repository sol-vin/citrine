require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 V-Blank CSR.FINISH, EDTV 480p VideoMode, SetTargetFPS & Overlay Arena Anti-Ratchet Suite" do
  it "verifies EDTV 480p progressive boot, runtime video mode switching, real SetTargetFPS(30)/GetFPS, and V-Blank CSR.FINISH 3D rendering" do
    tc = Citrine::Spec::Ps2TestCase.new("vsync_480p_and_target_fps")
    tc.auto_test_harness = true
    tc.enable_pine_telemetry
    tc.source(<<-CR
      require "citrine"
      require "citrine/draw3d"

      Citrine.boot_screen(false)
      Citrine.init_window(640, 448, "VSync & 480p Spec")

      # 1. Default boot mode is EDTV_480P (0) with 1 V-Blank cadence (60 FPS)
      Test.assert_equal(0, Citrine.get_video_mode, "boot_video_mode_edtv_480p")
      Test.assert_equal(1_u32, Pointer(UInt32).new(0x70000150)[0], "boot_target_vblanks_1")

      # 2. Render 6 3D frames with continuous camera yaw + pitch sweep at 60 FPS
      Citrine.set_target_fps(60)
      i = 0
      while i < 6
        ang = i.to_f32 * 0.35_f32
        cam = Camera3D.new(
          position: Vector3.new(Math.sin(ang).to_f32 * 4.0_f32, 1.5_f32 + i.to_f32 * 0.1_f32, Math.cos(ang).to_f32 * 4.0_f32),
          target: Vector3.zero,
          up: Vector3.up,
          fovy: 70.0_f32
        )
        Citrine.begin_drawing
        Citrine.clear_background(Color.new(16_u8, 24_u8, 40_u8, 255_u8))
        Citrine.begin_mode_3d(cam)
        Citrine.draw_cube(Vector3.zero, 1.5_f32, 1.5_f32, 1.5_f32, Color::Orange)
        Citrine.end_mode_3d
        Citrine.end_drawing
        i += 1
      end

      # Verify GIF staging buffer drained cleanly via V-Blank DMA + GS_CSR.FINISH
      Test.assert_equal(0_u32, Pointer(UInt32).new(0x70000094)[0], "gif_qwc_drained_after_end_drawing")
      Test.assert(Pointer(UInt32).new(0x7000014C)[0] > 10_u32, "last_gif_qwc_recorded")
      fps60 = Citrine.get_fps
      Test.assert(fps60 >= 50 && fps60 <= 66, "fps_at_60_target")

      # 3. Switch to 30 FPS (2 V-Blanks per frame -> ~33,356 us)
      Citrine.set_target_fps(30)
      Test.assert_equal(2_u32, Pointer(UInt32).new(0x70000150)[0], "target_vblanks_2_for_30fps")
      j = 0
      while j < 4
        Citrine.begin_drawing
        Citrine.clear_background(Color::DarkBlue)
        Citrine.end_drawing
        j += 1
      end
      frame_us_30 = Pointer(UInt32).new(0x70000148)[0]
      fps30 = Citrine.get_fps
      Test.assert(frame_us_30 >= 28_000_u32 && frame_us_30 <= 45_000_u32, "frame_us_30fps_two_vblanks")
      Test.assert(fps30 >= 24 && fps30 <= 35, "get_fps_30")

      # 4. Runtime switch to NTSC_480I (1) and back to EDTV_480P (0)
      Citrine.set_target_fps(60)
      Citrine.set_video_mode(Citrine::VideoMode::NTSC_480I)
      Test.assert_equal(1, Citrine.get_video_mode, "switched_to_ntsc_480i")
      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.end_drawing

      Citrine.set_video_mode(Citrine::VideoMode::EDTV_480P)
      Test.assert_equal(0, Citrine.get_video_mode, "restored_to_edtv_480p")
      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.end_drawing
    CR
    )

    res = tc.run_and_verify(timeout: 16.seconds)
    res.should_not_have_memory_faults
  end

  it "prevents 18 MB heap OOM ratchet across 45 consecutive 600 KB context cycles (27 MB cumulative) with pre-watermark Vector3 host escapes and zero-churn FPSController3D" do
    tc = Citrine::Spec::Ps2TestCase.new("arena_pre_wm_escape_anti_ratchet")
    tc.auto_test_harness = true
    tc.enable_pine_telemetry
    tc.source(<<-CR
      require "citrine"
      require "citrine/collision3d"
      require "citrine/fps"

      class PersistentHostState
        property player_pos : Vector3
        property rooms_visited : Int32

        def initialize
          @player_pos = Vector3.zero
          @rooms_visited = 0
        end
      end

      Citrine.boot_screen(false)
      Citrine.init_window(640, 448, "Arena Anti-Ratchet Spec")

      # Freeze post-init Tier-1 Scratch watermark on first frame
      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.end_drawing

      host = PersistentHostState.new

      # Verify FPSController3D#step performs zero Managed Heap allocations per frame
      world = Citrine::Collision3D::CollisionWorld3D.new(4)
      world.add_box(Vector3.new(0.0_f32, -0.5_f32, 0.0_f32), Vector3.new(10.0_f32, 0.5_f32, 10.0_f32))
      fps_ctrl = Citrine::FPS::FPSController3D.new(Vector3.new(0.0_f32, 1.0_f32, 0.0_f32))
      GC.collect
      alloc_before_fps = Pointer(UInt32).new(0x70000060)[0] # SPRAM_GC_ALLOC_SINCE
      k = 0
      while k < 10
        fps_ctrl.step(world, 0.016667_f32)
        _cam = fps_ctrl.camera
        k += 1
      end
      alloc_after_fps = Pointer(UInt32).new(0x70000060)[0]
      Test.assert_equal(alloc_before_fps, alloc_after_fps, "fps_controller_zero_heap_churn")

      # Simulate 45 room transitions x 600 KB = 27.0 MB cumulative (> 18 MB total PS2 heap!),
      # mutating `host.player_pos` AFTER loading room assets in every single cycle!
      cycle = 0
      while cycle < 45
        Citrine.make_vm_context(:room_overlay_sim) do
          meshes = [] of Bytes
          m = 0
          while m < 20
            buf = Bytes.new(30_720)
            buf[0] = (cycle & 0xFF).to_u8
            meshes << buf
            m += 1
          end

          # Escape promoted Vector3 structs into pre-watermark `host` object AFTER 600 KB room load!
          s = 0
          while s < 4
            host.player_pos = Vector3.new(cycle.to_f32, 1.7_f32, s.to_f32)
            s += 1
          end
          host.rooms_visited += 1
        end
        GC.collect
        cycle += 1
      end

      mapped_after = GC.stats.heap_size
      Test.assert_equal(45, host.rooms_visited, "completed_all_45_room_cycles")
      Test.assert(host.player_pos.x > 43.9_f32 && host.player_pos.x < 44.1_f32, "escaped_player_pos_intact")
      Test.assert(mapped_after < 2_621_440, "mapped_heap_bounded_under_2_5mb_no_ratchet")
    CR
    )

    res = tc.run_and_verify(timeout: 20.seconds)
    res.should_not_have_memory_faults
  end
end
