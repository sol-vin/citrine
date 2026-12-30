require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/debugger/pcsx2_bridge"
require "../../src/citrine/debugger/pine_client"
require "../../src/citrine/debugger/memory_dump_analyzer"

private def count_nonzero_bytes(slice : Bytes, offset : Int32, length : Int32) : Int32
  cnt = 0
  i = 0
  while i < length
    cnt += 1 if slice[offset + i] != 0_u8
    i += 1
  end
  cnt
end

describe "00_adv_example_menu Dynamic MIPS R5900 Code Overlay Loader & Offloader PS2 Hardware Verification" do
  it "boots with 0 example code in RAM, dynamically loads & swaps multiple COV1 overlays, and completely zeroes code/rodata/fibers/VRAM on unload" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end

    source_path = File.expand_path("examples/advanced/14_dynamic_overlay_screensaver_menu/main.cr")
    File.exists?(source_path).should be_true

    dump_dir = File.expand_path("build/mem_dumps/adv_example_menu_overlay")
    Dir.mkdir_p(dump_dir)

    Citrine::ISO::DiscManifest.reset!
    src = File.read(source_path)
    prog = Citrine::DslParser.new(source_path).parse(src)
    compiler = Citrine::BytecodeCompiler.new(source_path)
    cbc_bytes = compiler.compile(prog)
    compiler.diagnostics.should be_empty

    # VirtualInput schedule (at 60 FPS):
    # - Frame   1..95  : Sitting on Menu UI (0 overlays in RAM -> dump t0_menu_boot at ~1.0s)
    # - Frame 100      : Press Down     -> moves cursor to index 1 (`02_3d_verlet_cloth_and_spheres`)
    # - Frame 112      : Press Down     -> moves cursor to index 2 (`03_vu0_particle_nova`)
    # - Frame 126      : Press Circle   -> chooses & mounts `OVL/EX03.OVL` directly via Circle confirm!
    # - Frame 210..232 : Hold Tri+Cir   -> offloads `EX03.OVL` back to Menu via 18-frame Triangle+Circle chord!
    # - Frame 252      : Press Up       -> moves cursor from index 2 to index 1
    # - Frame 264      : Press Up x2    -> wraps cursor from index 1 -> 0 -> 10 (`11_gl_3d_crystal_cathedral`)
    # - Frame 290      : Press Cross    -> chooses & mounts `OVL/EX11.OVL` via Cross confirm!
    # - Frame 385      : Press L1       -> swaps to index 9 (`OVL/EX10.OVL`)! (dump t1_loaded)
    # - Frame 495      : Press L1       -> swaps to index 8 (`OVL/EX09.OVL`)!
    # - Frame 605      : Press Start    -> completely offloads active overlay back to Menu UI (0 B example code in RAM -> dump t2_unloaded)!
    up_mask = (1_u16 << 4)    # Button::Up
    dn_mask = (1_u16 << 6)    # Button::Down
    tri_mask = (1_u16 << 12)  # Button::Triangle
    cir_mask = (1_u16 << 13)  # Button::Circle
    x_mask = (1_u16 << 14)    # Button::Cross
    l1_mask = (1_u16 << 10)   # Button::L1
    start_mask = (1_u16 << 3) # Button::Start

    schedule = [
      Citrine::ISO::VirtualInput.new(100_u32, dn_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(112_u32, dn_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(126_u32, cir_mask, 4_u16),
      Citrine::ISO::VirtualInput.new(210_u32, tri_mask | cir_mask, 22_u16),
      Citrine::ISO::VirtualInput.new(252_u32, up_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(264_u32, up_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(276_u32, up_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(290_u32, x_mask, 4_u16),
      Citrine::ISO::VirtualInput.new(385_u32, l1_mask, 4_u16),
      Citrine::ISO::VirtualInput.new(495_u32, l1_mask, 4_u16),
      Citrine::ISO::VirtualInput.new(605_u32, start_mask, 4_u16),
    ]

    elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc_bytes, schedule, boot_screen: false)
    elf_path = File.join(dump_dir, "CITRINE.ELF")
    File.write(elf_path, elf_bytes)

    iso_path = File.join(dump_dir, "adv_example_menu.iso")
    Citrine::IsoBuilder.build(
      iso_path,
      cbc_bytes,
      elf_bytes: elf_bytes,
      input_schedule: schedule,
      boot_screen: false
    )

    bridge = Citrine::Debugger::Pcsx2Bridge.new
    bridge.ensure_logging_configured
    pine_port = 28011

    log_lines = [] of String
    heartbeats = [] of String
    load_logs = [] of String
    unload_logs = [] of String
    memory_errors = [] of String
    panics = [] of String
    cop2_warnings = [] of String

    rdram_snaps = Hash(String, Bytes).new
    audit_reports = Hash(String, Citrine::Debugger::MemoryDumpAnalyzer::AuditReport).new

    sampling_active = true
    capture_finished = false

    spawn do
      waited = 0.0
      while sampling_active && waited < 12.0
        break if log_lines.any? { |l| l.includes?("[SOAK] INIT AdvExampleMenu") }
        sleep 0.05.seconds
        waited += 0.05
      end

      t_init = Time.instant
      pine = Citrine::Debugger::PineClient.new(slot: pine_port, connect_timeout: 0.5.seconds, io_timeout: 4.0.seconds)

      # 1) Dump t0_menu while sitting on Menu before frame 130 (~1.0s after INIT)
      while sampling_active && (Time.instant - t_init).total_seconds < 1.0
        sleep 0.05.seconds
      end
      if sampling_active && (b0 = pine.dump_ps2_memory(dump_dir, "t0_menu"))
        r0 = File.read(b0.rdram_path).to_slice
        s0 = File.read(b0.spram_path).to_slice
        rep0 = Citrine::Debugger::MemoryDumpAnalyzer.analyze(r0, s0, label: "t0_menu", elf_bytes: elf_bytes)
        File.write(File.join(dump_dir, "audit_t0_menu.md"), rep0.to_markdown)
        rdram_snaps["t0_menu"] = r0
        audit_reports["t0_menu"] = rep0
      end

      # 2) Wait until at least 3 dynamic overlays have been mounted, then dump t1_loaded while active!
      w_load = 0.0
      while sampling_active && w_load < 14.0
        break if load_logs.size >= 3
        sleep 0.1.seconds
        w_load += 0.1
      end
      sleep 0.6.seconds if sampling_active
      if sampling_active && (b1 = pine.dump_ps2_memory(dump_dir, "t1_loaded"))
        r1 = File.read(b1.rdram_path).to_slice
        s1 = File.read(b1.spram_path).to_slice
        rep1 = Citrine::Debugger::MemoryDumpAnalyzer.analyze(r1, s1, label: "t1_loaded", elf_bytes: elf_bytes)
        File.write(File.join(dump_dir, "audit_t1_loaded.md"), rep1.to_markdown)
        rdram_snaps["t1_loaded"] = r1
        audit_reports["t1_loaded"] = rep1
      end

      # 3) Wait until final Start button offloads the active overlay back to the Menu (`unload_logs.size >= 2`), then dump t2_unloaded!
      w_unl = 0.0
      while sampling_active && w_unl < 16.0
        break if unload_logs.size >= 2
        sleep 0.1.seconds
        w_unl += 0.1
      end
      sleep 0.5.seconds if sampling_active
      if sampling_active && (b2 = pine.dump_ps2_memory(dump_dir, "t2_unloaded"))
        r2 = File.read(b2.rdram_path).to_slice
        s2 = File.read(b2.spram_path).to_slice
        rep2 = Citrine::Debugger::MemoryDumpAnalyzer.analyze(r2, s2, label: "t2_unloaded", elf_bytes: elf_bytes)
        File.write(File.join(dump_dir, "audit_t2_unloaded.md"), rep2.to_markdown)
        rdram_snaps["t2_unloaded"] = r2
        audit_reports["t2_unloaded"] = rep2
      end

      capture_finished = true
    end

    early_exit = ->(_line : String) : Bool { capture_finished }

    begin
      bridge.spawn_pcsx2(
        iso_path: iso_path,
        timeout: 36.seconds,
        early_exit_predicate: early_exit
      ) do |line|
        log_lines << line
        heartbeats << line if line.includes?("[SOAK] FRAME=")
        load_logs << line if line.includes?("[MENU] LOADED ID=")
        unload_logs << line if line.includes?("[MENU] OFFLOADED")
        memory_errors << line if line.includes?("[CITRINE MEMORY ERROR]") || line.includes?("Use-after-free") || line.includes?("out-of-bounds")
        panics << line if line.includes?("[CITRINE PANIC]")
        cop2_warnings << line if line.includes?("Possible old value used in COP2 code")
      end
    ensure
      sampling_active = false
    end

    File.write(File.join(dump_dir, "ee_console.log"), log_lines.join("\n"))

    panics.should be_empty
    memory_errors.should be_empty
    cop2_warnings.should be_empty
    load_logs.size.should be >= 4
    unload_logs.size.should be >= 1
    heartbeats.all? { |h| h.includes?("CANARY=OK") }.should be_true

    # Verify explicit Circle-chosen (3) & Cross-chosen (11) & L1-swapped (10, 9) 3D GL overlays all mounted cleanly!
    loaded_ids = load_logs.compact_map { |l| l.match(/ID=(\d+)/).try { |m| m[1].to_i } }
    loaded_seeds = load_logs.compact_map { |l| l.match(/SEED=(\d+)/).try { |m| m[1].to_u64 } }
    loaded_ids.includes?(3).should be_true
    loaded_ids.includes?(11).should be_true
    loaded_ids.includes?(10).should be_true
    loaded_ids.includes?(9).should be_true
    unload_logs.size.should be >= 2
    loaded_ids.uniq.size.should be >= 4
    loaded_seeds.uniq.size.should eq(loaded_seeds.size)

    # Verify unloaded log confirms 0 B code/rodata and 100% GS VRAM reclamation (`7424` blocks free!)
    last_unl = unload_logs.last
    last_unl.includes?("ACTIVE_ID=0").should be_true
    last_unl.includes?("CODE_B=0").should be_true
    last_unl.includes?("RO_B=0").should be_true
    last_unl.includes?("VRAM_FREE=7424").should be_true

    # Verify all 3 forensic 32 MB RDRAM + 16 KB SPRAM audits pass completely cleanly!
    ["t0_menu", "t1_loaded", "t2_unloaded"].each do |tag|
      rep = audit_reports[tag]
      rep.valid?.should be_true
      rep.canaries_valid.should be_true
      rep.panic_buf_clean.should be_true
      rep.text_matches_elf.should eq(true)
      rep.rodata_matches_elf.should eq(true)
      rep.heap_walk.corrupt_chunks.should eq(0)
      rep.heap_walk.free_list_valid.should be_true
      rep.unused_fiber_slots_non_zero.should eq(0_u32)
    end

    # Forensic RDRAM byte-level proof of code loading & offloading:
    r0 = rdram_snaps["t0_menu"]
    r1 = rdram_snaps["t1_loaded"]
    r2 = rdram_snaps["t2_unloaded"]

    ovl_meta = Citrine::Runtime::MemoryMap::OVERLAY_META_ADDR.to_i32
    ovl_text = Citrine::Runtime::MemoryMap::OVERLAY_TEXT_BASE.to_i32
    ovl_text_len = Citrine::Runtime::MemoryMap::OVERLAY_TEXT_MAX_BYTES.to_i32
    ovl_ro = Citrine::Runtime::MemoryMap::OVERLAY_RODATA_BASE.to_i32
    ovl_ro_len = Citrine::Runtime::MemoryMap::OVERLAY_RODATA_MAX.to_i32
    ovl_bss = Citrine::Runtime::MemoryMap::OVERLAY_BSS_BASE.to_i32
    ovl_bss_len = (Citrine::Runtime::MemoryMap::MARK_STACK_BASE - Citrine::Runtime::MemoryMap::OVERLAY_BSS_BASE).to_i32

    # 1) On boot menu (`t0_menu`): 0 bytes of example overlay code/rodata/bss exist in PS2 RAM!
    count_nonzero_bytes(r0, ovl_meta, 64).should eq(0)
    count_nonzero_bytes(r0, ovl_text, ovl_text_len).should eq(0)
    count_nonzero_bytes(r0, ovl_ro, ovl_ro_len).should eq(0)

    # 2) While an example is mounted (`t1_loaded`): COV1 header magic & live R5900 machine code reside at 0x002C0000+
    IO::ByteFormat::LittleEndian.decode(UInt32, r1[ovl_meta, 4]).should eq(Citrine::Runtime::MemoryMap::OVERLAY_HDR_MAGIC)
    IO::ByteFormat::LittleEndian.decode(UInt32, r1[ovl_meta + 4, 4]).should be > 0_u32
    count_nonzero_bytes(r1, ovl_text, ovl_text_len).should be > 1024

    # 3) After offloading back to Menu (`t2_unloaded`): 100% of `.ovl_meta`, `.ovl_text`, `.ovl_rodata`, and `.ovl_bss` are wiped to 0!
    count_nonzero_bytes(r2, ovl_meta, 64).should eq(0)
    count_nonzero_bytes(r2, ovl_text, ovl_text_len).should eq(0)
    count_nonzero_bytes(r2, ovl_ro, ovl_ro_len).should eq(0)
    count_nonzero_bytes(r2, ovl_bss, ovl_bss_len).should eq(0)
  end
end
