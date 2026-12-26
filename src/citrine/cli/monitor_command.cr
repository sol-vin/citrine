require "../cradare2/debugger"
require "../debugger/pine_client"
require "../runtime/memory_map"

module Citrine
  module CLI
    class MonitorCommand
      alias MM = Citrine::Runtime::MemoryMap

      def self.run(args : Array(String))
        host = "127.0.0.1"
        if idx = args.index("--host")
          host = args[idx + 1]? || "127.0.0.1"
        end

        port = 28011
        if idx = args.index("--port")
          port = args[idx + 1]?.try(&.to_i?) || 28011
        end

        samples = 10
        if idx = args.index("--samples")
          samples = args[idx + 1]?.try(&.to_i?) || 10
        end

        pine = Debugger::PineClient.new(slot: port, host: host)
        if first_snap = pine.read_telemetry
          puts "[Citrine Monitor] Connected to PCSX2 PINE IPC at #{host}:#{port}"
          if ver = pine.version
            puts "[Citrine Monitor] Emulator: #{ver}#{if t = pine.title
                                                        t.empty? ? "" : " (#{t})"
                                                      end}"
          end
          print_header

          prev_frame = first_snap.frame_counter
          prev_time = Time.instant
          count = 0

          loop do
            snap = (count == 0) ? first_snap : pine.read_telemetry
            unless snap
              puts "[Citrine Monitor] Connection closed by emulator."
              break
            end

            now = Time.instant
            dt = (now - prev_time).total_seconds
            fps = if count == 0 || dt <= 0.001 || snap.frame_counter < prev_frame
                    0.0
                  else
                    (snap.frame_counter - prev_frame).to_f64 / dt
                  end
            prev_frame = snap.frame_counter
            prev_time = now

            canary_tag = snap.canaries_valid? ? "OK  " : "FAIL"
            puts sprintf(
              "| Frame %6d | %5.1f FPS | Heap: %6.1f/%6.1f KB | Free: %5.1f KB | GC: %3d | VRegs: %3d | Fibers: %2d | Canary: %s |",
              snap.frame_counter,
              fps,
              snap.live_heap_bytes / 1024.0,
              snap.mapped_heap_bytes / 1024.0,
              snap.free_bytes / 1024.0,
              snap.gc_cycles,
              snap.active_spram_regs,
              snap.fiber_count,
              canary_tag
            )

            count += 1
            break if samples > 0 && count >= samples
            sleep 0.5.seconds
          end
          print_footer
          return
        end

        # Fallback: GDB Remote Serial Protocol (e.g., PineGdbProxy on --port 1234)
        puts "[Citrine Monitor] PINE IPC not responding on #{host}:#{port}; probing GDB RSP..."
        gdb = Cradare2::GdbClient.new(host, port)
        if gdb.connect
          puts "[Citrine Monitor] Connected via GDB RSP at #{host}:#{port}!"
          print_header
          prev_frame = 0_u32
          prev_time = Time.instant
          count = 0

          loop do
            spram = gdb.read_memory(MM::SPRAM_BASE.to_u64, 0xC0)
            unless spram && spram.size >= 0xC0
              puts "[Citrine Monitor] Failed to read SPRAM telemetry block."
              break
            end

            u32_at = ->(off : Int32) : UInt32 {
              IO::ByteFormat::LittleEndian.decode(UInt32, spram[off, 4])
            }

            primary_canary = u32_at.call(MM::SPRAM_PRIMARY_CANARY)
            frame_counter = u32_at.call(MM::SPRAM_FRAME_COUNTER)
            active_end = u32_at.call(MM::SPRAM_ACTIVE_REG_END)
            fiber_count = u32_at.call(MM::SPRAM_FIBER_COUNT)
            heap_top = u32_at.call(MM::SPRAM_HEAP_TOP)
            free_bytes = u32_at.call(MM::SPRAM_FREE_BYTES)
            gc_cycles = u32_at.call(MM::SPRAM_GC_CYCLES)

            mapped = heap_top >= MM::HEAP_BASE ? (heap_top - MM::HEAP_BASE) : 0_u32
            live = mapped > free_bytes ? (mapped - free_bytes) : 0_u32
            vreg_base = MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_BASE.to_u32
            vregs = active_end > vreg_base ? ((active_end - vreg_base) // 4).to_i32 : 0

            now = Time.instant
            dt = (now - prev_time).total_seconds
            fps = (count == 0 || dt <= 0.001 || frame_counter < prev_frame) ? 0.0 : ((frame_counter - prev_frame).to_f64 / dt)
            prev_frame = frame_counter
            prev_time = now

            canary_tag = (primary_canary == MM::PRIMARY_CANARY_MAGIC) ? "OK  " : "FAIL"
            puts sprintf(
              "| Frame %6d | %5.1f FPS | Heap: %6.1f/%6.1f KB | Free: %5.1f KB | GC: %3d | VRegs: %3d | Fibers: %2d | Canary: %s |",
              frame_counter,
              fps,
              live / 1024.0,
              mapped / 1024.0,
              free_bytes / 1024.0,
              gc_cycles,
              vregs,
              fiber_count,
              canary_tag
            )

            count += 1
            break if samples > 0 && count >= samples
            sleep 0.5.seconds
          end
          gdb.close
          print_footer
        else
          STDERR.puts "[Citrine Monitor] Could not connect to #{host}:#{port} via PINE IPC or GDB RSP."
          STDERR.puts "Ensure PCSX2 is running with PINE enabled ([EmuCore] EnablePINE = true, PINESlot = 28011)"
          STDERR.puts "or attach to an active 'citrine debug --port 1234' session with 'citrine monitor --port 1234'."
          exit(1)
        end
      end

      private def self.print_header
        line = "+" + ("-" * 118) + "+"
        puts line
        puts "| CITRINE PS2 LIVE HARDWARE TELEMETRY MONITOR" + (" " * 56) + "(Ctrl+C to quit) |"
        puts line
      end

      private def self.print_footer
        puts "+" + ("-" * 118) + "+"
      end
    end
  end
end
