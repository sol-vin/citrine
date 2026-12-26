require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Hardware Memory Map, Context Escape, Pointer Bounds/UAF & Zero-Churn GC Suite" do
  it "verifies all 5 hardware canaries, radare2 ELF map, Citrine_ContextClear escaped-container survival, and SPRAM_EXPLICIT_ALLOCS tracking" do
    tc = Citrine::Spec::Ps2TestCase.new("memmap_context_escape_and_explicit_allocs")
    tc.auto_test_harness = true
    tc.enable_r2_elf_audit
    tc.enable_pine_telemetry
    tc.source(<<-CR
      require "citrine"

      class GlobalRegistry
        @@saved_tag : String = "init"
        def self.set(v : String)
          @@saved_tag = v
        end
        def self.get : String
          @@saved_tag
        end
      end

      # 1. Verify all 5 hardware canaries directly in EE memory + SPRAM
      c_primary = Pointer(UInt32).new(0x70000000)[0]
      c_mid     = Pointer(UInt32).new(0x70003000)[0]
      c_end     = Pointer(UInt32).new(0x70003FFC)[0]
      c_scratch = Pointer(UInt32).new(0x0047FFF0)[0]
      c_stack   = Pointer(UInt32).new(0x01F00000)[0]

      Test.assert(c_primary == 0xDEADBEEF_u32, "canary_primary_spram")
      Test.assert(c_mid == 0xCAFEBABE_u32, "canary_mid_spram")
      Test.assert(c_end == 0xDEADC0DE_u32, "canary_end_spram")
      Test.assert(c_scratch == 0xC1725C2A_u32, "canary_scratch_pad_boundary")
      Test.assert(c_stack == 0xBEEFCAFE_u32, "canary_main_stack_bottom")

      # 2. Verify SPRAM_EXPLICIT_ALLOCS (0x700000BC) tracks explicit Pointer.malloc / free / Pointer.open
      exp_ptr = Pointer(UInt32).new(0x700000BC)
      base_exp = exp_ptr[0]
      p_a = Pointer(Int32).malloc(16)
      p_b = Pointer(UInt8).malloc(24)
      Test.assert_equal(base_exp + 2_u32, exp_ptr[0], "explicit_allocs_inc_2")
      p_a.free
      Test.assert_equal(base_exp + 1_u32, exp_ptr[0], "explicit_allocs_dec_1")
      Pointer(Int32).open(32) do |raii|
        raii[0] = 42
        Test.assert_equal(base_exp + 2_u32, exp_ptr[0], "explicit_allocs_raii_live")
      end
      Test.assert_equal(base_exp + 1_u32, exp_ptr[0], "explicit_allocs_raii_freed")
      p_b.free
      Test.assert_equal(base_exp, exp_ptr[0], "explicit_allocs_balanced_zero")

      # 3. Pre-context Array & Hash growing/reallocating inside Citrine.make_vm_context MUST survive ContextClear,
      #    while arena-local garbage & arena-local explicit pointers are reclaimed and poisoned!
      survivors = ["seed_0", "seed_1"]
      lookup = {"k0" => "v0"}

      Citrine.make_vm_context(:scene_loading) do
        # Force both Array backing buffer reallocation (capacity 16 -> 32 -> 64) and Hash rehash (>= watermark!)
        idx = 0
        while idx < 36
          survivors << "escaped_item_\#{idx}"
          lookup["key_\#{idx}"] = "val_\#{idx * 10}"
          idx += 1
        end
        GlobalRegistry.set("bss_escaped_\#{survivors.size}")

        # Allocate 128 KB of purely context-local garbage that must be reclaimed on ContextClear
        arena_scratch = Pointer(Int32).malloc(16384)
        arena_scratch[0] = 99999
        temp_list = [] of String
        20.times { |t| temp_list << "ephemeral_only_\#{t}" }
      end

      Test.assert_equal(base_exp, exp_ptr[0], "context_clear_reclaimed_explicit_alloc")
      GC.collect

      Test.assert_equal(38, survivors.size, "escaped_array_size_38")
      Test.assert_equal("seed_0", survivors[0], "escaped_array_seed_0")
      Test.assert_equal("escaped_item_0", survivors[2], "escaped_array_item_0")
      Test.assert_equal("escaped_item_35", survivors[37], "escaped_array_item_35")
      Test.assert_equal(37, lookup.size, "escaped_hash_size_37")
      Test.assert_equal("val_0", lookup["key_0"], "escaped_hash_key_0")
      Test.assert_equal("val_350", lookup["key_35"], "escaped_hash_key_35")
      Test.assert_equal("bss_escaped_38", GlobalRegistry.get, "escaped_bss_class_var")
    CR
    )

    res = tc.run_and_verify(timeout: 12.seconds)
    res.should_not_have_memory_faults
    res.should_verify_memory_map
  end

  it "traps byte-exact heap Pointer(T) bounds overruns and poisoned interior-pointer UAF without false-positiving live 0xDEADDEAD values" do
    tc = Citrine::Spec::Ps2TestCase.new("pointer_bounds_and_interior_uaf")
    tc.source(<<-CR
      require "citrine"

      # 1. Live buffer legitimately storing 0xDEADDEAD_u32 via interior pointer must NOT false-positive!
      live_u32 = Pointer(UInt32).malloc(8)
      live_u32[0] = 0xDEADDEAD_u32
      live_u32[5] = 0xDEADDEAD_u32
      interior_live = live_u32 + 5
      if interior_live[0] == 0xDEADDEAD_u32
        debug_puts "[CITRINE TEST] Live 0xDEADDEAD interior read: PASS"
      end

      # 2. Byte-exact upper-bound overrun trap (5-byte buffer inside 16B chunk -> index 5 must trap!)
      p5 = Pointer(UInt8).malloc(5)
      p5[4] = 0x7F_u8
      p5[5] = 0x99_u8
      if p5[4] == 0x7F_u8
        debug_puts "[CITRINE TEST] Exact 5-byte boundary enforced: PASS"
      end
      p5.free

      # 3. Freed payload poisoning (0xDEADDEAD) + interior pointer UAF trap ((live_u32 + 3)[0] and (live_u32 + 4)[0])
      interior_mid = live_u32 + 3
      interior_qword = live_u32 + 4
      live_u32.free
      uaf_v1 = interior_mid[0]
      uaf_v2 = interior_qword[0]
      if uaf_v1 == 0_u32 && uaf_v2 == 0_u32
        debug_puts "[CITRINE TEST] Interior UAF zeroed & trapped: PASS"
      end
    CR
    )

    res = tc.boot_pcsx2(timeout: 10.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_have_output("[CITRINE TEST] Live 0xDEADDEAD interior read: PASS")
    res.should_have_output("[CITRINE TEST] Exact 5-byte boundary enforced: PASS")
    res.should_have_output("[CITRINE MEMORY ERROR] Heap buffer out-of-bounds access")
    res.should_have_output("[CITRINE MEMORY ERROR] Use-after-free detected")
    res.should_have_output("[CITRINE TEST] Interior UAF zeroed & trapped: PASS")
  end

  it "achieves 0.0 B/frame steady-state heap churn across HUD string interpolation, Draw2D affine transforms, and Array(ValueStruct) updates" do
    tc = Citrine::Spec::Ps2TestCase.new("zero_churn_steady_state_frame_loop")
    tc.auto_test_harness = true
    tc.enable_r2_elf_audit
    tc.enable_pine_telemetry
    tc.source(<<-CR
      require "citrine"
      require "citrine/draw2d"
      require "citrine/ui"

      struct StarParticle
        property x : Float32
        property y : Float32
        property vx : Float32
        property layer : Int32

        def initialize(@x : Float32, @y : Float32, @vx : Float32, @layer : Int32)
        end
      end

      Citrine.init_window(640, 448, "Zero Churn Verifier")

      stars = [] of StarParticle
      s = 0
      while s < 16
        stars << StarParticle.new((s * 32).to_f32, (s * 20).to_f32, 2.5_f32, s & 3)
        s += 1
      end

      # Warm up 2 frames so post-init scratch watermark is frozen and steady-state baseline is recorded
      warm = 0
      while warm < 2
        Citrine.draw_2d do |d|
          d.background(Color::Black)
          d.text("WARMUP \#{warm}", 20, 20, size: 14, color: Color::White)
        end
        warm += 1
      end

      alloc_before = GC.stats.total_bytes
      heap_before  = GC.stats.heap_size

      frame = 0
      slider_v = 0.5_f32
      value_copy_ok = true

      while frame < 75
        # Verify Array(ValueStruct) retrieval maintains Crystal value semantics (mutating local copy does not mutate slot!)
        probe = stars[0]
        orig_x = probe.x
        probe.x = orig_x + 999.0_f32
        if stars[0].x != orig_x
          value_copy_ok = false
        end

        # Update all 16 ValueStruct slots per frame (previously 16 heap promotions/frame -> now 0 B/frame in-place!)
        i = 0
        while i < 16
          st = stars[i]
          nx = st.x + st.vx
          nx -= 640.0_f32 if nx > 640.0_f32
          stars[i] = StarParticle.new(nx, st.y, st.vx, st.layer)
          i += 1
        end

        # Render via Citrine.draw_2d + Draw2D transforms + star + UI + interpolated HUD text (0 B/frame!)
        Citrine.draw_2d do |d|
          d.background(Color.new(12_u8, 16_u8, 28_u8))
          d.transform(x: 320, y: 224, rotation: (frame * 3).to_f32) do
            d.star(0, 0, points: 5, inner_r: 18, outer_r: 42, fill: Color::Gold, stroke: Color::White)
            d.rect(-24, -24, 48, 48, fill: nil, stroke: Color::SkyBlue)
          end
          d.text("FRAME: \#{frame} | STARS: \#{stars.size}", 24, 24, size: 16, color: Color::White)
          Citrine::UI.scope do |ui|
            ui.label("HUD SCORE: \#{frame * 125} PTS", 24, 52, 12)
            slider_v = ui.slider_float("ENERGY", slider_v, 0.0_f32, 1.0_f32, 24, 76, 120)
          end
        end

        frame += 1
      end

      alloc_after = GC.stats.total_bytes
      heap_after  = GC.stats.heap_size

      Test.assert(value_copy_ok, "array_get_struct_value_semantics_intact")
      Test.assert_equal(alloc_before, alloc_after, "zero_heap_bytes_allocated_across_75_frames")
      Test.assert_equal(heap_before, heap_after, "mapped_heap_size_unchanged_across_75_frames")
    CR
    )

    res = tc.run_and_verify(timeout: 12.seconds)
    res.should_not_have_memory_faults
    res.should_verify_memory_map
    res.should_advance_frames(60_u32)
    res.steady_bytes_per_frame.should eq(0.0)
  end
end
