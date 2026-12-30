require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/iso/program_profile"
require "../../src/citrine/iso/elf_builder"

describe "Citrine PS2 Basic 01 & Native R5900 Codegen Verification" do
  it "compiles 07_immediate_mode_console_ui directly to native R5900 code and .rodata string constants without host pre-baking" do
    tc = Citrine::Spec::Ps2TestCase.new("native_r5900_codegen_spec")
    tc.target("examples/advanced/07_immediate_mode_console_ui/main.cr")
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

  it "boots basic/01_the_program on PCSX2, enters fn___main__, prints debug output, and preserves SPRAM" do
    tc = Citrine::Spec::Ps2TestCase.new("01_the_program_hw_spec")
    tc.target("examples/basic/01_the_program/main.cr")

    result = tc.boot_pcsx2(timeout: 5.0.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE] PS2 EE Engine Initialized")
    result.should_have_output("[CITRINE] Entering __main__")
    result.should_have_output("[01_the_program] Booting Crystal on Sony PlayStation 2")
  end
end
