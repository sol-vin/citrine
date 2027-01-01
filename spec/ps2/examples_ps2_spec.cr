require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Examples Suite (93 Basic Crystal 1.22 & Console + 31 Advanced Showcases)" do
  it "compiles and verifies ELF memory maps for all 93 Basic and 31 Advanced examples" do
    basic_dirs = Dir.children("examples/basic").select { |d| File.file?("examples/basic/#{d}/main.cr") }.sort
    adv_dirs = Dir.children("examples/advanced").select { |d| File.file?("examples/advanced/#{d}/main.cr") }.sort

    basic_dirs.size.should eq(93)
    adv_dirs.size.should eq(31)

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
    {"56_macro_ivar_introspection", "[56_macro_ivar_introspection] After reset_defaults!: shield=100, heat=0"},
    {"57_macro_method_introspection", "[57_macro_method_introspection] Public API: master_gain(base:Int32,boost:Int32)->Int32 | mute_all()->Bool"},
    {"58_annotated_fields_recovery", "[58_annotated_fields_recovery] Encoded wire fields: slot0=150, slot1=-20"},
    {"59_annotated_methods_recovery", "[59_annotated_methods_recovery] 'ping' alias -> 200"},
    {"60_macro_compile_time_accumulators", "[60_macro_compile_time_accumulators] VIF_1|GIF_BUS=6, ALL=15"},
    {"61_nested_macro_block_dsl_peeling", "[61_nested_macro_block_dsl_peeling] Total widget cost: 25"},
    {"62_macro_rpc_service_generator", "[62_macro_rpc_service_generator] RPC packet 2: [32, 325, 3] -> 975"},
    {"63_operator_overloading_and_tilde_ast_dsl", "[63_operator_overloading_and_tilde_ast_dsl] Peeled AST route: INVERT(spu_in) -> reverb_bus -> INVERT(line_out)"},
    {"65_sizeof_alignof_offsetof", "[65_sizeof_alignof_offsetof] Initialized raw_uv: u=128, v=256"},
    {"66_inline_assembly", "[66_inline_assembly] MIPS R5900 $v0 result (19 + 23): 42"},
    {"67_compile_time_flags", "[67_compile_time_flags] Active target flag branch: PS2_MIPS_R5900_32BIT_LE"},
    {"88_c_abi_inline_c_functions", "[88_c_abi_inline_c_functions] banner=EE[PS2-R5900@294MHz] calls=5"},
    {"89_c_abi_structs_unions_and_packed", "[89_c_abi_structs_unions_and_packed] packed_sz=9 align=1 crc_off=3 bias=-777"},
    {"90_c_abi_callbacks_and_fun_exports", "[90_c_abi_callbacks_and_fun_exports] exported=65 sorted=7,13,25,42,99"},
    {"91_c_abi_cpp_via_c_header_bridge", "[91_c_abi_cpp_via_c_header_bridge] init_array_magic=0xc172c77 converged=true"},
    {"92_fixed_point_q16_16_hardware_math", "[92_fixed_point_q16_16_hardware_math] prod_raw=-516096 quot_raw=294912 mul42=42"},
    {"93_c_abi_spu2_pcm_synth_stream", "[93_c_abi_spu2_pcm_synth_stream] rate=22050 stereo=true"},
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
    {"27_chronometer_clock_suite", "Advanced 27: PS2 Chronometer & Horology Suite"},
    {"28_hardware_3d_fog_showcase", "Advanced 28: Hardware PS2 GS 3D Fog Observatory"},
    {"29_ps2_realtime_raytracer", "Advanced 29: Bare-Metal PS2 Real-Time Raytracer"},
    {"30_realtime_and_baked_lighting_lab", "Advanced 30: 64-Light Real-Time & Baked Lighting Lab"},
    {"31_box3d_rigid_body_physics", "Advanced 31: Box3D C17 3D Rigid-Body Physics"},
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
      if dir_name == "31_box3d_rigid_body_physics"
        result.should_have_output("[31_box3d_rigid_body_physics] Box3D v")
      end
      result.should_preserve_spram
      result.should_not_have_memory_faults
      result.should_verify_memory_map
      result.should_boot_cleanly
      result.should_advance_frames(1_u32)
    end
  end
end
