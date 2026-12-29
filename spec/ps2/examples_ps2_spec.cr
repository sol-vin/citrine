require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Examples Runner Suite" do
  examples = [
    {"01_hello_world", "Example 01: Hello World", false},
    {"02_shapes_and_text", "Example 02: Shapes and Text", false},
    {"03_entity_fibers", "Example 03: Entity Fibers", false},
    {"04_safety_and_panic", "Example 04: Safety and Panic", true},
    {"05_rng_logo_stress", "Example 05: Hardware Entropy RNG Multi-Logo Stress", false},
    {"06_dvd_bounce", "Example 06: DVD Bounce", false},
    {"07_primitives_2d_3d", "Example 07: Primitives 2D & 3D", false},
    {"08_controller_tester", "Example 08: Controller Tester", false},
    {"09_concurrency_showcase", "Example 09: Concurrency Showcase", false},
    {"10_cd_player", "Example 10: CD Player", false},
    {"11_macro_ecs_showcase", "Example 11: Macro & ECS Showcase", false},
    {"12_immediate_ui", "Example 12: Immediate-Mode UI", false},
    {"13_physics_and_particles", "Example 13: Physics & Verlet Particles", false},
    {"14_creative_coding", "Example 14: Creative Coding", false},
    {"15_rigid_body_physics", "Example 15: Rigid Body Physics", false},
    {"16_shaders_and_postfx", "Example 16: Shaders and Post-FX", false},
    {"17_inline_assembly", "Example 17: Inline Assembly & COP0 Telemetry", false},
    {"18_3d_models_and_materials", "Example 18: 3D Models & Materials", false},
    {"19_memory_card_save_manager", "Example 19: Memory Card & Save Data Manager", false},
    {"20_crystal_vanguard_shmup", "Example 20: Crystal Vanguard Arcade Starfighter", false},
    {"21_gta_streaming_and_fmv", "Example 21: GTA Disc Streaming & FMV", false},
    {"22_video_player", "Example 22: DVD Video Player", false},
    {"23_model_viewer", "Example 23: 3D Model Viewer", false},
    {"24_font_explorer", "Example 24: Multi-Format Font Explorer", false},
  ]

  examples.each do |(dir_name, label, expects_panic)|
    it "boots and verifies #{label} on live PS2 EE" do
      tc = Citrine::Spec::Ps2TestCase.new(dir_name)
      tc.target("examples/#{dir_name}/main.cr")
      tc.boot_screen = false
      tc.enable_r2_elf_audit
      tc.enable_pine_telemetry unless expects_panic
      bytes, sm = tc.compile
      bytes.size.should be > 18
      tc.max_registers.should be <= 1024

      result = tc.boot_pcsx2(timeout: expects_panic ? 5.seconds : 3.2.seconds)
      result.should_have_output("[CITRINE] PS2 EE Engine Initialized")
      result.should_have_output("[CITRINE] Entering __main__")
      result.should_preserve_spram
      result.should_not_have_memory_faults
      result.should_verify_memory_map
      if expects_panic
        result.should_panic_with("CITRINE KERNEL FAULT TEST")
      else
        result.should_boot_cleanly
        result.should_advance_frames(1_u32)
      end
    end
  end
end
