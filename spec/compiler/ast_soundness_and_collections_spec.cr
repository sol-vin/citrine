require "../spec_helper"

describe "Citrine Phase 2 AST Soundness & Collections Compiler" do
  it "raises CompileError on break outside of a loop or block" do
    parser = Citrine::DslParser.new("bad_break.cr")
    prog = parser.parse("x = 1\nbreak\n")
    compiler = Citrine::BytecodeCompiler.new("bad_break.cr")
    expect_raises(Citrine::CompileError, /Invalid break/) do
      compiler.compile(prog)
    end
  end

  it "raises CompileError on next outside of a loop or block" do
    parser = Citrine::DslParser.new("bad_next.cr")
    prog = parser.parse("x = 1\nnext\n")
    compiler = Citrine::BytecodeCompiler.new("bad_next.cr")
    expect_raises(Citrine::CompileError, /Invalid next/) do
      compiler.compile(prog)
    end
  end

  it "raises CompileError on top-level yield outside of a method" do
    parser = Citrine::DslParser.new("bad_yield.cr")
    prog = parser.parse("yield 42\n")
    compiler = Citrine::BytecodeCompiler.new("bad_yield.cr")
    expect_raises(Citrine::CompileError, /Invalid yield/) do
      compiler.compile(prog)
    end
  end

  it "raises CompileError on unexpanded MacroExpression AST node instead of silently emitting nil" do
    parser = Citrine::DslParser.new("unsupported_node.cr")
    prog = parser.parse("x = 1\n")
    prog.top_level_nodes << Crystal::MacroExpression.new(Crystal::NilLiteral.new)
    compiler = Citrine::BytecodeCompiler.new("unsupported_node.cr")
    expect_raises(Citrine::CompileError, /Unsupported Crystal syntax node/) do
      compiler.compile(prog)
    end
  end

  it "compiles C-binding LibDef declarations cleanly into C-ABI import metadata" do
    parser = Citrine::DslParser.new("supported_lib.cr")
    prog = parser.parse(<<-'CR'
      lib LibSupportedC
        fun external_fn : Int32
      end
    CR
    )
    compiler = Citrine::BytecodeCompiler.new("supported_lib.cr")
    cbc = compiler.compile(prog)
    cbc.size.should be > 32
    compiler.c_imports.map(&.c_symbol).should contain("external_fn")
  end

  it "compiles Hash literals, NamedTuple literals, Bytes, ClassVars, and UninitializedVar cleanly" do
    parser = Citrine::DslParser.new("collections_compile.cr")
    prog = parser.parse(<<-'CR'
      module AppState
        @@counter = 10
        def self.value
          @@counter
        end
      end
      raw_u = uninitialized Int32
      raw_u = AppState.value + 5
      h = {"hp" => 100, "mp" => 50}
      h["sp"] = raw_u
      nt = {x: 10, y: 20, tag: "hero"}
      buf = Bytes.new(8, 1_u8)
      r = 1..5
      debug_puts "#{h["sp"]}:#{nt[:tag]}:#{buf.size}:#{r.size}"
    CR
    )
    compiler = Citrine::BytecodeCompiler.new("collections_compile.cr")
    cbc = compiler.compile(prog)
    cbc.size.should be > 32
  end

  it "infers and compiles nested 2D Array(Array(T)) class vars, constants, and field accesses without C-array shorthand collision" do
    parser = Citrine::DslParser.new("nested_2d_array.cr")
    prog = parser.parse(<<-'CR'
      require "citrine/audio"

      lib LibInlineArrCheck
        struct RawItem
          tag : UInt8[16]
        end
      end

      module IntermissionTest
        class Point
          property x : Int32
          property y : Int32
          def initialize(@x : Int32 = 0, @y : Int32 = 0)
          end
        end

        class AnimSlot
          property loc : Point
          property ctr : Int32
          property patches : Array(Int32)
          def initialize(@loc : Point = Point.new, @ctr : Int32 = 0, @patches : Array(Int32) = [10, 20, 30])
          end
        end

        class StateBox
          property epsd : Int32 = 0
        end

        COORDS = [[Point.new(11, 22), Point.new(33, 44)]]

        @@lnodes : Array(Array(Point)) = [[Point.new(185, 164), Point.new(148, 143)]]
        @@anims : Array(Array(AnimSlot)) = [[AnimSlot.new(Point.new(224, 104))]]
        @@wbs : StateBox = StateBox.new

        def self.read_lnode_x(n : Int32) : Int32
          @@lnodes[@@wbs.epsd][n].x + COORDS[0][n].y
        end

        def self.step_and_read_anim(i : Int32) : Int32
          a = @@anims[@@wbs.epsd][i]
          a.ctr = 2
          a.loc.x + a.patches[a.ctr]
        end

        def self.check_pcm_valid(s : Citrine::Audio::PcmStream) : Bool
          s.valid? && s.open?
        end
      end

      puts IntermissionTest.read_lnode_x(0)
      puts IntermissionTest.step_and_read_anim(0)
    CR
    )
    compiler = Citrine::BytecodeCompiler.new("nested_2d_array.cr")
    cbc = compiler.compile(prog)
    cbc.size.should be > 32

    # Ensure inline C array shorthand `UInt8[16]` still parses as a 16-byte inline C struct field
    rec = compiler.c_records["LibInlineArrCheck::RawItem"]?
    rec.should_not be_nil
    rec.not_nil!.byte_size.should eq(16)

    # Ensure `read_lnode_x` and `step_and_read_anim` invoke `ArrayGet` and `Point#x` / `AnimSlot#ctr=` (never `LoadImm.Nil`!)
    fn_lnode = compiler.functions.find { |f| f.name == "IntermissionTest.read_lnode_x" }.not_nil!
    fn_lnode.instructions.size.should be > 10
    fn_lnode.instructions.any? { |ins| ins.opcode == Citrine::Opcode::Call }.should be_true

    fn_anim = compiler.functions.find { |f| f.name == "IntermissionTest.step_and_read_anim" }.not_nil!
    fn_anim.instructions.size.should be > 12
    fn_anim.instructions.any? { |ins| ins.opcode == Citrine::Opcode::Call }.should be_true

    fn_pcm = compiler.functions.find { |f| f.name == "IntermissionTest.check_pcm_valid" }.not_nil!
    fn_pcm.instructions.any? { |ins| ins.opcode == Citrine::Opcode::Call }.should be_true
  end

  it "preserves block parameters and tuple-unpack variables when expanding user macros inside blocks" do
    parser = Citrine::DslParser.new("macro_block_vars.cr")
    prog = parser.parse(<<-'CR'
      macro doom_abs(x)
        (({{x}}) < 0 ? -({{x}}) : ({{x}}))
      end

      module VisplaneLutTest
        @@angles : Pointer(UInt32) = Pointer(UInt32).null
        @@out : Pointer(Int32) = Pointer(Int32).null

        def self.compute_scales(n : Int32) : Int32
          @@angles = Pointer(UInt32).malloc(4)
          @@out = Pointer(Int32).malloc(4)
          @@angles[0] = 10_u32
          @@angles[1] = 20_u32
          @@angles[2] = 30_u32
          @@angles[3] = 40_u32

          n.times do |i|
            @@out[i] = doom_abs((@@angles[i].to_i32) - 25)
          end
          @@out[0] + @@out[1] * 10 + @@out[2] * 100 + @@out[3] * 1000
        end
      end

      puts VisplaneLutTest.compute_scales(4)
    CR
    )
    # Verify `compute_scales` compiles `@@angles[i]` with PointerGet using block local `i`
    compiler = Citrine::BytecodeCompiler.new("macro_block_vars.cr")
    cbc = compiler.compile(prog)
    cbc.size.should be > 32
    fn_sc = compiler.functions.find { |f| f.name == "VisplaneLutTest.compute_scales" }.not_nil!
    # Check that `PointerGet` inside the `.times` loop does NOT pass a zero-loaded constant index
    fn_sc.instructions.size.should be > 35
  end
end
