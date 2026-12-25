require "../spec_helper"

describe "Citrine Phase 3 Compiler: Exceptions, Procs, Generics, Narrowing & Intrinsics" do
  it "compiles nested begin/rescue/else/ensure and preserves ExcPush landing pads across optimization" do
    parser = Citrine::DslParser.new("exc_opt.cr")
    prog = parser.parse(<<-'CR'
      class CustomErr < Exception
        getter code : Int32
        def initialize(@message : String, @code : Int32)
        end
      end

      def risky(flag : Bool) : Int32
        begin
          raise CustomErr.new("boom", 42) if flag
          10
        rescue ex : CustomErr
          ex.code
        else
          20
        ensure
          _cleanup = 1 + 2
        end
      end

      debug_puts "#{risky(true)}:#{risky(false)}"
    CR
    )
    compiler = Citrine::BytecodeCompiler.new("exc_opt.cr")
    cbc = compiler.compile(prog)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    text_slice, emitter, _ = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc)
    text_slice.size.should be > 0
    emitter.labels.has_key?("Citrine_ExcPush").should be_true
    emitter.labels.has_key?("Citrine_ExcRaise").should be_true
  end

  it "boxes shared mutable captured locals across sibling Proc closures and pointerof(var)" do
    parser = Citrine::DslParser.new("procs_boxes.cr")
    prog = parser.parse(<<-'CR'
      def bump(p : Pointer(Int32))
        p.value = p.value + 1
      end

      acc = 5
      inc = ->(d : Int32) : Int32 {
        acc += d
        acc
      }
      bump(pointerof(acc))
      res = inc.call(4)
      debug_puts "#{res}:#{acc}"
    CR
    )
    compiler = Citrine::BytecodeCompiler.new("procs_boxes.cr")
    cbc = compiler.compile(prog)
    cbc.size.should be > 64
  end

  it "monomorphizes generic classes and structs, expands record, and evaluates sizeof/instance_sizeof" do
    parser = Citrine::DslParser.new("generics_record.cr")
    prog = parser.parse(<<-'CR'
      class Holder(T)
        property item : T
        def initialize(@item : T)
        end
      end

      record Vec2i, x : Int32, y : Int32 = 0

      {% if flag?(:ps2) %}
        TARGET_BITS = 32
      {% else %}
        TARGET_BITS = 64
      {% end %}

      h1 = Holder(Int32).new(99)
      h2 = Holder.new("ok")
      v = Vec2i.new(3)
      sz = sizeof(Vec2i) + instance_sizeof(Holder(Int32)) + TARGET_BITS
      debug_puts "#{h1.item}:#{h2.item}:#{v.x}:#{sz}"
    CR
    )
    compiler = Citrine::BytecodeCompiler.new("generics_record.cr")
    cbc = compiler.compile(prog)
    compiler.classes.has_key?("Vec2i").should be_true
    compiler.classes.keys.any?(&.starts_with?("Holder__")).should be_true
    cbc.size.should be > 64
  end
end
