require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/debugger/radare2_bridge"
require "../../src/citrine/debugger/pcsx2_bridge"
require "../../src/citrine/debugger/pine_client"
require "../../src/citrine/debugger/memory_dump_analyzer"

private record SoakHeartbeat,
  frame : Int32,
  active : Int32,
  pool_cap : Int32,
  spawned : Int32,
  despawned : Int32,
  moved : Int32,
  wdisp : Int32,
  cdisp : Int32,
  oob : Int32,
  angle : Int32,
  live_b : Int32,
  tot_b : Int32,
  gc_cycles : Int32,
  expm : Int32,
  canary_ok : Bool,
  elapsed_sec : Int32,
  fps : Int32,
  ee_pct : Int32

private def parse_soak_heartbeat(line : String) : SoakHeartbeat?
  return nil unless line.includes?("[SOAK] FRAME=")
  md = line.match(/FRAME=(\d+)\s+ACTIVE=(\d+)\/(\d+)\s+SPAWN=(\d+)\s+DEL=(\d+)\s+MOVED=(\d+)\s+WDISP=(\d+)\s+CDISP=(\d+)\s+OOB=(\d+)\s+ANG=(-?\d+)\s+LIVE_B=(\d+)\s+TOT_B=(\d+)\s+GC=(\d+)\s+EXPM=(\d+)\s+CANARY=(\w+)(?:\s+TIME=(\d+):(\d+):(\d+)\s+FPS=(\d+)\s+EE_PCT=(\d+))?/)
  return nil unless md
  elapsed = (md[16]? && md[17]? && md[18]?) ? (md[16].to_i * 3600 + md[17].to_i * 60 + md[18].to_i) : 0
  fps_val = md[19]? ? md[19].to_i : 0
  ee_val = md[20]? ? md[20].to_i : 0
  SoakHeartbeat.new(
    frame: md[1].to_i,
    active: md[2].to_i,
    pool_cap: md[3].to_i,
    spawned: md[4].to_i,
    despawned: md[5].to_i,
    moved: md[6].to_i,
    wdisp: md[7].to_i,
    cdisp: md[8].to_i,
    oob: md[9].to_i,
    angle: md[10].to_i,
    live_b: md[11].to_i,
    tot_b: md[12].to_i,
    gc_cycles: md[13].to_i,
    expm: md[14].to_i,
    canary_ok: md[15] == "OK",
    elapsed_sec: elapsed,
    fps: fps_val,
    ee_pct: ee_val
  )
end

