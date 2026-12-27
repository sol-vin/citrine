require "json"
require "../parser/dsl_parser"
require "../compiler/bytecode_compiler"
require "../iso/elf_builder"
require "../iso/iso_builder"
require "../debugger/radare2_bridge"
require "../debugger/pcsx2_bridge"
require "../debugger/pine_client"
require "../runtime/memory_map"

module Citrine
  module CLI
    # Static (`radare2` ELF dissection + bytecode allocation analysis) and live PCSX2 PINE IPC
    # hardware memory/GC profiler (`citrine profile <target|--all-examples>`).
    class ProfileCommand
      alias MM = Citrine::Runtime::MemoryMap

      HEAP_ALLOC_NATIVE_IDS = Set{
        NativeId::ArrayNew,
        NativeId::StaticArrayNew,
        NativeId::HashNew,
        NativeId::MemoryIONew,
        NativeId::ObjectNew,
        NativeId::ProcNew,
        NativeId::BoxNew,
        NativeId::ChannelNew,
        NativeId::RegexNew,
        NativeId::PointerMalloc,
        NativeId::PointerMallocAtomic,
        NativeId::PointerMallocBytes,
        NativeId::UserPointerMallocAtomic,
        NativeId::UserPointerMallocBytes,
        NativeId::StringConcat,
        NativeId::ToString,
        NativeId::StrBufFinishHeap,
      }

      struct TargetProfile
        include JSON::Serializable

        getter name : String
        getter source_path : String
        getter cbc_bytes : Int32
        getter functions : Int32
        getter max_vregs : Int32
        getter heap_alloc_sites : Int32
        getter text_kb : Float64
        getter rodata_kb : Float64
        getter r2_map_valid : Bool
        getter r2_errors : Array(String)
        getter ran_live : Bool
        getter frames : UInt32
        getter mapped_heap_kb : Float64
        getter peak_live_kb : Float64
        getter free_list_kb : Float64
        getter total_alloc_kb : Float64
        getter steady_bytes_per_frame : Float64
        getter steady_kb_per_sec : Float64
        getter gc_cycles : UInt32
        getter explicit_allocs : UInt32
        getter scratch_used_bytes : UInt32
        getter active_vregs : Int32
        getter canaries_ok : Bool
        getter bounds_ok : Bool
        getter fault_count : Int32

        def initialize(
          @name : String,
          @source_path : String,
          @cbc_bytes : Int32,
          @functions : Int32,
          @max_vregs : Int32,
          @heap_alloc_sites : Int32,
          @text_kb : Float64,
          @rodata_kb : Float64,
          @r2_map_valid : Bool,
          @r2_errors : Array(String),
          @ran_live : Bool = false,
          @frames : UInt32 = 0_u32,
          @mapped_heap_kb : Float64 = 0.0,
          @peak_live_kb : Float64 = 0.0,
          @free_list_kb : Float64 = 0.0,
          @total_alloc_kb : Float64 = 0.0,
          @steady_bytes_per_frame : Float64 = 0.0,
          @steady_kb_per_sec : Float64 = 0.0,
          @gc_cycles : UInt32 = 0_u32,
          @explicit_allocs : UInt32 = 0_u32,
          @scratch_used_bytes : UInt32 = 0_u32,
          @active_vregs : Int32 = 0,
          @canaries_ok : Bool = true,
          @bounds_ok : Bool = true,
          @fault_count : Int32 = 0,
        )
        end
      end

      def self.run(args : Array(String))
        duration_sec = 5.0
        if idx = args.index("--duration")
          duration_sec = args[idx + 1]?.try(&.to_f?) || 5.0
        end

        pine_port = 28011
        if idx = (args.index("--port") || args.index("--gdb"))
          pine_port = args[idx + 1]?.try(&.to_i?) || 28011
        end

        static_only = args.includes?("--static-only")
        json_out = args.includes?("--json")
        all_examples = args.includes?("--all-examples")

        targets = resolve_targets(args, all_examples)
        if targets.empty?
          STDERR.puts "[Citrine Profile] No target .cr file found. Usage: citrine profile <file.cr|dir|--all-examples> [--duration 5] [--static-only] [--json]"
          exit(1)
        end

        results = targets.map do |t_path|
          profile_single(t_path, duration_sec, pine_port, static_only)
        end

        if json_out
          puts results.to_pretty_json
        else
          render_table(results, static_only, duration_sec)
        end

        failed = results.any? do |r|
          !r.r2_map_valid || (r.ran_live && (!r.canaries_ok || !r.bounds_ok || r.fault_count > 0))
        end
        exit(1) if failed
      end

      private def self.resolve_targets(args : Array(String), all_examples : Bool) : Array(String)
        if all_examples
          return Dir.glob("examples/*/main.cr").sort.reject(&.includes?("04_safety_and_panic"))
        end

        positional = [] of String
        skip_next = false
        args.each do |a|
          if skip_next
            skip_next = false
            next
          end
          if a == "--duration" || a == "--port" || a == "--gdb"
            skip_next = true
            next
          end
          next if a.starts_with?("-")
          positional << a
        end

        if positional.empty?
          return File.exists?("main.cr") ? ["main.cr"] : [] of String
        end

        out = [] of String
        positional.each do |p|
          if Dir.exists?(p)
            cand = File.join(p, "main.cr")
            if File.exists?(cand)
              out << cand
            else
              out.concat(Dir.glob(File.join(p, "*/main.cr").gsub('\\', '/')).sort)
            end
          elsif File.exists?(p)
            out << p
          end
        end
        out
      end

      def self.profile_single(
        source_path : String,
        duration_sec : Float64 = 5.0,
        pine_port : Int32 = 28011,
        static_only : Bool = false,
      ) : TargetProfile
        norm_path = source_path.gsub('\\', '/')
        name = if norm_path.includes?("examples/") || norm_path.includes?("adv_examples/")
                 File.basename(File.dirname(source_path))
               else
                 File.basename(source_path, ".cr")
               end

        work_dir = File.join(Dir.tempdir, "citrine_prof_#{name}_#{Process.pid}_#{Random.rand(1000..9999)}")
        Dir.mkdir_p(work_dir)

        begin
          ISO::DiscManifest.reset!
          src = File.read(source_path)
          parser = DslParser.new(source_path)
          prog = parser.parse(src)
          compiler = BytecodeCompiler.new(source_path)
          cbc_bytes = compiler.compile(prog)

          max_vregs = (compiler.functions.map(&.num_registers).max? || 0_u8).to_i
          alloc_sites = 0
          compiler.functions.each do |fn|
            fn.instructions.each do |ins|
              if ins.opcode == Opcode::CallNative
                nid = NativeId.from_value?((ins.raw & 0xFF_u32).to_u16)
                alloc_sites += 1 if nid && HEAP_ALLOC_NATIVE_IDS.includes?(nid)
              end
            end
          end

          elf_path = File.join(work_dir, "CITRINE.ELF")
          File.write(elf_path, ElfBuilder.build_default_runner_elf(cbc_bytes, boot_screen: false))

          r2_valid = true
          r2_errors = [] of String
          text_kb = 0.0
          rodata_kb = 0.0

          if Debugger::Radare2Bridge.available?
            audit = Debugger::Radare2Bridge.verify_elf_memory_map(elf_path)
            r2_valid = audit.valid
            r2_errors = audit.errors
            audit.sections.each do |sc|
              text_kb = sc.vsize / 1024.0 if sc.name == ".text"
              rodata_kb = sc.vsize / 1024.0 if sc.name == ".rodata"
            end
          end

          if static_only || !Debugger::Pcsx2Bridge.available?
            return TargetProfile.new(
              name: name,
              source_path: source_path,
              cbc_bytes: cbc_bytes.size,
              functions: compiler.functions.size,
              max_vregs: max_vregs,
              heap_alloc_sites: alloc_sites,
              text_kb: text_kb,
              rodata_kb: rodata_kb,
              r2_map_valid: r2_valid,
              r2_errors: r2_errors,
              ran_live: false
            )
          end

          # Collect sibling example assets (.cbt, .vag, .cas, assets/, CDDA track*.raw/bin)
          extra_files = Hash(String, Bytes).new
          audio_tracks = [] of String
          target_dir = File.dirname(source_path)
          if Dir.exists?(target_dir)
            ["*.cbt", "*.vag", "*.cas"].each do |pat|
              Dir.glob(File.join(target_dir, pat).gsub('\\', '/')).each do |f|
                extra_files[File.basename(f)] = File.read(f).to_slice
              end
            end
            assets_sub = File.join(target_dir, "assets")
            pack_extra = false
            if Dir.exists?(assets_sub)
              abs_assets = File.expand_path(assets_sub).gsub('\\', '/').rstrip('/')
              Dir.glob("#{abs_assets}/**/*").each do |f|
                next if File.directory?(f)
                rel = f.gsub('\\', '/')[(abs_assets.size + 1)..-1]
                extra_files[rel] ||= File.read(f).to_slice
              end
              pack_extra = true
            end
            audio_tracks = Dir.children(target_dir).select do |f|
              ext = File.extname(f).downcase
              (ext == ".raw" || ext == ".bin") && f.downcase.starts_with?("track")
            end.map { |f| File.join(target_dir, f) }.sort_by do |p|
              if md = File.basename(p).match(/track(\d+)/i)
                md[1].to_i
              else
                999
              end
            end
          else
            pack_extra = false
          end

          iso_path = File.join(work_dir, "profile.iso")
          IsoBuilder.build(
            iso_path,
            cbc_bytes,
            extra_files: extra_files,
            audio_tracks: audio_tracks,
            boot_screen: false,
            pack_extra: pack_extra
          )

          bridge = Debugger::Pcsx2Bridge.new
          bridge.ensure_logging_configured

          samples = [] of Debugger::PineClient::TelemetrySnapshot
          lines = [] of String
          fault_count = 0
          sampling = true

          spawn do
            waited = 0.0
            while sampling && waited < 8.0
              break if lines.any? { |l| l.includes?("Entering __main__") }
              sleep 0.05.seconds
              waited += 0.05
            end
            if sampling
              sleep 0.35.seconds
              pine = Debugger::PineClient.new(slot: pine_port, connect_timeout: 0.25.seconds, io_timeout: 0.5.seconds)
              while sampling
                if snap = pine.read_telemetry
                  if snap.primary_canary != 0_u32
                    samples << snap
                  end
                end
                sleep 0.05.seconds
              end
            end
          end

          begin
            bridge.spawn_pcsx2(
              iso_path: iso_path,
              batch: true,
              nogui: true,
              gdb_port: pine_port,
              timeout: duration_sec.seconds
            ) do |line|
              lines << line
              if line.includes?("[CITRINE MEMORY ERROR]") || line.includes?("[CITRINE PANIC]")
                fault_count += 1
              end
            end
          ensure
            sampling = false
          end

          if samples.empty?
            return TargetProfile.new(
              name: name,
              source_path: source_path,
              cbc_bytes: cbc_bytes.size,
              functions: compiler.functions.size,
              max_vregs: max_vregs,
              heap_alloc_sites: alloc_sites,
              text_kb: text_kb,
              rodata_kb: rodata_kb,
              r2_map_valid: r2_valid,
              r2_errors: r2_errors,
              ran_live: true,
              fault_count: fault_count
            )
          end

          last = samples.last
          peak_live = samples.map(&.live_heap_bytes).max? || 0_u32
          canaries_ok = samples.all?(&.canaries_valid?)
          bounds_ok = samples.all?(&.memory_bounds_valid?)

          # Steady-state window: first sample after frame >= 8 (post-startup) through final sample
          steady_start = samples.find { |s| s.frame_counter >= 8_u32 } || samples.first
          df = last.frame_counter > steady_start.frame_counter ? (last.frame_counter - steady_start.frame_counter) : 0_u32
          da = last.gc_total_bytes >= steady_start.gc_total_bytes ? (last.gc_total_bytes - steady_start.gc_total_bytes) : 0_u32
          bpf = df > 0_u32 ? (da.to_f64 / df.to_f64) : 0.0
          kbps = (bpf * 60.0) / 1024.0

          scr_base = last.post_init_mark >= MM::SCRATCH_BASE ? last.post_init_mark : MM::SCRATCH_BASE
          scr_used = last.scratch_ptr >= scr_base ? (last.scratch_ptr - scr_base) : 0_u32

          TargetProfile.new(
            name: name,
            source_path: source_path,
            cbc_bytes: cbc_bytes.size,
            functions: compiler.functions.size,
            max_vregs: max_vregs,
            heap_alloc_sites: alloc_sites,
            text_kb: text_kb,
            rodata_kb: rodata_kb,
            r2_map_valid: r2_valid,
            r2_errors: r2_errors,
            ran_live: true,
            frames: last.frame_counter,
            mapped_heap_kb: last.mapped_heap_bytes / 1024.0,
            peak_live_kb: peak_live / 1024.0,
            free_list_kb: last.free_bytes / 1024.0,
            total_alloc_kb: last.gc_total_bytes / 1024.0,
            steady_bytes_per_frame: bpf,
            steady_kb_per_sec: kbps,
            gc_cycles: last.gc_cycles,
            explicit_allocs: last.explicit_allocs,
            scratch_used_bytes: scr_used,
            active_vregs: last.active_spram_regs,
            canaries_ok: canaries_ok,
            bounds_ok: bounds_ok,
            fault_count: fault_count
          )
        ensure
          Dir.glob(File.join(work_dir, "*").gsub('\\', '/')).each { |f| File.delete(f) rescue nil }
          Dir.delete(work_dir) rescue nil
        end
      end

      private def self.render_table(results : Array(TargetProfile), static_only : Bool, duration_sec : Float64)
        sep = "=" * 116
        puts "\n" + sep
        mode_lbl = static_only ? "STATIC RADARE2 ELF & BYTECODE PROFILE" : sprintf("STATIC RADARE2 + LIVE PCSX2 PINE TELEMETRY PROFILE (%.1fs / target)", duration_sec)
        puts "  CITRINE PS2 MEMORY & GC PROFILER — #{mode_lbl}"
        puts sep
        if static_only
          puts sprintf("%-28s %8s %5s %7s %7s %8s %6s",
            "Target", "CBC (B)", "VRegs", ".text", ".rodata", "AllocOp", "r2Map")
          puts "-" * 116
          results.each do |r|
            puts sprintf("%-28s %8d %5d %6.1fK %6.1fK %8d %6s",
              r.name[0, Math.min(28, r.name.size)],
              r.cbc_bytes,
              r.max_vregs,
              r.text_kb,
              r.rodata_kb,
              r.heap_alloc_sites,
              r.r2_map_valid ? "VALID" : "FAIL")
          end
        else
          puts sprintf("%-26s %6s %5s %6s %6s %7s %7s %9s %4s %4s %6s %7s",
            "Target", "Frames", "VRegs", ".text", "MapKB", "LiveKB", "TotKB", "B/frame", "GC#", "ExpM", "r2Map", "5Canary")
          puts "-" * 116
          results.each do |r|
            puts sprintf("%-26s %6d %5d %5.1fK %6.1f %7.1f %7.1f %9.1f %4d %4d %6s %7s",
              r.name[0, Math.min(26, r.name.size)],
              r.frames,
              r.max_vregs,
              r.text_kb,
              r.mapped_heap_kb,
              r.peak_live_kb,
              r.total_alloc_kb,
              r.steady_bytes_per_frame,
              r.gc_cycles,
              r.explicit_allocs,
              r.r2_map_valid ? "VALID" : "FAIL",
              (r.canaries_ok && r.bounds_ok && r.fault_count == 0) ? "5/5 OK" : "FAULT")
            unless r.r2_errors.empty?
              r.r2_errors.each { |err| puts "  [r2 ERROR] #{err}" }
            end
          end
        end
        puts sep + "\n"
      end
    end
  end
end
