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
    class DebugCommand
      alias MM = Citrine::Runtime::MemoryMap

      def self.run(args : Array(String))
        if args.includes?("--mem-check")
          MemCheckCommand.run(args.reject { |a| a == "--mem-check" })
          return
        end

        is_ci = args.includes?("--ci") || args.includes?("--batch")
        with_r2 = args.includes?("--r2")
        no_break = args.includes?("--no-break") || args.includes?("--run")
        port = 1234
        if idx = args.index("--port")
          port = args[idx + 1]?.try(&.to_i?) || 1234
        end

        pine_slot = (port == 28011) ? 28012 : 28011
        if idx = args.index("--pine-port")
          pine_slot = args[idx + 1]?.try(&.to_i?) || pine_slot
        end

        timeout_sec = 10.0
        if idx = args.index("--timeout")
          timeout_sec = args[idx + 1]?.try(&.to_f?) || 10.0
        end

        skip_next = false
        target : String? = nil
        args.each do |arg|
          if skip_next
            skip_next = false
            next
          end
          if arg == "--port" || arg == "--pine-port" || arg == "--timeout"
            skip_next = true
            next
          end
          if !arg.starts_with?("-") && target.nil?
            target = arg
          end
        end

        iso_path, source_map = prepare_target(target)

        puts "[Citrine Debugger] Target ISO: #{iso_path}"
        bridge = Debugger::Pcsx2Bridge.new

        unless bridge.pcsx2_path
          puts "\n[Citrine Debugger] Warning: PCSX2 executable not found in standard paths."
          puts "You can still run radare2 GDB client manually against port #{port}:"
          generate_r2_script(iso_path, port, source_map)
          return
        end

        puts "[Citrine Debugger] Using PCSX2 at: #{bridge.pcsx2_path}"
        bridge.ensure_logging_configured

        if with_r2
          generate_r2_script(iso_path, port, source_map)
          puts "[Citrine Debugger] radare2 script 'citrine_r2.rc' prepared."
        end

        proxy = Debugger::PineGdbProxy.new(gdb_port: port, pine_slot: pine_slot)
        if proxy.start
          puts "[Citrine Debugger] GDB-RSP-to-PINE proxy active on gdb://127.0.0.1:#{port} -> PINE slot #{pine_slot}"
          puts "[Citrine Debugger] Attach radare2 with: radare2 -i citrine_r2.rc -d gdb://127.0.0.1:#{port}" if with_r2
        else
          puts "[Citrine Debugger] Note: Port #{port} busy; PINE IPC remains directly accessible on slot #{pine_slot}."
        end

        puts "[Citrine Debugger] Launching PCSX2 in supervised debug mode..."
        if is_ci
          puts "[Citrine Debugger] Running in headless CI verification mode (timeout: #{timeout_sec}s)..."
        end

        ai_log_path = ".citrine_debug.log"
        ai_log = File.open(ai_log_path, "w")
        event_count = 0

        puts "[Citrine Debugger] AI Debug Bridge active -> #{File.expand_path(ai_log_path)}"
        unless is_ci
          puts "[Citrine Debugger] Interactive PCSX2 display running with live telemetry."
          puts "[Citrine Debugger] Press buttons on your controller in PCSX2 to inspect input."
          puts "[Citrine Debugger] (Close PCSX2 window or press Ctrl+C to exit)..."
        end

        crash_detected = false
        timeout = is_ci ? timeout_sec.seconds : nil

        begin
          bridge.spawn_pcsx2(
            iso_path: iso_path,
            batch: is_ci,
            nogui: is_ci,
            debugger_gui: !no_break && !is_ci,
            gdb_port: pine_slot,
            timeout: timeout
          ) do |line|
            if line.includes?("[Citrine") || line.includes?("[CITRINE") || line.includes?("[DEBUG") || line.includes?("PANIC") || line.includes?("Watchdog") || line.includes?("Exception") || line.includes?("Button") || line.includes?("PAD") || line.includes?("Pad:") || line.includes?("padman") || line.includes?("sio2man")
              puts " [PS2 EE] #{line}"
              ai_log.puts(line)
              ai_log.flush
              event_count += 1
            end

            if report = Debugger::CrashAnalyzer.analyze(line, source_map)
              crash_detected = true
              STDERR.puts report.render
              ai_log.puts("[CRASH REPORT] #{report.render}")
              ai_log.flush
            end
          end
        ensure
          proxy.stop
          ai_log.close rescue nil
        end

        puts "\n[Citrine Debugger] Debug session ended. Captured #{event_count} events to #{ai_log_path}."

        if crash_detected
          STDERR.puts "\n[Citrine Debugger] FAILED: Hardware crash or panic detected during execution."
          exit(1) if is_ci
        elsif is_ci
          puts "\n[Citrine Debugger] PASSED: No hardware crashes or panics detected (#{timeout_sec}s test run clean)."
        end
      end

      private def self.prepare_target(target : String?) : Tuple(String, SourceMap?)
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
          puts "[Citrine Debugger] Compiling Crystal source: #{resolved}..."
          source = File.read(resolved)
          parser = DslParser.new(resolved)
          program = parser.parse(source)

          compiler = BytecodeCompiler.new(resolved)
          cbc_bytes = compiler.compile(program)
          source_map = compiler.source_map

          cbc_path = resolved.gsub(/\.cr$/, ".cbc")
          sym_path = resolved.gsub(/\.cr$/, ".cbcsym")
          File.write(cbc_path, cbc_bytes)
          source_map.save(sym_path)

          iso_path = resolved.gsub(/\.cr$/, ".iso")
          puts "[Citrine Debugger] Packaging bootable ISO: #{iso_path}..."
          IsoBuilder.build(iso_path, cbc_bytes)
          return {iso_path, source_map}
        elsif resolved.ends_with?(".cbc")
          cbc_bytes = File.read(resolved).to_slice
          sym_path = resolved.gsub(/\.cbc$/, ".cbcsym")
          if File.exists?(sym_path)
            source_map = SourceMap.from_file(sym_path)
          end

          iso_path = resolved.gsub(/\.cbc$/, ".iso")
          IsoBuilder.build(iso_path, cbc_bytes)
          return {iso_path, source_map}
        else
          sym_path = resolved.gsub(/\.iso$/, ".cbcsym")
          if File.exists?(sym_path)
            source_map = SourceMap.from_file(sym_path)
          end
          return {resolved, source_map}
        end
      end

      private def self.generate_r2_script(target : String, port : Int32, source_map : SourceMap?)
        rc_path = "citrine_r2.rc"
        io = IO::Memory.new
        io.puts "#!/usr/bin/env r2 -i"
        io.puts "# Auto-generated Citrine PS2 Radare2 Script (GDB RSP port #{port})"
        io.puts "e asm.arch = mips"
        io.puts "e asm.cpu = r5900"
        io.puts "e asm.bits = 32"
        io.puts "e dbg.backend = gdb"

        io.puts "\n# PS2 Hardware & Citrine Memory Regions"
        io.puts "f spram.start      = 0x70000000"
        io.puts "f spram.canary     = 0x70000000"
        io.puts "f spram.vregs      = 0x70000400"
        io.puts "f spram.mid_canary = 0x70003000"
        io.puts "f spram.end_canary = 0x70003FFC"
        io.puts "f spram.end        = 0x70004000"
        io.puts "f mem.heap_start   = 0x00A00000"
        io.puts "f mem.heap_end     = 0x01C00000"
        io.puts "f mem.scratch      = 0x00400000"
        io.puts "f stack.canary     = 0x01F00000"
        io.puts "f gs.fb0           = 0x00000000"
        io.puts "f gs.fb1           = 0x00080000"
        io.puts "f gs.zbuf          = 0x00100000"

        io.puts "\n# Macros for Emotion Engine & SPRAM VReg inspection"
        io.puts "(spram idx; pxw 16 @ 0x70000000 + ($0 * 16))"
        io.puts "(vreg idx; pxw 4 @ 0x70000400 + ($0 * 4))"
        io.puts "(canaries; pxw 4 @ 0x70000000; pxw 4 @ 0x70003000; pxw 4 @ 0x70003FFC; pxw 4 @ 0x01F00000)"
        io.puts "(ee_regs; dr)"

        if source_map
          io.puts "\n# Crystal Source Map Markers"
          source_map.locations.each do |offset, loc|
            addr = MM::TEXT_BASE + (offset.to_u32 * 4_u32)
            io.puts sprintf("CC %s:%d @ 0x%08X", File.basename(loc.file), loc.line, addr)
          end
        end

        File.write(rc_path, io.to_s)
      end
    end
  end
end
