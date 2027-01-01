require "process"
require "file_utils"
require "socket"
require "./pine_client"

module Citrine
  module Debugger
    struct PeripheralConfig
      property memcard_slot1_path : String? = nil
      property hostfs : Bool = false
      property hdd_image_path : String? = nil
      property eth_enable : Bool = false
      property eth_intercept_dhcp : Bool = true
      property usb1_msd_image_path : String? = nil
      property usb1_hid_subtype : Int32? = nil
      property usb2_hid_subtype : Int32? = nil
      property usb1_eyetoy_subtype : Int32? = nil
      property usb2_eyetoy_subtype : Int32? = nil

      def any? : Bool
        !@memcard_slot1_path.nil? || @hostfs || !@hdd_image_path.nil? || @eth_enable ||
          !@usb1_msd_image_path.nil? || !@usb1_hid_subtype.nil? || !@usb2_hid_subtype.nil? ||
          !@usb1_eyetoy_subtype.nil? || !@usb2_eyetoy_subtype.nil?
      end
    end

    class Pcsx2Bridge
      getter pcsx2_path : String?
      getter log_path : String?
      getter inis_path : String?
      getter is_running : Bool = false
      getter last_panic_message : String? = nil
      getter last_crash_pc : UInt32? = nil
      getter log_history : Array(String) = [] of String

      def self.available? : Bool
        bridge = new
        bridge.find_pcsx2_executable != nil && bridge.bios_installed?
      end

      def bios_installed? : Bool
        !find_bios_file.nil?
      end

      def self.valid_ps2_bios_file?(path : String) : Bool
        return false unless File.file?(path)
        size = File.size(path).to_i64
        return false if size < 4_194_304_i64
        scan_len = ::Math.min(size, 524_288_i64).to_i
        buf = Bytes.new(scan_len)
        read_n = File.open(path, "rb") { |f| f.read_fully?(buf) ? scan_len : f.read(buf) }
        i = 0
        while i + 32 <= read_n
          if buf[i] == 0x52_u8 && buf[i + 1] == 0x45_u8 && buf[i + 2] == 0x53_u8 &&
             buf[i + 3] == 0x45_u8 && buf[i + 4] == 0x54_u8 && buf[i + 5] == 0x00_u8 &&
             buf[i + 16] == 0x52_u8 && buf[i + 17] == 0x4F_u8 && buf[i + 18] == 0x4D_u8 &&
             buf[i + 19] == 0x44_u8 && buf[i + 20] == 0x49_u8 && buf[i + 21] == 0x52_u8
            return true
          end
          i += 16
        end
        false
      rescue
        false
      end

      def find_bios_file : String?
        {% if flag?(:wasm32) %}
          return nil
        {% else %}
          if env_bios = ENV["PCSX2_BIOS_PATH"]?
            return env_bios if Pcsx2Bridge.valid_ps2_bios_file?(env_bios)
          end

          home = Path.home
          bios_dirs = [
            "C:\\SolVinCache\\tools\\pcsx2\\bios",
            home.join("Documents", "PCSX2", "bios").to_s,
            "C:\\Program Files\\PCSX2\\bios",
            home.join("AppData", "Roaming", "PCSX2", "bios").to_s,
            home.join(".config", "PCSX2", "bios").to_s,
            File.expand_path("bios"),
          ]

          preferred = ["scph39001.bin", "scph-39001_bios_v7_usa_160.bin", "scph-70012.bin", "scph-70004_bios_v12_pal_200.bin"]
          candidates = [] of String

          bios_dirs.each do |dir|
            next unless Dir.exists?(dir)
            entries = Dir.children(dir).sort
            preferred.each do |pref|
              if match = entries.find { |e| e.downcase == pref }
                full = File.join(dir, match)
                return full if Pcsx2Bridge.valid_ps2_bios_file?(full)
              end
            end
            entries.each do |entry|
              low = entry.downcase
              next unless low.ends_with?(".bin") || low.ends_with?(".rom")
              full = File.join(dir, entry)
              candidates << full if Pcsx2Bridge.valid_ps2_bios_file?(full)
            end
          end

          candidates.first?
        {% end %}
      end

      def initialize
        @pcsx2_path = find_pcsx2_executable
        @log_path = find_emulog_path
        @inis_path = find_inis_path
      end

      def find_pcsx2_executable : String?
        {% if flag?(:wasm32) %}
          return nil
        {% else %}
          if env_path = ENV["PCSX2_PATH"]?
            return env_path if File.exists?(env_path)
          end

          home = Path.home
          # Check standard installation locations on Windows and PATH
          candidates = [
            "C:\\SolVinCache\\tools\\pcsx2\\pcsx2-qt.exe",
            "C:\\SolVinCache\\tools\\pcsx2\\pcsx2-qtx64.exe",
            "C:\\SolVinCache\\tools\\pcsx2\\pcsx2-qtx64-avx2.exe",
            "C:\\Program Files\\PCSX2\\pcsx2-qt.exe",
            "C:\\Program Files\\PCSX2\\pcsx2-qtx64.exe",
            "C:\\Program Files\\PCSX2\\pcsx2-qtx64-avx2.exe",
            "C:\\Program Files\\PCSX2\\pcsx2.exe",
            "C:\\Program Files (x86)\\PCSX2\\pcsx2-qt.exe",
            "C:\\Program Files (x86)\\PCSX2\\pcsx2-qtx64.exe",
            "C:\\Program Files (x86)\\PCSX2\\pcsx2.exe",
            home.join("AppData", "Local", "Programs", "PCSX2", "pcsx2-qt.exe").to_s,
            home.join("AppData", "Local", "Programs", "PCSX2", "pcsx2-qtx64.exe").to_s,
            home.join("Documents", "PCSX2", "pcsx2-qt.exe").to_s,
            home.join("Documents", "PCSX2", "pcsx2-qtx64.exe").to_s,
            home.join("Documents", "PCSX2", "pcsx2.exe").to_s,
          ]

          candidates.each do |c|
            return c if File.exists?(c)
          end

          Process.find_executable("pcsx2-qt") || Process.find_executable("pcsx2-qtx64") || Process.find_executable("pcsx2")
        {% end %}
      end

      def find_emulog_path : String?
        if env_log = ENV["PCSX2_LOG"]?
          return env_log
        end

        if (bin = @pcsx2_path) && (File.exists?(File.join(File.dirname(bin), "portable.txt")) || File.exists?(File.join(File.dirname(bin), "portable.ini")))
          return File.join(File.dirname(bin), "logs", "emulog.txt")
        end

        home = Path.home
        candidates = [
          "C:\\SolVinCache\\tools\\pcsx2\\logs\\emulog.txt",
          home.join("Documents", "PCSX2", "logs", "emulog.txt").to_s,
          "C:\\Program Files\\PCSX2\\logs\\emulog.txt",
          home.join("AppData", "Roaming", "PCSX2", "logs", "emulog.txt").to_s,
          home.join("AppData", "Local", "PCSX2", "logs", "emulog.txt").to_s,
          File.expand_path("logs/emulog.txt"),
        ]

        candidates.each do |c|
          return c if File.exists?(c)
        end

        # Return primary default
        home.join("Documents", "PCSX2", "logs", "emulog.txt").to_s
      end

      def find_inis_path : String?
        if env_inis = ENV["PCSX2_INIS"]?
          return env_inis
        end

        if (bin = @pcsx2_path) && (File.exists?(File.join(File.dirname(bin), "portable.txt")) || File.exists?(File.join(File.dirname(bin), "portable.ini")))
          portable_ini = File.join(File.dirname(bin), "inis", "PCSX2.ini")
          return portable_ini if File.exists?(portable_ini)
        end

        home = Path.home
        candidates = [
          "C:\\SolVinCache\\tools\\pcsx2\\inis\\PCSX2.ini",
          home.join("Documents", "PCSX2", "inis", "PCSX2.ini").to_s,
          "C:\\Program Files\\PCSX2\\inis\\PCSX2.ini",
          home.join("AppData", "Roaming", "PCSX2", "inis", "PCSX2.ini").to_s,
          File.expand_path("inis/PCSX2.ini"),
        ]

        candidates.each do |c|
          return c if File.exists?(c)
        end

        home.join("Documents", "PCSX2", "inis", "PCSX2.ini").to_s
      end

      def ensure_logging_configured : Bool
        ini_file = @inis_path
        return false unless ini_file && File.exists?(ini_file)

        content = File.read(ini_file)
        modified = false

        if content.includes?("EnableEEConsole = false")
          content = content.gsub("EnableEEConsole = false", "EnableEEConsole = true")
          modified = true
        elsif !content.includes?("EnableEEConsole = true")
          if content.includes?("[Logging]")
            content = content.sub("[Logging]", "[Logging]\nEnableEEConsole = true")
          else
            content += "\n[Logging]\nEnableEEConsole = true\n"
          end
          modified = true
        end

        if content.includes?("EnableIOPConsole = false")
          content = content.gsub("EnableIOPConsole = false", "EnableIOPConsole = true")
          modified = true
        elsif !content.includes?("EnableIOPConsole = true")
          if content.includes?("[Logging]")
            content = content.sub("[Logging]", "[Logging]\nEnableIOPConsole = true")
          else
            content += "\n[Logging]\nEnableIOPConsole = true\n"
          end
          modified = true
        end

        if content.includes?("EnableFileLogging = false")
          content = content.gsub("EnableFileLogging = false", "EnableFileLogging = true")
          modified = true
        elsif !content.includes?("EnableFileLogging = true")
          if content.includes?("[Logging]")
            content = content.sub("[Logging]", "[Logging]\nEnableFileLogging = true")
          else
            content += "\n[Logging]\nEnableFileLogging = true\n"
          end
          modified = true
        end

        if content.includes?("EnableEESIOInput = false")
          content = content.gsub("EnableEESIOInput = false", "EnableEESIOInput = true")
          modified = true
        elsif !content.includes?("EnableEESIOInput = true")
          if content.includes?("[Logging]")
            content = content.sub("[Logging]", "[Logging]\nEnableEESIOInput = true\nShowEESIOInput = true")
          else
            content += "\n[Logging]\nEnableEESIOInput = true\nShowEESIOInput = true\n"
          end
          modified = true
        end

        unless content.includes?("[Filenames]") && content.includes?("BIOS =")
          if content.includes?("[Filenames]")
            content = content.sub("[Filenames]", "[Filenames]\nBIOS = SCPH-39001_BIOS_V7_USA_160.BIN")
          else
            content += "\n[Filenames]\nBIOS = SCPH-39001_BIOS_V7_USA_160.BIN\n"
          end
          modified = true
        end

        unless content.includes?("EnablePINE = true")
          content = set_ini_key(content, "EmuCore", "EnablePINE", "true")
          modified = true
        end
        unless content.includes?("PINESlot =")
          content = set_ini_key(content, "EmuCore", "PINESlot", "28011")
          modified = true
        end

        unless content.includes?("VsyncEnable =")
          content = set_ini_key(content, "EmuCore/GS", "VsyncEnable", "true")
          modified = true
        end

        # Ensure a persistent default 8 MB Memory Card (Mcd001.ps2) is configured in Slot 1
        # so `citrine run` apps using `mc0:` detect a card out of the box.
        if (bin = @pcsx2_path) && !content.includes?("Slot1_Filename =")
          mc_dir = File.join(File.dirname(bin), "memcards")
          Dir.mkdir_p(mc_dir)
          default_mc = File.join(mc_dir, "Mcd001.ps2")
          self.class.create_blank_memcard_8mb(default_mc) unless File.exists?(default_mc)
          content = set_ini_key(content, "Folders", "MemoryCards", mc_dir)
          content = set_ini_key(content, "MemoryCards", "Slot1_Enable", "true")
          content = set_ini_key(content, "MemoryCards", "Slot1_Filename", "Mcd001.ps2")
          modified = true
        end

        if modified
          File.write(ini_file, content)
        end
        true
      rescue
        false
      end

      # Creates a blank unformatted 8 MB Sony PS2 Memory Card image (16,384 pages x 528 bytes = 8,650,752 bytes)
      # in erased Toshiba NAND flash state (all 528-byte data + spare areas = 0xFF so rom0:MCMAN sees 0 bad blocks).
      def self.create_blank_memcard_8mb(path : String) : Nil
        chunk = Bytes.new(65_536, 0xFF_u8)
        File.open(path, "wb") do |f|
          (8_650_752 // 65_536).times { f.write(chunk) }
        end
      end

      private def set_ini_key(content : String, section : String, key : String, value : String) : String
        lines = content.lines
        sec_header = "[#{section}]"
        sec_idx = lines.index { |l| l.strip == sec_header }
        if sec_idx.nil?
          return content.rstrip + "\n\n#{sec_header}\n#{key} = #{value}\n"
        end

        end_idx = lines.size
        ((sec_idx + 1)...lines.size).each do |i|
          s = lines[i].strip
          if s.starts_with?("[") && s.ends_with?("]")
            end_idx = i
            break
          end
        end

        key_idx : Int32? = nil
        ((sec_idx + 1)...end_idx).each do |i|
          s = lines[i].strip
          if s.starts_with?("#{key} =") || s.starts_with?("#{key}=")
            key_idx = i
            break
          end
        end

        if ki = key_idx
          lines[ki] = "#{key} = #{value}"
        else
          lines.insert(sec_idx + 1, "#{key} = #{value}")
        end
        lines.join("\n") + "\n"
      end

      private def apply_peripheral_config_to_ini(content : String, cfg : PeripheralConfig) : String
        updated = content
        if cfg.hostfs
          updated = set_ini_key(updated, "EmuCore", "HostFs", "true")
        end
        if mc_path = cfg.memcard_slot1_path
          abs_mc = File.expand_path(mc_path)
          updated = set_ini_key(updated, "Folders", "MemoryCards", File.dirname(abs_mc))
          updated = set_ini_key(updated, "MemoryCards", "Slot1_Enable", "true")
          updated = set_ini_key(updated, "MemoryCards", "Slot1_Filename", File.basename(abs_mc))
          updated = set_ini_key(updated, "MemoryCards", "Slot2_Enable", "false")
        end
        if hdd_path = cfg.hdd_image_path
          abs_hdd = File.expand_path(hdd_path)
          updated = set_ini_key(updated, "DEV9/Hdd", "HddEnable", "true")
          updated = set_ini_key(updated, "DEV9/Hdd", "HddFile", abs_hdd)
        end
        if cfg.eth_enable
          updated = set_ini_key(updated, "DEV9/Eth", "EthEnable", "true")
          updated = set_ini_key(updated, "DEV9/Eth", "EthApi", "Sockets")
          updated = set_ini_key(updated, "DEV9/Eth", "EthDevice", "Auto")
          updated = set_ini_key(updated, "DEV9/Eth", "InterceptDHCP", cfg.eth_intercept_dhcp ? "true" : "false")
        end
        if usb_msd = cfg.usb1_msd_image_path
          abs_usb = File.expand_path(usb_msd)
          updated = set_ini_key(updated, "USB1", "Type", "Msd")
          updated = set_ini_key(updated, "USB1", "Msd_ImagePathMsd", abs_usb)
        elsif u1_et = cfg.usb1_eyetoy_subtype
          updated = set_ini_key(updated, "USB1", "Type", "webcam")
          updated = set_ini_key(updated, "USB1", "webcam_subtype", u1_et.to_s)
        elsif u1_hid = cfg.usb1_hid_subtype
          u1_type = u1_hid == 1 ? "hidmouse" : "hidkbd"
          updated = set_ini_key(updated, "USB1", "Type", u1_type)
        end
        if u2_et = cfg.usb2_eyetoy_subtype
          updated = set_ini_key(updated, "USB2", "Type", "webcam")
          updated = set_ini_key(updated, "USB2", "webcam_subtype", u2_et.to_s)
        elsif u2_hid = cfg.usb2_hid_subtype
          u2_type = u2_hid == 1 ? "hidmouse" : "hidkbd"
          updated = set_ini_key(updated, "USB2", "Type", u2_type)
        end
        updated
      end

      {% if flag?(:wasm32) %}
        def spawn_pcsx2(
          iso_path : String,
          batch : Bool = false,
          nogui : Bool = true,
          debugger_gui : Bool = false,
          gdb_port : Int32? = nil,
          timeout : Time::Span? = nil,
          early_exit_predicate : Proc(String, Bool)? = nil,
          peripheral_config : PeripheralConfig? = nil,
          &block : String -> Nil
        ) : Process::Status?
          raise "PCSX2 execution runs natively on desktop hosts; download #{iso_path} from Citrine Web Studio to boot in PCSX2 or on PS2 hardware."
        end
      {% else %}
        def spawn_pcsx2(
          iso_path : String,
          batch : Bool = false,
          nogui : Bool = true,
          debugger_gui : Bool = false,
          gdb_port : Int32? = nil,
          timeout : Time::Span? = nil,
          early_exit_predicate : Proc(String, Bool)? = nil,
          peripheral_config : PeripheralConfig? = nil,
          &block : String -> Nil
        ) : Process::Status?
          bin = @pcsx2_path
          unless bin && File.exists?(bin)
            raise "PCSX2 executable not found. Run 'pwsh scripts/setup-dev.ps1' or set PCSX2_PATH."
          end

          unless bios_installed?
            raise "PS2 BIOS (.bin) not found in PCSX2 bios directory. Run 'pwsh scripts/setup-dev.ps1 -BiosPath <path>' or '-BiosUrl <url>'."
          end

          ensure_logging_configured

          temp_gamecfg_path : String? = nil
          restorable_ini_path : String? = nil
          original_ini_content : String? = nil
          has_periph = (pcfg = peripheral_config) && pcfg.any?
          headless_mode = nogui
          needs_ini_override = has_periph || !gdb_port.nil? || headless_mode
          if needs_ini_override
            base_ini = File.join(File.dirname(bin), "inis", "PCSX2.ini")
            base_ini = @inis_path.not_nil! if !File.exists?(base_ini) && @inis_path && File.exists?(@inis_path.not_nil!)
            gamecfg_content = ""
            if pcfg = peripheral_config
              gamecfg_content = apply_peripheral_config_to_ini(gamecfg_content, pcfg) if pcfg.any?
            end
            if p_slot = gdb_port
              gamecfg_content = set_ini_key(gamecfg_content, "EmuCore", "EnablePINE", "true")
              gamecfg_content = set_ini_key(gamecfg_content, "EmuCore", "PINESlot", p_slot.to_s)
            elsif headless_mode
              gamecfg_content = set_ini_key(gamecfg_content, "EmuCore", "EnablePINE", "true")
            end
            if headless_mode
              gamecfg_content = set_ini_key(gamecfg_content, "EmuCore/GS", "VsyncEnable", "false")
            end
            if File.exists?(base_ini)
              original_ini_content = File.read(base_ini)
              restorable_ini_path = base_ini
              updated_base = original_ini_content.not_nil!
              if pcfg = peripheral_config
                updated_base = apply_peripheral_config_to_ini(updated_base, pcfg) if pcfg.any?
              end
              if p_slot = gdb_port
                updated_base = set_ini_key(updated_base, "EmuCore", "EnablePINE", "true")
                updated_base = set_ini_key(updated_base, "EmuCore", "PINESlot", p_slot.to_s)
              elsif headless_mode
                updated_base = set_ini_key(updated_base, "EmuCore", "EnablePINE", "true")
                updated_base = set_ini_key(updated_base, "EmuCore", "PINESlot", "28011") unless updated_base.includes?("PINESlot =")
              end
              if headless_mode
                updated_base = set_ini_key(updated_base, "EmuCore/GS", "VsyncEnable", "false")
              end
              File.write(base_ini, updated_base)
            end
            temp_gamecfg_path = File.expand_path(File.join(Dir.tempdir, "citrine_pcsx2_gamecfg_#{Process.pid}_#{Random.rand(1000..9999)}.ini"))
            File.write(temp_gamecfg_path.not_nil!, gamecfg_content)
          end

          begin
            args = [] of String
            if File.exists?(File.join(File.dirname(bin), "portable.ini"))
              args << "-portable"
            end
            args << "-fastboot"
            args << "-earlyconsolelog"
            if debugger_gui && !nogui
              args << "-debugger"
            end
            if cfg_p = temp_gamecfg_path
              args << "-gamecfg"
              args << cfg_p
            end

            if batch
              args << "-batch"
            end
            if nogui
              args << "-nogui"
            end

            args << "--"
            args << File.expand_path(iso_path)

            home = Path.home
            log_candidates = [
              File.join(File.dirname(bin), "logs", "emulog.txt"),
              @log_path,
              "C:\\SolVinCache\\tools\\pcsx2\\logs\\emulog.txt",
              home.join("Documents", "PCSX2", "logs", "emulog.txt").to_s,
              "C:\\Program Files\\PCSX2\\logs\\emulog.txt",
              home.join("AppData", "Roaming", "PCSX2", "logs", "emulog.txt").to_s,
              home.join("AppData", "Local", "PCSX2", "logs", "emulog.txt").to_s,
              File.expand_path("logs/emulog.txt"),
            ].compact.uniq

            log_candidates.each do |cand|
              if File.exists?(cand)
                25.times do
                  begin
                    File.delete(cand)
                    break
                  rescue
                    sleep 0.05.seconds
                  end
                end
              end
            end
            start_pos = 0_i64

            # Spawn PCSX2 process with stdout and stderr pipes captured
            process = Process.new(
              bin,
              args,
              output: Process::Redirect::Pipe,
              error: Process::Redirect::Pipe
            )
            @is_running = true
            early_exit_triggered = false

            # Start background fibers to capture stdout and stderr directly
            spawn do
              if out = process.output?
                out.each_line do |line|
                  line_clean = line.strip
                  unless line_clean.empty?
                    @log_history << line_clean
                    block.call(line_clean)
                    check_for_faults(line_clean)
                    if early_exit_predicate.try(&.call(line_clean))
                      early_exit_triggered = true
                    end
                  end
                end
              end
            rescue
            end

            spawn do
              if err = process.error?
                err.each_line do |line|
                  line_clean = line.strip
                  unless line_clean.empty?
                    @log_history << line_clean
                    block.call(line_clean)
                    check_for_faults(line_clean)
                    if early_exit_predicate.try(&.call(line_clean))
                      early_exit_triggered = true
                    end
                  end
                end
              end
            rescue
            end

            # Start background fiber to tail emulog.txt across candidate paths
            stop_tailing = false
            tail_finished = false
            current_offset = start_pos
            tail_fiber = spawn do
              begin
                while !stop_tailing
                  active_log = log_candidates.find { |cand| File.exists?(cand) }
                  if active_log
                    begin
                      file_size = File.size(active_log)
                      if file_size < current_offset
                        current_offset = 0_i64
                      end
                      if file_size > current_offset
                        File.open(active_log, "r") do |f|
                          f.seek(current_offset)
                          while line = f.gets
                            line_clean = line.strip
                            unless line_clean.empty?
                              @log_history << line_clean
                              block.call(line_clean)
                              check_for_faults(line_clean)
                              if early_exit_predicate.try(&.call(line_clean))
                                early_exit_triggered = true
                              end
                            end
                          end
                          current_offset = f.pos
                        end
                      end
                    rescue
                      # Ignore concurrent read access errors
                    end
                  end
                  sleep 0.05.seconds
                end
              ensure
                tail_finished = true
              end
            end

            status : Process::Status? = nil

            if timeout
              # Run with supervisor timeout:
              # Allow up to boot_deadline for PS2 BIOS fastboot to load CITRINE.ELF and emit `[CITRINE]`,
              # then measure `timeout` as the post-boot application execution budget.
              boot_deadline = ::Math.max(timeout.total_seconds + 14.0, 20.0)
              total_elapsed = 0.0
              app_elapsed = 0.0
              app_booted = false
              interval = 0.05
              while total_elapsed < boot_deadline && app_elapsed < timeout.total_seconds
                sleep interval.seconds
                total_elapsed += interval
                if !app_booted && @log_history.any? { |l| l.includes?("[CITRINE]") }
                  app_booted = true
                end
                app_elapsed += interval if app_booted

                # Check if process terminated on its own
                if process.terminated?
                  status = process.wait
                  break
                end

                # Check if early exit condition was triggered
                if early_exit_triggered
                  kill_process_tree(process)
                  status = process.wait rescue nil
                  break
                end

                # If panic was detected, terminate gracefully
                if @last_panic_message
                  kill_process_tree(process)
                  status = process.wait rescue nil
                  break
                end
              end

              unless process.terminated?
                kill_process_tree(process)
                status = process.wait rescue nil
              end
            else
              # Interactive wait until user closes PCSX2 (sleep yields to tail fibers)
              while !process.terminated?
                sleep 0.05.seconds
              end
              status = process.wait rescue nil
            end

            stop_tailing = true
            20.times do
              break if tail_finished
              sleep 0.01.seconds
            end

            # Final drain to capture any remaining lines flushed on exit
            if active_log = log_candidates.find { |cand| File.exists?(cand) }
              begin
                file_size = File.size(active_log)
                if file_size < current_offset
                  current_offset = 0_i64
                end
                if file_size > current_offset
                  File.open(active_log, "r") do |f|
                    f.seek(current_offset)
                    while line = f.gets
                      line_clean = line.strip
                      unless line_clean.empty?
                        @log_history << line_clean
                        block.call(line_clean)
                        check_for_faults(line_clean)
                      end
                    end
                    current_offset = f.pos
                  end
                end
              rescue
              end
            end

            @is_running = false
            status
          ensure
            if (ini_p = restorable_ini_path) && (orig_c = original_ini_content)
              10.times do
                begin
                  File.write(ini_p, orig_c)
                  break
                rescue
                  sleep 0.02.seconds
                end
              end
            end
            if cfg_p = temp_gamecfg_path
              10.times do
                begin
                  File.delete(cfg_p) if File.exists?(cfg_p)
                  break
                rescue
                  sleep 0.02.seconds
                end
              end
            end
          end
        end
      {% end %}

      private def kill_process_tree(process : Process)
        {% if flag?(:wasm32) %}
          return
        {% else %}
          return if process.terminated?
          {% if flag?(:windows) %}
            Process.run("taskkill", ["/F", "/T", "/PID", process.pid.to_s], input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close) rescue nil
          {% else %}
            process.terminate rescue nil
          {% end %}
          10.times do
            break if process.terminated?
            sleep 0.1.seconds
          end
        {% end %}
      end

      private def check_for_faults(line : String)
        if line.includes?("[CITRINE PANIC]")
          @last_panic_message = line
          if match = line.match(/PC:\s*(\d+)/i)
            @last_crash_pc = match[1].to_u32?
          elsif match_ra = line.match(/\(RA:\s*0x([0-9A-Fa-f]+)\)/)
            @last_crash_pc = match_ra[1].to_u32?(16)
          end
        elsif line.includes?("Instruction Watchdog Timeout")
          @last_panic_message = line
        elsif line.includes?("Unhandled Exception") || line.includes?("TLB Miss") || line.includes?("Bus Error") || line.includes?("Address Error") || line.includes?("Unknown R5900")
          @last_panic_message = line
        end
      end

      # Injects a 16-bit button mask into PS2 SPRAM 0x70000010 via PINE IPC (with GDB RSP fallback)
      def inject_button_gdb(button_mask : UInt16, gdb_port : Int32 = 28011) : Bool
        pine = PineClient.new(slot: gdb_port)
        return true if pine.write32(0x70000010_u32, button_mask.to_u32)

        begin
          client = TCPSocket.new("127.0.0.1", gdb_port, connect_timeout: 1.second)
          b0 = (button_mask & 0xFF).to_s(16).rjust(2, '0')
          b1 = ((button_mask >> 8) & 0xFF).to_s(16).rjust(2, '0')
          payload = "M70000010,4:#{b0}#{b1}0000"
          checksum = payload.bytes.reduce(0) { |acc, b| (acc + b) & 0xFF }.to_s(16).rjust(2, '0')
          packet = "$#{payload}##{checksum}"
          client << packet
          client.flush
          client.close
          true
        rescue
          false
        end
      end

      # Captures a screenshot from the running PCSX2 instance to output_path (PNG format).
      # Returns true on success.
      def capture_screenshot(output_path : String) : Bool
        abs_output = File.expand_path(output_path).gsub('/', '\\')
        Dir.mkdir_p(File.dirname(abs_output))

        {% if flag?(:windows) %}
          # Check PCSX2 snaps directories (both Documents/PCSX2 and portable install)
          home = Path.home
          doc_pcsx2 = home.join("Documents", "PCSX2").to_s
          if Dir.exists?(doc_pcsx2)
            Dir.mkdir_p(File.join(doc_pcsx2, "snaps")) rescue nil
          end
          snap_dirs = [
            File.join(doc_pcsx2, "snaps"),
            "C:\\SolVinCache\\tools\\pcsx2\\snaps",
            "C:\\Program Files\\PCSX2\\snaps",
          ].select { |d| Dir.exists?(d) }
          before_snaps = snap_dirs.flat_map { |d| Dir.glob(File.join(d, "*.png").gsub('\\', '/')) rescue [] of String }

          script = <<-POWERSHELL
        $ErrorActionPreference = 'SilentlyContinue'
        $env:LIB = ""
        Add-Type -AssemblyName System.Drawing
        Add-Type @"
        using System;
        using System.Runtime.InteropServices;
        public class WinSnap {
            public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
            [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
            [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
            [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
            [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
            [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
            [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
            [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
            [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
            [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);
            [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
            [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
            [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
            [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

            public static IntPtr FindRenderWindow(uint targetPid) {
                IntPtr best = IntPtr.Zero;
                long bestArea = 0;
                EnumWindows((hWnd, lParam) => {
                    uint pid = 0;
                    GetWindowThreadProcessId(hWnd, out pid);
                    if (pid == targetPid && IsWindowVisible(hWnd)) {
                        if (IsIconic(hWnd)) {
                            ShowWindow(hWnd, 9);
                        }
                        RECT r;
                        if (GetClientRect(hWnd, out r)) {
                            long w = r.Right - r.Left;
                            long h = r.Bottom - r.Top;
                            long area = w * h;
                            if (w >= 200 && h >= 200 && area > bestArea) {
                                bestArea = area;
                                best = hWnd;
                            }
                        }
                    }
                    return true;
                }, IntPtr.Zero);
                return best;
            }
        }
        "@
        [WinSnap]::SetProcessDPIAware() | Out-Null
        $procs = Get-Process -Name "pcsx2-qt" -ErrorAction SilentlyContinue
        $hwnd = [IntPtr]::Zero
        foreach ($p in $procs) {
            $cand = [WinSnap]::FindRenderWindow([uint32]$p.Id)
            if ($cand -ne [IntPtr]::Zero) {
                $hwnd = $cand
                break
            }
        }
        if ($hwnd -ne [IntPtr]::Zero) {
            [WinSnap]::SetForegroundWindow($hwnd) | Out-Null
            Start-Sleep -Milliseconds 60
            [WinSnap]::PostMessage($hwnd, 0x0100, [IntPtr]0x77, [IntPtr]0) | Out-Null
            [WinSnap]::PostMessage($hwnd, 0x0101, [IntPtr]0x77, [IntPtr]0) | Out-Null
            Start-Sleep -Milliseconds 160

            # DPI-aware GDI Client-Area Capture fallback
            $rect = New-Object WinSnap+RECT
            $pt = New-Object WinSnap+POINT
            [WinSnap]::GetClientRect($hwnd, [ref]$rect) | Out-Null
            [WinSnap]::ClientToScreen($hwnd, [ref]$pt) | Out-Null
            $w = $rect.Right - $rect.Left
            $rawH = $rect.Bottom - $rect.Top
            if ($w -ge 200 -and $rawH -ge 200) {
                $topTrim = if ($rawH -gt 520) { 30 } else { 0 }
                $botTrim = if ($rawH -gt 520) { 28 } else { 0 }
                $h = [Math]::Max(100, $rawH - $topTrim - $botTrim)
                $bmp = New-Object System.Drawing.Bitmap($w, $h)
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                $g.CopyFromScreen($pt.X, $pt.Y + $topTrim, 0, 0, (New-Object System.Drawing.Size($w, $h)))
                $g.Dispose()
                $bmp.Save($outputPath, [System.Drawing.Imaging.ImageFormat]::Png)
                $bmp.Dispose()
            }
        }
        POWERSHELL

          Process.run("powershell", ["-NoProfile", "-Command", "$outputPath = '#{abs_output.gsub('\'', "''")}'; " + script], env: {"LIB" => ""}) rescue nil

          # If F8 produced a native GS framebuffer snapshot in snaps/, prefer that file!
          2.times do
            current_snaps = snap_dirs.flat_map { |d| Dir.glob(File.join(d, "*.png").gsub('\\', '/')) rescue [] of String }
            after_snaps = current_snaps - before_snaps
            if newest = after_snaps.last?
              FileUtils.cp(newest, abs_output) rescue nil
              break
            end
            sleep 0.10.seconds
          end
        {% end %}

        File.exists?(abs_output) && File.size(abs_output) > 0
      end

      # Copies a captured screenshot to the Antigravity conversation artifact directory for inline viewing.
      def copy_to_artifacts(src_png : String, artifact_name : String = "screen.png") : String?
        artifact_dir = ENV["ANTIGRAVITY_ARTIFACT_DIR"]?
        if artifact_dir && Dir.exists?(artifact_dir) && File.exists?(src_png)
          dest = File.join(artifact_dir, artifact_name)
          FileUtils.cp(src_png, dest) rescue nil
          return dest
        end
        nil
      end

      # Computes 2-digit hex checksum for GDB RSP packet data
      def self.gdb_checksum(cmd : String) : String
        sum = cmd.bytes.reduce(0_u8) { |acc, b| acc &+ b }
        sum.to_s(16).rjust(2, '0').downcase
      end

      # Sends a GDB RSP command packet and reads the response payload
      def self.send_gdb_packet(socket : IO, cmd : String) : String?
        chk = gdb_checksum(cmd)
        socket.print("$#{cmd}##{chk}")
        socket.flush

        # Expect ACK '+'
        ack = socket.read_char
        return nil unless ack == '+'

        # Wait for '$' response start
        char = socket.read_char
        while char && char != '$'
          char = socket.read_char
        end
        return nil unless char == '$'

        resp = IO::Memory.new
        while (c = socket.read_char) && c != '#'
          resp << c
        end
        # Read 2 checksum characters
        socket.read_char
        socket.read_char

        resp.to_s
      end

      # Reads a block of live EE/SPRAM memory via PCSX2 PINE IPC (port 28011 by default),
      # falling back to GDB RSP for external non-PINE GDB targets.
      def read_memory_gdb(address : UInt64, length : Int32, port : Int32 = 28011, retries : Int32 = 10) : Bytes?
        pine = PineClient.new(slot: port)
        addr32 = (address & 0xFFFF_FFFF_u64).to_u32

        retries.times do
          if bytes = pine.read_bytes(addr32, length)
            return bytes
          end

          begin
            socket = TCPSocket.new("127.0.0.1", port, connect_timeout: 0.4.seconds)
            socket.read_timeout = 1.0.seconds

            socket.write_byte(0x03_u8)
            socket.flush
            sleep 0.05.seconds

            socket.read_timeout = 0.15.seconds
            begin
              buf = Bytes.new(128)
              socket.read(buf)
            rescue
            end
            socket.read_timeout = 1.0.seconds

            cmd = "m#{address.to_s(16)},#{length.to_s(16)}"
            resp = Pcsx2Bridge.send_gdb_packet(socket, cmd)

            Pcsx2Bridge.send_gdb_packet(socket, "c") rescue nil
            socket.close rescue nil

            if resp && !resp.starts_with?("E")
              bytes = Bytes.new(resp.size // 2)
              (0...bytes.size).each do |i|
                bytes[i] = resp[i * 2, 2].to_u8(16)
              end
              return bytes
            end
          rescue
          end
          sleep 0.25.seconds
        end
        nil
      end

      # Reads full Citrine VM, GC, SPRAM & Stack Canary telemetry via PINE IPC.
      def read_telemetry_pine(port : Int32 = 28011, retries : Int32 = 8) : PineClient::TelemetrySnapshot?
        pine = PineClient.new(slot: port)
        retries.times do
          if snap = pine.read_telemetry
            return snap if snap.primary_canary != 0_u32 || snap.heap_top != 0_u32
          end
          sleep 0.25.seconds
        end
        pine.read_telemetry
      end

      # Reads the 32-bit SPRAM canary at 0x70000000 via GDB
      def inspect_spram_canary_gdb(port : Int32 = 28011) : UInt32?
        if bytes = read_memory_gdb(0x70000000_u64, 4, port)
          return nil unless bytes.size == 4
          # Little-endian 32-bit word
          bytes[0].to_u32 | (bytes[1].to_u32 << 8) | (bytes[2].to_u32 << 16) | (bytes[3].to_u32 << 24)
        else
          nil
        end
      end
    end
  end
end