describe "Citrine PS2 Long-Run Soak & 32 MB Memory-Map Audit: Verlet Windmill Chamber" do
  it "compiles multi-file examples/advanced/15_verlet_windmill_chamber, runs sustained PCSX2 soak, verifies ball spawning/deletion/movement, and audits 3x 32 MB RAM dumps" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      if ENV["REQUIRE_PCSX2"]? == "1"
        fail "PCSX2 + PS2 BIOS required (REQUIRE_PCSX2=1) but not found."
      end
      pending! "PCSX2 not available"
    end

    source_path = File.expand_path("examples/advanced/15_verlet_windmill_chamber/main.cr")
    File.exists?(source_path).should be_true

    dump_dir = File.expand_path("build/mem_dumps/verlet_windmill_soak")
    Dir.mkdir_p(dump_dir)

    # 1. Compile multi-file Crystal project -> .cbc -> CITRINE.ELF -> ISO9660
    Citrine::ISO::DiscManifest.reset!
    src = File.read(source_path)
    parser = Citrine::DslParser.new(source_path)
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new(source_path)
    cbc_bytes = compiler.compile(prog)
    cbc_bytes.size.should be > 1024

    elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc_bytes, boot_screen: false)
    elf_path = File.join(dump_dir, "CITRINE.ELF")
    File.write(elf_path, elf_bytes)

    if Citrine::Debugger::Radare2Bridge.available?
      r2_audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map(elf_path)
      r2_audit.valid.should be_true
    end

    iso_path = File.join(dump_dir, "verlet_windmill_soak.iso")
    Citrine::IsoBuilder.build(iso_path, cbc_bytes, elf_bytes: elf_bytes, boot_screen: false)

    # 2. Boot in PCSX2 and soak for ~42s, taking 3 full 32 MB RDRAM + 16 KB SPRAM dumps (t0, t1, t2)
    bridge = Citrine::Debugger::Pcsx2Bridge.new
    bridge.ensure_logging_configured
    pine_port = 28011

    log_lines = [] of String
    heartbeats = [] of SoakHeartbeat
    memory_errors = [] of String
    panics = [] of String
    dump_reports = [] of Citrine::Debugger::MemoryDumpAnalyzer::AuditReport
    capture_finished = false
    sampling_active = true

    snap_schedule = [5.0, 21.0, 38.0] # seconds after Entering __main__

    spawn do
      waited = 0.0
      while sampling_active && waited < 12.0
        break if log_lines.any? { |l| l.includes?("Entering __main__") }
        sleep 0.05.seconds
        waited += 0.05
      end

      t_main = Time.instant
      pine = Citrine::Debugger::PineClient.new(slot: pine_port, connect_timeout: 0.5.seconds, io_timeout: 4.0.seconds)

      snap_schedule.each_with_index do |sec, idx|
        while sampling_active && (Time.instant - t_main).total_seconds < sec
          sleep 0.1.seconds
        end
        break unless sampling_active

        label = "t#{idx}"
        if bundle = pine.dump_ps2_memory(dump_dir, label)
          rdram = File.read(bundle.rdram_path).to_slice
          spram = File.read(bundle.spram_path).to_slice
          rep = Citrine::Debugger::MemoryDumpAnalyzer.analyze(rdram, spram, label: label, elf_bytes: elf_bytes)
          dump_reports << rep
          File.write(File.join(dump_dir, "audit_#{label}.md"), rep.to_markdown)
          File.write(File.join(dump_dir, "audit_#{label}.json"), rep.to_pretty_json)
        end
      end

      capture_finished = true
    end

    begin
      early_exit = ->(_l : String) { capture_finished }
      bridge.spawn_pcsx2(
        iso_path: iso_path,
        batch: true,
        nogui: true,
        gdb_port: pine_port,
        timeout: 60.seconds,
        early_exit_predicate: early_exit
      ) do |line|
        log_lines << line
        if hb = parse_soak_heartbeat(line)
          heartbeats << hb
        end
        if line.includes?("[CITRINE MEMORY ERROR]") || line.includes?("Use-after-free") || line.includes?("out-of-bounds")
          memory_errors << line
        end
        if line.includes?("[CITRINE PANIC]")
          panics << line
        end
      end
    ensure
      sampling_active = false
    end

    File.write(File.join(dump_dir, "ee_console.log"), log_lines.join("\n"))

    # 3. Verify zero crashes, zero panics, zero memory errors
    panics.should be_empty
    memory_errors.should be_empty
    log_lines.any? { |l| l.includes?("[SOAK] INIT VerletWindmillChamber") }.should be_true

    # 4. Verify live physics liveness: spawning, offscreen deleting, continuous movement, spinning windmill
    heartbeats.size.should be >= 6
    heartbeats.all?(&.canary_ok).should be_true
    heartbeats.all? { |h| h.oob == 0 }.should be_true
    heartbeats.all? { |h| h.active <= h.pool_cap }.should be_true

    first_hb = heartbeats.first
    last_hb = heartbeats.last
    last_hb.frame.should be > first_hb.frame
    last_hb.spawned.should be > last_hb.pool_cap
    last_hb.despawned.should be >= 8
    last_hb.cdisp.should be > first_hb.cdisp
    heartbeats.count { |h| h.moved > 0 && h.wdisp > 0 }.should eq(heartbeats.size)
    # Windmill must actually be rotating across heartbeats
    heartbeats.map(&.angle).uniq.size.should be >= 3
    # Hardware COP0 Count HH:MM:SS wall-clock timer must advance monotonically and sustain >= 30 FPS
    last_hb.elapsed_sec.should be > first_hb.elapsed_sec + 10
    heartbeats.all? { |h| h.fps >= 30 }.should be_true

    # 5. Verify all 3 full 32 MB RDRAM + 16 KB SPRAM forensic dumps
    dump_reports.size.should eq(3)
    dump_reports.each do |rep|
      rep.valid?.should be_true
      rep.canaries_valid.should be_true
      rep.panic_buf_clean.should be_true
      rep.text_matches_elf.should eq(true)
      rep.rodata_matches_elf.should eq(true)
      rep.heap_walk.corrupt_chunks.should eq(0)
      rep.heap_walk.free_list_valid.should be_true
      rep.heap_walk.unpoisoned_freed_words.should eq(0)
      rep.heap_walk.unmapped_tail_non_zero_bytes.should eq(0_u32)
      rep.unused_fiber_slots_non_zero.should eq(0_u32)
    end

    # 6. Verify steady-state zero memory leaks across t0 -> t1 -> t2
    diff_01 = Citrine::Debugger::MemoryDumpAnalyzer.diff(dump_reports[0], dump_reports[1])
    diff_12 = Citrine::Debugger::MemoryDumpAnalyzer.diff(dump_reports[1], dump_reports[2])

    summary_io = IO::Memory.new
    summary_io.puts "# Verlet Windmill Chamber Live Soak — 32 MB Memory Audit Summary"
    summary_io.puts ""
    summary_io.puts "- Heartbeats logged: `#{heartbeats.size}` (last frame=`#{last_hb.frame}`, spawned=`#{last_hb.spawned}`, despawned=`#{last_hb.despawned}`, active=`#{last_hb.active}/#{last_hb.pool_cap}`, cdisp=`#{last_hb.cdisp}`)"
    summary_io.puts ""
    summary_io.puts diff_01.to_markdown
    summary_io.puts ""
    summary_io.puts diff_12.to_markdown
    summary_io.puts ""
    dump_reports.each do |r|
      summary_io.puts r.to_markdown
      summary_io.puts "---"
    end
    File.write(File.join(dump_dir, "SUMMARY.md"), summary_io.to_s)

    diff_01.frame_delta.should be > 300_i64
    diff_12.frame_delta.should be > 300_i64
    diff_12.leak_free?.should be_true
    diff_12.heap_top_delta.should eq(0_i64)
    diff_12.alive_payload_delta.should eq(0_i64)
    diff_12.explicit_allocs_delta.should eq(0_i64)
  end
end
