require "../spec_helper"
require "../../src/citrine/iso/mips_compiler"
require "../../src/citrine/iso/text_segment_builder"
require "../../src/citrine/iso/rodata_segment_builder"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/debugger/radare2_bridge"

describe "Citrine Tier 1: MIPS R5900 Native Dispatch & AOT Codegen Suite" do
  it "translates 2D graphics native calls into MIPS subroutine branches" do
    source = <<-CRYSTAL
      Citrine.draw_rectangle(10, 20, 100, 50, 0xFF0000FF)
      Citrine.draw_circle(50, 50, 25, 0x00FF00FF)
      Citrine.draw_line(0, 0, 100, 100, 0x0000FFFF)
    CRYSTAL

    parser = Citrine::DslParser.new("draw.cr")
    prog = parser.parse(source)
    compiler = Citrine::BytecodeCompiler.new("draw.cr")
    cbc_bytes = compiler.compile(prog)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_bytes)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_bytes, emitter, mips_comp = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc_bytes)

    text_bytes.size.should be > 100
    mips_comp.should_not be_nil

    # Verify that the emitter recorded calls to our runtime subroutines
    emitter.labels.has_key?("Citrine_DrawRectangle").should be_true
    emitter.labels.has_key?("Citrine_DrawCircle").should be_true
    emitter.labels.has_key?("Citrine_DrawLine").should be_true
  end

  it "translates audio and CDDA calls into SPU2 machine instructions" do
    source = <<-CRYSTAL
      Citrine.play_sound(1)
      Citrine.set_volume(200)
      Citrine.play_cdda(2)
      Citrine.stop_cdda
    CRYSTAL

    parser = Citrine::DslParser.new("audio.cr")
    prog = parser.parse(source)
    compiler = Citrine::BytecodeCompiler.new("audio.cr")
    cbc_bytes = compiler.compile(prog)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_bytes)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_bytes, emitter, mips_comp = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc_bytes)

    emitter.labels.has_key?("Citrine_PlaySound").should be_true
    emitter.labels.has_key?("Citrine_SetVolume").should be_true
    emitter.labels.has_key?("Citrine_StopSound").should be_true
  end

  it "translates collection and dynamic array operations into leaf subroutines" do
    source = <<-CRYSTAL
      arr = [10, 20, 30]
      arr << 40
      val = arr[1]
      arr[2] = 99
      sz = arr.size
      popped = arr.pop
    CRYSTAL

    parser = Citrine::DslParser.new("coll.cr")
    prog = parser.parse(source)
    compiler = Citrine::BytecodeCompiler.new("coll.cr")
    cbc_bytes = compiler.compile(prog)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_bytes)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_bytes, emitter, mips_comp = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc_bytes)

    emitter.labels.has_key?("Citrine_ArrayNew").should be_true
    emitter.labels.has_key?("Citrine_ArrayPush").should be_true
    emitter.labels.has_key?("Citrine_ArrayGet").should be_true
    emitter.labels.has_key?("Citrine_ArraySet").should be_true
    emitter.labels.has_key?("Citrine_ArraySize").should be_true
    emitter.labels.has_key?("Citrine_ArrayPop").should be_true
  end

  it "translates input controller action mapping calls" do
    source = <<-CRYSTAL
      pressed = Action.is_pressed?(:jump)
      down = Action.is_down?(:fire)
      released = Action.is_released?(:pause)
    CRYSTAL

    parser = Citrine::DslParser.new("input.cr")
    prog = parser.parse(source)
    compiler = Citrine::BytecodeCompiler.new("input.cr")
    cbc_bytes = compiler.compile(prog)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_bytes)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_bytes, emitter, mips_comp = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc_bytes)

    emitter.labels.has_key?("Citrine_ActionPressed").should be_true
    emitter.labels.has_key?("Citrine_ActionDown").should be_true
    emitter.labels.has_key?("Citrine_ActionReleased").should be_true
  end

  it "shares out-of-line debug pointer checks and fuses static .bss accesses to keep large games under 1.5 MB .text" do
    body = String.build do |io|
      io << "module BigEngine\n"
      io << "  @@acc : Int32 = 0\n"
      io << "  @@label : String = \"init\"\n"
      io << "  def self.step(p32 : Pointer(Int32), p8 : Pointer(UInt8), tag : String)\n"
      io << "    @@label = tag\n"
      300.times do |i|
        idx = i % 32
        io << "    p32[#{idx}] = p32[#{(idx + 1) % 32}] &+ p8[#{idx}].to_i32 &+ @@acc\n"
        io << "    p8[#{idx}] = (p32[#{idx}] & 0xFF).to_u8\n"
        io << "    @@acc = @@acc &+ p32[#{idx}]\n"
      end
      io << "  end\n"
      io << "end\n"
      io << "buf32 = Pointer(Int32).malloc(32)\n"
      io << "buf8 = Pointer(UInt8).malloc(32)\n"
      io << "BigEngine.step(buf32, buf8, \"tick\")\n"
    end

    # Debug mode (`release_mode = false`, matching Web Studio default): ~2,100 pointer/.bss ops
    # Previously inlined ~420 bytes per op (~940+ KB for 2,100 ops; 5.29 MB on doo-ci).
    # Shared `citrine_chk_*` + `citrine_bss_store` keeps `.text` ~133 KB (< 180 KB, within 32 KB of --release)!
    parser = Citrine::DslParser.new("big_debug.cr", release_mode: false)
    prog = parser.parse(body)
    compiler = Citrine::BytecodeCompiler.new("big_debug.cr")
    compiler.release_mode = false
    cbc_debug = compiler.compile(prog)

    rel_parser = Citrine::DslParser.new("big_rel.cr", release_mode: true)
    rel_prog = rel_parser.parse(body)
    rel_compiler = Citrine::BytecodeCompiler.new("big_rel.cr")
    rel_compiler.release_mode = true
    cbc_rel = rel_compiler.compile(rel_prog)
    rel_profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_rel)
    rel_rodata = Citrine::ISO::RodataSegmentBuilder.build(rel_profile)
    rel_text_bytes, _, _ = Citrine::ISO::TextSegmentBuilder.build(rel_profile, rel_rodata, cbc_rel)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_debug)
    profile.release_mode.should be_false
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_bytes, emitter, _ = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc_debug)

    text_bytes.size.should be < 180_000
    (text_bytes.size - rel_text_bytes.size).should be < 32_768
    emitter.labels.has_key?("citrine_chk_pg2").should be_true
    emitter.labels.has_key?("citrine_chk_ps2").should be_true
    emitter.labels.has_key?("citrine_chk_pg0").should be_true
    emitter.labels.has_key?("citrine_chk_ps0").should be_true
    emitter.labels.has_key?("citrine_bss_store").should be_true
    emitter.labels.has_key?("Citrine_UafTrap").should be_true
    emitter.labels.has_key?("Citrine_BoundsTrap").should be_true
    emitter.labels.has_key?("Citrine_PromoteScratchIfNeeded").should be_true

    elf_debug = Citrine::ElfBuilder.build_default_runner_elf(cbc_debug)
    audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_debug)
    audit.valid.should be_true
    audit.errors.should be_empty
  end
end
