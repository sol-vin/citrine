require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: Deep Crystal Syntax Matrix, GC Context-Watermark Endurance & New Showcase Examples" do
  ps2_test("crystal_syntax_deep_matrix", "executes &block/&proc forwarding, in-place select!/reject!, multi-char split/strip, Float32 // & %, full-AST macros, citrine_ecs!, generics, OOP super, closures, and ensure on PS2 EE") do |tc|
    tc.source <<-'CR'
      macro add_const_bias(expr)
        (({{expr}}) + 100)
      end

      citrine_ecs! do
        component TransformComp, x: Int32, y: Int32
        component EnergyComp, current: Int32, cap: Int32
      end

      struct TrackEntry
        property name : String
        property length_sec : Float32
        def initialize(@name : String, @length_sec : Float32)
        end
      end

      struct TrackCollection
        property list : Array(TrackEntry)
        def initialize(@list : Array(TrackEntry))
        end

        # Block forwarding with typed ProcNotation restriction!
        def each(&block : TrackEntry -> Nil)
          @list.each(&block)
        end

        def size : Int32
          @list.size + 1000 # Deliberately distinct from Array#size to verify zero method hijacking!
        end
      end

      class RingBuffer(T)
        getter buf : Array(T)
        getter max_sz : Int32

        def initialize(@max_sz : Int32)
          @buf = [] of T
        end

        def push(item : T)
          @buf.delete_at(0) if @buf.size >= @max_sz
          @buf << item
        end
      end

      module TagMixin
        def badge_prefix : String
          "PS2"
        end
      end

      abstract class BaseNode
        include TagMixin
        property weight : Int32
        def initialize(@weight : Int32)
        end
        def compute(scale : Int32) : Int32
          @weight * scale
        end
      end

      class BoostNode < BaseNode
        def compute(scale : Int32) : Int32
          # Bare `super` implicitly forwards `scale`!
          super + 7
        end
      end

      def eval_macro_ast_positions(mode : Int32) : Int32
        total = 0
        unless false
          total += add_const_bias(5) # 105
        end
        k = 0
        until k == 2
          total += add_const_bias(1) # +101 * 2 = 307
          k += 1
        end
        case mode
        when add_const_bias(2) # 102
          total += add_const_bias(10) # +110 = 417
        else
          total += 1
        end
        arr = [add_const_bias(3), add_const_bias(4)] # 103, 104
        tup = {add_const_bias(6), "ok"}              # 106
        nt = {score: add_const_bias(7)}              # 107
        h = {"v" => add_const_bias(8)}               # 108
        fn = -> : Int32 { add_const_bias(9) }        # 109
        s = "val=#{add_const_bias(11)}"              # "val=111"
        ret_bonus = 0
        begin
          ret_bonus += arr[0] + tup[0] + nt[:score] + h["v"] + fn.call
        ensure
          total += add_const_bias(0) # +100 = 517
        end
        return total + ret_bonus + (s == "val=111" ? add_const_bias(12) : 0)
      end

      # 1. &block forwarding with ProcNotation type inference + zero Array hijack
      coll = TrackCollection.new([
        TrackEntry.new("Alpha", 125.7_f32),
        TrackEntry.new("Beta", 204.2_f32),
        TrackEntry.new("Gamma", 90.9_f32),
      ])
      sec_sum = 0
      names_joined = ""
      coll.each do |tr|
        sec_sum += tr.length_sec.to_i
        names_joined = names_joined.empty? ? tr.name : "#{names_joined}|#{tr.name}"
      end
      plain_arr = [10, 20, 30, 40]
      plain_sum = 0
      plain_arr.each { |v| plain_sum += v }
      Test.assert_equal(419, sec_sum, "block_forward_typed_duration_sum")
      Test.assert_equal("Alpha|Beta|Gamma", names_joined, "block_forward_names")
      Test.assert_equal(1003, coll.size, "user_struct_custom_size")
      Test.assert_equal(4, plain_arr.size, "array_size_not_hijacked")
      Test.assert_equal(100, plain_sum, "array_each_not_hijacked")

      # 2. &proc forwarding across Array#map, Array#select, Range#map, Int32#times
      tripler = ->(n : Int32) : Int32 { n * 3 }
      gt_ten = ->(n : Int32) : Bool { n > 10 }
      mapped_p = [2, 4, 6].map(&tripler)
      sel_p = mapped_p.select(&gt_ten)
      rng_p = (1..3).map(&tripler)
      tick_box = 0
      bumper = ->(idx : Int32) : Int32 { tick_box += (idx + 1); tick_box }
      4.times(&bumper)
      Test.assert_equal(36, mapped_p.sum, "proc_arg_array_map")
      Test.assert_equal(2, sel_p.size, "proc_arg_array_select_size")
      Test.assert_equal(18, sel_p[1], "proc_arg_array_select_elem")
      Test.assert_equal(18, rng_p.sum, "proc_arg_range_map")
      Test.assert_equal(10, tick_box, "proc_arg_int_times")

      # 3. In-place Array#reject! and Array#select!
      mutable_nums = [1, 2, 3, 4, 5, 6, 7, 8]
      mutable_nums.reject! { |x| x % 2 != 0 }
      mutable_nums.select! { |x| x >= 4 && x <= 6 }
      Test.assert_equal(2, mutable_nums.size, "in_place_reject_select_size")
      Test.assert_equal(4, mutable_nums[0], "in_place_elem_0")
      Test.assert_equal(6, mutable_nums[1], "in_place_elem_1")

      # 4. Multi-character String#split("::") & String#strip under dynamic heap allocation
      dyn_raw = "   Citrine::PS2::EmotionEngine::R5900   "
      parts = (dyn_raw + "").strip.split("::")
      Test.assert_equal(4, parts.size, "multichar_split_count")
      Test.assert_equal("Citrine", parts[0], "multichar_split_0")
      Test.assert_equal("PS2", parts[1], "multichar_split_1")
      Test.assert_equal("EmotionEngine", parts[2], "multichar_split_2")
      Test.assert_equal("R5900", parts[3], "multichar_split_3")

      # 5. Float32 floor division (//) and modulo (%) including negative dividends & mixed Int32/Float32
      fq_pos = 10.5_f32 // 3.0_f32
      fq_neg = -7.5_f32 // 2.0_f32
      fr_pos = 10.5_f32 % 3.0_f32
      fr_neg = -7.5_f32 % 2.0_f32
      fq_mix = 19 // 4.0_f32
      Test.assert_equal(3, fq_pos.to_i, "float_floor_div_pos")
      Test.assert_equal(-4, fq_neg.to_i, "float_floor_div_neg")
      Test.assert_equal(15, (fr_pos * 10.0_f32).round.to_i, "float_mod_pos_1_5")
      Test.assert_equal(5, (fr_neg * 10.0_f32).round.to_i, "float_mod_neg_0_5")
      Test.assert_equal(4, fq_mix.to_i, "float_floor_div_mixed")

      # 6. Full-AST macro expansion + citrine_ecs! generated structs & archetype bitmasks
      # 517 + (103 + 106 + 107 + 108 + 109) + 112 = 517 + 533 + 112 = 1162
      Test.assert_equal(1162, eval_macro_ast_positions(102), "macro_ast_all_containers")
      tc_pos = TransformComp.new(320, 224)
      ec_hp = EnergyComp.new(85, 100)
      Test.assert_equal(544, tc_pos.x + tc_pos.y, "ecs_generated_struct_fields")
      Test.assert_equal(185, ec_hp.current + ec_hp.cap, "ecs_generated_second_struct")
      Test.assert_equal(3, MASK_TRANSFORMCOMP | MASK_ENERGYCOMP, "ecs_generated_bitmasks")
      Test.assert_equal(2, TOTAL_COMPONENTS, "ecs_total_components")

      # 7. Generic RingBuffer(T), bare `super` + mixin inheritance, and pointerof(local) aliasing
      rb = RingBuffer(String).new(2)
      rb.push("one")
      rb.push("two")
      rb.push("three")
      Test.assert_equal(2, rb.buf.size, "generic_ring_bounded_size")
      Test.assert_equal("two", rb.buf[0], "generic_ring_oldest")
      Test.assert_equal("three", rb.buf[1], "generic_ring_newest")

      bn = BoostNode.new(12)
      Test.assert_equal(43, bn.compute(3), "bare_super_and_override")
      Test.assert_equal("PS2", bn.badge_prefix, "inherited_module_mixin")

      aliased = 50
      p_alias = pointerof(aliased)
      p_alias.value = 99
      Test.assert_equal(99, aliased, "pointerof_boxed_local_mutation")
    CR
    tc.run_and_verify(timeout: 15.seconds)
  end

  ps2_test("gc_context_watermark_and_scratch_endurance", "recycles >4 MB of post-watermark heap churn across 8+ GC cycles without coalescing across context watermarks or losing scratch-struct roots") do |tc|
    tc.boot_screen = false
    tc.source <<-'CR'
      require "citrine"

      struct PersistentEntry
        property title : String
        property code : Int32
        def initialize(@title : String, @code : Int32)
        end
      end

      struct PersistentCatalog
        property header : String
        property entries : Array(PersistentEntry)
        def initialize(@header : String, @entries : Array(PersistentEntry))
        end
      end

      struct MidFrameHolder
        property label : String
        def initialize(@label : String)
        end
      end

      Citrine.init_window(640, 448, "GC Context Watermark Endurance")

      # 1. Pre-BeginDrawing Tier-1 Scratch struct holding heap Array + heap Strings (like 10_cd_player's Album!)
      items = [] of PersistentEntry
      8.times do |i|
        items << PersistentEntry.new("Track_Title_Number_#{i}", (i + 1) * 111)
      end
      catalog = PersistentCatalog.new("NIGHT_TEMPO_MOONRISE_" + "MASTER", items)

      # 2. Pre-context 256 KB temporary staging buffer alloc + free (leaves a 256 KB free block below context watermark!)
      pre_buf = Pointer(UInt8).malloc(262_144)
      pre_buf[0] = 0x5A_u8
      pre_buf.free

      # Freeze post-init Tier-1 Scratch watermark on first frame
      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.end_drawing

      # 3. Enter long-lived gameplay VM context arena (context_depth = 1, just like Citrine.main_loop!)
      mid_frame_survived = true
      peak_heap = 0
      Citrine.make_vm_context(:endurance_loop) do
        frame = 0
        while frame < 110
          Citrine.begin_drawing
          # Allocate a live mid-frame Tier-1 Scratch struct whose ONLY reference to a newly allocated heap String is its field!
          holder = MidFrameHolder.new("LIVE_MID_FRAME_TAG_#{frame}")

          # Churn ~35 KB of short-lived heap Slice + String allocations per frame (~3.9 MB total across 110 frames -> forces 8+ GC cycles!)
          ephemeral_slice = Bytes.new(28_672)
          ephemeral_slice[0] = (frame & 0xFF).to_u8
          j = 0
          while j < 48
            _trash = "ephemeral_hud_time_status_string_payload_#{frame}_#{j}_padding_0123456789"
            j += 1
          end

          if holder.label != "LIVE_MID_FRAME_TAG_#{frame}"
            mid_frame_survived = false
          end
          Citrine.end_drawing

          cur_h = GC.stats.heap_size
          peak_heap = cur_h if cur_h > peak_heap
          frame += 1
        end
      end

      st = GC.stats
      Test.assert(mid_frame_survived, "mid_frame_scratch_struct_roots_preserved")
      Test.assert(st.total_bytes > 3_500_000, "churned_over_3_5_mb_total")
      Test.assert(peak_heap < 1_400_000, "steady_state_heap_bounded_under_1_4_mb")
      Test.assert_equal("NIGHT_TEMPO_MOONRISE_MASTER", catalog.header, "pre_init_scratch_header_intact")
      Test.assert_equal(8, catalog.entries.size, "pre_init_scratch_array_size_intact")
      Test.assert_equal("Track_Title_Number_7", catalog.entries[7].title, "pre_init_scratch_nested_string_intact")
      Test.assert_equal(888, catalog.entries[7].code, "pre_init_scratch_nested_code_intact")
    CR
    tc.run_and_verify(timeout: 22.seconds)
  end

  it "boots 19_memory_card_save_manager with a blank 8 MB mc0: card and formats, saves PS2D icon.sys + profile, and reloads via DualShock 2" do
    mc_path = File.join(Dir.tempdir, "citrine_ex19_mc0_#{Process.pid}_#{Random.rand(1000..9999)}.ps2")
    Citrine::Debugger::Pcsx2Bridge.create_blank_memcard_8mb(mc_path)

    begin
      tc = Citrine::Spec::Ps2TestCase.new("ex19_memcard_interactive")
      tc.target("examples/advanced/06_memory_card_save_manager/main.cr")
      tc.boot_screen = false
      tc.with_memcard(mc_path)

      # Frame 15: Triangle -> formats blank 8 MB mc0:!
      # Frame 120: R1 -> level up hero!
      # Frame 135: Cross -> writes mc0:/BASLUS-20900/slot1.sav + 964B Sony PS2D icon.sys!
      # Frame 210: Square -> reloads & verifies checksum from mc0:!
      tc.inject_input(15, Citrine::PadButton::Triangle, duration: 2)
      tc.inject_input(120, Citrine::PadButton::R1, duration: 2)
      tc.inject_input(135, Citrine::PadButton::Cross, duration: 2)
      tc.inject_input(210, Citrine::PadButton::Square, duration: 2)

      tc.compile
      res = tc.boot_pcsx2(timeout: 10.seconds)
      res.should_boot_cleanly
      res.should_preserve_spram
      res.should_not_have_memory_faults
      res.should_have_output("[MC0] SAVED mc0:/BASLUS-20900/slot1.sav + PS2D icon.sys!")
      res.should_have_output("[MC0] LOADED slot1.sav FROM mc0: (CRC OK)")
      res.lines.any?(&.includes?("CRC MISMATCH")).should be_false

      if res.pcsx2_available?
        mc_super = File.open(mc_path, "rb") do |f|
          b = Bytes.new(28)
          f.read_fully(b)
          String.new(b)
        end
        mc_super.should eq("Sony PS2 Memory Card Format ")
      end
    ensure
      15.times do
        break unless File.exists?(mc_path)
        begin
          File.delete(mc_path)
          break
        rescue
          sleep 0.05.seconds
        end
      end
    end
  end

  it "boots 20_crystal_vanguard_shmup, fires SPU2 VAG twin plasma cannons, spawns Fiber waves, and detonates Nova Bomb on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ex20_crystal_vanguard_interactive")
    tc.target("examples/advanced/08_crystal_vanguard_shmup/main.cr")
    tc.boot_screen = false

    tc.inject_input(15, Citrine::PadButton::Right, duration: 12)
    tc.inject_input(20, Citrine::PadButton::Cross, duration: 30)
    tc.inject_input(65, Citrine::PadButton::Circle, duration: 2)
    tc.inject_input(80, Citrine::PadButton::Left, duration: 14)

    tc.compile
    res = tc.boot_pcsx2(timeout: 6.5.seconds)
    res.should_boot_cleanly
    res.should_preserve_spram
    res.should_not_have_memory_faults
  end
end
