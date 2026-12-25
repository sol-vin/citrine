require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/iso/program_profile"
require "../../src/citrine/iso/elf_builder"

describe "Citrine PS2 Example 01: Hello World & Live Telemetry" do
  it "compiles 01_hello_world directly to native R5900 code and .rodata string constants without host pre-baking" do
    tc = Citrine::Spec::Ps2TestCase.new("01_hello_world_codegen_spec")
    tc.target("examples/01_hello_world/main.cr")
    bytes, _ = tc.compile

    profile = Citrine::ISO::ProgramProfile.from_cbc(bytes)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_bytes, emitter, mips_comp = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, bytes)

    mips_comp.should_not be_nil
    mips_comp.not_nil!.main_fn_idx.should_not be_nil
    rodata.const_str_addrs.size.should be > 0
    rodata.digit_table_addr.should be >= 0x00500000_u32
    rodata.font_table_addr.should be >= 0x00500000_u32
    text_bytes.size.should be < 262_144
    emitter.labels.has_key?("Citrine_DrawCircle").should be_true
    emitter.labels.has_key?("Citrine_DrawText").should be_true
  end

  it "boots 01_hello_world on PCSX2, enters fn___main__, and preserves SPRAM" do
    tc = Citrine::Spec::Ps2TestCase.new("01_hello_world_hw_spec")
    tc.target("examples/01_hello_world/main.cr")

    result = tc.boot_pcsx2(timeout: 8.0.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE] PS2 EE Engine Initialized")
    result.should_have_output("[CITRINE] Entering __main__")
  end
end
