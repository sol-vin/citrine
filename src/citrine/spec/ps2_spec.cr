require "spec"
require "../parser/dsl_parser"
require "../compiler/bytecode_compiler"
require "../compiler/tool_runner"
require "../iso/elf_builder"
require "../iso/iso_builder"
require "../debugger/radare2_bridge"
require "../debugger/pcsx2_bridge"
require "../debugger/pine_client"
require "../debugger/crash_analyzer"
require "../runtime/memory_map"
require "../subsystems/controller"

module Citrine
  module Spec
    class Ps2ExecutionResult
      getter lines : Array(String)
      getter panic_detected : Bool
      getter panic_message : String?
      getter crash_report : Debugger::CrashReport?
      getter status : Process::Status?
      getter spram_canary_valid : Bool
      getter boot_time_seconds : Float64
      getter screenshot_path : String?
      getter memory_reads : Hash(UInt64, Bytes) = Hash(UInt64, Bytes).new
      getter telemetry_samples : Array(Debugger::PineClient::TelemetrySnapshot) = [] of Debugger::PineClient::TelemetrySnapshot
      getter elf_map_audit : Debugger::Radare2Bridge::MemoryMapAudit? = nil
      getter test_inits : Array(String) = [] of String
      getter test_closes : Int32 = 0
      getter close_status : Symbol? = nil
      getter passed_assertions : Array(String) = [] of String
      getter failed_assertions : Array(String) = [] of String

      def initialize(
        @lines : Array(String) = [] of String,
        @panic_detected : Bool = false,
        @panic_message : String? = nil,
        @crash_report : Debugger::CrashReport? = nil,
        @status : Process::Status? = nil,
        @spram_canary_valid : Bool = true,
        @boot_time_seconds : Float64 = 0.0,
        @screenshot_path : String? = nil,
        @memory_reads : Hash(UInt64, Bytes) = Hash(UInt64, Bytes).new,
        @telemetry_samples : Array(Debugger::PineClient::TelemetrySnapshot) = [] of Debugger::PineClient::TelemetrySnapshot,
        @elf_map_audit : Debugger::Radare2Bridge::MemoryMapAudit? = nil,
      )
        parse_test_events
      end

      private def parse_test_events
        @lines.each do |line|
          clean_line = line.strip
          if clean_line.includes?("[CITRINE TEST] INIT")
            raw_name = clean_line.split("[CITRINE TEST] INIT").last.strip.sub(/^:\s*/, "")
            @test_inits << raw_name unless @test_inits.includes?(raw_name)
          elsif clean_line.includes?("[CITRINE TEST] CLOSE")
            @test_closes += 1
            if clean_line.includes?("FAILED")
              @close_status = :failed
            elsif clean_line.includes?("PASSED")
              @close_status = :passed
            end
          elsif clean_line.includes?("[CITRINE TEST]")
            if clean_line.ends_with?(": PASS") || clean_line.ends_with?("[CITRINE TEST] PASS")
              msg = clean_line.split("[CITRINE TEST]").last.strip
              @passed_assertions << msg unless @passed_assertions.includes?(msg)
            elsif clean_line.ends_with?(": FAIL") || clean_line.ends_with?("[CITRINE TEST] FAIL")
              msg = clean_line.split("[CITRINE TEST]").last.strip
              @failed_assertions << msg unless @failed_assertions.includes?(msg)
            end
          end
        end
      end

      def pcsx2_available? : Bool
        !(@lines.empty? || @lines.any? { |l| l.includes?("PCSX2 runner not available") })
      end

      private def check_pcsx2_availability(file, line)
        if @lines.any? { |l| l.includes?("PCSX2 runner not available") }
          if ENV["REQUIRE_PCSX2"]? == "1"
            fail "PCSX2 runner was required but unavailable: #{@lines.first?}", file, line
          end
          pending! "Skipped live PCSX2 execution (#{@lines.first?})"
          true
        elsif @lines.empty?
          fail "PCSX2 launched but produced 0 log lines before exit/timeout.", file, line
          true
        else
          false
        end
      end

      def should_boot_cleanly(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        if @panic_detected
          fail "Expected game to boot cleanly without panic, but encountered: #{@panic_message}", file, line
        end
        unless @lines.any? { |l| l.includes?("[CITRINE] Entering __main__") }
          fail "Expected PS2 EE to reach '[CITRINE] Entering __main__', but it was not found in #{@lines.size} log lines.", file, line
        end
      end

      def should_not_panic(file = __FILE__, line = __LINE__)
        should_boot_cleanly(file, line)
      end

      def should_panic_with(expected_substring : String, file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        unless @panic_detected && @panic_message.try(&.includes?(expected_substring))
          fail "Expected game to panic with '#{expected_substring}', but got: #{@panic_message || "no panic"}", file, line
        end
      end

      def should_have_output(expected_text : String, file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        has_match = @lines.any? { |l| l.includes?(expected_text) }
        unless has_match
          fail "Expected log output to contain '#{expected_text}', but it was not found in #{@lines.size} lines.", file, line
        end
      end

      def should_preserve_spram(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        unless @spram_canary_valid
          fail "Expected SPRAM canary 0xDEADBEEF to be preserved, but corruption was detected.", file, line
        end
      end

      def should_have_no_memory_leaks(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        leak_lines = @lines.select { |l| l.includes?("[Citrine Leak]") || l.includes?("Memory leak:") }
        unless leak_lines.empty?
          fail "Expected zero memory leaks, but found:\n  #{leak_lines.join("\n  ")}", file, line
        end
      end

      def should_not_have_memory_faults(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        fault_lines = @lines.select { |l| l.includes?("[CITRINE MEMORY ERROR]") || l.includes?("Use-after-free") || l.includes?("Double free") || l.includes?("out-of-bounds") }
        unless fault_lines.empty?
          fail "Expected zero memory faults, but found:\n  #{fault_lines.join("\n  ")}", file, line
        end
      end

      def latest_telemetry : Debugger::PineClient::TelemetrySnapshot?
        @telemetry_samples.last?
      end

      def steady_bytes_per_frame : Float64
        return 0.0 if @telemetry_samples.size < 2
        first = @telemetry_samples.find { |s| s.frame_counter >= 6_u32 } || @telemetry_samples.first
        last = @telemetry_samples.last
        return 0.0 if last.frame_counter <= first.frame_counter || last.gc_total_bytes < first.gc_total_bytes
        (last.gc_total_bytes - first.gc_total_bytes).to_f64 / (last.frame_counter - first.frame_counter).to_f64
      end

      def should_verify_memory_map(file = __FILE__, line = __LINE__)
        if audit = @elf_map_audit
          unless audit.valid
            fail "radare2 static ELF memory-map verification failed:\n  #{audit.errors.join("\n  ")}", file, line
          end
        end
        return if check_pcsx2_availability(file, line)
        should_preserve_spram(file, line)
        @telemetry_samples.each_with_index do |snap, idx|
          unless snap.canaries_valid?
            fail sprintf(
              "Live PINE hardware canary corrupted at sample #%d: primary=0x%08X mid=0x%08X end=0x%08X scratch=0x%08X stack=0x%08X",
              idx, snap.primary_canary, snap.mid_canary, snap.end_canary, snap.scratch_canary, snap.stack_canary
            ), file, line
          end
          unless snap.memory_bounds_valid?
            fail sprintf(
              "Live PINE memory pointer out of MemoryMap bounds at sample #%d: heap_top=0x%08X scratch_ptr=0x%08X overflow_ptr=0x%08X active_reg_end=0x%08X",
              idx, snap.heap_top, snap.scratch_ptr, snap.overflow_ptr, snap.active_reg_end
            ), file, line
          end
        end
      end

      def should_advance_frames(min_frames : UInt32 = 1_u32, file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        max_fc = @telemetry_samples.map(&.frame_counter).max? || 0_u32
        if max_fc < min_frames
          fail "Expected PS2 GS V-Blank frame_counter >= #{min_frames}, but observed #{max_fc} across #{@telemetry_samples.size} PINE samples.", file, line
        end
      end

      def memory_at(address : UInt64) : Bytes?
        @memory_reads[address]?
      end

      def memory_word(address : UInt64) : UInt32?
        if b = @memory_reads[address]?
          return nil unless b.size >= 4
          b[0].to_u32 | (b[1].to_u32 << 8) | (b[2].to_u32 << 16) | (b[3].to_u32 << 24)
        else
          nil
        end
      end

      def should_not_exceed_boot_time(max_time : ::Time::Span | Float64, file = __FILE__, line = __LINE__)
        limit = max_time.is_a?(::Time::Span) ? max_time.total_seconds : max_time
        if @boot_time_seconds > limit
          fail "Expected boot time to not exceed #{limit}s, but took #{@boot_time_seconds}s.", file, line
        end
      end

      def should_have_screenshot(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        path = @screenshot_path
        if path.nil? || !File.exists?(path) || File.size(path) == 0
          fail "Expected screenshot to be captured, but file '#{path || "nil"}' does not exist or is empty.", file, line
        end
      end

      def initialized?(test_name : String? = nil) : Bool
        if test_name
          @test_inits.any? { |init_name| init_name.includes?(test_name) }
        else
          !@test_inits.empty?
        end
      end

      def closed? : Bool
        @test_closes > 0
      end

      def passed_count : Int32
        @passed_assertions.size
      end

      def failed_count : Int32
        @failed_assertions.size
      end

      def should_have_init(test_name : String? = nil, file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        unless initialized?(test_name)
          fail "Expected test to execute Test.init#{test_name ? "('#{test_name}')" : ""}, but init marker was not found in #{@lines.size} log lines.", file, line
        end
      end

      def should_have_close(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        unless closed?
          fail "Expected test to execute Test.close, but close marker was not found in #{@lines.size} log lines (test may have crashed, hung, or halted prematurely).", file, line
        end
      end

      def should_pass(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        should_boot_cleanly(file, line)
        should_preserve_spram(file, line)
        should_have_init(file: file, line: line)
        should_have_close(file: file, line: line)

        if @failed_assertions.size > 0
          fail "Test failed with #{@failed_assertions.size} failure(s):\n  #{@failed_assertions.join("\n  ")}", file, line
        end

        if @close_status == :failed
          fail "Test execution closed with failure status (CLOSE: FAILED).", file, line
        end

        if @passed_assertions.empty?
          fail "Expected at least one passed assertion (Test.pass), but none were recorded.", file, line
        end
      end

      def should_pass(first_msg : String, *more_msgs : String, file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        should_pass(file: file, line: line)
        all_msgs = [first_msg] + more_msgs.to_a
        all_msgs.each do |msg|
          matched = @passed_assertions.any? { |p| p.includes?(msg) }
          unless matched
            fail "Expected test to pass check '#{msg}', but it was not found among passed assertions:\n  #{@passed_assertions.join("\n  ")}", file, line
          end
        end
      end

      def should_fail(file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        should_boot_cleanly(file, line)
        should_have_init(file: file, line: line)

        if @failed_assertions.empty?
          fail "Expected test to fail, but zero failures were recorded.", file, line
        end
      end

      def should_fail(first_msg : String, *more_msgs : String, file = __FILE__, line = __LINE__)
        return if check_pcsx2_availability(file, line)
        should_fail(file: file, line: line)
        all_msgs = [first_msg] + more_msgs.to_a
        all_msgs.each do |msg|
          matched = @failed_assertions.any? { |f| f.includes?(msg) }
          unless matched
            fail "Expected test failure matching '#{msg}', but found:\n  #{@failed_assertions.join("\n  ")}", file, line
          end
        end
      end
    end

    class Ps2TestCase
      getter name : String
      property source_code : String?
      property target_file : String?
      property max_registers : UInt8 = 0_u8
      property total_bytecode_bytes : Int32 = 0
      property input_schedule : Array(Citrine::VirtualInput) = [] of Citrine::VirtualInput
      property screenshot_frame : Int32? = nil
      property screenshot_output : String? = nil
      property gdb_port : Int32? = nil
      property memory_queries : Array(Tuple(UInt64, Int32)) = [] of Tuple(UInt64, Int32)
      property auto_test_harness : Bool = false
      property boot_screen : Bool? = nil
      property peripheral_config : Debugger::PeripheralConfig = Debugger::PeripheralConfig.new
      property custom_iso_files : Hash(String, Bytes) = Hash(String, Bytes).new
      property pack_extra : Bool = false
      property capture_pine_telemetry : Bool = false
      property verify_r2_elf_map : Bool = false

      def initialize(@name : String)
      end

      def enable_pine_telemetry(port : Int32 = 28011)
        @capture_pine_telemetry = true
        @gdb_port ||= port
      end

      def enable_r2_elf_audit(enabled : Bool = true)
        @verify_r2_elf_map = enabled
      end

      def with_memcard(slot1_path : String)
        @peripheral_config.memcard_slot1_path = File.expand_path(slot1_path)
      end

      def with_hostfs(enabled : Bool = true)
        @peripheral_config.hostfs = enabled
      end

      def with_hdd_image(hdd_path : String)
        @peripheral_config.hdd_image_path = File.expand_path(hdd_path)
      end

      def with_ethernet(intercept_dhcp : Bool = true)
        @peripheral_config.eth_enable = true
        @peripheral_config.eth_intercept_dhcp = intercept_dhcp
      end

      def with_usb_msd(image_path : String)
        @peripheral_config.usb1_msd_image_path = File.expand_path(image_path)
      end

      def with_usb_hid(port1_subtype : Int32? = 0, port2_subtype : Int32? = 1)
        @peripheral_config.usb1_hid_subtype = port1_subtype
        @peripheral_config.usb2_hid_subtype = port2_subtype
      end

      def with_usb_eyetoy(port : Int32 = 1, subtype : Int32 = 0)
        if port == 2
          @peripheral_config.usb2_eyetoy_subtype = subtype
        else
          @peripheral_config.usb1_eyetoy_subtype = subtype
        end
      end

      def add_iso_file(filename : String, content : Bytes | String)
        @custom_iso_files[filename] = content.is_a?(String) ? content.to_slice : content
      end

      def source(code : String)
        @source_code = code
      end

      def target(path : String)
        @target_file = path
      end

      def enable_gdb(port : Int32 = 28011)
        @gdb_port = port
      end

      def inspect_memory(address : UInt64, length : Int32)
        @memory_queries << {address, length}
      end

      def capture_screenshot(frame : Int32 = 30, output_path : String? = nil)
        @screenshot_frame = frame
        @screenshot_output = output_path || "tmp_snap_#{@name.gsub(/[^a-zA-Z0-9_]/, "_")}.png"
      end

      def inject_input(frame : Int32, button : Citrine::PadButton | Int32, duration : Int32 = 2, port : Int32 = 0)
        mask = Citrine::VirtualInput.button_mask(button.to_i)
        @input_schedule << Citrine::VirtualInput.new(frame.to_u32, mask, duration.to_u16, port.to_u8)
      end

      def compile : Tuple(Bytes, SourceMap)
        src = @source_code
        if src.nil? && (tf = @target_file)
          src = File.read(tf)
        end
        raise "No source code or target file provided for #{name}" unless src

        if (@auto_test_harness || src.includes?("Test.")) && !src.includes?("module Test")
          src = build_harnessed_source(src)
        elsif src.includes?("[CITRINE TEST]") && !src.includes?("[CITRINE TEST] CLOSE") && !src.includes?("main_loop")
          src = "#{src}\ndebug_puts \"[CITRINE TEST] CLOSE: PASSED\"\n"
        end

        ISO::DiscManifest.reset!
        ToolRunner.reset_session!
        parser = DslParser.new(@target_file || "test.cr")
        prog = parser.parse(src)
        compiler = BytecodeCompiler.new(@target_file || "test.cr")
        bytes = compiler.compile(prog)

        @total_bytecode_bytes = bytes.size
        @max_registers = compiler.functions.map(&.num_registers).max? || 0_u8
        {bytes, compiler.source_map}
      end

      private def build_harnessed_source(src : String) : String
        <<-CR
        boot_screen false

        module Test
          @@pass_count : Int32 = 0
          @@fail_count : Int32 = 0

          def self.init(name : String = "")
            @@pass_count = 0
            @@fail_count = 0
            if name != ""
              debug_puts "[CITRINE TEST] INIT: \#{name}"
            else
              debug_puts "[CITRINE TEST] INIT"
            end
          end

          def self.pass(msg : String = "")
            @@pass_count += 1
            if msg != ""
              debug_puts "[CITRINE TEST] \#{msg}: PASS"
            else
              debug_puts "[CITRINE TEST] PASS"
            end
          end

          def self.fail(msg : String = "")
            @@fail_count += 1
            if msg != ""
              debug_puts "[CITRINE TEST] \#{msg}: FAIL"
            else
              debug_puts "[CITRINE TEST] FAIL"
            end
          end

          def self.assert(cond : Bool, msg : String = "")
            if cond
              Test.pass(msg)
            else
              Test.fail(msg)
            end
          end

          def self.assert_equal(expected, actual, msg : String = "")
            if expected == actual
              Test.pass(msg)
            else
              Test.fail(msg)
            end
          end

          def self.close
            if @@fail_count > 0
              debug_puts "[CITRINE TEST] CLOSE: FAILED"
            else
              debug_puts "[CITRINE TEST] CLOSE: PASSED"
            end
          end
        end

        Test.init("#{name}")
        #{src}
        Test.close
        CR
      end

      def run_and_verify(timeout : ::Time::Span = 12.seconds, min_bytecode_size : Int32 = 18) : Ps2ExecutionResult
        bytes, sm = compile
        bytes.size.should be > min_bytecode_size
        result = boot_pcsx2(timeout: timeout)
        result.should_boot_cleanly
        result.should_preserve_spram
        result.should_pass
        result
      end

      def boot_pcsx2(timeout : ::Time::Span = 12.seconds) : Ps2ExecutionResult
        bytes, sm = compile
        r2_audit : Debugger::Radare2Bridge::MemoryMapAudit? = nil
        if @verify_r2_elf_map && Debugger::Radare2Bridge.available?
          tmp_elf = File.join(Dir.tempdir, "citrine_r2_audit_#{@name.gsub(/[^a-zA-Z0-9_]/, "_")}_#{Process.pid}_#{Random.rand(1000..9999)}.elf")
          begin
            effective_bs = !@boot_screen.nil? ? @boot_screen.not_nil! : false
            File.write(tmp_elf, ElfBuilder.build_default_runner_elf(bytes, boot_screen: effective_bs))
            r2_audit = Debugger::Radare2Bridge.verify_elf_memory_map(tmp_elf)
          ensure
            File.delete(tmp_elf) if File.exists?(tmp_elf)
          end
        end

        if ENV["SKIP_PCSX2"]? == "1"
          return Ps2ExecutionResult.new(
            lines: ["PCSX2 runner not available: SKIP_PCSX2=1"],
            panic_detected: false,
            spram_canary_valid: true,
            memory_reads: Hash(UInt64, Bytes).new,
            elf_map_audit: r2_audit
          )
        elsif !Debugger::Pcsx2Bridge.available?
          if ENV["REQUIRE_PCSX2"]? == "1"
            raise "PCSX2 runner was required (REQUIRE_PCSX2=1) but PCSX2 executable or PS2 BIOS was not found."
          end
          return Ps2ExecutionResult.new(
            lines: ["PCSX2 runner not available: missing PCSX2 binary or BIOS"],
            panic_detected: false,
            spram_canary_valid: true,
            memory_reads: Hash(UInt64, Bytes).new,
            elf_map_audit: r2_audit
          )
        end

        unique_suffix = "#{Process.pid}_#{Random.rand(1000..9999)}"
        temp_iso = "tmp_spec_#{@name.gsub(/[^a-zA-Z0-9_]/, "_")}_#{unique_suffix}.iso"

        extra_files = @custom_iso_files.dup
        extra_file_paths = Hash(String, String).new
        audio_tracks = [] of String

        # Ingest all compile-time tool / DiscManifest data files as disk-backed paths
        ISO::DiscManifest.current.data_files.each do |asset|
          tname = asset.target_name
          spath = asset.source_path
          @pack_extra = true if asset.metadata["loose"]? != "true"
          if File.exists?(spath) && !extra_files.has_key?(tname)
            extra_file_paths[tname] ||= spath
          end
        end

        if tf = @target_file
          target_dir = File.dirname(tf)
          if Dir.exists?(target_dir)
            Dir.glob(File.join(target_dir, "*.cbt").gsub('\\', '/')).each do |f|
              b = File.basename(f)
              extra_file_paths[b] ||= f unless extra_files.has_key?(b)
            end
            Dir.glob(File.join(target_dir, "*.vag").gsub('\\', '/')).each do |f|
              b = File.basename(f)
              extra_file_paths[b] ||= f unless extra_files.has_key?(b)
            end
            Dir.glob(File.join(target_dir, "*.cas").gsub('\\', '/')).each do |f|
              b = File.basename(f)
              extra_file_paths[b] ||= f unless extra_files.has_key?(b)
            end
            assets_sub = File.join(target_dir, "assets")
            if Dir.exists?(assets_sub)
              abs_assets = File.expand_path(assets_sub).gsub('\\', '/').rstrip('/')
              cache_root = File.join(target_dir, ".citrine", "cache")
              Dir.glob("#{abs_assets}/**/*").each do |f|
                next if File.directory?(f)
                rel = f.gsub('\\', '/')[(abs_assets.size + 1)..-1]
                ext = File.extname(rel).downcase
                stem_rel = rel[0...(rel.size - ext.size)]
                # Prefer cached converted runtime formats (.cbt/.cbm/.vag/.cbf/.cvf) if present, and skip raw multi-MB .ttf/.ttc source fonts if not converted
                mapped_cand = case ext
                              when ".bmp", ".png", ".jpg", ".jpeg" then {"#{stem_rel}.cbt", File.join(cache_root, "#{stem_rel}.cbt")}
                              when ".obj", ".glb", ".gltf"         then {"#{stem_rel}.cbm", File.join(cache_root, "#{stem_rel}.cbm")}
                              when ".wav"                          then {"#{stem_rel}.vag", File.join(cache_root, "#{stem_rel}.vag")}
                              when ".ttf", ".ttc", ".otf", ".fnt"  then {"#{stem_rel}.cbf", File.join(cache_root, "#{stem_rel}.cbf")}
                              when ".mp4", ".mkv", ".avi", ".mov"  then {"#{stem_rel}.cvf", File.join(cache_root, "#{stem_rel}.cvf")}
                              else                                      nil
                              end
                if mc = mapped_cand
                  if File.exists?(mc[1])
                    extra_file_paths[mc[0]] ||= mc[1] unless extra_files.has_key?(mc[0])
                    next
                  elsif ext == ".ttf" || ext == ".ttc" || ext == ".otf"
                    # Skip raw multi-MB TrueType font sources when handled by a compile-time tool
                    next if !ISO::DiscManifest.current.data_files.empty?
                  end
                end
                extra_file_paths[rel] ||= f unless extra_files.has_key?(rel)
              end
              @pack_extra = true
            end
            discovered = Dir.children(target_dir).select do |f|
              ext = File.extname(f).downcase
              (ext == ".raw" || ext == ".bin") && f.downcase.starts_with?("track")
            end.map { |f| File.join(target_dir, f) }.sort_by do |p|
              base = File.basename(p)
              if md = base.match(/track(\d+)/i)
                md[1].to_i
              else
                999
              end
            end
            audio_tracks = discovered
          end
        end

        effective_boot_screen = if !@boot_screen.nil?
                                  @boot_screen
                                elsif !@name.includes?("splash") && !(@source_code.try(&.includes?("boot_screen true")) == true)
                                  false
                                else
                                  nil
                                end

        IsoBuilder.build(
          temp_iso,
          bytes,
          extra_files: extra_files,
          input_schedule: @input_schedule,
          audio_tracks: audio_tracks,
          boot_screen: effective_boot_screen,
          pack_extra: @pack_extra,
          extra_file_paths: extra_file_paths
        )

        bridge = Debugger::Pcsx2Bridge.new
        lines = [] of String
        panic_found = false
        panic_msg : String? = nil
        crash_rep : Debugger::CrashReport? = nil

        status : Process::Status? = nil
        snap_path : String? = nil
        if @screenshot_frame && (out_p = @screenshot_output)
          snap_path = out_p
          target_frame = @screenshot_frame.not_nil!
          spawn do
            start_t = Time.instant
            while (Time.instant - start_t) < 30.seconds
              break if bridge.log_history.any? { |l| l.includes?("PS2 EE Engine Initialized") }
              sleep 0.1.seconds
            end
            sleep (target_frame.to_f / 60.0).seconds
            bridge.capture_screenshot(out_p)
            bridge.copy_to_artifacts(out_p, "screen.png") rescue nil
          end
        end

        mem_reads = Hash(UInt64, Bytes).new
        pine_samples = [] of Debugger::PineClient::TelemetrySnapshot
        pine_sampling = @capture_pine_telemetry
        active_port = @gdb_port || ((@memory_queries.empty? && !@capture_pine_telemetry) ? nil : 28011)
        if (gdb_p = active_port) && !@memory_queries.empty?
          spawn do
            wait_start = Time.instant
            while (Time.instant - wait_start) < 20.seconds
              break unless bridge.is_running || (Time.instant - wait_start) < 2.seconds
              if bridge.log_history.any? { |l| l.includes?("Entering __main__") }
                break
              end
              sleep 0.1.seconds
            end
            sleep 0.6.seconds
            @memory_queries.each do |(addr, len)|
              if b = bridge.read_memory_gdb(addr, len, gdb_p)
                mem_reads[addr] = b
              end
            end
          end
        end

        if (pine_p = active_port) && @capture_pine_telemetry
          spawn do
            wait_t0 = Time.instant
            while pine_sampling && (Time.instant - wait_t0) < 25.seconds
              break if bridge.log_history.any? { |l| l.includes?("PS2 EE Engine Initialized") || l.includes?("Entering __main__") }
              sleep 0.05.seconds
            end
            pine = Debugger::PineClient.new(slot: pine_p, connect_timeout: 0.2.seconds, io_timeout: 0.4.seconds)
            while pine_sampling
              if snap = pine.read_telemetry
                if snap.primary_canary == Runtime::MemoryMap::PRIMARY_CANARY_MAGIC &&
                   snap.heap_top >= Runtime::MemoryMap::HEAP_BASE &&
                   snap.heap_top <= Runtime::MemoryMap::HEAP_LIMIT
                  pine_samples << snap
                end
              end
              sleep 0.04.seconds
            end
          end
        end

        target_image = temp_iso
        temp_cue = temp_iso.sub(/\.iso$/i, ".cue")

        nogui_mode = @screenshot_frame.nil?
        early_exit = ->(line : String) {
          if line.includes?("[CITRINE TEST] CLOSE")
            pine_sampling = false
            if @capture_pine_telemetry && (ep = active_port)
              final_pine = Debugger::PineClient.new(slot: ep, connect_timeout: 0.25.seconds, io_timeout: 0.5.seconds)
              if snap = final_pine.read_telemetry
                if snap.primary_canary == Runtime::MemoryMap::PRIMARY_CANARY_MAGIC &&
                   snap.heap_top >= Runtime::MemoryMap::HEAP_BASE &&
                   snap.heap_top <= Runtime::MemoryMap::HEAP_LIMIT
                  pine_samples << snap
                end
              end
            end
            true
          else
            false
          end
        }
        boot_start = Time.instant
        begin
          pcfg = @peripheral_config.any? ? @peripheral_config : nil
          status = bridge.spawn_pcsx2(target_image, batch: true, nogui: nogui_mode, gdb_port: active_port, timeout: timeout, early_exit_predicate: early_exit, peripheral_config: pcfg) do |line|
            lines << line
            if !line.includes?("[CITRINE MEMORY ERROR]") && (rep = Debugger::CrashAnalyzer.analyze(line, sm))
              panic_found = true
              panic_msg = rep.message
              crash_rep = rep
            end
          end
        ensure
          pine_sampling = false
          if @capture_pine_telemetry && pine_samples.empty? && (p = active_port)
            # Fast-finishing tests may exit right after CLOSE; take one final opportunistic read if PCSX2 is still up
          end
          File.delete(temp_iso) if File.exists?(temp_iso)
          File.delete(temp_cue) if File.exists?(temp_cue)
        end
        boot_elapsed = (Time.instant - boot_start).total_seconds
        canary_ok = !lines.any? { |l| l.includes?("SPRAM Stack Canary Corrupted") }
        canary_ok = false if pine_samples.any? { |s| !s.canaries_valid? }

        Ps2ExecutionResult.new(
          lines: lines,
          panic_detected: panic_found,
          panic_message: panic_msg,
          crash_report: crash_rep,
          status: status,
          spram_canary_valid: canary_ok,
          boot_time_seconds: boot_elapsed,
          screenshot_path: snap_path,
          memory_reads: mem_reads,
          telemetry_samples: pine_samples,
          elf_map_audit: r2_audit
        )
      end
    end
  end
end

# Top-level DSL Macro
def ps2_spec(name : String, &block : Citrine::Spec::Ps2TestCase -> Nil)
  describe "PS2 [#{name}]" do
    test_case = Citrine::Spec::Ps2TestCase.new(name)
    block.call(test_case)
  end
end

# Spec test case macro for PS2 hardware test execution
macro ps2_test(name, description = nil, &block)
  {% desc = description || name %}
  it {{desc}}, file: __FILE__, line: __LINE__ do
    __ps2_tc = Citrine::Spec::Ps2TestCase.new({{name}})
    __ps2_tc.auto_test_harness = true
    {% if block.args.size > 0 %}
      {{block.args.first}} = __ps2_tc
    {% end %}
    {{block.body}}
  end
end
