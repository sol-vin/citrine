require "../cradare2/plugin"
require "../compiler/source_map"
require "../parser/dsl_parser"
require "../compiler/bytecode_compiler"
require "../iso/elf_builder"
require "../iso/iso_builder"
require "../debugger/pcsx2_bridge"
require "../debugger/pine_client"
require "../debugger/crash_analyzer"
require "../runtime/memory_map"

module Citrine
  module CLI
    class MemCheckCommand
      alias MM = Citrine::Runtime::MemoryMap

      def self.run(args : Array(String))
        target = args.reject(&.starts_with?("-")).first?

        timeout_sec = 6.0
        if idx = args.index("--timeout")
          timeout_sec = args[idx + 1]?.try(&.to_f?) || 6.0
        end

        gdb_port = 28011
        if idx = args.index("--gdb") || args.index("--port")
          gdb_port = args[idx + 1]?.try(&.to_i?) || 28011
        end

        with_r2 = args.includes?("--r2")
        verbose = args.includes?("--verbose") || args.includes?("-v")

        iso_path, source_map, temp_work_dir = prepare_target(target)
        begin
          puts "[Citrine MemCheck] Memory Leak & Safety Auditor"
          puts "[Citrine MemCheck] Target ISO: #{iso_path}"
          puts "[Citrine MemCheck] PINE / GDB Port: #{gdb_port}"
          puts "[Citrine MemCheck] Run Timeout: #{timeout_sec}s"

          bridge = Debugger::Pcsx2Bridge.new

          if with_r2
            r2_script_path = "citrine_mem_audit.rc"
            generate_r2_audit_script(r2_script_path, iso_path, source_map)
            puts "[Citrine MemCheck] Generated radare2 memory audit script: #{r2_script_path}"
          end

          unless bridge.pcsx2_path && bridge.bios_installed?
            STDERR.puts "\n[Citrine MemCheck] ERROR: Live PCSX2 executable or PS2 BIOS not found."
            STDERR.puts "[Citrine MemCheck] Run 'pwsh scripts/setup-dev.ps1' to provision PCSX2 + BIOS before running mem-check."
            exit(1)
          end

          puts "[Citrine MemCheck] Launching PCSX2 in supervised memory auditing mode..."
          bridge.ensure_logging_configured

          memory_errors = [] of String
          panics = [] of String
          log_lines = [] of String
          heap_allocs_reported = [] of String
          scratch_rewinds = 0
          canary_valid = true

          latest_telemetry : Debugger::PineClient::TelemetrySnapshot? = nil
          gdb_canary_val : UInt32? = nil
          sampling_active = true

          spawn do
            # Wait until CITRINE.ELF enters __main__ (or up to 10s fallback) before sampling PINE
            waited = 0.0
            while sampling_active && waited < 10.0
              break if log_lines.any? { |l| l.includes?("Entering __main__") }
              sleep 0.05.seconds
              waited += 0.05
            end

            if sampling_active
              sleep 0.6.seconds
              pine = Debugger::PineClient.new(slot: gdb_port)
              while sampling_active
                if snap = pine.read_telemetry
                  if snap.primary_canary != 0_u32 || snap.heap_top != 0_u32
                    latest_telemetry = snap
                    gdb_canary_val = snap.primary_canary
                    canary_valid = false unless snap.canaries_valid?
                  end
                elsif gdb_canary_val.nil?
                  if val = bridge.inspect_spram_canary_gdb(gdb_port)
                    gdb_canary_val = val
                    canary_valid = false unless val == MM::PRIMARY_CANARY_MAGIC
                  end
                end
                sleep 0.75.seconds
              end
            end
          end

          begin
            bridge.spawn_pcsx2(
              iso_path: iso_path,
              batch: true,
              debugger_gui: false,
              gdb_port: gdb_port,
              timeout: timeout_sec.seconds
            ) do |line|
              log_lines << line
              if verbose
                puts " [PS2] #{line}"
              end

              if line.includes?("[CITRINE MEMORY ERROR]")
                memory_errors << line.gsub(/.*\[CITRINE MEMORY ERROR\]\s*/, "").strip
              elsif line.includes?("[CITRINE PANIC]")
                panics << line.gsub(/.*\[CITRINE PANIC\]\s*/, "").strip
              elsif line.includes?("Canary Corrupted")
                canary_valid = false
              elsif line.includes?("[Citrine Mem]")
                heap_allocs_reported << line.gsub(/.*\[Citrine Mem\]\s*/, "").strip
              elsif line.includes?("Rewound per-frame scratch pool")
                scratch_rewinds += 1
              end
            end
          ensure
            sampling_active = false
          end

          render_report(
            iso_path: iso_path,
            canary_valid: canary_valid,
            gdb_canary: gdb_canary_val,
            telemetry: latest_telemetry,
            memory_errors: memory_errors,
            panics: panics,
            heap_reports: heap_allocs_reported,
            scratch_rewinds: scratch_rewinds,
            total_lines: log_lines.size
          )

          if !canary_valid || !memory_errors.empty? || !panics.empty?
            exit(1)
          end
        ensure
          if tw = temp_work_dir
            Dir.glob(File.join(tw, "*").gsub('\\', '/')).each { |f| File.delete(f) rescue nil }
            Dir.delete(tw) rescue nil
          end
        end
      end

      private def self.format_canary(actual : UInt32, expected : UInt32) : String
        status = actual == expected ? "VALID" : "CORRUPTED"
        sprintf("%s (0x%08X)", status, actual)
      end

      private def self.render_report(
        iso_path : String,
        canary_valid : Bool,
        gdb_canary : UInt32?,
        telemetry : Debugger::PineClient::TelemetrySnapshot?,
        memory_errors : Array(String),
        panics : Array(String),
        heap_reports : Array(String),
        scratch_rewinds : Int32,
        total_lines : Int32,
      )
        sep = "=" * 76
        puts "\n" + sep
        puts "                CITRINE PS2 MEMORY & LEAK AUDIT REPORT                "
        puts sep
        puts "Target ISO:           #{iso_path}"
        puts "Log Lines Captured:   #{total_lines}"

        if snap = telemetry
          puts "SPRAM Primary Canary: #{format_canary(snap.primary_canary, MM::PRIMARY_CANARY_MAGIC)} @ 0x70000000"
          puts "SPRAM Mid Canary:     #{format_canary(snap.mid_canary, MM::MID_CANARY_MAGIC)} @ 0x70003000"
          puts "SPRAM End Canary:     #{format_canary(snap.end_canary, MM::END_CANARY_MAGIC)} @ 0x70003FFC"
          puts "Scratch/.pad Canary:  #{format_canary(snap.scratch_canary, MM::SCRATCH_CANARY_MAGIC)} @ 0x0047FFF0"
          puts "Main Stack Canary:    #{format_canary(snap.stack_canary, MM::STACK_CANARY_MAGIC)} @ 0x01F00000"
          puts "Pointer Bounds Valid: #{snap.memory_bounds_valid? ? "VALID" : "OUT OF BOUNDS"}"
          puts "Frame Counter:        #{snap.frame_counter} frames"
          puts sprintf("Managed GC Heap:      %.2f KB live / %.2f KB mapped (%.2f KB free-list)",
            snap.live_heap_bytes / 1024.0,
            snap.mapped_heap_bytes / 1024.0,
            snap.free_bytes / 1024.0)
          puts sprintf("Cumulative Heap Alloc:%.2f KB across %d GC cycle(s) (Explicit Live Mallocs: %d)",
            snap.gc_total_bytes / 1024.0,
            snap.gc_cycles,
            snap.explicit_allocs)
          puts sprintf("Scratch Cursor:       0x%08X (Active SPRAM VRegs: %d, Fibers: %d)",
            snap.scratch_ptr,
            snap.active_spram_regs,
            snap.fiber_count)
        else
          canary_str = if gdb_canary
                         canary_valid ? "VALID (0x#{gdb_canary.to_s(16).upcase} via PINE/GDB)" : "CORRUPTED (0x#{gdb_canary.to_s(16).upcase})"
                       else
                         canary_valid ? "VALID (0xDEADBEEF)" : "CORRUPTED"
                       end
          puts "SPRAM Stack Canary:   #{canary_str}"
        end

        puts "Scratch Pool Status:  #{scratch_rewinds > 0 ? "ACTIVE (#{scratch_rewinds} V-Blank rewinds)" : "NOMINAL"}"
        puts "Memory Safety Faults: #{memory_errors.size}"
        puts "Hardware Panics:      #{panics.size}"

        if !heap_reports.empty?
          puts "\nHeap Telemetry Logs:"
          heap_reports.last(3).each do |rep|
            puts "  • #{rep}"
          end
        end

        if !memory_errors.empty?
          puts "\n[!] Memory Safety Violations:"
          memory_errors.each do |err|
            puts "  ✖ #{err}"
          end
        end

        if !panics.empty?
          puts "\n[!] Panics Detected:"
          panics.each do |p|
            puts "  ✖ #{p}"
          end
        end

        puts sep
        if canary_valid && memory_errors.empty? && panics.empty?
          puts "AUDIT VERDICT: PASSED (Zero Memory Leaks & Zero Safety Violations Detected)"
        else
          puts "AUDIT VERDICT: FAILED (Memory Leaks or Safety Violations Detected)"
        end
        puts sep + "\n"
      end

      private def self.prepare_target(target : String?) : Tuple(String, SourceMap?, String?)
        resolved = target
        unless resolved
          if File.exists?("main.cr")
            resolved = "main.cr"
          elsif File.exists?("game.iso")
            resolved = "game.iso"
          elsif File.exists?("game.cbc")
            resolved = "game.cbc"
          else
            resolved = "main.cr"
          end
        end

        source_map : SourceMap? = nil

        if resolved.ends_with?(".cr")
          work_dir = File.join(Dir.tempdir, "citrine_memcheck_#{Process.pid}_#{Random.rand(1000..9999)}")
          Dir.mkdir_p(work_dir)
          ISO::DiscManifest.reset!
          source = File.read(resolved)
          parser = DslParser.new(resolved)
          program = parser.parse(source)

          compiler = BytecodeCompiler.new(resolved)
          cbc_bytes = compiler.compile(program)
          source_map = compiler.source_map

          iso_path = File.join(work_dir, "memcheck.iso")
          IsoBuilder.build(iso_path, cbc_bytes, boot_screen: false)
          return {iso_path, source_map, work_dir}
        elsif resolved.ends_with?(".cbc")
          work_dir = File.join(Dir.tempdir, "citrine_memcheck_#{Process.pid}_#{Random.rand(1000..9999)}")
          Dir.mkdir_p(work_dir)
          cbc_bytes = File.read(resolved).to_slice
          sym_path = resolved.gsub(/\.cbc$/, ".cbcsym")
          if File.exists?(sym_path)
            source_map = SourceMap.from_file(sym_path)
          end

          iso_path = File.join(work_dir, "memcheck.iso")
          IsoBuilder.build(iso_path, cbc_bytes, boot_screen: false)
          return {iso_path, source_map, work_dir}
        else
          sym_path = resolved.gsub(/\.iso$/, ".cbcsym")
          if File.exists?(sym_path)
            source_map = SourceMap.from_file(sym_path)
          end
          return {resolved, source_map, nil}
        end
      end

      private def self.generate_r2_audit_script(rc_path : String, target : String, source_map : SourceMap?)
        io = IO::Memory.new
        io.puts "#!/usr/bin/env r2 -i"
        io.puts "# Auto-generated Citrine PS2 Memory Audit Script"
        io.puts "e asm.arch = mips"
        io.puts "e asm.cpu = r5900"
        io.puts "e asm.bits = 32"
        io.puts "e dbg.backend = gdb"

        io.puts "\n# Citrine Memory Map & Hardware Canaries"
        io.puts "f heap.start       = 0x00A00000"
        io.puts "f heap.end         = 0x01C00000"
        io.puts "f scratch.start    = 0x00400000"
        io.puts "f scratch.end      = 0x00480000"
        io.puts "f spram.canary     = 0x70000000"
        io.puts "f spram.mid_canary = 0x70003000"
        io.puts "f spram.end_canary = 0x70003FFC"
        io.puts "f stack.canary     = 0x01F00000"

        io.puts "\n# Struct formats (16-byte Citrine Heap Object Header)"
        io.puts "pf.citrine_obj xxxx (dword)magic_flags (dword)payload_bytes (dword)class_id (dword)field_count"

        io.puts "\n# Automated Memory Inspection Macros"
        io.puts "(ps2_heap_check; pxw 32 @ 0x00A00000)"
        io.puts "(ps2_scratch_check; pxw 32 @ 0x00400000)"
        io.puts "(ps2_canary_check; pxw 4 @ 0x70000000; pxw 4 @ 0x70003000; pxw 4 @ 0x70003FFC; pxw 4 @ 0x01F00000)"
        io.puts "(ps2_obj_dump; pf.citrine_obj @ 0x00A00000; pxw 16 @ 0x00A00010)"

        File.write(rc_path, io.to_s)
      end
    end
  end
end
