require "../spec_helper"
require "../../src/citrine/mips/mips_emitter"
require "../../src/citrine/mips/assembler"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/parser/dsl_parser"

describe "Citrine EE COP2 / VU0 Macro Mode & MMI Emitters" do
  it "emits exact R5900 COP2 load/store, register move, and 4-wide VU0 SIMD words" do
    e = Citrine::MIPS::MipsEmitter.new
    e.lqc2(1, 0, Citrine::MIPS::S0)
    e.sqc2(11, 16, Citrine::MIPS::S0)
    e.qmfc2(Citrine::MIPS::T0, 1)
    e.qmtc2(Citrine::MIPS::T1, 2)
    e.cfc2(Citrine::MIPS::T6, 17)
    e.vadd(7, 1, 2)
    e.vsub(10, 21, 9)
    e.vmul_bc(7, 7, 20, 3) # vmulw.xyzw vf7, vf7, vf20w
    e.vmula(7, 7)
    e.vmadd(9, 8, 8)
    e.vabs(13, 13)
    e.vnop
    e.pnor(Citrine::MIPS::T6, Citrine::MIPS::ZERO, Citrine::MIPS::ZERO)

    words = e.words
    # LQC2 vf1, 0(s0): opcode 0x36, base=16, ft=1
    words[0].should eq((0x36_u32 << 26) | (16_u32 << 21) | (1_u32 << 16))
    # SQC2 vf11, 16(s0): opcode 0x3E, base=16, ft=11, off=16
    words[1].should eq((0x3E_u32 << 26) | (16_u32 << 21) | (11_u32 << 16) | 16_u32)
    # QMFC2 t0, vf1: opcode 0x12, rs=0x01, rt=8, fs=1
    words[2].should eq((0x12_u32 << 26) | (0x01_u32 << 21) | (8_u32 << 16) | (1_u32 << 11))
    # QMTC2 t1, vf2: opcode 0x12, rs=0x05, rt=9, fd=2
    words[3].should eq((0x12_u32 << 26) | (0x05_u32 << 21) | (9_u32 << 16) | (2_u32 << 11))
    # CFC2 t6, vi17 (MAC): opcode 0x12, rs=0x02, rt=14, id=17
    words[4].should eq((0x12_u32 << 26) | (0x02_u32 << 21) | (14_u32 << 16) | (17_u32 << 11))
    # VADD.xyzw vf7, vf1, vf2
    words[5].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (2_u32 << 16) | (1_u32 << 11) | (7_u32 << 6) | 0x28_u32)
    # VSUB.xyzw vf10, vf21, vf9
    words[6].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (9_u32 << 16) | (21_u32 << 11) | (10_u32 << 6) | 0x2C_u32)
    # VMULw.xyzw vf7, vf7, vf20w (func = 0x18 | 3 = 0x1B)
    words[7].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (20_u32 << 16) | (7_u32 << 11) | (7_u32 << 6) | 0x1B_u32)
    # VMULA.xyzw ACC, vf7, vf7
    words[8].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (7_u32 << 16) | (7_u32 << 11) | (0x0A_u32 << 6) | 0x3E_u32)
    # VMADD.xyzw vf9, vf8, vf8
    words[9].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (8_u32 << 16) | (8_u32 << 11) | (9_u32 << 6) | 0x29_u32)
    # VABS.xyzw vf13, vf13
    words[10].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (13_u32 << 16) | (13_u32 << 11) | (0x07_u32 << 6) | 0x3D_u32)
    # VNOP
    words[11].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0B_u32 << 6) | 0x3F_u32)
    # PNOR t6, zero, zero (MMI3 0x13 / 0x29)
    words[12].should eq((0x1C_u32 << 26) | (14_u32 << 11) | (0x13_u32 << 6) | 0x29_u32)
  end

  it "assembles inline COP2 instructions matching MipsEmitter encodings" do
    words = Citrine::MIPS::Assembler.assemble(<<-ASM)
      lqc2 vf1, 0($s0)
      sqc2 vf11, 16($s0)
      qmfc2 $t0, vf1
      qmtc2 $t1, vf2
      vabs.xyzw vf13, vf13
      vnop
    ASM
    words.size.should eq(6)
    words[0].should eq((0x36_u32 << 26) | (16_u32 << 21) | (1_u32 << 16))
    words[1].should eq((0x3E_u32 << 26) | (16_u32 << 21) | (11_u32 << 16) | 16_u32)
    words[2].should eq((0x12_u32 << 26) | (0x01_u32 << 21) | (8_u32 << 16) | (1_u32 << 11))
    words[3].should eq((0x12_u32 << 26) | (0x05_u32 << 21) | (9_u32 << 16) | (2_u32 << 11))
    words[4].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0F_u32 << 21) | (13_u32 << 16) | (13_u32 << 11) | (0x07_u32 << 6) | 0x3D_u32)
    words[5].should eq((0x12_u32 << 26) | (1_u32 << 25) | (0x0B_u32 << 6) | 0x3F_u32)
  end

  it "compiles unary bitwise NOT (~x) using NOR(x, x) instead of vreg 0" do
    src = <<-CR
      def align4(n : Int32) : Int32
        (n + 3) & ~3
      end
      align4(49)
    CR
    prog = Citrine::DslParser.new("bitnot_test.cr").parse(src)
    compiler = Citrine::BytecodeCompiler.new("bitnot_test.cr")
    compiler.compile(prog)

    nor_instrs = compiler.functions.flat_map(&.instructions).select do |inst|
      inst.opcode == Citrine::Opcode::Bitwise && inst.subop == Citrine::BitwiseSubOp::Nor.value
    end
    nor_instrs.should_not be_empty
    nor_instrs.each do |inst|
      inst.a.should eq(inst.b)
      inst.a.should_not eq(0_u8)
    end
  end
end
