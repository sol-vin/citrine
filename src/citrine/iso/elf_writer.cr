require "io/memory"
require "../runtime/memory_map"
require "./pad_runtime_payload"

module Citrine
  module ISO
    # Low-level 32-bit Little-Endian MIPS R5900 ELF Executable Writer
    class ElfWriter
      alias MM = Citrine::Runtime::MemoryMap

      # ELF Magic & Identity Constants
      ELFMAG        = Bytes[0x7F, 0x45, 0x4C, 0x46] # \x7FELF
      ELFCLASS32    =  1_u8
      ELFDATA2LSB   =  1_u8
      EV_CURRENT    =  1_u8
      ELFOSABI_SYSV =  0_u8
      ET_EXEC       = 2_u16
      EM_MIPS       = 8_u16

      # MIPS R5900 Flags: EF_MIPS_NOREORDER (1) | EF_MIPS_ARCH_R5900 (0x20924000)
      EF_MIPS_R5900 = 0x20924001_u32

      # Section Types
      SHT_NULL     = 0_u32
      SHT_PROGBITS = 1_u32
      SHT_SYMTAB   = 2_u32
      SHT_STRTAB   = 3_u32
      SHT_NOBITS   = 8_u32

      # Section Flags
      SHF_WRITE     = 0x1_u32
      SHF_ALLOC     = 0x2_u32
      SHF_EXECINSTR = 0x4_u32

      # Program Header Types
      PT_LOAD = 1_u32
      PF_R    = 4_u32
      PF_W    = 2_u32
      PF_X    = 1_u32

      # Symbol Bind & Types
      STB_GLOBAL = 1_u8
      STT_FUNC   = 2_u8
      STT_OBJECT = 1_u8

      record SymbolDef, name : String, address : UInt32, size : UInt32, type : UInt8, binding : UInt8, section_idx : UInt16
      private record LoadSeg, offset : UInt32, vaddr : UInt32, filesz : UInt32, memsz : UInt32, flags : UInt32, data : Bytes
      private record SecHdr, name : String, sh_type : UInt32, sh_flags : UInt32, vaddr : UInt32, offset : UInt32, size : UInt32, link : UInt32, info : UInt32, align : UInt32, entsize : UInt32

      def self.write(
        text_data : Bytes,
        rodata_data : Bytes,
        data_data : Bytes,
        symbols : Array(SymbolDef),
        entry_point : UInt32 = MM::TEXT_BASE,
        pad_payload : Bytes? = PadRuntimePayload.bytes,
        rodata_vaddr : UInt32 = MM::RODATA_BASE,
        splash_payload : Bytes? = nil,
        splash_vaddr : UInt32 = MM::SPLASH_VADDR,
        c_bss_size : UInt32 = 0_u32,
      ) : Bytes
        if text_data.size.to_u32 > MM::TEXT_MAX_BYTES
          raise "ELF .text segment (#{text_data.size} bytes) exceeds 1.5 MB limit"
        end
        if rodata_data.size.to_u32 > MM::RODATA_MAX_BYTES
          raise "ELF .rodata segment (#{rodata_data.size} bytes) exceeds 3.0 MB limit"
        end

        data_vaddr = ((rodata_vaddr + rodata_data.size.to_u32 + 0xFFF_u32) & ~0xFFF_u32)
        c_bss_vaddr = ((data_vaddr + data_data.size.to_u32 + 15_u32) & ~15_u32)
        data_seg_end = c_bss_size > 0_u32 ? (c_bss_vaddr + c_bss_size) : (data_vaddr + data_data.size.to_u32)
        if data_seg_end > MM::RODATA_LIMIT
          raise "ELF .rodata + .data + .c_bss segments (ending at 0x#{data_seg_end.to_s(16)}) exceed 0x00800000 GIF DMA boundary"
        end
        data_memsz = data_seg_end - data_vaddr

        # 4096-byte (2 CD-ROM sector) segment file alignment in strictly ascending virtual address order:
        #   0x00100000 (.text) -> 0x002C0000 (.splash) -> 0x00480000 (.pad) -> 0x00500000 (.rodata) -> data_vaddr (.data)
        seg_align = 0x1000_u32
        cur_file_off = 0x1000_u32

        offset_text = cur_file_off
        cur_file_off = (offset_text + text_data.size.to_u32 + seg_align - 1) & ~(seg_align - 1)

        offset_splash = 0_u32
        if sp = splash_payload
          offset_splash = cur_file_off
          cur_file_off = (offset_splash + sp.size.to_u32 + seg_align - 1) & ~(seg_align - 1)
        end

        offset_pad = 0_u32
        if pp = pad_payload
          offset_pad = cur_file_off
          cur_file_off = (offset_pad + pp.size.to_u32 + seg_align - 1) & ~(seg_align - 1)
        end

        offset_rodata = cur_file_off
        cur_file_off = (offset_rodata + rodata_data.size.to_u32 + seg_align - 1) & ~(seg_align - 1)

        offset_data = cur_file_off
        after_progbits_off = offset_data + data_data.size.to_u32

        load_segs = [] of LoadSeg
        load_segs << LoadSeg.new(offset_text, entry_point, text_data.size.to_u32, text_data.size.to_u32, PF_R | PF_X, text_data)
        if sp = splash_payload
          load_segs << LoadSeg.new(offset_splash, splash_vaddr, sp.size.to_u32, sp.size.to_u32, PF_R, sp)
        end
        if pp = pad_payload
          load_segs << LoadSeg.new(offset_pad, PadRuntimePayload::VADDR, pp.size.to_u32, PadRuntimePayload::MEM_SIZE, PF_R | PF_W | PF_X, pp)
        end
        load_segs << LoadSeg.new(offset_rodata, rodata_vaddr, rodata_data.size.to_u32, rodata_data.size.to_u32, PF_R, rodata_data)
        load_segs << LoadSeg.new(offset_data, data_vaddr, data_data.size.to_u32, data_memsz, PF_R | PF_W, data_data)
        load_segs.sort_by!(&.vaddr)

        # Build complete allocated section table in ascending virtual address order across 32 MB RDRAM + 16 KB SPRAM
        alloc_secs = [] of SecHdr
        alloc_secs << SecHdr.new(".text", SHT_PROGBITS, SHF_ALLOC | SHF_EXECINSTR, entry_point, offset_text, text_data.size.to_u32, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".bss", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::CLASS_PROP_BASE, 0_u32, MM::BSS_CLEAR_BYTES, 0_u32, 0_u32, 16_u32, 0_u32)
        if sp = splash_payload
          alloc_secs << SecHdr.new(".splash", SHT_PROGBITS, SHF_ALLOC, splash_vaddr, offset_splash, sp.size.to_u32, 0_u32, 0_u32, 16_u32, 0_u32)
        end
        alloc_secs << SecHdr.new(".mark_stack", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::MARK_STACK_BASE, 0_u32, MM::MARK_STACK_LIMIT - MM::MARK_STACK_BASE, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".scratch", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::SCRATCH_BASE, 0_u32, MM::SCRATCH_LIMIT - MM::SCRATCH_BASE, 0_u32, 0_u32, 16_u32, 0_u32)
        if pp = pad_payload
          alloc_secs << SecHdr.new(".pad", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE | SHF_EXECINSTR, PadRuntimePayload::VADDR, offset_pad, pp.size.to_u32, 0_u32, 0_u32, 16_u32, 0_u32)
          pad_bss_off = (pp.size.to_u32 + 15_u32) & ~15_u32
          if pad_bss_off < PadRuntimePayload::MEM_SIZE
            alloc_secs << SecHdr.new(".pad_bss", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, PadRuntimePayload::VADDR + pad_bss_off, 0_u32, PadRuntimePayload::MEM_SIZE - pad_bss_off, 0_u32, 0_u32, 16_u32, 0_u32)
          end
        end
        alloc_secs << SecHdr.new(".rodata", SHT_PROGBITS, SHF_ALLOC, rodata_vaddr, offset_rodata, rodata_data.size.to_u32, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".data", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE, data_vaddr, offset_data, data_data.size.to_u32, 0_u32, 0_u32, 16_u32, 0_u32)
        if c_bss_size > 0_u32
          alloc_secs << SecHdr.new(".c_bss", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, c_bss_vaddr, 0_u32, c_bss_size, 0_u32, 0_u32, 16_u32, 0_u32)
        end
        alloc_secs << SecHdr.new(".gif_dma", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::GIF_DMA_PHYS_BASE, 0_u32, MM::GIF_DMA_PHYS_LIMIT - MM::GIF_DMA_PHYS_BASE, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".heap", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::HEAP_BASE, 0_u32, MM::HEAP_LIMIT - MM::HEAP_BASE, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".vreg_overflow", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::REG_OVERFLOW_BASE, 0_u32, MM::REG_OVERFLOW_LIMIT - MM::REG_OVERFLOW_BASE, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".fibers", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::FIBER_SLOTS_BASE, 0_u32, MM::FIBER_SLOTS_LIMIT - MM::FIBER_SLOTS_BASE, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".stack", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::MAIN_STACK_BOTTOM, 0_u32, MM::RDRAM_LIMIT - MM::MAIN_STACK_BOTTOM, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs << SecHdr.new(".spram", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, MM::SPRAM_BASE, 0_u32, MM::SPRAM_SIZE, 0_u32, 0_u32, 16_u32, 0_u32)
        alloc_secs.sort_by!(&.vaddr)

        # Resolve every symbol's exact ELF section index from its virtual address
        resolve_sec_idx = ->(addr : UInt32, fallback : UInt16) : UInt16 {
          found : UInt16? = nil
          alloc_secs.each_with_index do |sec, idx|
            eff_sz = sec.size > 0_u32 ? sec.size : 1_u32
            if addr >= sec.vaddr && addr < (sec.vaddr + eff_sz)
              found = (idx + 1).to_u16 # +1 for [0] SHT_NULL
              break
            end
          end
          found || fallback
        }

        # .strtab & .symtab
        strtab = IO::Memory.new
        strtab.write_byte(0_u8)
        add_str = ->(s : String) : UInt32 {
          off = strtab.pos.to_u32
          strtab.write(s.to_slice)
          strtab.write_byte(0_u8)
          off
        }

        symtab = IO::Memory.new
        16.times { symtab.write_byte(0_u8) } # STN_UNDEF

        symbols.each do |sym|
          name_offset = add_str.call(sym.name)
          info = (sym.binding << 4) | (sym.type & 0xF)
          eff_sec_idx = resolve_sec_idx.call(sym.address, sym.section_idx)
          symtab.write_bytes(name_offset, IO::ByteFormat::LittleEndian)
          symtab.write_bytes(sym.address, IO::ByteFormat::LittleEndian)
          symtab.write_bytes(sym.size, IO::ByteFormat::LittleEndian)
          symtab.write_byte(info)
          symtab.write_byte(0_u8)
          symtab.write_bytes(eff_sec_idx, IO::ByteFormat::LittleEndian)
        end

        symtab_data = symtab.to_slice
        strtab_data = strtab.to_slice

        offset_symtab = after_progbits_off
        offset_strtab = offset_symtab + symtab_data.size.to_u32
        offset_shstrtab = offset_strtab + strtab_data.size.to_u32

        # Assemble final section headers list: [0] NULL + alloc_secs + .symtab + .strtab + .shstrtab
        shstrtab = IO::Memory.new
        shstrtab.write_byte(0_u8)
        add_shstr = ->(s : String) : UInt32 {
          off = shstrtab.pos.to_u32
          shstrtab.write(s.to_slice)
          shstrtab.write_byte(0_u8)
          off
        }

        all_secs = [] of Tuple(UInt32, SecHdr)
        all_secs << {0_u32, SecHdr.new("", SHT_NULL, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32)}
        alloc_secs.each do |sec|
          all_secs << {add_shstr.call(sec.name), sec}
        end

        strtab_sec_idx = (all_secs.size + 1).to_u32 # index of .strtab right after .symtab
        symtab_name_off = add_shstr.call(".symtab")
        strtab_name_off = add_shstr.call(".strtab")
        shstrtab_name_off = add_shstr.call(".shstrtab")
        shstrtab_data = shstrtab.to_slice

        all_secs << {symtab_name_off, SecHdr.new(".symtab", SHT_SYMTAB, 0_u32, 0_u32, offset_symtab, symtab_data.size.to_u32, strtab_sec_idx, 1_u32, 4_u32, 16_u32)}
        all_secs << {strtab_name_off, SecHdr.new(".strtab", SHT_STRTAB, 0_u32, 0_u32, offset_strtab, strtab_data.size.to_u32, 0_u32, 0_u32, 1_u32, 0_u32)}
        all_secs << {shstrtab_name_off, SecHdr.new(".shstrtab", SHT_STRTAB, 0_u32, 0_u32, offset_shstrtab, shstrtab_data.size.to_u32, 0_u32, 0_u32, 1_u32, 0_u32)}

        num_ph = load_segs.size.to_u16
        shnum = all_secs.size.to_u16
        shstrndx = (shnum - 1_u16).to_u16
        shoff = (offset_shstrtab + shstrtab_data.size.to_u32 + 3_u32) & ~3_u32

        io = IO::Memory.new

        # ELF Header (52 bytes)
        io.write(ELFMAG)
        io.write_byte(ELFCLASS32)
        io.write_byte(ELFDATA2LSB)
        io.write_byte(EV_CURRENT)
        io.write_byte(ELFOSABI_SYSV)
        8.times { io.write_byte(0_u8) }

        io.write_bytes(ET_EXEC, IO::ByteFormat::LittleEndian)
        io.write_bytes(EM_MIPS, IO::ByteFormat::LittleEndian)
        io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(entry_point, IO::ByteFormat::LittleEndian)
        io.write_bytes(52_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(shoff, IO::ByteFormat::LittleEndian)
        io.write_bytes(EF_MIPS_R5900, IO::ByteFormat::LittleEndian)
        io.write_bytes(52_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(32_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(num_ph, IO::ByteFormat::LittleEndian)
        io.write_bytes(40_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(shnum, IO::ByteFormat::LittleEndian)
        io.write_bytes(shstrndx, IO::ByteFormat::LittleEndian)

        # Program Headers (strictly sorted by ascending p_vaddr & file offset)
        load_segs.each do |seg|
          io.write_bytes(PT_LOAD, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg.offset, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg.vaddr, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg.vaddr, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg.filesz, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg.memsz, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg.flags, IO::ByteFormat::LittleEndian)
          io.write_bytes(seg_align, IO::ByteFormat::LittleEndian)
        end

        # Segment Payloads
        load_segs.each do |seg|
          while io.pos < seg.offset
            io.write_byte(0_u8)
          end
          io.write(seg.data)
        end

        io.write(symtab_data)
        io.write(strtab_data)
        io.write(shstrtab_data)

        while io.pos < shoff
          io.write_byte(0_u8)
        end

        # Section Headers
        all_secs.each do |(name_off, sec)|
          io.write_bytes(name_off, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.sh_type, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.sh_flags, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.vaddr, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.offset, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.size, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.link, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.info, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.align, IO::ByteFormat::LittleEndian)
          io.write_bytes(sec.entsize, IO::ByteFormat::LittleEndian)
        end

        io.to_slice
      end
    end
  end
end
