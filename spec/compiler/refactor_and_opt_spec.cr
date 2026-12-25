require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/compiler/cbc_container"
require "../../src/citrine/disassembler/disassembler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/iso/text_segment_builder"

describe "Citrine Refactoring, Optimizer & Link-Time Tree-Shaking Suite" do
  it "folds 32-bit shifts, bitwise ops, and products accurately without 16-bit truncation" do
    source = <<-CRYSTAL
      def compute_constants
        sh = 1
        amt = 20
        big_shift = sh << amt
        p1 = 1000
        p2 = 1000
        million = p1 * p2
        u1 = 20000
        u2 = 20000
        forty_k = u1 + u2
        big_shift + million + forty_k
      end
    CRYSTAL

    prog = Citrine::DslParser.new("fold32.cr").parse(source)
    compiler = Citrine::BytecodeCompiler.new("fold32.cr")
    cbc = compiler.compile(prog)

    decoded = Citrine::CbcContainer.decode(cbc).not_nil!
    fn = compiler.functions.find { |f| f.name == "compute_constants" }.not_nil!

    # Entire constant chain 1_048_576 + 1_000_000 + 40_000 = 2_088_576 folds into ConstPool!
    int_consts = decoded.constants.select { |c| c.type == Citrine::ConstType::Int32 }.map(&.int_val)
    int_consts.should contain(2_088_576)
    fn.instructions.any? { |i| i.opcode == Citrine::Opcode::Shift }.should be_false
    fn.instructions.any? { |i| i.opcode == Citrine::Opcode::Mul }.should be_false
  end

  it "round-trips all ConstType variants (including Vec2) through CbcContainer and Disassembler" do
    fn = Citrine::CompiledFunction.new("__main__", 0_u8)
    fn.num_registers = 2_u8
    fn.instructions = [
      Citrine::Instruction.encode_ab_imm(Citrine::Opcode::LoadConst, 0_u8, 0_u16),
      Citrine::Instruction.encode_ab_imm(Citrine::Opcode::Return, 0_u8, 0_u16),
    ]
    consts = [
      Citrine::ConstValue.new(Citrine::ConstType::Vec2, float_val: 12.5_f32, float_val2: -3.25_f32),
      Citrine::ConstValue.new(Citrine::ConstType::Color, uint_val: 0xFF112233_u32),
      Citrine::ConstValue.new(Citrine::ConstType::Int32, int_val: -123456),
      Citrine::ConstValue.new(Citrine::ConstType::Bool, int_val: 1),
      Citrine::ConstValue.new(Citrine::ConstType::String, int_val: 0, str_val: "ps2_vec"),
    ]
    strings = ["ps2_vec"]

    encoded = Citrine::CbcContainer.encode([fn], consts, strings)
    decoded = Citrine::CbcContainer.decode(encoded).not_nil!
    decoded.constants.size.should eq(5)
    decoded.constants[0].type.should eq(Citrine::ConstType::Vec2)
    decoded.constants[0].f32_val.should eq(12.5_f32)
    decoded.constants[0].f32_val2.should eq(-3.25_f32)
    decoded.constants[1].u32_val.should eq(0xFF112233_u32)
    decoded.constants[2].int_val.should eq(-123456)
    decoded.constants[4].str_val.should eq("ps2_vec")

    buf_io = IO::Memory.new
    Citrine::Disassembler.new(buf_io).disassemble(encoded)
    buf_io.to_s.should contain("Vec2(12.5, -3.25)")
  end

  it "lazily loads stdlib prelude and strips unreferenced stdlib methods from .cbc" do
    hello_prog = Citrine::DslParser.new("hello.cr").parse("puts \"Hello PS2\"\n")
    hello_comp = Citrine::BytecodeCompiler.new("hello.cr")
    hello_cbc = hello_comp.compile(hello_prog)
    hello_dec = Citrine::CbcContainer.decode(hello_cbc).not_nil!

    hello_dec.functions.map(&.name).should eq(["__main__"])
    hello_cbc.size.should be < 250

    set_src = <<-CRYSTAL
      s = Set(Int32).new
      s.add(42)
      puts s.includes?(42)
    CRYSTAL
    set_prog = Citrine::DslParser.new("set.cr").parse(set_src)
    set_comp = Citrine::BytecodeCompiler.new("set.cr")
    set_cbc = set_comp.compile(set_prog)
    set_names = Citrine::CbcContainer.decode(set_cbc).not_nil!.functions.map(&.name)

    set_names.should contain("Set__Int32#initialize")
    set_names.should contain("Set__Int32#add")
    set_names.should contain("Set__Int32#includes?")
    set_names.should_not contain("Set__Int32#|")
    set_names.should_not contain("Set__Int32#&")
    set_names.should_not contain("Set__Int32#-")
  end

  it "tree-shakes unreachable runtime subroutines in .text while transitively linking needed helpers" do
    # 1. Minimal Hello World: active .text stays well inside the 16 KB R5900 L1 I-Cache
    hello_prog = Citrine::DslParser.new("min.cr").parse("Citrine.boot_screen(false)\nputs \"Hi\"\n")
    hello_cbc = Citrine::BytecodeCompiler.new("min.cr").compile(hello_prog)
    hello_prof = Citrine::ISO::ProgramProfile.from_cbc(hello_cbc)
    hello_ro = Citrine::ISO::RodataSegmentBuilder.build(hello_prof)
    hello_tsb = Citrine::ISO::TextSegmentBuilder.new(hello_prof, hello_ro, hello_cbc, keep_all_stubs: false)
    _, hello_emitter = hello_tsb.build

    hello_tsb.active_code_bytes.should be < 3072
    hello_emitter.labels.has_key?("debug_puts").should be_true
    hello_emitter.labels.has_key?("citrine_vm_panic").should be_true
    hello_emitter.labels.has_key?("Citrine_FsReadFile").should be_false
    hello_emitter.labels.has_key?("Citrine_TcpConnect").should be_false
    hello_emitter.labels.has_key?("Citrine_DrawCube").should be_false

    # 2. Filesystem read: transitively pulls in FAT32 & block I/O helpers, omits TCP & 3D
    fs_prog = Citrine::DslParser.new("fs.cr").parse("Citrine.boot_screen(false)\ndata = File.read(\"hdd0:/test.txt\")\nputs data\n")
    fs_cbc = Citrine::BytecodeCompiler.new("fs.cr").compile(fs_prog)
    fs_prof = Citrine::ISO::ProgramProfile.from_cbc(fs_cbc)
    fs_ro = Citrine::ISO::RodataSegmentBuilder.build(fs_prof)
    fs_tsb = Citrine::ISO::TextSegmentBuilder.new(fs_prof, fs_ro, fs_cbc, keep_all_stubs: false)
    _, fs_emitter = fs_tsb.build

    fs_emitter.labels.has_key?("Citrine_FsReadFile").should be_true
    fs_emitter.labels.has_key?("Citrine_PeripheralProbe").should be_true
    fs_emitter.labels.has_key?("fat32_mount").should be_true
    fs_emitter.labels.has_key?("Citrine_StringAlloc").should be_true
    fs_emitter.labels.has_key?("Citrine_TcpConnect").should be_false
    fs_emitter.labels.has_key?("Citrine_DrawCube").should be_false
  end
end
