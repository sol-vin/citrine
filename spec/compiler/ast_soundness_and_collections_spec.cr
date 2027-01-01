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
end
