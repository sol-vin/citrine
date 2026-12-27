require "json"
require "../parser/dsl_parser"
require "../compiler/bytecode_compiler"
require "../iso/elf_builder"
require "../iso/iso_builder"
require "../debugger/pcsx2_bridge"
require "../debugger/pine_client"
require "../debugger/memory_dump_analyzer"

module Citrine
  module CLI
    # Boots a Citrine PS2 target in live PCSX2, captures full 32 MB EE RDRAM + 16 KB SPRAM
    # memory dumps at multiple timestamps (`t0`, `t1`, `t2`, ...), runs `MemoryDumpAnalyzer`
    # on every snapshot plus multi-snapshot leak diffing, and writes binary + Markdown/JSON reports.
    class MemDumpCommand
      def self.run(args : Array(String))
        target = nil.as(String?)
        duration_sec = 30.0
        snapshot_count = 3
        out_dir = nil.as(String?)
        pine_port = 28011
        warmup_sec = 4.0

        i = 0
        while i < args.size
          a = args[i]
          case a
          when "--duration"
            duration_sec = args[i + 1]?.try(&.to_f?) || 30.0
            i += 2
          when "--snapshots"
            snapshot_count = ::Math.max(1, args[i + 1]?.try(&.to_i?) || 3)
            i += 2
          when "--warmup"
            warmup_sec = args[i + 1]?.try(&.to_f?) || 4.0
            i += 2
          when "--out", "-o"
            out_dir = args[i + 1]?
            i += 2
          when "--port", "--gdb"
            pine_port = args[i + 1]?.try(&.to_i?) || 28011
            i += 2
          else
            target = a unless a.starts_with?("-")
            i += 1
          end
        end

        target ||= "main.cr"
        unless File.exists?(target)
          STDERR.puts "Usage: citrine mem-dump <file.cr|file.iso> [--duration 30] [--snapshots 3] [--warmup 4] [--out build/mem_dumps/run]"
          exit(1)
        end

        bridge = Debugger::Pcsx2Bridge.new
        unless bridge.pcsx2_path && bridge.bios_installed?
          STDERR.puts "[Citrine MemDump] ERROR: PCSX2 executable or PS2 BIOS not found."
          exit(1)
        end
        bridge.ensure_logging_configured

        name = File.basename(target, File.extname(target))
        if name == "main"
          name = File.basename(File.dirname(File.expand_path(target)))
        end
        dump_dir = out_dir || File.join("build", "mem_dumps", name)
        Dir.mkdir_p(dump_dir)

        elf_bytes : Bytes? = nil
        iso_path : String
        temp_work : String? = nil

        if target.ends_with?(".cr")
          work_dir = File.join(Dir.tempdir, "citrine_memdump_#{Process.pid}_#{Random.rand(1000..9999)}")
          Dir.mkdir_p(work_dir)
          temp_work = work_dir

          ISO::DiscManifest.reset!
          src = File.read(target)
          parser = DslParser.new(target)
          prog = parser.parse(src)
          compiler = BytecodeCompiler.new(target)
          cbc_bytes = compiler.compile(prog)

          eb = ElfBuilder.build_default_runner_elf(cbc_bytes, boot_screen: false)
          elf_bytes = eb
          File.write(File.join(dump_dir, "CITRINE.ELF"), eb)

          iso_path = File.join(work_dir, "memdump.iso")
          IsoBuilder.build(iso_path, cbc_bytes, elf_bytes: eb, boot_screen: false)
        else
          iso_path = target
        end

        puts "[Citrine MemDump] Target: #{target}"
        puts "[Citrine MemDump] Output Dir: #{dump_dir}"
        puts "[Citrine MemDump] Schedule: warmup=#{warmup_sec}s, duration=#{duration_sec}s, snapshots=#{snapshot_count} (32 MB RDRAM + 16 KB SPRAM each)"

        reports = [] of Debugger::MemoryDumpAnalyzer::AuditReport
        log_lines = [] of String
        fault_lines = [] of String
        capture_done = false
        sampling_active = true

        # Compute snapshot timestamps after __main__ entry
        snap_times = [] of Float64
        if snapshot_count == 1
          snap_times << warmup_sec
        else
          span = ::Math.max(2.0, duration_sec - warmup_sec - 4.0)
          snapshot_count.times do |idx|
            snap_times << warmup_sec + (span * idx.to_f64 / (snapshot_count - 1).to_f64)
          end
        end

        spawn do
          waited = 0.0
          while sampling_active && waited < 12.0
            break if log_lines.any? { |l| l.includes?("Entering __main__") }
            sleep 0.05.seconds
            waited += 0.05
          end

          t_main = Time.instant
          pine = Debugger::PineClient.new(slot: pine_port, connect_timeout: 0.5.seconds, io_timeout: 4.0.seconds)

          snap_times.each_with_index do |target_sec, idx|
            while sampling_active && (Time.instant - t_main).total_seconds < target_sec
              sleep 0.1.seconds
            end
            break unless sampling_active

            label = "t#{idx}"
            puts sprintf("[Citrine MemDump] Capturing 32 MB RDRAM + 16 KB SPRAM snapshot '%s' at +%.1fs...",
              label, (Time.instant - t_main).total_seconds)
            if bundle = pine.dump_ps2_memory(dump_dir, label)
              rdram = File.read(bundle.rdram_path).to_slice
              spram = File.read(bundle.spram_path).to_slice
              rep = Debugger::MemoryDumpAnalyzer.analyze(rdram, spram, label: label, elf_bytes: elf_bytes)
              reports << rep
              File.write(File.join(dump_dir, "audit_#{label}.md"), rep.to_markdown)
              File.write(File.join(dump_dir, "audit_#{label}.json"), rep.to_pretty_json)
              puts sprintf("[Citrine MemDump] Snapshot '%s' done in %.2fs | Frame=%d | HeapTop=0x%08X | Alive=%d chunks (%.2f KB) | TailNZ=%d B | Verdict=%s",
                label, bundle.elapsed_seconds, rep.frame_counter, rep.heap_top,
                rep.heap_walk.alive_chunks, rep.heap_walk.alive_payload_bytes / 1024.0,
                rep.heap_walk.unmapped_tail_non_zero_bytes, rep.valid? ? "PASS" : "FAIL")
            else
              STDERR.puts "[Citrine MemDump] ERROR: Failed to capture PINE dump for '#{label}'"
            end
          end
          capture_done = true
        end

        begin
          early_exit = ->(_l : String) { capture_done }
          bridge.spawn_pcsx2(
            iso_path: iso_path,
            batch: true,
            nogui: true,
            gdb_port: pine_port,
            timeout: (duration_sec + 18.0).seconds,
            early_exit_predicate: early_exit
          ) do |line|
            log_lines << line
            if line.includes?("[CITRINE MEMORY ERROR]") || line.includes?("[CITRINE PANIC]")
              fault_lines << line
            end
          end
        ensure
          sampling_active = false
          if tw = temp_work
            Dir.glob(File.join(tw, "*").gsub('\\', '/')).each { |f| File.delete(f) rescue nil }
            Dir.delete(tw) rescue nil
          end
        end

        # Write combined summary & multi-snapshot diff report
        summary_io = IO::Memory.new
        summary_io.puts "# Citrine PS2 Multi-Snapshot 32 MB Memory Audit Summary (`#{name}`)"
        summary_io.puts ""
        summary_io.puts "- Snapshots captured: `#{reports.size} / #{snapshot_count}`"
        summary_io.puts "- EE Console log lines: `#{log_lines.size}` | Fault lines: `#{fault_lines.size}`"
        summary_io.puts ""

        diffs = [] of Debugger::MemoryDumpAnalyzer::SnapshotDiffReport
        if reports.size >= 2
          (0...(reports.size - 1)).each do |k|
            d = Debugger::MemoryDumpAnalyzer.diff(reports[k], reports[k + 1])
            diffs << d
            summary_io.puts d.to_markdown
            summary_io.puts ""
          end
        end

        reports.each do |r|
          summary_io.puts r.to_markdown
          summary_io.puts "---"
        end

        summary_path = File.join(dump_dir, "SUMMARY.md")
        File.write(summary_path, summary_io.to_s)
        File.write(File.join(dump_dir, "ee_console.log"), log_lines.join("\n"))

        puts "\n[Citrine MemDump] Full forensic report written to: #{summary_path}"

        any_fail = reports.size < snapshot_count ||
                   !fault_lines.empty? ||
                   reports.any? { |r| !r.valid? } ||
                   diffs.any? { |d| !d.leak_free? }

        if any_fail
          STDERR.puts "[Citrine MemDump] AUDIT FAILED — inspect #{summary_path} for details."
          exit(1)
        else
          puts "[Citrine MemDump] AUDIT PASSED (all #{reports.size} 32 MB snapshots valid & leak-free)."
        end
      end
    end
  end
end
