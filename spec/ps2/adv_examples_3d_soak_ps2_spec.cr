require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/debugger/pcsx2_bridge"
require "../../src/citrine/debugger/pine_client"
require "../../src/citrine/debugger/memory_dump_analyzer"

private record AdvSoakRun,
  log_lines : Array(String),
  heartbeats : Array(String),
  dump_reports : Array(Citrine::Debugger::MemoryDumpAnalyzer::AuditReport)

private def run_adv_example_soak(name : String, source_rel : String, init_marker : String) : AdvSoakRun
  source_path = File.expand_path(source_rel)
  File.exists?(source_path).should be_true

  dump_dir = File.expand_path("build/mem_dumps/#{name}")
  Dir.mkdir_p(dump_dir)

  Citrine::ISO::DiscManifest.reset!
  src = File.read(source_path)
  parser = Citrine::DslParser.new(source_path)
  prog = parser.parse(src)
  compiler = Citrine::BytecodeCompiler.new(source_path)
  cbc_bytes = compiler.compile(prog)

  elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc_bytes, boot_screen: false)
  elf_path = File.join(dump_dir, "CITRINE.ELF")
  File.write(elf_path, elf_bytes)

  iso_path = File.join(dump_dir, "#{name}.iso")
  Citrine::IsoBuilder.build(iso_path, cbc_bytes, elf_bytes: elf_bytes, boot_screen: false)

  bridge = Citrine::Debugger::Pcsx2Bridge.new
  bridge.ensure_logging_configured
  pine_port = 28011

  log_lines = [] of String
  heartbeats = [] of String
  memory_errors = [] of String
  panics = [] of String
  cop2_warnings = [] of String
  dump_reports = [] of Citrine::Debugger::MemoryDumpAnalyzer::AuditReport

  sampling_active = true
  capture_finished = false
  snap_schedule = [4.5, 11.5, 19.0]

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

      tag = "t#{idx}"
      if bundle = pine.dump_ps2_memory(dump_dir, tag)
        rdram = File.read(bundle.rdram_path).to_slice
        spram = File.read(bundle.spram_path).to_slice
        rep = Citrine::Debugger::MemoryDumpAnalyzer.analyze(rdram, spram, label: tag, elf_bytes: elf_bytes)
        File.write(File.join(dump_dir, "audit_#{tag}.md"), rep.to_markdown)
        dump_reports << rep
      end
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
  log_lines.any? { |l| l.includes?(init_marker) }.should be_true
  heartbeats.size.should be >= 5
  heartbeats.all? { |h| h.includes?("CANARY=OK") }.should be_true

  # Verify real hardware HH:MM:SS clock advances & FPS >= 30
  fps_vals = heartbeats.compact_map { |h| h.match(/FPS=(\d+)/).try { |m| m[1].to_i } }
  fps_vals.size.should eq(heartbeats.size)
  fps_vals.all? { |f| f >= 30 }.should be_true

  sec_vals = heartbeats.compact_map do |h|
    h.match(/TIME=(\d+):(\d+):(\d+)/).try { |m| m[1].to_i * 3600 + m[2].to_i * 60 + m[3].to_i }
  end
  sec_vals.size.should eq(heartbeats.size)
  sec_vals.last.should be > sec_vals.first + 4

  # Verify 3x 32 MB RDRAM + 16 KB SPRAM forensic dumps and zero leaks t1 -> t2
  dump_reports.size.should eq(3)
  dump_reports.each do |rep|
    rep.valid?.should be_true
    rep.canaries_valid.should be_true
    rep.panic_buf_clean.should be_true
    rep.text_matches_elf.should eq(true)
    rep.rodata_matches_elf.should eq(true)
    rep.heap_walk.corrupt_chunks.should eq(0)
    rep.heap_walk.free_list_valid.should be_true
    rep.heap_walk.unmapped_tail_non_zero_bytes.should eq(0_u32)
  end

  diff_12 = Citrine::Debugger::MemoryDumpAnalyzer.diff(dump_reports[1], dump_reports[2])
  diff_12.frame_delta.should be > 150_i64
  diff_12.leak_free?.should be_true
  diff_12.heap_top_delta.should eq(0_i64)
  diff_12.alive_payload_delta.should eq(0_i64)
  diff_12.explicit_allocs_delta.should eq(0_i64)

  AdvSoakRun.new(log_lines, heartbeats, dump_reports)
end

describe "Citrine PS2 Advanced 3D Examples Soak & 32 MB Memory Audit Suite" do
  it "02_3d_verlet_cloth_and_spheres runs >= 30 FPS (target 60) with VU0 3D cloth, ZBUF Gouraud spheres, and 0 leaks" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end
    run = run_adv_example_soak(
      "cloth_3d_soak",
      "examples/advanced/16_3d_verlet_cloth_and_spheres/main.cr",
      "[SOAK] INIT VerletCloth3D"
    )
    last = run.heartbeats.last
    disp = last.match(/DISP=(\d+)/).try { |m| m[1].to_i } || 0
    disp.should be > 50
  end

  it "03_vu0_particle_nova runs 2,048 additive 3D VU0 particles >= 30 FPS (target 60) with 0 leaks" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end
    run = run_adv_example_soak(
      "particle_nova_soak",
      "examples/advanced/17_vu0_particle_nova/main.cr",
      "[SOAK] INIT ParticleNova3D"
    )
    drawn_vals = run.heartbeats.compact_map { |h| h.match(/DRAWN=(\d+)/).try { |m| m[1].to_i } }
    drawn_vals.any? { |d| d >= 500 }.should be_true
  end

  it "04_win95_3d_pipes grows Gouraud Z-buffered 3D pipes >= 30 FPS (target 60) with 0 leaks" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end
    run = run_adv_example_soak(
      "win95_pipes_soak",
      "examples/advanced/18_win95_3d_pipes/main.cr",
      "[SOAK] INIT Win95Pipes3D"
    )
    last = run.heartbeats.last
    segs = last.match(/SEGS=(\d+)/).try { |m| m[1].to_i } || 0
    jnts = last.match(/JNTS=(\d+)/).try { |m| m[1].to_i } || 0
    segs.should be >= 40
    jnts.should be >= 10
  end
end
