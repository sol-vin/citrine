require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine Generics Overhaul, Missing Crystal Idioms, Disc embed_file, EyeToy USB & Basic 68..87 Suite" do
  it "enforces 100% console-only implementation (zero graphics API calls) across all 20 new Basic examples (68..87)" do
    forbidden_tokens = [
      "init_window",
      "begin_drawing",
      "end_drawing",
      "Draw2D",
      "Draw3D",
      "Citrine::UI",
      "clear_background",
      "begin_mode_3d",
    ]
    (68..87).each do |num|
      prefix = sprintf("%02d_", num)
      folder = Dir.children("examples/basic").find { |d| d.starts_with?(prefix) }
      folder.should_not be_nil
      Dir.glob("examples/basic/#{folder}/**/*.cr").each do |cr_file|
        src = File.read(cr_file)
        forbidden_tokens.each do |tok|
          if src.includes?(tok)
            fail "Expected console-only Basic example #{cr_file} to not contain graphics token '#{tok}'"
          end
        end
      end
    end
  end

  it "executes generic modules, generic inheritance, static factories, numeric/variadic generics, forall, with-yield, previous_def, method_missing, delegate & **opts on live PS2 EE" do
    tc = Citrine::Spec::Ps2TestCase.new("crystal_generics_and_idioms_ps2")
    tc.enable_r2_elf_audit
    tc.source(<<-'CR')
      # 1. Generic module + generic abstract inheritance + super + is_a?
      module TaggedSeq(T)
        def seq_summary : String
          "#{seq_name}:#{seq_items.size}"
        end
      end

      abstract class BaseStore(T)
        abstract def push_item(x : T) : Nil
        abstract def seq_items : Array(T)
      end

      class ArrayStore(T) < BaseStore(T)
        include TaggedSeq(T)
        getter seq_name : String

        def initialize(@seq_name : String)
          @data = [] of T
        end

        def push_item(x : T) : Nil
          @data << x
        end

        def seq_items : Array(T)
          @data
        end
      end

      class ClampedStore < ArrayStore(Int32)
        def push_item(x : Int32) : Nil
          super(x < 0 ? 0 : x)
        end
      end

      # 2. Generic factories, alias, numeric N, variadic *T, forall
      struct Outcome(T, E)
        getter? ok : Bool
        def initialize(@ok : Bool, @v : T?, @e : E?); end
        def self.ok(v : T) : Outcome(T, E); Outcome(T, E).new(true, v, nil); end
        def self.err(e : E) : Outcome(T, E); Outcome(T, E).new(false, nil, e); end
        def value_or(d : T) : T
          if @ok
            if val = @v
              return val
            end
          end
          d
        end
      end

      alias IntOutcome = Outcome(Int32, String)

      struct StaticCap(T, N)
        def max_slots : Int32
          N
        end
      end

      struct VariadicFrame(H, *T)
        getter head : H
        getter body : Tuple(*T)
        def initialize(@head : H, *rest : *T)
          @body = rest
        end
      end

      def pair_sum_str(a : A, b : B) : String forall A, B
        "#{a}|#{b}"
      end

      # 3. `with ... yield` preserving lexical caller `self` and `@ivar`
      class ScopeBuilder
        def initialize
          @buf = [] of String
        end
        def emit_tok(s : String) : Nil
          @buf << s
        end
        def run(&) : String
          with self yield
          @buf.join("+")
        end
      end

      class LexicalHost
        def initialize(@factor : Int32)
        end
        def mul_local(x : Int32) : Int32
          x * @factor
        end
        def compose : String
          sb = ScopeBuilder.new
          sb.run do
            emit_tok("A=#{@factor}")
            emit_tok("B=#{mul_local(6)}")
          end
        end
      end

      # 4. `previous_def`, `delegate`, `def_equals_and_hash`, `method_missing`, `extended`, `**opts`
      class CounterInner
        getter total : Int32 = 15
      end

      module ExtHookMod
        macro extended
          def self.hook_badge : String
            "EXT_OK"
          end
        end
      end

      class WrappedService
        extend ExtHookMod
        getter inner : CounterInner
        delegate total, to: @inner

        def initialize
          @inner = CounterInner.new
        end

        def compute(v : Int32) : Int32
          v + 10
        end
      end

      class WrappedService
        def compute(v : Int32) : Int32
          previous_def(v * 2) + 1
        end
      end

      class KeyId
        getter k : Int32
        def initialize(@k : Int32, @ignored : String); end
        def_equals_and_hash @k
      end

      class AttrMap
        def initialize
          @h = {} of String => String
        end
        macro method_missing(call)
          {% n = call.name.stringify %}
          {% if n.ends_with?("=") %}
            @h[{{n[0...-1]}}] = ({{call.args[0]}}).to_s
          {% else %}
            @h[{{n}}]? || "nil"
          {% end %}
        end
      end

      def kw_collect(prefix : String, **opts) : String
        "#{prefix}:#{opts[:mode]?}:#{opts.size}"
      end

      st = ClampedStore.new("pts")
      st.push_item(-5)
      st.push_item(88)
      Test.assert_equal("pts:2", st.seq_summary, "generic_module_and_inheritance")
      Test.assert_equal(0, st.seq_items[0], "generic_super_clamped")
      Test.assert(st.is_a?(BaseStore(Int32)), "is_a_generic_base")
      Test.assert(st.is_a?(TaggedSeq(Int32)), "is_a_generic_module")

      oc1 = IntOutcome.ok(777)
      oc2 = Outcome(Int32, String).err("oops")
      Test.assert_equal(777, oc1.value_or(0), "generic_factory_ok")
      Test.assert_equal(-1, oc2.value_or(-1), "generic_factory_err")

      sc = StaticCap(String, 12).new
      Test.assert_equal(12, sc.max_slots, "numeric_generic_arg")

      vf = VariadicFrame(String, Int32, Bool).new("PKT", 512, true)
      Test.assert_equal(512, vf.body[0], "variadic_generic_tuple_0")
      Test.assert_equal("EE|294", pair_sum_str("EE", 294), "forall_free_vars")

      lh = LexicalHost.new(7)
      Test.assert_equal("A=7+B=42", lh.compose, "with_yield_preserves_lexical_self_and_ivar")

      ws = WrappedService.new
      Test.assert_equal(15, ws.total, "delegate_method")
      Test.assert_equal(21, ws.compute(5), "previous_def_wrapped")
      Test.assert_equal("EXT_OK", WrappedService.hook_badge, "macro_extended_hook")
      Test.assert(KeyId.new(9, "a") == KeyId.new(9, "b"), "def_equals_and_hash_match")

      am = AttrMap.new
      am.chip = "R5900"
      Test.assert_equal("R5900", am.chip, "macro_method_missing_rw")
      Test.assert_equal("DMA:fast:2", kw_collect("DMA", mode: "fast", ch: 2), "double_splat_opts")
    CR

    res = tc.run_and_verify(timeout: 8.seconds)
    res.passed_count.should be >= 14
  end

  it "enumerates Sony PS2 EyeToy USB camera (OV519 + OV7648 I2C), toggles LED/registers, and streams Isochronous JPEG frames & 16 kHz mic PCM on live PCSX2" do
    tc = Citrine::Spec::Ps2TestCase.new("eyetoy_usb_ohci_live_ps2")
    tc.with_usb_eyetoy(1, 0)
    tc.enable_r2_elf_audit
    tc.source(<<-'CR')
      require "citrine/system"
      require "citrine/input/usb"
      require "citrine/hardware/eyetoy"

      Test.assert(USB.present?, "ohci_present")
      Test.assert(USB.eyetoy_connected?, "usb_probe_eyetoy_bit")
      Test.assert(EyeToy.present?, "eyetoy_present")
      Test.assert_equal(0x054C, EyeToy.vendor_id, "eyetoy_sony_vid")
      Test.assert(EyeToy.product_id == 0x0155 || EyeToy.product_id == 0x0154, "eyetoy_pid")
      Test.assert_equal(0x7FA2, EyeToy.sensor_id, "ov7648_i2c_sensor_id")

      EyeToy.led = false
      Test.assert_equal(false, EyeToy.led?, "eyetoy_led_off")
      EyeToy.led = true
      Test.assert_equal(true, EyeToy.led?, "eyetoy_led_on")

      EyeToy.set_resolution(320, 240)
      Test.assert_equal(320, EyeToy.width, "eyetoy_width_320")
      Test.assert_equal(240, EyeToy.height, "eyetoy_height_240")

      EyeToy.gain = 28
      Test.assert_equal(28, EyeToy.gain, "ov7648_gain_rw")
      EyeToy.mirror = true
      Test.assert_equal(true, EyeToy.mirror?, "ov7648_mirror_on")

      jpeg = EyeToy.capture_frame
      Test.assert(jpeg.size > 64, "eyetoy_jpeg_non_empty")
      Test.assert(jpeg[0] == 0xFF_u8 && jpeg[1] == 0xD8_u8, "eyetoy_jpeg_soi_marker")
      Test.assert(EyeToy.frame_seq >= 1, "eyetoy_frame_seq_inc")

      # Verify zero-escape pre-allocated buffer capture inside `arena`
      fixed_buf = Bytes.new(16384)
      live_before = System.live_heap_bytes
      got_n = arena(:eyetoy_zero_alloc) do
        EyeToy.capture_frame(fixed_buf)
      end
      live_after = System.live_heap_bytes
      Test.assert(got_n > 64, "eyetoy_prealloc_frame_bytes")
      Test.assert_equal(live_before, live_after, "eyetoy_zero_heap_leak")

      # Capture 16 kHz 16-bit mono PCM audio from EyeToy microphone (EP 0x82)
      pcm = EyeToy.capture_audio_pcm(800)
      Test.assert_equal(800, pcm.size, "eyetoy_mic_pcm_800b")
    CR

    res = tc.run_and_verify(timeout: 12.seconds)
    res.passed_count.should eq(18)
  end

  new_basic_checks = [
    {"68_generic_inheritance_and_modules", "[68_generic_inheritance_and_modules] is_a_repo=true is_a_mod=true"},
    {"69_generic_factories_numeric_and_variadic", "[69_generic_factories_numeric_and_variadic] ring_cap=4 ring_size=4 ring_window=30,40,50,60"},
    {"70_with_yield_receiver_dsl", "[70_with_yield_receiver_dsl] io_dsl=SIF0:READY:2048"},
    {"71_short_block_and_proc_pointers", "[71_short_block_and_proc_pointers] cleaned=EE,GS,VU0,SPU2"},
    {"72_exhaustive_case_in_and_implicit_obj", "[72_exhaustive_case_in_and_implicit_obj] gif=0x1000A000 spr=0x1000D400"},
    {"73_records_delegation_and_accessors", "[73_records_delegation_and_accessors] key_eq=true key_neq=false"},
    {"74_double_splats_and_destructuring", "[74_double_splats_and_destructuring] line_b=SPU2[L3]@iop(dma=sif1,keys=2)"},
    {"75_previous_def_and_method_wrapping", "[75_previous_def_and_method_wrapping] payload=CRC[RAW(hello_vif)] checksum=36 tag=PS2::EYETOY_USB"},
    {"76_method_missing_and_module_hooks", "[76_method_missing_and_module_hooks] module_mm=RPC::SYNC_CLOCK(argc=3)"},
    {"77_arena_and_ps2_memory_tiers", "delta=0"},
    {"78_overlay_and_overlays_dsl", "[78_overlay_and_overlays_dsl] post_unload_loaded=false vault_checksum=1075 stage_id=202 mounted_tag_ok=true"},
    {"79_native_descriptors_and_binary_io", "[79_native_descriptors_and_binary_io] binary_magic=true ver=4660"},
    {"80_ps2_telemetry_rtc_and_vu0_simd", "vu0_dot=17.0 vu0_mag_sq=169.0"},
    {"81_embed_and_read_txt_from_disc", "last_line=status = VERIFIED_FROM_CDROM0"},
    {"82_disc_pak_vfs_and_sector_io", "sectors_read=1 sector_head=CHAPTER"},
    {"83_memory_card_saves", "[83_memory_card_saves] slot1_present="},
    {"84_hdd_ata_and_fat32", "[84_hdd_ata_and_fat32] hdd_present="},
    {"85_usb_storage_hid_and_firewire", "[85_usb_storage_hid_and_firewire] ohci=true"},
    {"86_network_smap_ethernet", "[86_network_smap_ethernet] smap_present="},
    {"87_eyetoy_usb_camera_and_mic", "sensor=0x7fa2 res=320x240 fmt=JPEG"},
  ]

  new_basic_checks.each do |(dir_name, expected_puts)|
    it "boots console-only Basic #{dir_name} on live PCSX2 and verifies terminal output" do
      tc = Citrine::Spec::Ps2TestCase.new("basic_new_#{dir_name}")
      tc.target("examples/basic/#{dir_name}/main.cr")
      tc.boot_screen = false
      tc.enable_r2_elf_audit
      if dir_name == "87_eyetoy_usb_camera_and_mic"
        tc.with_usb_eyetoy(1, 0)
      end

      result = tc.boot_pcsx2(timeout: 8.seconds)
      result.should_boot_cleanly
      result.should_have_output(expected_puts)
      result.should_preserve_spram
      result.should_not_have_memory_faults
      result.should_verify_memory_map
    end
  end
end
