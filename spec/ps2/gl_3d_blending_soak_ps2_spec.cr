require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/debugger/pcsx2_bridge"
require "../../src/citrine/debugger/pine_client"
require "../../src/citrine/debugger/memory_dump_analyzer"

private record GLBlendSoakRun,
  log_lines : Array(String),
  heartbeats : Array(String),
  dump_reports : Array(Citrine::Debugger::MemoryDumpAnalyzer::AuditReport)

private def run_gl_3d_blend_soak(
  name : String,
  source_rel : String,
  init_marker : String,
  schedule : Array(Citrine::ISO::VirtualInput) = [] of Citrine::ISO::VirtualInput,
) : GLBlendSoakRun
  source_path = File.expand_path(source_rel)
  File.exists?(source_path).should be_true

  dump_dir = File.expand_path("build/mem_dumps/#{name}")
  Dir.mkdir_p(dump_dir)

  Citrine::ISO::DiscManifest.reset!
  src = File.read(source_path)
  prog = Citrine::DslParser.new(source_path).parse(src)
  compiler = Citrine::BytecodeCompiler.new(source_path)
  cbc_bytes = compiler.compile(prog)
  compiler.diagnostics.should be_empty

  elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc_bytes, schedule, boot_screen: false)
  elf_path = File.join(dump_dir, "CITRINE.ELF")
  File.write(elf_path, elf_bytes)

  iso_path = File.join(dump_dir, "#{name}.iso")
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
  memory_errors = [] of String
  panics = [] of String
  cop2_warnings = [] of String
  dump_reports = [] of Citrine::Debugger::MemoryDumpAnalyzer::AuditReport

  sampling_active = true
  capture_finished = false
  snap_schedule = [4.0, 9.5, 15.0]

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
      timeout: 34.seconds,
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
  heartbeats.size.should be >= 4
  heartbeats.all? { |h| h.includes?("CANARY=OK") }.should be_true

  fps_vals = heartbeats.compact_map { |h| h.match(/FPS=(\d+)/).try { |m| m[1].to_i } }
  fps_vals.size.should eq(heartbeats.size)
  fps_vals.all? { |f| f >= 30 }.should be_true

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
  diff_12.frame_delta.should be > 100_i64
  diff_12.leak_free?.should be_true
  diff_12.heap_top_delta.should eq(0_i64)
  diff_12.alive_payload_delta.should eq(0_i64)
  diff_12.explicit_allocs_delta.should eq(0_i64)

  GLBlendSoakRun.new(log_lines, heartbeats, dump_reports)
end

describe "Citrine PS2 3D GL Modes & Hardware Alpha/Color Blending Soak & 32 MB Memory Audit Suite" do
  tri_mask = (1_u16 << 12) # Triangle
  cir_mask = (1_u16 << 13) # Circle
  sq_mask = (1_u16 << 15)  # Square
  x_mask = (1_u16 << 14)   # Cross

  it "09_gl_3d_blend_alchemy exercises all 4 3D blending chambers, COLCLAMP=0, and ZMSK toggles >= 30 FPS with 0 leaks" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end
    # Cycle through all 4 chambers + COLCLAMP + ZMSK before t1 (9.5s) so t1..t2 steady-state diff is pure rendering
    sched = [
      Citrine::ISO::VirtualInput.new(90_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(160_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(230_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(290_u32, sq_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(340_u32, x_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(390_u32, x_mask, 3_u16),
    ]
    run = run_gl_3d_blend_soak(
      "gl_3d_blend_alchemy_soak",
      "examples/advanced/23_gl_3d_blend_alchemy/main.cr",
      "[SOAK] INIT GL3DBlendAlchemy",
      sched
    )
    chambers_seen = run.heartbeats.compact_map { |h| h.match(/CHAMBER=(\d+)/).try { |m| m[1].to_i } }.uniq
    chambers_seen.size.should be >= 3
  end

  it "10_gl_3d_color_space_volume exercises 3D RGB Cube, HSV Cone, and 20-Slice STQ Nebula >= 30 FPS with 0 leaks" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end
    sched = [
      Citrine::ISO::VirtualInput.new(100_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(200_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(280_u32, cir_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(350_u32, cir_mask, 3_u16),
    ]
    run = run_gl_3d_blend_soak(
      "gl_3d_color_space_volume_soak",
      "examples/advanced/24_gl_3d_color_space_volume/main.cr",
      "[SOAK] INIT GL3DColorSpaceVolume",
      sched
    )
    spaces_seen = run.heartbeats.compact_map { |h| h.match(/SPACE=(\d+)/).try { |m| m[1].to_i } }.uniq
    spaces_seen.size.should be >= 2
  end

  it "11_gl_3d_crystal_cathedral renders 5-pass planar mirror, STQ marble floor, rose window & god-rays >= 30 FPS with 0 leaks" do
    unless Citrine::Debugger::Pcsx2Bridge.available?
      pending! "PCSX2 not available"
    end
    sched = [
      Citrine::ISO::VirtualInput.new(110_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(220_u32, tri_mask, 3_u16),
      Citrine::ISO::VirtualInput.new(310_u32, cir_mask, 3_u16),
    ]
    run = run_gl_3d_blend_soak(
      "gl_3d_crystal_cathedral_soak",
      "examples/advanced/25_gl_3d_crystal_cathedral/main.cr",
      "[SOAK] INIT GL3DCrystalCathedral",
      sched
    )
    themes_seen = run.heartbeats.compact_map { |h| h.match(/THEME=(\d+)/).try { |m| m[1].to_i } }.uniq
    themes_seen.size.should be >= 2
  end
end
