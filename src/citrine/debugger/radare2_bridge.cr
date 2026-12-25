module Citrine
  module Debugger
    class Radare2Bridge
      # Locates radare2 executable on PATH or known directories, preferring native
      # `radare2.exe` / `radare2` binaries over `.bat` wrapper shims on Windows.
      def self.r2_path : String?
        if env_path = ENV["RADARE2_PATH"]?
          return env_path if File.exists?(env_path)
        end

        explicit_candidates = [
          "C:\\SolVinCache\\tools\\radare2\\radare2-6.2.6-w64\\bin\\radare2.exe",
          "C:\\Program Files\\radare2\\bin\\radare2.exe",
          File.expand_path("~/scoop/apps/radare2/current/bin/radare2.exe"),
          "C:\\SolVinCache\\tools\\radare2\\radare2-6.2.6-w64\\bin\\r2.exe",
          "C:\\Program Files\\radare2\\bin\\r2.exe",
          File.expand_path("~/scoop/shims/radare2.exe"),
          File.expand_path("~/scoop/shims/r2.exe"),
          "/usr/bin/radare2",
          "/usr/local/bin/radare2",
          "/usr/bin/r2",
          "/usr/local/bin/r2",
        ]

        explicit_candidates.each do |cand|
          return cand if File.exists?(cand)
        end

        {% if flag?(:windows) %}
          if Dir.exists?("C:\\SolVinCache\\tools\\radare2")
            globbed = Dir.glob("C:/SolVinCache/tools/radare2/*/bin/radare2.exe")
            return globbed.first.gsub('/', '\\') unless globbed.empty?
          end
        {% end %}

        ["radare2", "r2"].each do |bin_name|
          if found = Process.find_executable(bin_name)
            # Avoid .bat shims if radare2.exe exists right next to it
            if found.downcase.ends_with?(".bat")
              sibling_exe = File.join(File.dirname(found), "radare2.exe")
              return sibling_exe if File.exists?(sibling_exe)
            end
            return found if File.exists?(found)
          end
        end

        nil
      end

      # Returns true if radare2 is installed and reachable
      def self.available? : Bool
        !r2_path.nil?
      end

      # Executes non-interactive radare2 command batch against an ELF or ISO
      def self.run_command(target_path : String, commands : String, extra_args : Array(String) = [] of String) : String
        bin = r2_path || raise "radare2 executable not found on system PATH (run 'pwsh scripts/setup-dev.ps1')"
        args = ["-q", "-c", commands]
        args.concat(extra_args)
        args << File.expand_path(target_path)

        output_io = IO::Memory.new
        error_io = IO::Memory.new

        Process.run(
          bin,
          args,
          input: Process::Redirect::Close,
          output: output_io,
          error: error_io
        )

        output_io.to_s
      end

      # Analyzes symbol table and returns symbol names
      def self.analyze_symbols(target_path : String) : Array(String)
        output = run_command(target_path, "is")
        lines = [] of String
        output.each_line do |l|
          line = l.strip
          lines << line unless line.empty?
        end
        lines
      end

      # Disassembles MIPS instructions from the given address or function symbol
      def self.disassemble(target_path : String, symbol_or_addr : String = "main", count : Int32 = 25) : Array(String)
        cmd = "e scr.color = 0; e asm.pseudo = 0; e asm.arch = mips; e asm.bits = 32; pd #{count} @ #{symbol_or_addr}"
        output = run_command(target_path, cmd)
        lines = [] of String
        output.each_line do |l|
          line = l.strip
          lines << line unless line.empty?
        end
        lines
      end

      # Audits branch delay slot utilization in disassembled code
      def self.audit_delay_slots(target_path : String, symbol_or_addr : String = "main", count : Int32 = 40) : NamedTuple(branches: Int32, delay_slots_filled: Int32, delay_slots_nop: Int32)
        lines = disassemble(target_path, symbol_or_addr, count)
        branches = 0
        filled = 0
        nops = 0

        branch_keywords = ["j ", "jal ", "jalr ", "jr ", "bal ", "beq ", "bne ", "beqz ", "bnez ", "bgez ", "bltz "]

        (0...lines.size - 1).each do |i|
          curr = lines[i].downcase
          is_br = branch_keywords.any? { |kw| curr.includes?(kw) }
          if is_br
            branches += 1
            delay_slot = lines[i + 1].downcase
            if delay_slot.includes?("nop")
              nops += 1
            else
              filled += 1
            end
          end
        end

        {branches: branches, delay_slots_filled: filled, delay_slots_nop: nops}
      end
    end
  end
end
