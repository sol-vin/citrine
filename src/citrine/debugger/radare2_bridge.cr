require "json"
require "../runtime/memory_map"

module Citrine
  module Debugger
    class Radare2Bridge
      alias MM = Citrine::Runtime::MemoryMap

      record ElfSegmentInfo,
        name : String,
        vaddr : UInt32,
        vsize : UInt32,
        paddr : UInt32,
        filesz : UInt32,
        perm : String

      record ElfSectionInfo,
        name : String,
        vaddr : UInt32,
        vsize : UInt32,
        filesz : UInt32,
        perm : String,
        kind : String

      record MemoryMapAudit,
        valid : Bool,
        errors : Array(String),
        segments : Array(ElfSegmentInfo),
        sections : Array(ElfSectionInfo),
        unbound_symbols : Array(String)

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

      # Audits a PS2 ELF binary via radare2 (`iSS; iS; is`) against Citrine::Runtime::MemoryMap:
      # 1. All PT_LOAD segments strictly ascending by vaddr and pairwise non-overlapping
      # 2. .text segment is -r-x within [0x00100000, 0x00280000) (never writable)
      # 3. .rodata segment is -r-- (never writable), and .rodata + .data stay < 0x00800000
      # 4. .pad covers 0x00480000..0x00486000 disjoint from .scratch (0x00400000..0x00480000)
      # 5. All runtime SHT_NOBITS regions (.bss, .mark_stack, .scratch, .gif_dma, .heap,
      #    .vreg_overflow, .fibers, .stack, .spram) exist at exact MemoryMap coordinates
      # 6. Zero symbols in `.symtab` (`is`) have unbound (`----------`) section mappings
      def self.verify_elf_memory_map(elf_path : String) : MemoryMapAudit
        raw = run_command(
          elf_path,
          "e scr.color = 0; iSSj; ?e ===CITRINE_SECTIONS===; iSj; ?e ===CITRINE_SYMBOLS===; isj"
        )

        parts_a = raw.split("===CITRINE_SECTIONS===", 2)
        seg_json_str = extract_json_array(parts_a[0]? || "[]")
        rest = parts_a[1]? || ""
        parts_b = rest.split("===CITRINE_SYMBOLS===", 2)
        sec_json_str = extract_json_array(parts_b[0]? || "[]")
        sym_json_str = extract_json_array(parts_b[1]? || "[]")

        segments = [] of ElfSegmentInfo
        JSON.parse(seg_json_str).as_a.each do |item|
          name = item["name"]?.try(&.as_s?) || ""
          vaddr = (item["vaddr"]?.try(&.as_i64?) || 0_i64).to_u32!
          vsize = (item["vsize"]?.try(&.as_i64?) || 0_i64).to_u32!
          paddr = (item["paddr"]?.try(&.as_i64?) || 0_i64).to_u32!
          filesz = (item["size"]?.try(&.as_i64?) || 0_i64).to_u32!
          perm = item["perm"]?.try(&.as_s?) || ""
          segments << ElfSegmentInfo.new(name, vaddr, vsize, paddr, filesz, perm)
        end

        sections = [] of ElfSectionInfo
        JSON.parse(sec_json_str).as_a.each do |item|
          name = item["name"]?.try(&.as_s?) || ""
          next if name.empty?
          vaddr = (item["vaddr"]?.try(&.as_i64?) || 0_i64).to_u32!
          vsize = (item["vsize"]?.try(&.as_i64?) || 0_i64).to_u32!
          filesz = (item["size"]?.try(&.as_i64?) || 0_i64).to_u32!
          perm = item["perm"]?.try(&.as_s?) || ""
          kind = item["type"]?.try(&.as_s?) || ""
          sections << ElfSectionInfo.new(name, vaddr, vsize, filesz, perm, kind)
        end

        alloc_sections = sections.select { |sc| sc.vaddr > 0_u32 }
        unbound_symbols = [] of String
        JSON.parse(sym_json_str).as_a.each do |sym|
          sname = sym["name"]?.try(&.as_s?) || ""
          next if sname.empty?
          svaddr = (sym["vaddr"]?.try(&.as_i64?) || 0_i64).to_u32!
          spaddr_raw = sym["paddr"]?.try { |v| v.as_i64? || (v.raw.is_a?(UInt64) ? v.raw.as(UInt64).to_i64! : nil) } || 0_i64
          owner = alloc_sections.find do |sc|
            eff_sz = sc.vsize > 0_u32 ? sc.vsize : 1_u32
            svaddr >= sc.vaddr && svaddr < (sc.vaddr &+ eff_sz)
          end
          if owner.nil?
            unbound_symbols << "#{sname}@0x#{svaddr.to_s(16)}"
          elsif owner.kind == "PROGBITS" && (spaddr_raw <= 0_i64 || spaddr_raw == -1_i64)
            unbound_symbols << "#{sname}(unmapped-paddr)"
          end
        end

        errors = [] of String

        load_segs = segments.select { |sg| sg.name.starts_with?("LOAD") }
        if load_segs.size < 3
          errors << "Expected >= 3 PT_LOAD segments in radare2 iSSj output, found #{load_segs.size}"
        end

        (0...load_segs.size).each do |i|
          cur = load_segs[i]
          if i > 0
            prev = load_segs[i - 1]
            if cur.vaddr <= prev.vaddr
              errors << "PT_LOAD #{cur.name} (0x#{cur.vaddr.to_s(16)}) is not sorted strictly after #{prev.name} (0x#{prev.vaddr.to_s(16)})"
            end
            prev_end = prev.vaddr &+ prev.vsize
            if prev_end > cur.vaddr
              errors << "PT_LOAD #{prev.name} [0x#{prev.vaddr.to_s(16)}..0x#{prev_end.to_s(16)}) overlaps #{cur.name} @ 0x#{cur.vaddr.to_s(16)}"
            end
          end

          if cur.vaddr == MM::TEXT_BASE
            if cur.perm.includes?("w") || !cur.perm.includes?("x") || !cur.perm.includes?("r")
              errors << ".text PT_LOAD @ 0x00100000 must be -r-x, got '#{cur.perm}'"
            end
            if cur.vaddr &+ cur.vsize > MM::TEXT_BASE &+ MM::TEXT_MAX_BYTES
              errors << ".text PT_LOAD exceeds 1.5 MB ceiling (end=0x#{(cur.vaddr &+ cur.vsize).to_s(16)})"
            end
          elsif cur.vaddr == MM::PAD_RUNTIME_VADDR
            if cur.vaddr &+ cur.vsize != MM::PAD_RUNTIME_LIMIT
              errors << ".pad PT_LOAD memsz must span 0x00480000..0x00486000, got vsize=0x#{cur.vsize.to_s(16)}"
            end
          elsif cur.vaddr == MM::RODATA_BASE
            if cur.perm.includes?("w") || cur.perm.includes?("x") || !cur.perm.includes?("r")
              errors << ".rodata PT_LOAD @ 0x00500000 must be read-only (-r--), got '#{cur.perm}'"
            end
          end

          if cur.vaddr >= MM::RODATA_BASE && cur.vaddr < MM::RODATA_LIMIT
            if cur.vaddr &+ cur.vsize > MM::RODATA_LIMIT
              errors << "RODATA/DATA PT_LOAD #{cur.name} overflows 0x00800000 GIF DMA boundary"
            end
          end
        end

        sec_by_name = Hash(String, ElfSectionInfo).new
        sections.each { |sc| sec_by_name[sc.name] = sc }

        expected_sections = {
          ".text"          => {MM::TEXT_BASE, 0_u32},
          ".bss"           => {MM::CLASS_PROP_BASE, MM::BSS_CLEAR_BYTES},
          ".mark_stack"    => {MM::MARK_STACK_BASE, MM::MARK_STACK_LIMIT - MM::MARK_STACK_BASE},
          ".scratch"       => {MM::SCRATCH_BASE, MM::SCRATCH_LIMIT - MM::SCRATCH_BASE},
          ".pad"           => {MM::PAD_RUNTIME_VADDR, 0_u32},
          ".pad_bss"       => {0x00483970_u32, MM::PAD_RUNTIME_LIMIT - 0x00483970_u32},
          ".rodata"        => {MM::RODATA_BASE, 0_u32},
          ".gif_dma"       => {MM::GIF_DMA_PHYS_BASE, MM::GIF_DMA_PHYS_LIMIT - MM::GIF_DMA_PHYS_BASE},
          ".heap"          => {MM::HEAP_BASE, MM::HEAP_LIMIT - MM::HEAP_BASE},
          ".vreg_overflow" => {MM::REG_OVERFLOW_BASE, MM::REG_OVERFLOW_LIMIT - MM::REG_OVERFLOW_BASE},
          ".fibers"        => {MM::FIBER_SLOTS_BASE, MM::FIBER_SLOTS_LIMIT - MM::FIBER_SLOTS_BASE},
          ".stack"         => {MM::MAIN_STACK_BOTTOM, MM::RDRAM_LIMIT - MM::MAIN_STACK_BOTTOM},
          ".spram"         => {MM::SPRAM_BASE, MM::SPRAM_SIZE},
        }

        expected_sections.each do |sname, (exp_addr, exp_size)|
          if sc = sec_by_name[sname]?
            if sc.vaddr != exp_addr
              errors << "Section #{sname} expected vaddr 0x#{exp_addr.to_s(16)}, got 0x#{sc.vaddr.to_s(16)}"
            end
            if exp_size > 0_u32 && sc.vsize != exp_size
              errors << "Section #{sname} expected vsize 0x#{exp_size.to_s(16)}, got 0x#{sc.vsize.to_s(16)}"
            end
            if sname == ".rodata" && sc.perm.includes?("w")
              errors << "Section .rodata must not be writable, got '#{sc.perm}'"
            end
          else
            errors << "Missing required ELF memory-map section '#{sname}' @ 0x#{exp_addr.to_s(16)}"
          end
        end

        unless unbound_symbols.empty?
          errors << "Found #{unbound_symbols.size} unbound symbol(s) in radare2 `isj`: #{unbound_symbols.first(5).join(", ")}"
        end

        MemoryMapAudit.new(
          valid: errors.empty?,
          errors: errors,
          segments: segments,
          sections: sections,
          unbound_symbols: unbound_symbols
        )
      end

      private def self.extract_json_array(chunk : String) : String
        l = chunk.index('[')
        r = chunk.rindex(']')
        return "[]" unless l && r && r >= l
        chunk[l..r].gsub("18446744073709551615", "-1")
      end
    end
  end
end
