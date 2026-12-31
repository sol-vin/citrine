require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/iso/elf_builder"

describe "Module Block Inlining, yield self Substitution & Class Variable Namespace Preservation" do
  it "substitutes yielded module aliases (Citrine::UI.scope do |ui|) and shares module @@class_vars across inlined calls" do
    src = <<-'CR'
      require "citrine"
      require "citrine/ui"

      vol = 75
      vsync_on = true

      Citrine::UI.scope do |ui|
        ui.panel(40, 40, 260, 180, "AUDIO & VIDEO")
        ui.label("MASTER VOLUME", 60, 72)
        vol = ui.slider_int("VOLUME LEVEL", vol, 0, 100, 60, 92, 180)
        vsync_on = ui.checkbox("VSYNC LOCK", vsync_on, 60, 122)
        if ui.button("RESET", 60, 152, 120, 24)
          vol = 50
        end
      end

      puts "UI_ITEMS=#{Citrine::UI.item_count} VOL=#{vol} VSYNC=#{vsync_on}"
    CR

    parser = Citrine::DslParser.new("ui_scope_inlining_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("ui_scope_inlining_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty

    io = IO::Memory.new
    Citrine::Disassembler.new(io).disassemble(cbc)
    disasm = io.to_s
    disasm.should contain("AUDIO & VIDEO")
    disasm.should contain("MASTER VOLUME")
    disasm.should contain("VSYNC LOCK")
    disasm.should contain("RESET")
    # Ensure @@item_count resolved consistently under UI:: rather than leaking into __main__::
    disasm.should_not contain("__main__::@@item_count")
  end

  it "resolves unqualified sibling module calls and nested block methods inside Citrine.draw_2d / Draw2D.card" do
    src = <<-'CR'
      require "citrine"
      require "citrine/draw2d"

      angle = 45.0_f32
      Citrine.draw_2d do |d|
        d.card(16, 12, 300, 44, Color::DarkBlue, Color::Cyan) do
          d.text("AFFINE HEADER CARD", 12, 8, 16, Color::Gold)
        end

        d.transform(x: 320, y: 224, rot: angle, scale: 1.25_f32) do
          d.rect(-24, -24, 48, 48, Color::Magenta)
          d.text("SPINNING LABEL", -40, -6, 10, Color::White)
        end
      end
    CR

    parser = Citrine::DslParser.new("draw2d_nested_inlining_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("draw2d_nested_inlining_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty

    io = IO::Memory.new
    Citrine::Disassembler.new(io).disassemble(cbc)
    disasm = io.to_s
    disasm.should contain("AFFINE HEADER CARD")
    disasm.should contain("SPINNING LABEL")
  end

  it "compiles StaticArray[...] bracket literals with element type inference and []= mutation" do
    src = <<-'CR'
      require "citrine"

      flags = StaticArray[false, true, false, false]
      rates = StaticArray[0.25_f32, 0.50_f32, 0.75_f32, 1.0_f32]
      pts = StaticArray[Vector3.new(1.0_f32, 2.0_f32, 3.0_f32), Vector3.new(4.0_f32, 5.0_f32, 6.0_f32)]

      flags[0] = true
      rates[2] = rates[2] * 2.0_f32
      puts "#{flags[0]} #{rates[2]} #{pts[1].z}"
    CR

    parser = Citrine::DslParser.new("static_array_literal_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("static_array_literal_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty

    io = IO::Memory.new
    Citrine::Disassembler.new(io).disassemble(cbc)
    disasm = io.to_s
    disasm.should contain("native:ArrayNew")
    disasm.should contain("native:ArraySet")
    disasm.should contain("FloatAlu")
  end

  it "boxes and captures free variables referenced only inside StringInterpolation within closures" do
    src = <<-'CR'
      require "citrine"

      slot_hw_port = StaticArray[0, 1, 2, 3]
      cb = ->(p_i : Int32) { "PAD #{slot_hw_port[p_i] + 1}" }
      slot_hw_port[1] = 1
      puts cb.call(1)
    CR

    parser = Citrine::DslParser.new("closure_interp_capture_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("closure_interp_capture_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty

    io = IO::Memory.new
    Citrine::Disassembler.new(io).disassemble(cbc)
    disasm = io.to_s
    disasm.should contain("native:BoxNew")
    disasm.should contain("native:BoxUnbox")
  end
end
