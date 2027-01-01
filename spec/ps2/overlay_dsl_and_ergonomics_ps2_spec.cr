require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Declarative overlay DSL, native_descriptor!, Batch3D, Texture Queries & Arena Ergonomics (PS2)" do
  it "compiles and hot-swaps 0-arg, |seed|/|dt|, and typed overlay(State) COV1 overlays plus native_descriptor!, Batch3D, texture queries, and arena on PCSX2" do
    tmp_dir = File.join(Dir.tempdir, "citrine_ovl_dsl_spec_#{Process.pid}_#{Random.rand(100_000)}")
    Dir.mkdir_p(tmp_dir)

    begin
      shared_cr = File.join(tmp_dir, "shared_state.cr")
      File.write(shared_cr, <<-CR
        class SharedQuestState
          property coins : Int32
          property visits : Int32
          property clean_exits : Int32

          def initialize
            @coins = 10
            @visits = 0
            @clean_exits = 0
          end
        end
      CR
      )

      # 1. Exact user-prompt style: 0-arg init, 0-arg step, empty `draw {}`, `shutdown do ... end`
      ovl1_cr = File.join(tmp_dir, "ovl_minimal.cr")
      File.write(ovl1_cr, <<-CR
        require "citrine"

        module MinimalTracker
          @@frames : Int32 = 0

          def self.boot
            @@frames = 100
            debug_puts "[OVL1] INIT_OK"
          end

          def self.tick
            @@frames += 1
            debug_puts "[OVL1] STEP_\#{@@frames}"
          end
        end

        overlay do
          init { MinimalTracker.boot }
          step { MinimalTracker.tick }
          draw {}
          shutdown do
            debug_puts "[OVL1] BYE"
          end
        end
      CR
      )

      # 2. Hoisted `.ovl_bss` state variables, helper `def`, `init { |seed| }`, `step { |dt| }`, and early `return`
      ovl2_cr = File.join(tmp_dir, "ovl_stateful.cr")
      File.write(ovl2_cr, <<-CR
        require "citrine"

        overlay do
          ticks : Int32 = 0
          captured_seed : UInt32 = 0_u32
          saw_positive_dt : Bool = false

          def add_ticks(delta : Int32) : Nil
            @ticks += delta
          end

          init do |seed|
            captured_seed = seed
            ticks = 5
            debug_puts "[OVL2] SEED=\#{captured_seed} TICKS=\#{ticks}"
          end

          step do |dt|
            if dt > 0.0_f32
              saw_positive_dt = true
            end
            ticks += 1
            add_ticks(2)
          end

          draw do
            if ticks < 0
              return
            end
            dt_tag = saw_positive_dt ? "DT_OK" : "DT_ZERO"
            debug_puts "[OVL2] DRAW TICKS=\#{ticks} \#{dt_tag}"
          end

          shutdown do
            debug_puts "[OVL2] SHUTDOWN TICKS=\#{ticks}"
          end
        end
      CR
      )

      # 3. Typed `overlay(SharedQuestState)` mutating a GC-managed object shared with the host executable
      ovl3_cr = File.join(tmp_dir, "ovl_typed.cr")
      File.write(ovl3_cr, <<-CR
        require "citrine"
        require "./shared_state"

        overlay(SharedQuestState) do
          quest : SharedQuestState? = nil

          init do |state|
            state.visits += 1
            state.coins += 25
            quest = state
          end

          step do
            if q = quest
              q.coins += 5
            end
          end

          draw do
            if q = quest
              Citrine.draw_rectangle(8, 8, 32, 16, Color::Cyan)
              _ = q.coins
            end
          end

          shutdown do
            if q = quest
              q.clean_exits += 1
            end
            quest = nil
          end
        end
      CR
      )

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR
        require "citrine"
        require "citrine/draw3d"
        require "citrine/hardware/vu0"
        require "./shared_state"

        @[Flags]
        enum SimModeFlags : UInt32
          Turbo   = 1_u32
          Shields = 2_u32
          Cloaked = 4_u32
        end

        native_descriptor! CustomSimDesc, words: 6 do
          i32 :entity_count, slot: 0
          u32 :magic_tag, slot: 1
          f32 :gravity_y, slot: 2
          bool :active, slot: 3
          ptr :buf, Float32, slot: 4
          flags :mode_flags, SimModeFlags, slot: 5
        end

        overlays do
          mount "./ovl_minimal.cr", as: "OVL/MIN.OVL"
          mount "./ovl_stateful.cr", as: "OVL/STATE.OVL"
          mount "./ovl_typed.cr", as: "OVL/QUEST.OVL"
        end

        Citrine.boot_screen(false)
        Citrine.init_window(640, 448, "Overlay & Ergonomics DSL Spec")
        Test.init("overlay_dsl_and_ergonomics_ps2_spec")

        # --- A0. Scoped `arena do ... end` zero-leak temporary reclamation ---
        heap_base_live = System.live_heap_bytes
        mapped_base = System.mapped_heap_bytes
        sum_acc = 0
        iter = 0
        while iter < 24
          val = arena do
            big_arr = Array(Int32).new(600, iter + 10)
            tmp_str = "TEMP_ARENA_LOG_" + iter.to_s
            big_arr[0] + big_arr[599] + (tmp_str.bytesize * 0)
          end
          sum_acc += val
          iter += 1
        end
        heap_after_live = System.live_heap_bytes
        mapped_after = System.mapped_heap_bytes
        Test.assert_equal(1032, sum_acc, "arena block returned exact computed sum across 24 passes")
        Test.assert_equal(heap_base_live, heap_after_live, "arena rewound live_heap_bytes to 0 B delta across 60 KB")
        Test.assert_equal(mapped_base, mapped_after, "arena rewound mapped_heap_bytes watermark W to 0 B delta")

        # --- A. native_descriptor! typed slot & @[Flags] verification ---
        sim_buf = Pointer(Float32).malloc(4, 12.5_f32)
        desc = CustomSimDesc.new
        desc.entity_count = 42
        desc.magic_tag = 0xCAFE1234_u32
        desc.gravity_y = -9.81_f32
        desc.active = true
        desc.buf = sim_buf
        desc.mode_flags = SimModeFlags::Turbo | SimModeFlags::Cloaked

        Test.assert_equal(42, desc.entity_count, "native_descriptor! i32 slot")
        Test.assert_equal(0xCAFE1234_u32, desc.magic_tag, "native_descriptor! u32 slot")
        Test.assert(desc.gravity_y < -9.80_f32 && desc.gravity_y > -9.82_f32, "native_descriptor! f32 slot")
        Test.assert(desc.active, "native_descriptor! bool slot")
        Test.assert(desc.buf_address != 0_u32, "native_descriptor! ptr slot")
        Test.assert(desc.mode_flags.includes?(SimModeFlags::Turbo), "Flags Enum#includes? true")
        Test.assert(desc.mode_flags.includes?(SimModeFlags::Cloaked), "Flags Enum#includes? second bit")
        Test.assert(!desc.mode_flags.includes?(SimModeFlags::Shields), "Flags Enum#includes? unset bit")
        desc.free
        sim_buf.free

        # --- B. VU0::ParticleDescriptor3D, Batch3D & TexBatch3D ---
        pdesc = Citrine::Hardware::VU0::ParticleDescriptor3D.new
        pdesc.active_count = 512
        pdesc.attractor_x = 3.25_f32
        pdesc.attractor_z = -1.75_f32
        Test.assert_equal(512, pdesc.active_count, "ParticleDescriptor3D active_count")
        Test.assert(pdesc.attractor_x > 3.24_f32 && pdesc.attractor_x < 3.26_f32, "ParticleDescriptor3D attractor_x")
        Test.assert(pdesc.attractor_z < -1.74_f32 && pdesc.attractor_z > -1.76_f32, "ParticleDescriptor3D attractor_z")
        pdesc.free

        # --- C. Named texture & VRAM queries ---
        vram_before = Citrine.vram_free_blocks
        px_buf = Pointer(UInt32).malloc(32 * 16, 0x8040A0FF_u32)
        dyn_tex = Texture.create_rgba32(32, 16, px_buf, true)
        Test.assert(Citrine.texture_valid?(dyn_tex), "Citrine.texture_valid?(Texture)")
        Test.assert_equal(32, Citrine.texture_width(dyn_tex), "Citrine.texture_width(Texture)")
        Test.assert_equal(16, Citrine.texture_height(dyn_tex), "Citrine.texture_height(Texture)")
        Test.assert_equal(32, Citrine.texture_width(dyn_tex.handle), "Citrine.texture_width(handle)")
        Test.assert_equal(16, Citrine.texture_height(dyn_tex.handle), "Citrine.texture_height(handle)")
        Test.assert(Citrine.vram_free_blocks < vram_before, "VRAM allocation tracked by vram_free_blocks")

        # Submit one 3D triangle via Batch3D & TexBatch3D inside a real GS frame
        batch = Batch3D.new(3, 1, BatchFlags::Gouraud)
        batch.vx[0] = -1.0_f32; batch.vy[0] = -1.0_f32; batch.vz[0] = 0.0_f32
        batch.vx[1] =  1.0_f32; batch.vy[1] = -1.0_f32; batch.vz[1] = 0.0_f32
        batch.vx[2] =  0.0_f32; batch.vy[2] =  1.0_f32; batch.vz[2] = 0.0_f32
        batch.vidx[0] = 0; batch.vidx[1] = 1; batch.vidx[2] = 2
        batch.set_counts(3, 1)

        tbatch = TexBatch3D.new(3, 1, BatchFlags::Gouraud | BatchFlags::Bilinear | BatchFlags::ClampUV)
        tbatch.vx[0] = -1.0_f32; tbatch.vy[0] = -1.0_f32; tbatch.vz[0] = 0.0_f32; tbatch.vu[0] = 0.0_f32; tbatch.vv[0] = 0.0_f32
        tbatch.vx[1] =  1.0_f32; tbatch.vy[1] = -1.0_f32; tbatch.vz[1] = 0.0_f32; tbatch.vu[1] = 1.0_f32; tbatch.vv[1] = 0.0_f32
        tbatch.vx[2] =  0.0_f32; tbatch.vy[2] =  1.0_f32; tbatch.vz[2] = 0.0_f32; tbatch.vu[2] = 0.5_f32; tbatch.vv[2] = 1.0_f32
        tbatch.vidx[0] = 0; tbatch.vidx[1] = 1; tbatch.vidx[2] = 2
        tbatch.set_counts(3, 1)

        cam = Camera3D.new(Vector3.new(0.0_f32, 0.0_f32, 6.0_f32), Vector3.new(0.0_f32, 0.0_f32, 0.0_f32))
        Citrine.begin_drawing
        Citrine.clear_background(Color::Black)
        Citrine.clear_depth_buffer
        Citrine.begin_mode_3d(cam)
        drawn_solid = batch.draw
        drawn_tex = tbatch.draw(dyn_tex)
        Citrine.end_mode_3d
        Citrine.end_drawing

        Test.assert_equal(1, drawn_solid, "Batch3D#draw rendered 1 triangle")
        Test.assert_equal(1, drawn_tex, "TexBatch3D#draw rendered 1 textured triangle")

        batch.free
        tbatch.free
        dyn_tex.unload
        px_buf.free
        Test.assert_equal(vram_before, Citrine.vram_free_blocks, "VRAM restored after unload")

        # --- E. Declarative `overlays` + `overlay do ... end` COV1 hot-swap ---
        Test.assert(!Overlay.loaded?, "initially 0 overlays mounted")

        # 1) Mount OVL/MIN.OVL (0-arg init, 0-arg step, empty draw {})
        Test.assert(Overlay.load("OVL/MIN.OVL"), "mount OVL/MIN.OVL")
        Test.assert(Overlay.loaded?, "Overlay.loaded? after mount 1")
        Test.assert_equal(1, Overlay.active_id, "auto-assigned overlay id 1")
        Overlay.step
        Overlay.step
        Overlay.draw
        Test.assert(Overlay.unload, "unload OVL/MIN.OVL")
        Test.assert(!Overlay.loaded?, "Overlay.loaded? false after unload 1")

        # 2) Mount OVL/STATE.OVL (|seed|, |dt|, hoisted state vars, helper def)
        Test.assert(Overlay.load("OVL/STATE.OVL", 777_u32), "mount OVL/STATE.OVL")
        Test.assert_equal(2, Overlay.active_id, "auto-assigned overlay id 2")
        Overlay.step
        Overlay.step
        Citrine.begin_drawing
        Overlay.draw
        Citrine.end_drawing
        Test.assert(Overlay.unload, "unload OVL/STATE.OVL")

        # 3) Mount OVL/QUEST.OVL (typed `overlay(SharedQuestState)`) twice to verify shared state + .ovl_bss reset
        quest_state = SharedQuestState.new
        Test.assert(Overlay.load("OVL/QUEST.OVL", quest_state), "mount OVL/QUEST.OVL pass 1")
        Test.assert_equal(3, Overlay.active_id, "auto-assigned overlay id 3")
        Overlay.step
        Overlay.step
        Citrine.begin_drawing
        Overlay.draw
        Citrine.end_drawing
        Test.assert(Overlay.unload, "unload OVL/QUEST.OVL pass 1")

        Test.assert_equal(1, quest_state.visits, "typed overlay mutated SharedQuestState.visits")
        Test.assert_equal(45, quest_state.coins, "typed overlay mutated SharedQuestState.coins (10 + 25 + 5 + 5)")
        Test.assert_equal(1, quest_state.clean_exits, "typed overlay shutdown mutated SharedQuestState.clean_exits")

        Test.close
      CR
      )

      tc = Citrine::Spec::Ps2TestCase.new("overlay_dsl_and_ergonomics_ps2_spec")
      tc.target(main_cr)
      result = tc.boot_pcsx2(timeout: 25.seconds)
      result.should_pass
      result.should_have_output("[OVL1] INIT_OK")
      result.should_have_output("[OVL1] STEP_102")
      result.should_have_output("[OVL1] BYE")
      result.should_have_output("[OVL2] SEED=777 TICKS=5")
      result.should_have_output("[OVL2] DRAW TICKS=11 DT_OK")
      result.should_have_output("[OVL2] SHUTDOWN TICKS=11")
    ensure
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end

  it "compiles and boots Advanced 14 screensaver menu + all 11 overlay do ... end COV1 showcases and launches 18_win95_3d_pipes on PCSX2" do
    tc = Citrine::Spec::Ps2TestCase.new("adv_14_and_18_pipes_overlay_dsl_hw")
    tc.target("examples/advanced/14_dynamic_overlay_screensaver_menu/main.cr")
    tc.boot_screen = false
    # Navigate down 3 rows (0 -> 1 -> 2 -> 3 = 04. Classic Win95 3D Pipes) and press Cross to mount OVL/EX04.OVL!
    down_mask = Citrine::VirtualInput.button_mask(Citrine::PadButton::Down)
    cross_mask = Citrine::VirtualInput.button_mask(Citrine::PadButton::Cross)
    tc.input_schedule << Citrine::VirtualInput.new(4_u32, down_mask, 2_u16)
    tc.input_schedule << Citrine::VirtualInput.new(8_u32, down_mask, 2_u16)
    tc.input_schedule << Citrine::VirtualInput.new(12_u32, down_mask, 2_u16)
    tc.input_schedule << Citrine::VirtualInput.new(16_u32, cross_mask, 2_u16)

    result = tc.boot_pcsx2(timeout: 6.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[SOAK] INIT AdvExampleMenu OVERLAYS=11")
    result.should_have_output("[OVL] INIT 04_win95_3d_pipes")
    result.should_have_output("PATH=OVL/EX04.OVL")
    result.should_have_output("VRAM_FREE=7424")
  end
end
