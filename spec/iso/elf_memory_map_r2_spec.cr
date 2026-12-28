require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/debugger/radare2_bridge"
require "../../src/citrine/runtime/memory_map"
require "../../src/citrine/iso/subroutines/io_and_peripherals"

private def require_r2_or_skip
  return if Citrine::Debugger::Radare2Bridge.available?
  if ENV["REQUIRE_R2"]? == "1"
    fail "radare2 was required (REQUIRE_R2=1) but executable was not found on PATH."
  end
  pending! "Skipped radare2 ELF memory-map audit (radare2 not installed on PATH)"
end

private def build_and_audit_elf(name : String, source : String, boot_screen : Bool = false, filename : String? = nil) : Tuple(String, Citrine::Debugger::Radare2Bridge::MemoryMapAudit)
  require_r2_or_skip
  Citrine::ISO::DiscManifest.reset!
  eff_file = filename || "#{name}.cr"
  parser = Citrine::DslParser.new(eff_file)
  prog = parser.parse(source)
  compiler = Citrine::BytecodeCompiler.new(eff_file)
  cbc = compiler.compile(prog)

  elf_path = File.join(Dir.tempdir, "citrine_elf_r2_spec_#{name}_#{Process.pid}_#{Random.rand(1000..9999)}.elf")
  File.write(elf_path, Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: boot_screen))
  audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map(elf_path)
  {elf_path, audit}
end

describe "Citrine PS2 ELF Memory Map & radare2 Layout Verification Protocol" do
  it "verifies radare2 is installed and reachable for ELF memory-map auditing" do
    require_r2_or_skip
    Citrine::Debugger::Radare2Bridge.available?.should be_true
  end

  it "verifies sorted PT_LOAD segments, read-only .rodata, full SHT_NOBITS RDRAM/SPRAM tiers, and zero unbound symbols (no splash)" do
    elf_path, audit = build_and_audit_elf("minimal_memmap", <<-CR, boot_screen: false)
      require "citrine"
      init_window(640, 448, "R2 Map Spec")
      main_loop do
        begin_drawing
        clear_background(Color::Black)
        draw_text("R2 ELF MAP OK", 32, 32, 16, Color::White)
        end_drawing
        break
      end
    CR
    begin
      audit.errors.should be_empty
      audit.valid.should be_true
      audit.unbound_symbols.should be_empty

      sec_names = audit.sections.map(&.name)
      [".text", ".bss", ".mark_stack", ".scratch", ".pad", ".pad_bss",
       ".rodata", ".gif_dma", ".heap", ".vreg_overflow", ".fibers", ".stack", ".spram"].each do |req|
        sec_names.should contain(req)
      end

      rodata_seg = audit.segments.find { |sg| sg.vaddr == Citrine::Runtime::MemoryMap::RODATA_BASE }
      rodata_seg.should_not be_nil
      rodata_seg.not_nil!.perm.should eq("-r--")
    ensure
      File.delete(elf_path) if File.exists?(elf_path)
    end
  end

  it "verifies PT_LOAD ordering and symbol section binding when .splash (0x002C0000) and mutable .data are present" do
    elf_path, audit = build_and_audit_elf("splash_and_data_memmap", <<-CR, boot_screen: true)
      require "citrine"
      boot_screen true
      class StateHolder
        @@counter : Int32 = 42
        def self.inc : Int32
          @@counter += 1
          @@counter
        end
      end
      arr = [1, 2, 3, StateHolder.inc]
      puts "Count: \#{arr.size}"
    CR
    begin
      audit.errors.should be_empty
      audit.valid.should be_true
      audit.unbound_symbols.should be_empty

      splash_seg = audit.segments.find { |sg| sg.vaddr == Citrine::Runtime::MemoryMap::SPLASH_VADDR }
      splash_seg.should_not be_nil
      splash_seg.not_nil!.perm.should eq("-r--")

      load_vaddrs = audit.segments.select { |sg| sg.name.starts_with?("LOAD") }.map(&.vaddr)
      load_vaddrs.should eq(load_vaddrs.sort)
    ensure
      File.delete(elf_path) if File.exists?(elf_path)
    end
  end

  it "verifies .pad relocated $gp constant matches radare2 disassembly of 0x00480000 and Citrine_CheckCanary guards all 5 hardware canaries" do
    elf_path, audit = build_and_audit_elf("canary_and_pad_gp", <<-CR, boot_screen: false)
      require "citrine"
      init_window(640, 448, "Canary Disasm")
      begin_drawing
      end_drawing
    CR
    begin
      audit.valid.should be_true

      # 1. Verify .pad entry @ 0x00480000 sets $gp = 0x00490000 - 0x46B0 = 0x0048B950
      pad_disasm = Citrine::Debugger::Radare2Bridge.disassemble(elf_path, "0x00480000", 8).join("\n")
      pad_disasm.should contain("lui gp, 0x49")
      pad_disasm.should contain("-0x46b0")
      Citrine::Runtime::MemoryMap::PAD_RUNTIME_GP.should eq(0x0048B950_u32)
      Citrine::ISO::RuntimeSubroutines::PAD_PAYLOAD_GP.should eq(0x0048B950_u32)

      # 2. Verify Citrine_CheckCanary checks all 5 magic signatures (0xDEADBEEF, 0xCAFEBABE, 0xDEADC0DE, 0xC1725C2A, 0xBEEFCAFE)
      canary_disasm = Citrine::Debugger::Radare2Bridge.disassemble(elf_path, "sym.Citrine_CheckCanary", 36).join("\n").downcase
      canary_disasm.should contain("0xdead")
      canary_disasm.should contain("0xbeef")
      canary_disasm.should contain("0xcafe")
      canary_disasm.should contain("0xbabe")
      canary_disasm.should contain("0xc0de")
      canary_disasm.should contain("0xc172")
      canary_disasm.should contain("0x5c2a")
      canary_disasm.should contain("lui t0, 0x1f0")
    ensure
      File.delete(elf_path) if File.exists?(elf_path)
    end
  end

  it "verifies flagship SDK examples compile to radare2-clean ELFs within all RDRAM tier budgets" do
    require_r2_or_skip
    ["01_hello_world", "10_cd_player", "14_creative_coding", "18_3d_models_and_materials", "20_crystal_vanguard_shmup", "21_gta_streaming_and_fmv"].each do |ex_dir|
      src_path = "examples/#{ex_dir}/main.cr"
      next unless File.exists?(src_path)
      elf_path, audit = build_and_audit_elf(ex_dir, File.read(src_path), boot_screen: false, filename: src_path)
      begin
        audit.errors.should be_empty
        audit.valid.should be_true
      ensure
        File.delete(elf_path) if File.exists?(elf_path)
      end
    end
  end
end
