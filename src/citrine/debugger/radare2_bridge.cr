require "json"
require "../runtime/memory_map"
require "../cradare2/r5900_disassembler"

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

      # Optional external radare2 binary locator (only used for interactive GDB attach or raw r2 commands).
      # All disassembly, symbol analysis, delay-slot audits, and ELF memory-map audits run 100% in-process
      # via `Citrine::Cradare2::R5900Disassembler`.
      def self.r2_path : String?
        {% if flag?(:wasm32) %}
          return nil
        {% else %}
          if env_path = ENV["RADARE2_PATH"]?
            return env_path if File.exists?(env_path)
          end

          ["radare2", "r2"].each do |bin_name|
            if found = Process.find_executable(bin_name)
              if found.downcase.ends_with?(".bat")
                sibling_exe = File.join(File.dirname(found), "radare2.exe")
                return sibling_exe if File.exists?(sibling_exe)
              end
              return found if File.exists?(found)
            end
          end

          nil
        {% end %}
      end

      # Embedded R5900 Disassembler & ELF32 Auditor is always available in-process (Desktop & WebAssembly).
      def self.available? : Bool
        true
      end

      def self.external_r2_available? : Bool
        !r2_path.nil?
      end

      # Executes non-interactive radare2 command batch if external r2 is installed; otherwise uses embedded dissector.
      def self.run_command(target_path : String, commands : String, extra_args : Array(String) = [] of String) : String
        {% unless flag?(:wasm32) %}
          if bin = r2_path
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

            return output_io.to_s
          end
        {% end %}

        # Embedded fallback for common r2 inspection commands (`is`, `pd`)
        dis = Cradare2::R5900Disassembler.from_file(target_path)
        if commands.includes?("pd ")
          dis.disassemble_at("main", 25).map(&.formatted).join("\n")
        else
          dis.symbols.map { |s| sprintf("0x%08x %6d %s", s.vaddr, s.size, s.name) }.join("\n")
        end
      end

      # Analyzes symbol table in-process via `Cradare2::R5900Disassembler`
      def self.analyze_symbols(target_path : String) : Array(String)
        dis = Cradare2::R5900Disassembler.from_file(target_path)
        dis.symbols.map { |s| sprintf("0x%08x %6d %s", s.vaddr, s.size, s.name) }
      end

      # Disassembles MIPS R5900 + MMI instructions in-process from an ELF file
      def self.disassemble(target_path : String, symbol_or_addr : String = "main", count : Int32 = 25) : Array(String)
        dis = Cradare2::R5900Disassembler.from_file(target_path)
        dis.disassemble_at(symbol_or_addr, count).map(&.formatted)
      end

      # Disassembles MIPS R5900 + MMI instructions directly from in-memory ELF bytes
      def self.disassemble_bytes(elf_bytes : Bytes, symbol_or_addr : String = "main", count : Int32 = 25) : Array(String)
        dis = Cradare2::R5900Disassembler.new(elf_bytes)
        dis.disassemble_at(symbol_or_addr, count).map(&.formatted)
      end

      # Audits branch delay slot utilization in-process
      def self.audit_delay_slots(target_path : String, symbol_or_addr : String = "main", count : Int32 = 40) : NamedTuple(branches: Int32, delay_slots_filled: Int32, delay_slots_nop: Int32)
        audit_delay_slots_bytes(File.read(target_path).to_slice, symbol_or_addr, count)
      end

      def self.audit_delay_slots_bytes(elf_bytes : Bytes, symbol_or_addr : String = "main", count : Int32 = 40) : NamedTuple(branches: Int32, delay_slots_filled: Int32, delay_slots_nop: Int32)
        dis = Cradare2::R5900Disassembler.new(elf_bytes)
        insns = dis.disassemble_at(symbol_or_addr, count)
        branches = 0
        filled = 0
        nops = 0

        if insns.size >= 2
          (0...insns.size - 1).each do |i|
            if insns[i].is_branch
              branches += 1
              if insns[i + 1].is_nop
                nops += 1
              else
                filled += 1
              end
            end
          end
        end

        {branches: branches, delay_slots_filled: filled, delay_slots_nop: nops}
      end

      # Audits a PS2 ELF binary 100% in-process against `Citrine::Runtime::MemoryMap`
      def self.verify_elf_memory_map(elf_path : String) : MemoryMapAudit
        verify_elf_memory_map_bytes(File.read(elf_path).to_slice)
      end

      def self.verify_elf_memory_map_bytes(elf_bytes : Bytes) : MemoryMapAudit
        dis = Cradare2::R5900Disassembler.new(elf_bytes)

        segments = [] of ElfSegmentInfo
        load_idx = 0
        dis.program_headers.each do |ph|
          if ph.p_type == 1_u32 # PT_LOAD
            segments << ElfSegmentInfo.new(
              name: "LOAD#{load_idx}",
              vaddr: ph.vaddr,
              vsize: ph.memsz,
              paddr: ph.paddr,
              filesz: ph.filesz,
              perm: ph.perm_string
            )
            load_idx += 1
          end
        end

        sections = [] of ElfSectionInfo
        dis.section_headers.each do |sh|
          next if sh.name.empty?
          sections << ElfSectionInfo.new(
            name: sh.name,
            vaddr: sh.vaddr,
            vsize: sh.size,
            filesz: sh.sh_type == 8_u32 ? 0_u32 : sh.size,
            perm: sh.perm_string,
            kind: sh.kind_name
          )
        end

        alloc_sections = sections.select { |sc| sc.vaddr > 0_u32 }
        unbound_symbols = [] of String
        dis.symbols.each do |sym|
          next if sym.name.empty?
          owner = alloc_sections.find do |sc|
            eff_sz = sc.vsize > 0_u32 ? sc.vsize : 1_u32
            sym.vaddr >= sc.vaddr && sym.vaddr < (sc.vaddr &+ eff_sz)
          end
          if owner.nil?
            unbound_symbols << "#{sym.name}@0x#{sym.vaddr.to_s(16)}"
          elsif owner.kind == "PROGBITS" && dis.vaddr_to_file_offset(sym.vaddr).nil?
            unbound_symbols << "#{sym.name}(unmapped-paddr)"
          end
        end

        errors = [] of String
        load_segs = segments.select { |sg| sg.name.starts_with?("LOAD") }
        if load_segs.size < 3
          errors << "Expected >= 3 PT_LOAD segments, found #{load_segs.size}"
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
          errors << "Found #{unbound_symbols.size} unbound symbol(s): #{unbound_symbols.first(5).join(", ")}"
        end

        MemoryMapAudit.new(
          valid: errors.empty?,
          errors: errors,
          segments: segments,
          sections: sections,
          unbound_symbols: unbound_symbols
        )
      end
    end
  end
end
