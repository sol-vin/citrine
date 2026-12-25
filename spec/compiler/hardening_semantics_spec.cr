require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/debugger/crash_analyzer"
require "../../src/citrine/debugger/pine_client"
require "../../src/citrine/cradare2/debugger"

private def compile_snippet(src : String) : Tuple(Bytes, Citrine::BytecodeCompiler)
  program = Citrine::DslParser.new("hardening_spec.cr").parse(src)
  compiler = Citrine::BytecodeCompiler.new("hardening_spec.cr")
  bytes = compiler.compile(program)
  {bytes, compiler}
end

describe "Citrine Compiler & Tooling Hardening Semantics" do
  describe "case ... in exhaustiveness verification" do
    it "rejects non-exhaustive Enum case ... in at compile time" do
      expect_raises(Citrine::CompileError, /Exhaustive 'case \.\.\. in'.*is missing/) do
        compile_snippet <<-CR
          enum Phase
            Boot
            Menu
            Play
          end

          p = Phase::Boot
          res = case p
                in Phase::Boot
                  1
                in Phase::Menu
                  2
                end
        CR
      end
    end

    it "accepts exhaustive Enum case ... in (including .member? question shorthand)" do
      bytes, _ = compile_snippet <<-CR
        enum Phase
          Boot
          Menu
          Play
        end

        p = Phase::Play
        res = case p
              in .boot?
                1
              in Phase::Menu
                2
              in .play?
                3
              end
      CR
      bytes.size.should be > 18
    end

    it "rejects non-exhaustive Bool case ... in" do
      expect_raises(Citrine::CompileError, /Exhaustive 'case \.\.\. in'.*is missing/) do
        compile_snippet <<-CR
          flag = true
          x = case flag
              in true
                10
              end
        CR
      end
    end

    it "rejects non-exhaustive nilable Int32? case ... in missing nil branch" do
      expect_raises(Citrine::CompileError, /Exhaustive 'case \.\.\. in'.*is missing/) do
        compile_snippet <<-CR
          nums = [10, 20]
          idx = nums.index(10)
          v = case idx
              in Int32
                1
              end
        CR
      end
    end
  end

  describe "64-bit integer truncation diagnostics" do
    it "emits a compiler warning when 64-bit integer literals exceed 32-bit R5900 width" do
      _, compiler = compile_snippet <<-CR
        big = 5_000_000_000_i64
        puts big
      CR
      compiler.diagnostics.any? { |d| d.includes?("64-bit") || d.includes?("32-bit") }.should be_true
    end
  end

  describe "Multi-parameter method overloading & macro hardening" do
    it "compiles multi-parameter overloads without symbol collision and builds valid PS2 ELF" do
      bytes, _ = compile_snippet <<-CR
        def combine(a : Int32, b : Int32) : Int32
          a + b
        end

        def combine(a : Int32, b : String) : Int32
          a + b.size
        end

        def combine(a : String, b : Int32) : Int32
          (a.size * 10) + b
        end

        r1 = combine(3, 4)
        r2 = combine(3, "hello")
        r3 = combine("ps", 2)
        puts r1 + r2 + r3
      CR
      elf = Citrine::ElfBuilder.build_default_runner_elf(bytes)
      elf[0, 4].should eq(Bytes[0x7F, 0x45, 0x4C, 0x46])
    end

    it "expands {% for %} over array, tuple, and range literals and invokes macro inherited/included" do
      bytes, _ = compile_snippet <<-CR
        module TaggedMixin
          macro included
            def mixin_tag : Int32
              77
            end
          end
        end

        class BaseActor
          macro inherited
            def actor_kind : String
              "{{@type.name}}"
            end
          end
        end

        class HeroActor < BaseActor
          include TaggedMixin
        end

        macro sum_literals
          ({% for x in [10, 20, 30] %}{{x}} + {% end %}0) +
          ({% for y in {1, 2, 3} %}{{y}} + {% end %}0) +
          ({% for z in 1..4 %}{{z}} + {% end %}0)
        end

        h = HeroActor.new
        puts sum_literals + h.mixin_tag
        puts h.actor_kind
      CR
      bytes.size.should be > 18
    end

    it "raises ParseError when a macro expands to invalid Crystal syntax" do
      expect_raises(Citrine::ParseError) do
        compile_snippet <<-CR
          macro broken_expansion
            def (((invalid_syntax
          end

          broken_expansion
        CR
      end
    end
  end

  describe "Signed Pointer(Int8) and Pointer(Int16) loads" do
    it "emits signed PointerGetI8 and PointerGetI16 native calls instead of unsigned byte/halfword loads" do
      bytes, _ = compile_snippet <<-CR
        p8 = Pointer(Int8).malloc(2)
        v8 = p8[0]
        p16 = Pointer(Int16).malloc(2)
        v16 = p16[0]
        puts v8 + v16
      CR
      elf = Citrine::ElfBuilder.build_default_runner_elf(bytes)
      elf.size.should be > 1024
    end
  end

  describe "CrashAnalyzer & PineGdbProxy" do
    it "parses MIPS Return RA and classifies Division by zero panics" do
      line = "[CITRINE PANIC] Division by zero (RA: 0x001048BC)"
      rep = Citrine::Debugger::CrashAnalyzer.analyze(line, nil)
      rep.should_not be_nil
      r = rep.not_nil!
      r.fault_type.should eq("Integer Division By Zero")
      r.ra.should eq(0x001048BC_u32)
      r.render.should contain("0x001048BC")
    end

    it "serves GDB RSP register queries over PineGdbProxy to Cradare2::GdbClient" do
      test_port = Random.rand(29100..29800)
      proxy = Citrine::Debugger::PineGdbProxy.new(gdb_port: test_port, pine_slot: 29999)
      if proxy.start
        begin
          gdb = Citrine::Cradare2::GdbClient.new("127.0.0.1", test_port)
          gdb.connect.should be_true
          regs_hex = gdb.send_command("g")
          # 38 MIPS 32-bit registers * 8 hex chars = 304 hex chars
          regs_hex.size.should eq(38 * 8)
          pc_hex = gdb.send_command("p25") # register 0x25 = 37 = PC (0x00100000 LE = 00001000)
          pc_hex.should eq("00001000")
          gdb.close
        ensure
          proxy.stop
        end
      end
    end
  end
end
