require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/iso/overlay_builder"

describe Citrine::ISO::OverlayBuilder do
  it "compiles all 11 3D showcases into valid COV1 MIPS R5900 overlays and packages 14_dynamic_overlay_screensaver_menu ISO" do
    menu_path = File.expand_path("examples/advanced/14_dynamic_overlay_screensaver_menu/main.cr")
    File.exists?(menu_path).should be_true

    Citrine::ISO::DiscManifest.reset!
    menu_src = File.read(menu_path)
    parser = Citrine::DslParser.new(menu_path)
    prog = parser.parse(menu_src)
    compiler = Citrine::BytecodeCompiler.new(menu_path)
    cbc_bytes = compiler.compile(prog)
    compiler.diagnostics.should be_empty

    manifest = Citrine::ISO::DiscManifest.current
    manifest.overlays.size.should eq(11)

    elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc_bytes, boot_screen: false)
    host_labels = Citrine::ElfBuilder.last_host_labels
    host_labels.has_key?("Citrine_OverlayLoad").should be_true
    host_labels.has_key?("Citrine_OverlayUnload").should be_true
    host_labels.has_key?("Citrine_OverlayCall").should be_true
    host_labels.has_key?("Citrine_GSDrawTexBatch3D").should be_true
    host_labels.has_key?("Citrine_RtcSeed").should be_true
    host_labels.has_key?("Citrine_GLStateControl").should be_true
    host_labels.has_key?("Citrine_GLRotate").should be_true
    host_labels.has_key?("Citrine_GLTexCoord").should be_true

    manifest.overlays.each do |ov_spec|
      built = Citrine::ISO::OverlayBuilder.build(
        ov_spec.id,
        ov_spec.target_name,
        ov_spec.source_path,
        host_labels
      )
      built.bytes.size.should eq(64 + built.text_bytes + built.rodata_bytes)
      (built.text_bytes % 16).should eq(0)
      (built.rodata_bytes % 16).should eq(0)
      built.text_bytes.should be <= Citrine::Runtime::MemoryMap::OVERLAY_TEXT_MAX_BYTES.to_i32
      built.rodata_bytes.should be <= Citrine::Runtime::MemoryMap::OVERLAY_RODATA_MAX.to_i32

      hdr = built.bytes[0, 64]
      magic = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x00, 4])
      active_id = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x04, 4])
      text_vaddr = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x08, 4])
      rodata_vaddr = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x10, 4])
      fn_init = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x1C, 4])
      fn_step = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x20, 4])
      fn_draw = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x24, 4])
      fn_shut = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x28, 4])
      checksum = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x38, 4])
      canary = IO::ByteFormat::LittleEndian.decode(UInt32, hdr[0x3C, 4])

      magic.should eq(Citrine::Runtime::MemoryMap::OVERLAY_HDR_MAGIC)
      active_id.should eq(ov_spec.id.to_u32)
      text_vaddr.should eq(Citrine::Runtime::MemoryMap::OVERLAY_TEXT_BASE)
      rodata_vaddr.should eq(Citrine::Runtime::MemoryMap::OVERLAY_RODATA_BASE)
      canary.should eq(Citrine::Runtime::MemoryMap::OVERLAY_HDR_CANARY)

      text_end = Citrine::Runtime::MemoryMap::OVERLAY_TEXT_BASE + built.text_bytes.to_u32
      [fn_init, fn_step, fn_draw, fn_shut].each do |ep|
        ep.should be >= Citrine::Runtime::MemoryMap::OVERLAY_TEXT_BASE
        ep.should be < text_end
      end

      text_slice = built.bytes[64, built.text_bytes]
      ro_slice = built.bytes[64 + built.text_bytes, built.rodata_bytes]
      Citrine::ISO::OverlayBuilder.compute_fnv1a_words(text_slice, ro_slice).should eq(checksum)
    end

    tmp_iso = File.expand_path("build/test_adv_menu_pkg.iso")
    Dir.mkdir_p(File.dirname(tmp_iso))
    Citrine::IsoBuilder.build(tmp_iso, cbc_bytes, elf_bytes: elf_bytes, boot_screen: false)
    File.exists?(tmp_iso).should be_true
    iso_data = File.read(tmp_iso)
    # Verify COV1 headers & EX01..EX11 entries exist in built ISO image
    (1..11).each do |idx|
      ovl_name = idx < 10 ? "EX0#{idx}.OVL" : "EX#{idx}.OVL"
      iso_data.includes?(ovl_name).should be_true
    end
  end

  it "compiles standalone main.cr for all Windows screensavers (18..22) and 3D GL blending examples (23..25) cleanly" do
    [
      "examples/advanced/18_win95_3d_pipes/main.cr",
      "examples/advanced/19_win95_3d_maze/main.cr",
      "examples/advanced/20_ps2_starfield_odyssey/main.cr",
      "examples/advanced/21_win95_mystify/main.cr",
      "examples/advanced/22_win95_3d_flowerbox/main.cr",
      "examples/advanced/23_gl_3d_blend_alchemy/main.cr",
      "examples/advanced/24_gl_3d_color_space_volume/main.cr",
      "examples/advanced/25_gl_3d_crystal_cathedral/main.cr",
    ].each do |rel_path|
      full = File.expand_path(rel_path)
      File.exists?(full).should be_true
      Citrine::ISO::DiscManifest.reset!
      src = File.read(full)
      prog = Citrine::DslParser.new(full).parse(src)
      bc = Citrine::BytecodeCompiler.new(full)
      cbc = bc.compile(prog)
      bc.diagnostics.should be_empty
      elf = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)
      elf.size.should be > 65536
    end

    # Verify 04_win95_3d_pipes has zero mismatched gold-valve overrides or Candy-Cane joint color splits
    pipes_src = File.read(File.expand_path("examples/advanced/18_win95_3d_pipes/src/sim/pipes_world.cr"))
    pipes_src.includes?("is_gold").should be_false
    pipes_src.includes?("0x953D919E").should be_false
    pipes_src.includes?("append_flange_valve").should be_true
    pipes_src.includes?("Citrine.rtc_seed").should be_true
  end
end
