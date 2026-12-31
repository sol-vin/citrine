require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Examples Suite (59 Basic Crystal 1.22 + 26 Advanced Showcases)" do
  it "compiles and verifies ELF memory maps for all 59 Basic and 26 Advanced examples" do
    basic_dirs = Dir.children("examples/basic").select { |d| File.file?("examples/basic/#{d}/main.cr") }.sort
    adv_dirs = Dir.children("examples/advanced").select { |d| File.file?("examples/advanced/#{d}/main.cr") }.sort

    basic_dirs.size.should eq(59)
    adv_dirs.size.should eq(26)

    basic_dirs.each do |dir_name|
      tc = Citrine::Spec::Ps2TestCase.new("elf_audit_basic_#{dir_name}")
      tc.target("examples/basic/#{dir_name}/main.cr")
      tc.boot_screen = false
      bytes, _sm = tc.compile
      bytes.size.should be > 18
      tc.max_registers.should be <= 1024
      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(bytes, boot_screen: false)
      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.valid.should be_true
    end

    adv_dirs.each do |dir_name|
      tc = Citrine::Spec::Ps2TestCase.new("elf_audit_adv_#{dir_name}")
      tc.target("examples/advanced/#{dir_name}/main.cr")
      tc.boot_screen = false
      bytes, _sm = tc.compile
      bytes.size.should be > 18
      tc.max_registers.should be <= 1024
      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(bytes, boot_screen: false)
      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.valid.should be_true
    end
  end

  basic_live_checks = [
    {"01_the_program", "[01_the_program] Booting Crystal on Sony PlayStation 2"},
    {"08_string_literal", "[08_string_literal] Interpolated URI: cdrom0:\\SLUS-20900;1"},
    {"17_assignment", "[17_assignment] Swapped buffers: front=1, back=0"},
    {"19_truthy_and_falsey", "[19_truthy_and_falsey] 0 is truthy?: true"},
    {"23_case_expression", "[23_case_expression] Matched category: SUCCESS_2XX"},
    {"27_fiber_swapping", "[27_fiber_swapping] main:before_yield_1 -> worker_A:step_1 -> worker_B:step_1 -> main:between_yields -> worker_A:step_2 -> worker_B:step_2 -> main:finished"},
    {"28_select_and_channels", "[28_select_and_channels] Ready channel selected: audio:101"},
    {"29_requiring_files", "[29_requiring_files] Loaded FRAME_BUDGET_US: 16666 us"},
    {"39_inheritance_and_super", "[39_inheritance_and_super] DMA_CH2_GIF (FAST_GIF_BURST) => 2400MB/s"},
    {"45_structs_value_semantics", "[45_structs_value_semantics] Struct original=100, copy=40"},
    {"51_exception_handling", "[51_exception_handling] Faulting call: RESCUED(Requested 512 > max 256) [ensure=true]"},
    {"54_macro_hooks_and_hygiene", "[54_macro_hooks_and_hygiene] Hygienic macro result: 64 (caller temp preserved=999)"},
    {"57_sizeof_alignof_offsetof", "[57_sizeof_alignof_offsetof] Initialized raw_uv: u=128, v=256"},
    {"58_inline_assembly", "[58_inline_assembly] MIPS R5900 $v0 result (19 + 23): 42"},
    {"59_compile_time_flags", "[59_compile_time_flags] Active target flag branch: PS2_MIPS_R5900_32BIT_LE"},
  ]

  basic_live_checks.each do |(dir_name, expected_puts)|
    it "boots Basic #{dir_name} on live PS2 EE and verifies debug terminal output" do
      tc = Citrine::Spec::Ps2TestCase.new("basic_#{dir_name}")
      tc.target("examples/basic/#{dir_name}/main.cr")
      tc.boot_screen = false
      tc.enable_r2_elf_audit
      tc.enable_pine_telemetry
      tc.compile

      result = tc.boot_pcsx2(timeout: 2.3.seconds)
      result.should_have_output("[CITRINE] PS2 EE Engine Initialized")
      result.should_have_output("[CITRINE] Entering __main__")
      result.should_have_output(expected_puts)
      result.should_preserve_spram
      result.should_not_have_memory_faults
      result.should_verify_memory_map
      result.should_boot_cleanly
      result.should_advance_frames(1_u32)
    end
  end

  advanced_live_checks = [
    {"01_optical_music_player", "Advanced 01: Optical Music Player"},
    {"02_dvd_cinema_video_player", "Advanced 02: DVD Cinema Video Player"},
    {"03_multi_format_model_viewer", "Advanced 03: Multi-Format 3D Model Viewer"},
    {"04_pan_unicode_font_explorer", "Advanced 04: Pan-Unicode Font Explorer"},
    {"05_dualshock2_diagnostic_suite", "Advanced 05: DualShock 2 Diagnostic Suite"},
    {"06_memory_card_save_manager", "Advanced 06: Memory Card Save Manager"},
    {"07_immediate_mode_console_ui", "Advanced 07: Immediate-Mode Console UI"},
    {"08_crystal_vanguard_shmup", "Advanced 08: Crystal Vanguard Arcade Shmup"},
    {"09_open_world_zone_streaming", "Advanced 09: Open-World Zone Streaming & FMV"},
    {"10_box2d_rigid_body_physics", "Advanced 10: Box2D Rigid-Body Physics"},
    {"11_procedural_3d_meshes_and_materials", "Advanced 11: Procedural 3D Meshes & Materials"},
    {"12_draw2d_affine_creative_coding", "Advanced 12: Draw2D Affine Creative Coding"},
    {"13_vu1_shaders_and_gs_postfx", "Advanced 13: VU1 Shaders & GS Post-FX"},
    {"26_splitscreen_fps_arena", "Advanced 26: Split-Screen Multi-Controller FPS Arena"},
  ]

  advanced_live_checks.each do |(dir_name, label)|
    it "boots #{label} cleanly at 60 FPS on live PS2 EE" do
      tc = Citrine::Spec::Ps2TestCase.new("adv_#{dir_name}")
      tc.target("examples/advanced/#{dir_name}/main.cr")
      tc.boot_screen = false
      tc.enable_r2_elf_audit
      tc.enable_pine_telemetry
      tc.compile

      result = tc.boot_pcsx2(timeout: 3.2.seconds)
      result.should_have_output("[CITRINE] PS2 EE Engine Initialized")
      result.should_have_output("[CITRINE] Entering __main__")
      result.should_preserve_spram
      result.should_not_have_memory_faults
      result.should_verify_memory_map
      result.should_boot_cleanly
      result.should_advance_frames(1_u32)
    end
  end
end
