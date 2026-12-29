module Citrine
  module Cradare2
    # Self-contained pure-Crystal PlayStation 2 Emotion Engine (MIPS-III + Toshiba R5900
    # 128-bit MMI, LQ/SQ, COP0, COP1 single-precision FPU, and COP2 VU0 Macro) Disassembler
    # and ELF32 Segment / Section / Symbol Table Auditor.
    # Runs identically on Windows, Linux, macOS, and WebAssembly with zero external binaries.
    class R5900Disassembler
      GPR_NAMES = StaticArray[
        "zero", "at", "v0", "v1", "a0", "a1", "a2", "a3",
        "t0", "t1", "t2", "t3", "t4", "t5", "t6", "t7",
        "s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7",
        "t8", "t9", "k0", "k1", "gp", "sp", "fp", "ra",
      ]

      COP0_NAMES = {
         0 => "Index",
         1 => "Random",
         2 => "EntryLo0",
         3 => "EntryLo1",
         4 => "Context",
         5 => "PageMask",
         6 => "Wired",
         8 => "BadVAddr",
         9 => "Count",
        10 => "EntryHi",
        11 => "Compare",
        12 => "Status",
        13 => "Cause",
        14 => "EPC",
        15 => "PRId",
        16 => "Config",
        23 => "BadPAddr",
        24 => "Debug",
        25 => "Perf",
        28 => "TagLo",
        29 => "TagHi",
        30 => "ErrorEPC",
      }

      record DisasmLine,
        vaddr : UInt32,
        word : UInt32,
        mnemonic : String,
        operands : String,
        is_branch : Bool,
        is_nop : Bool,
        symbol : String? = nil do
        def formatted : String
          op_part = operands.empty? ? mnemonic : "#{mnemonic} #{operands}"
          sym_part = symbol ? " ; <#{symbol}>" : ""
          sprintf("0x%08x  %08x  %s%s", vaddr, word, op_part, sym_part)
        end
      end

      record ElfProgramHeader,
        index : Int32,
        p_type : UInt32,
        offset : UInt32,
        vaddr : UInt32,
        paddr : UInt32,
        filesz : UInt32,
        memsz : UInt32,
        flags : UInt32,
        align : UInt32 do
        def perm_string : String
          r = (flags & 4_u32) != 0 ? 'r' : '-'
          w = (flags & 2_u32) != 0 ? 'w' : '-'
          x = (flags & 1_u32) != 0 ? 'x' : '-'
          "-#{r}#{w}#{x}"
        end
      end

      record ElfSectionHeader,
        index : Int32,
        name : String,
        sh_type : UInt32,
        flags : UInt32,
        vaddr : UInt32,
        offset : UInt32,
        size : UInt32,
        link : UInt32,
        entsize : UInt32 do
        def kind_name : String
          case sh_type
          when 0_u32 then "NULL"
          when 1_u32 then "PROGBITS"
          when 2_u32 then "SYMTAB"
          when 3_u32 then "STRTAB"
          when 4_u32 then "RELA"
          when 8_u32 then "NOBITS"
          when 9_u32 then "REL"
          else            "TYPE_#{sh_type}"
          end
        end

        def perm_string : String
          r = (flags & 2_u32) != 0 ? 'r' : '-'
          w = (flags & 1_u32) != 0 ? 'w' : '-'
          x = (flags & 4_u32) != 0 ? 'x' : '-'
          "-#{r}#{w}#{x}"
        end
      end

      record ElfSymbol,
        name : String,
        vaddr : UInt32,
        size : UInt32,
        info : UInt8,
        shndx : UInt16

      getter bytes : Bytes
      getter entry_point : UInt32 = 0_u32
      getter program_headers : Array(ElfProgramHeader) = [] of ElfProgramHeader
      getter section_headers : Array(ElfSectionHeader) = [] of ElfSectionHeader
      getter symbols : Array(ElfSymbol) = [] of ElfSymbol
      getter addr_to_symbol : Hash(UInt32, String) = {} of UInt32 => String
      getter symbol_to_addr : Hash(String, UInt32) = {} of String => UInt32

      def initialize(@bytes : Bytes)
        parse_elf32
      end

      def self.from_file(path : String) : R5900Disassembler
        new(File.read(path).to_slice)
      end

      def valid_elf? : Bool
        @bytes.size >= 52 && @bytes[0, 4] == Bytes[0x7F, 0x45, 0x4C, 0x46] && @bytes[4] == 1_u8
      end

      private def u16(off : Int) : UInt16
        IO::ByteFormat::LittleEndian.decode(UInt16, @bytes[off, 2])
      end

      private def u32(off : Int) : UInt32
        IO::ByteFormat::LittleEndian.decode(UInt32, @bytes[off, 4])
      end

      private def read_cstring(table : Bytes, str_off : UInt32) : String
        return "" if str_off >= table.size
        sub = table[str_off.to_i..]
        nul = sub.index(0_u8) || sub.size
        nul > 0 ? String.new(sub[0, nul]) : ""
      end

      private def parse_elf32 : Nil
        return unless valid_elf?
        @entry_point = u32(24)
        e_phoff = u32(28).to_i
        e_shoff = u32(32).to_i
        e_phentsize = u16(42).to_i
        e_phnum = u16(44).to_i
        e_shentsize = u16(46).to_i
        e_shnum = u16(48).to_i
        e_shstrndx = u16(50).to_i

        if e_phoff > 0 && e_phentsize >= 32 && e_phnum > 0
          e_phnum.times do |i|
            off = e_phoff + i * e_phentsize
            break if off + 32 > @bytes.size
            @program_headers << ElfProgramHeader.new(
              index: i,
              p_type: u32(off),
              offset: u32(off + 4),
              vaddr: u32(off + 8),
              paddr: u32(off + 12),
              filesz: u32(off + 16),
              memsz: u32(off + 20),
              flags: u32(off + 24),
              align: u32(off + 28)
            )
          end
        end

        return unless e_shoff > 0 && e_shentsize >= 40 && e_shnum > 0

        shstrtab = Bytes.empty
        if e_shstrndx < e_shnum
          soff = e_shoff + e_shstrndx * e_shentsize
          if soff + 40 <= @bytes.size
            st_off = u32(soff + 16).to_i
            st_sz = u32(soff + 20).to_i
            if st_off >= 0 && st_sz > 0 && st_off + st_sz <= @bytes.size
              shstrtab = @bytes[st_off, st_sz]
            end
          end
        end

        e_shnum.times do |i|
          off = e_shoff + i * e_shentsize
          break if off + 40 > @bytes.size
          sh_name_off = u32(off)
          sname = shstrtab.empty? ? "" : read_cstring(shstrtab, sh_name_off)
          @section_headers << ElfSectionHeader.new(
            index: i,
            name: sname,
            sh_type: u32(off + 4),
            flags: u32(off + 8),
            vaddr: u32(off + 12),
            offset: u32(off + 16),
            size: u32(off + 20),
            link: u32(off + 24),
            entsize: u32(off + 36)
          )
        end

        @section_headers.each do |sec|
          next unless sec.sh_type == 2_u32 # SHT_SYMTAB
          link_idx = sec.link.to_i
          next unless link_idx >= 0 && link_idx < @section_headers.size
          str_sec = @section_headers[link_idx]
          next unless str_sec.offset.to_i + str_sec.size.to_i <= @bytes.size
          strtab = @bytes[str_sec.offset.to_i, str_sec.size.to_i]

          ent_sz = sec.entsize > 0 ? sec.entsize.to_i : 16
          next if ent_sz < 16 || sec.offset.to_i + sec.size.to_i > @bytes.size
          count = sec.size.to_i // ent_sz
          count.times do |si|
            soff = sec.offset.to_i + si * ent_sz
            st_name = u32(soff)
            st_val = u32(soff + 4)
            st_sz = u32(soff + 8)
            st_info = @bytes[soff + 12]
            st_shndx = u16(soff + 14)
            nm = read_cstring(strtab, st_name)
            next if nm.empty?
            sym = ElfSymbol.new(nm, st_val, st_sz, st_info, st_shndx)
            @symbols << sym
            @symbol_to_addr[nm] = st_val
            @addr_to_symbol[st_val] ||= nm if st_val > 0
          end
        end
      end

      def resolve_vaddr(symbol_or_addr : String) : UInt32
        s = symbol_or_addr.strip
        if s.starts_with?("0x") || s.starts_with?("0X")
          return s[2..].to_u32?(16) || @entry_point
        end
        s = s[4..] if s.starts_with?("sym.") || s.starts_with?("dbg.") || s.starts_with?("fcn.")
        if exact = @symbol_to_addr[s]?
          return exact
        end
        if s == "entry0" || s == "_start" || s == "main"
          if m = (@symbol_to_addr["main"]? || @symbol_to_addr["_start"]? || @symbol_to_addr["citrine_entry"]?)
            return m if s != "entry0"
          end
          return @entry_point if @entry_point > 0
        end
        if partial = @symbols.find { |sym| sym.name.ends_with?(s) || sym.name.includes?(s) }
          return partial.vaddr
        end
        s.to_u32?(16) || @entry_point
      end

      def vaddr_to_file_offset(vaddr : UInt32) : Int32?
        @section_headers.each do |sec|
          next if sec.sh_type == 8_u32 || sec.size == 0_u32
          if vaddr >= sec.vaddr && vaddr < (sec.vaddr &+ sec.size)
            off = sec.offset.to_i + (vaddr - sec.vaddr).to_i
            return off if off >= 0 && off + 4 <= @bytes.size
          end
        end
        @program_headers.each do |ph|
          next unless ph.p_type == 1_u32 && ph.filesz > 0_u32
          if vaddr >= ph.vaddr && vaddr < (ph.vaddr &+ ph.filesz)
            off = ph.offset.to_i + (vaddr - ph.vaddr).to_i
            return off if off >= 0 && off + 4 <= @bytes.size
          end
        end
        nil
      end

      def disassemble_at(symbol_or_addr : String = "main", count : Int32 = 25) : Array(DisasmLine)
        start_vaddr = resolve_vaddr(symbol_or_addr)
        lines = [] of DisasmLine
        cur_vaddr = start_vaddr
        count.clamp(1, 32_768).times do
          foff = vaddr_to_file_offset(cur_vaddr)
          break unless foff && foff + 4 <= @bytes.size
          word = u32(foff)
          lines << Self.decode_instruction(word, cur_vaddr, @addr_to_symbol[cur_vaddr]?)
          cur_vaddr &+= 4_u32
        end
        lines
      end

      private alias Self = R5900Disassembler

      private def self.gpr(idx : UInt32) : String
        GPR_NAMES[idx & 31]
      end

      private def self.simm16(imm : UInt32) : Int32
        v = (imm & 0xFFFF_u32).to_i32
        v >= 0x8000 ? (v - 0x10000) : v
      end

      private def self.fmt_simm(imm : UInt32) : String
        v = simm16(imm)
        if v < -9
          sprintf("-0x%x", -v)
        elsif v > 9
          sprintf("0x%x", v)
        else
          v.to_s
        end
      end

      private def self.branch_target(pc : UInt32, imm : UInt32) : UInt32
        offset = (simm16(imm).to_i64 << 2)
        ((pc.to_i64 + 4_i64 + offset) & 0xFFFF_FFFF_i64).to_u32
      end

      def self.decode_instruction(word : UInt32, pc : UInt32 = 0_u32, symbol : String? = nil) : DisasmLine
        if word == 0_u32
          return DisasmLine.new(pc, word, "nop", "", false, true, symbol)
        end

        op = (word >> 26) & 0x3F_u32
        rs = (word >> 21) & 0x1F_u32
        rt = (word >> 16) & 0x1F_u32
        rd = (word >> 11) & 0x1F_u32
        sa = (word >> 6) & 0x1F_u32
        fn = word & 0x3F_u32
        imm = word & 0xFFFF_u32

        mnem = "dw"
        ops = sprintf("0x%08x", word)
        is_br = false

        case op
        when 0x00_u32 # SPECIAL
          mnem, ops, is_br = decode_special(word, rs, rt, rd, sa, fn)
        when 0x01_u32 # REGIMM
          tgt = sprintf("0x%08x", branch_target(pc, imm))
          case rt
          when 0x00_u32 then mnem = "bltz"; ops = "#{gpr(rs)}, #{tgt}"; is_br = true
          when 0x01_u32 then mnem = "bgez"; ops = "#{gpr(rs)}, #{tgt}"; is_br = true
          when 0x02_u32 then mnem = "bltzl"; ops = "#{gpr(rs)}, #{tgt}"; is_br = true
          when 0x03_u32 then mnem = "bgezl"; ops = "#{gpr(rs)}, #{tgt}"; is_br = true
          when 0x10_u32 then mnem = "bltzal"; ops = "#{gpr(rs)}, #{tgt}"; is_br = true
          when 0x11_u32
            if rs == 0_u32
              mnem = "bal"; ops = tgt
            else
              mnem = "bgezal"; ops = "#{gpr(rs)}, #{tgt}"
            end
            is_br = true
          when 0x18_u32 then mnem = "mtsab"; ops = "#{gpr(rs)}, #{fmt_simm(imm)}"
          when 0x19_u32 then mnem = "mtsah"; ops = "#{gpr(rs)}, #{fmt_simm(imm)}"
          end
        when 0x02_u32 # J
          jtarget = ((pc &+ 4_u32) & 0xF000_0000_u32) | ((word & 0x03FF_FFFF_u32) << 2)
          mnem = "j"; ops = sprintf("0x%08x", jtarget); is_br = true
        when 0x03_u32 # JAL
          jtarget = ((pc &+ 4_u32) & 0xF000_0000_u32) | ((word & 0x03FF_FFFF_u32) << 2)
          mnem = "jal"; ops = sprintf("0x%08x", jtarget); is_br = true
        when 0x04_u32 # BEQ
          tgt = sprintf("0x%08x", branch_target(pc, imm))
          if rs == 0_u32 && rt == 0_u32
            mnem = "b"; ops = tgt
          elsif rt == 0_u32
            mnem = "beqz"; ops = "#{gpr(rs)}, #{tgt}"
          else
            mnem = "beq"; ops = "#{gpr(rs)}, #{gpr(rt)}, #{tgt}"
          end
          is_br = true
        when 0x05_u32 # BNE
          tgt = sprintf("0x%08x", branch_target(pc, imm))
          if rt == 0_u32
            mnem = "bnez"; ops = "#{gpr(rs)}, #{tgt}"
          else
            mnem = "bne"; ops = "#{gpr(rs)}, #{gpr(rt)}, #{tgt}"
          end
          is_br = true
        when 0x06_u32 then mnem = "blez"; ops = "#{gpr(rs)}, #{sprintf("0x%08x", branch_target(pc, imm))}"; is_br = true
        when 0x07_u32 then mnem = "bgtz"; ops = "#{gpr(rs)}, #{sprintf("0x%08x", branch_target(pc, imm))}"; is_br = true
        when 0x08_u32 then mnem = "addi"; ops = "#{gpr(rt)}, #{gpr(rs)}, #{fmt_simm(imm)}"
        when 0x09_u32
          if rs == 0_u32
            mnem = "li"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}"
          else
            mnem = "addiu"; ops = "#{gpr(rt)}, #{gpr(rs)}, #{fmt_simm(imm)}"
          end
        when 0x0A_u32 then mnem = "slti"; ops = "#{gpr(rt)}, #{gpr(rs)}, #{fmt_simm(imm)}"
        when 0x0B_u32 then mnem = "sltiu"; ops = "#{gpr(rt)}, #{gpr(rs)}, #{fmt_simm(imm)}"
        when 0x0C_u32 then mnem = "andi"; ops = sprintf("%s, %s, 0x%x", gpr(rt), gpr(rs), imm)
        when 0x0D_u32
          if rs == 0_u32
            mnem = "li"; ops = sprintf("%s, 0x%x", gpr(rt), imm)
          else
            mnem = "ori"; ops = sprintf("%s, %s, 0x%x", gpr(rt), gpr(rs), imm)
          end
        when 0x0E_u32 then mnem = "xori"; ops = sprintf("%s, %s, 0x%x", gpr(rt), gpr(rs), imm)
        when 0x0F_u32 then mnem = "lui"; ops = sprintf("%s, 0x%x", gpr(rt), imm)
        when 0x10_u32 # COP0
          mnem, ops, is_br = decode_cop0(rs, rt, rd, fn, imm, pc)
        when 0x11_u32 # COP1 (FPU)
          mnem, ops, is_br = decode_cop1(rs, rt, rd, sa, fn, imm, pc)
        when 0x12_u32 # COP2 (VU0 Macro)
          mnem, ops, is_br = decode_cop2(word, rs, rt, rd, sa, fn, imm, pc)
        when 0x14_u32 then mnem = "beql"; ops = "#{gpr(rs)}, #{gpr(rt)}, #{sprintf("0x%08x", branch_target(pc, imm))}"; is_br = true
        when 0x15_u32 then mnem = "bnel"; ops = "#{gpr(rs)}, #{gpr(rt)}, #{sprintf("0x%08x", branch_target(pc, imm))}"; is_br = true
        when 0x16_u32 then mnem = "blezl"; ops = "#{gpr(rs)}, #{sprintf("0x%08x", branch_target(pc, imm))}"; is_br = true
        when 0x17_u32 then mnem = "bgtzl"; ops = "#{gpr(rs)}, #{sprintf("0x%08x", branch_target(pc, imm))}"; is_br = true
        when 0x18_u32 then mnem = "daddi"; ops = "#{gpr(rt)}, #{gpr(rs)}, #{fmt_simm(imm)}"
        when 0x19_u32 then mnem = "daddiu"; ops = "#{gpr(rt)}, #{gpr(rs)}, #{fmt_simm(imm)}"
        when 0x1A_u32 then mnem = "ldl"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x1B_u32 then mnem = "ldr"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x1C_u32 # R5900 MMI 128-bit SIMD
          mnem, ops = decode_mmi(word, rs, rt, rd, sa, fn)
        when 0x1E_u32 then mnem = "lq"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x1F_u32 then mnem = "sq"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x20_u32 then mnem = "lb"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x21_u32 then mnem = "lh"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x22_u32 then mnem = "lwl"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x23_u32 then mnem = "lw"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x24_u32 then mnem = "lbu"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x25_u32 then mnem = "lhu"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x26_u32 then mnem = "lwr"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x27_u32 then mnem = "lwu"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x28_u32 then mnem = "sb"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x29_u32 then mnem = "sh"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x2A_u32 then mnem = "swl"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x2B_u32 then mnem = "sw"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x2C_u32 then mnem = "sdl"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x2D_u32 then mnem = "sdr"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x2E_u32 then mnem = "swr"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x2F_u32 then mnem = "cache"; ops = sprintf("0x%x, %s(%s)", rt, fmt_simm(imm), gpr(rs))
        when 0x31_u32 then mnem = "lwc1"; ops = "$f#{rt}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x33_u32 then mnem = "pref"; ops = sprintf("0x%x, %s(%s)", rt, fmt_simm(imm), gpr(rs))
        when 0x36_u32 then mnem = "lqc2"; ops = "$vf#{rt}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x37_u32 then mnem = "ld"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x39_u32 then mnem = "swc1"; ops = "$f#{rt}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x3E_u32 then mnem = "sqc2"; ops = "$vf#{rt}, #{fmt_simm(imm)}(#{gpr(rs)})"
        when 0x3F_u32 then mnem = "sd"; ops = "#{gpr(rt)}, #{fmt_simm(imm)}(#{gpr(rs)})"
        end

        DisasmLine.new(pc, word, mnem, ops, is_br, mnem == "nop", symbol)
      end

      private def self.decode_special(word : UInt32, rs : UInt32, rt : UInt32, rd : UInt32, sa : UInt32, fn : UInt32) : Tuple(String, String, Bool)
        case fn
        when 0x00_u32 then {"sll", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x02_u32 then {"srl", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x03_u32 then {"sra", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x04_u32 then {"sllv", "#{gpr(rd)}, #{gpr(rt)}, #{gpr(rs)}", false}
        when 0x06_u32 then {"srlv", "#{gpr(rd)}, #{gpr(rt)}, #{gpr(rs)}", false}
        when 0x07_u32 then {"srav", "#{gpr(rd)}, #{gpr(rt)}, #{gpr(rs)}", false}
        when 0x08_u32 then {"jr", gpr(rs), true}
        when 0x09_u32 then {"jalr", rd == 31_u32 ? gpr(rs) : "#{gpr(rd)}, #{gpr(rs)}", true}
        when 0x0A_u32 then {"movz", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x0B_u32 then {"movn", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x0C_u32 then {"syscall", "", false}
        when 0x0D_u32 then {"break", "", false}
        when 0x0F_u32 then {sa == 16_u32 ? "sync.p" : "sync.l", "", false}
        when 0x10_u32 then {"mfhi", gpr(rd), false}
        when 0x11_u32 then {"mthi", gpr(rs), false}
        when 0x12_u32 then {"mflo", gpr(rd), false}
        when 0x13_u32 then {"mtlo", gpr(rs), false}
        when 0x14_u32 then {"dsllv", "#{gpr(rd)}, #{gpr(rt)}, #{gpr(rs)}", false}
        when 0x16_u32 then {"dsrlv", "#{gpr(rd)}, #{gpr(rt)}, #{gpr(rs)}", false}
        when 0x17_u32 then {"dsrav", "#{gpr(rd)}, #{gpr(rt)}, #{gpr(rs)}", false}
        when 0x18_u32 then {"mult", rd == 0_u32 ? "#{gpr(rs)}, #{gpr(rt)}" : "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x19_u32 then {"multu", rd == 0_u32 ? "#{gpr(rs)}, #{gpr(rt)}" : "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x1A_u32 then {"div", "#{gpr(rs)}, #{gpr(rt)}", false}
        when 0x1B_u32 then {"divu", "#{gpr(rs)}, #{gpr(rt)}", false}
        when 0x20_u32 then {"add", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x21_u32
          if rt == 0_u32
            {"move", "#{gpr(rd)}, #{gpr(rs)}", false}
          else
            {"addu", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
          end
        when 0x22_u32 then {"sub", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x23_u32 then {"subu", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x24_u32 then {"and", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x25_u32
          if rt == 0_u32
            {"move", "#{gpr(rd)}, #{gpr(rs)}", false}
          else
            {"or", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
          end
        when 0x26_u32 then {"xor", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x27_u32 then {"nor", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x28_u32 then {"mfsa", gpr(rd), false}
        when 0x29_u32 then {"mtsa", gpr(rs), false}
        when 0x2A_u32 then {"slt", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x2B_u32 then {"sltu", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x2C_u32 then {"dadd", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x2D_u32
          if rt == 0_u32
            {"dmove", "#{gpr(rd)}, #{gpr(rs)}", false}
          else
            {"daddu", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
          end
        when 0x2E_u32 then {"dsub", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x2F_u32 then {"dsubu", "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}", false}
        when 0x38_u32 then {"dsll", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x3A_u32 then {"dsrl", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x3B_u32 then {"dsra", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x3C_u32 then {"dsll32", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x3E_u32 then {"dsrl32", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        when 0x3F_u32 then {"dsra32", "#{gpr(rd)}, #{gpr(rt)}, #{sa}", false}
        else               {"special", sprintf("0x%08x", word), false}
        end
      end

      private def self.decode_cop0(rs : UInt32, rt : UInt32, rd : UInt32, fn : UInt32, imm : UInt32, pc : UInt32) : Tuple(String, String, Bool)
        c0_reg = COP0_NAMES[rd.to_i]? || "$#{rd}"
        case rs
        when 0x00_u32 then {"mfc0", "#{gpr(rt)}, #{c0_reg}", false}
        when 0x04_u32 then {"mtc0", "#{gpr(rt)}, #{c0_reg}", false}
        when 0x08_u32
          tgt = sprintf("0x%08x", branch_target(pc, imm))
          {rt == 0_u32 ? "bc0f" : "bc0t", tgt, true}
        when 0x10_u32
          case fn
          when 0x01_u32 then {"tlbr", "", false}
          when 0x02_u32 then {"tlbwi", "", false}
          when 0x06_u32 then {"tlbwr", "", false}
          when 0x08_u32 then {"tlbp", "", false}
          when 0x18_u32 then {"eret", "", true}
          when 0x38_u32 then {"ei", "", false}
          when 0x39_u32 then {"di", "", false}
          else               {"cop0", sprintf("0x%x", fn), false}
          end
        else
          {"cop0", sprintf("rs=%d", rs), false}
        end
      end

      private def self.decode_cop1(rs : UInt32, rt : UInt32, rd : UInt32, sa : UInt32, fn : UInt32, imm : UInt32, pc : UInt32) : Tuple(String, String, Bool)
        case rs
        when 0x00_u32 then {"mfc1", "#{gpr(rt)}, $f#{rd}", false}
        when 0x02_u32 then {"cfc1", "#{gpr(rt)}, $fcr#{rd}", false}
        when 0x04_u32 then {"mtc1", "#{gpr(rt)}, $f#{rd}", false}
        when 0x06_u32 then {"ctc1", "#{gpr(rt)}, $fcr#{rd}", false}
        when 0x08_u32
          tgt = sprintf("0x%08x", branch_target(pc, imm))
          case rt
          when 0x00_u32 then {"bc1f", tgt, true}
          when 0x01_u32 then {"bc1t", tgt, true}
          when 0x02_u32 then {"bc1fl", tgt, true}
          else               {"bc1tl", tgt, true}
          end
        when 0x10_u32 # S (single-precision R5900 FPU)
          fd = "$f#{sa}"; fs = "$f#{rd}"; ft = "$f#{rt}"
          case fn
          when 0x00_u32 then {"add.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x01_u32 then {"sub.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x02_u32 then {"mul.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x03_u32 then {"div.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x04_u32 then {"sqrt.s", "#{fd}, #{ft}", false}
          when 0x05_u32 then {"abs.s", "#{fd}, #{fs}", false}
          when 0x06_u32 then {"mov.s", "#{fd}, #{fs}", false}
          when 0x07_u32 then {"neg.s", "#{fd}, #{fs}", false}
          when 0x16_u32 then {"rsqrt.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x18_u32 then {"adda.s", "#{fs}, #{ft}", false}
          when 0x19_u32 then {"suba.s", "#{fs}, #{ft}", false}
          when 0x1A_u32 then {"mula.s", "#{fs}, #{ft}", false}
          when 0x1C_u32 then {"madd.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x1D_u32 then {"msub.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x1E_u32 then {"madda.s", "#{fs}, #{ft}", false}
          when 0x1F_u32 then {"msuba.s", "#{fs}, #{ft}", false}
          when 0x24_u32 then {"cvt.w.s", "#{fd}, #{fs}", false}
          when 0x28_u32 then {"max.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x29_u32 then {"min.s", "#{fd}, #{fs}, #{ft}", false}
          when 0x30_u32 then {"c.f.s", "#{fs}, #{ft}", false}
          when 0x32_u32 then {"c.eq.s", "#{fs}, #{ft}", false}
          when 0x34_u32 then {"c.lt.s", "#{fs}, #{ft}", false}
          when 0x36_u32 then {"c.le.s", "#{fs}, #{ft}", false}
          else               {"fpu.s", sprintf("fn=0x%x", fn), false}
          end
        when 0x14_u32 # W
          {"cvt.s.w", "$f#{sa}, $f#{rd}", false}
        else
          {"cop1", sprintf("fmt=0x%x", rs), false}
        end
      end

      private def self.decode_cop2(word : UInt32, rs : UInt32, rt : UInt32, rd : UInt32, sa : UInt32, fn : UInt32, imm : UInt32, pc : UInt32) : Tuple(String, String, Bool)
        case rs
        when 0x01_u32 then {"qmfc2", "#{gpr(rt)}, $vf#{rd}", false}
        when 0x02_u32 then {"cfc2", "#{gpr(rt)}, $vi#{rd}", false}
        when 0x05_u32 then {"qmtc2", "#{gpr(rt)}, $vf#{rd}", false}
        when 0x06_u32 then {"ctc2", "#{gpr(rt)}, $vi#{rd}", false}
        when 0x08_u32
          tgt = sprintf("0x%08x", branch_target(pc, imm))
          {rt == 0_u32 ? "bc2f" : "bc2t", tgt, true}
        else
          if (rs & 0x10_u32) != 0
            dest_mask = ""
            dest_mask += "x" if ((word >> 24) & 1) != 0
            dest_mask += "y" if ((word >> 23) & 1) != 0
            dest_mask += "z" if ((word >> 22) & 1) != 0
            dest_mask += "w" if ((word >> 21) & 1) != 0
            sfx = dest_mask.empty? ? "" : ".#{dest_mask}"
            vfd = "$vf#{sa}"; vfs = "$vf#{rd}"; vft = "$vf#{rt}"
            case fn
            when 0x28_u32 then {"vadd#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            when 0x2C_u32 then {"vsub#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            when 0x2A_u32 then {"vmul#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            when 0x29_u32 then {"vmadd#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            when 0x2D_u32 then {"vmsub#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            when 0x2B_u32 then {"vmax#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            when 0x2F_u32 then {"vmini#{sfx}", "#{vfd}, #{vfs}, #{vft}", false}
            else               {"vu0#{sfx}", sprintf("0x%08x", word), false}
            end
          else
            {"cop2", sprintf("0x%08x", word), false}
          end
        end
      end

      MMI0_TABLE = {
        0x00_u32 => "paddw", 0x01_u32 => "psubw", 0x02_u32 => "pcgtw", 0x03_u32 => "pmaxw",
        0x04_u32 => "paddh", 0x05_u32 => "psubh", 0x06_u32 => "pcgth", 0x07_u32 => "pmaxh",
        0x08_u32 => "paddb", 0x09_u32 => "psubb", 0x0A_u32 => "pcgtb",
        0x10_u32 => "paddsw", 0x11_u32 => "psubsw", 0x12_u32 => "pextlw", 0x13_u32 => "ppacw",
        0x14_u32 => "paddsh", 0x15_u32 => "psubsh", 0x16_u32 => "pextlh", 0x17_u32 => "ppach",
        0x18_u32 => "paddsb", 0x19_u32 => "psubsb", 0x1A_u32 => "pextlb", 0x1B_u32 => "ppacb",
        0x1E_u32 => "pext5", 0x1F_u32 => "ppac5",
      }

      MMI1_TABLE = {
        0x01_u32 => "pabsw", 0x02_u32 => "pceqw", 0x03_u32 => "pminw",
        0x04_u32 => "padsbh", 0x05_u32 => "pabsh", 0x06_u32 => "pceqh", 0x07_u32 => "pminh",
        0x0A_u32 => "pceqb", 0x10_u32 => "padduw", 0x11_u32 => "psubuw", 0x12_u32 => "pextuw",
        0x14_u32 => "padduh", 0x15_u32 => "psubuh", 0x16_u32 => "pextuh",
        0x18_u32 => "paddub", 0x19_u32 => "psubub", 0x1A_u32 => "pextub", 0x1B_u32 => "qfsrv",
      }

      MMI2_TABLE = {
        0x00_u32 => "pmaddw", 0x02_u32 => "psllvw", 0x03_u32 => "psrlvw", 0x04_u32 => "pmsubw",
        0x08_u32 => "pmfhi", 0x09_u32 => "pmflo", 0x0A_u32 => "pinth", 0x0C_u32 => "pmultw",
        0x0D_u32 => "pdivw", 0x0E_u32 => "pcpyld", 0x10_u32 => "pmaddh", 0x11_u32 => "phmadh",
        0x12_u32 => "pand", 0x13_u32 => "pxor", 0x14_u32 => "pmsubh", 0x15_u32 => "phmsbh",
        0x1A_u32 => "pexeh", 0x1B_u32 => "prevh", 0x1C_u32 => "pmulth", 0x1D_u32 => "pdivbw",
        0x1E_u32 => "pexew", 0x1F_u32 => "prot3w",
      }

      MMI3_TABLE = {
        0x00_u32 => "pmadduw", 0x03_u32 => "psravw", 0x08_u32 => "pmthi", 0x09_u32 => "pmtlo",
        0x0A_u32 => "pinteh", 0x0C_u32 => "pmultuw", 0x0D_u32 => "pdivuw", 0x0E_u32 => "pcpyud",
        0x12_u32 => "por", 0x13_u32 => "pnor", 0x1A_u32 => "pexch", 0x1B_u32 => "pcpyh",
        0x1E_u32 => "pexcw",
      }

      private def self.decode_mmi(word : UInt32, rs : UInt32, rt : UInt32, rd : UInt32, sa : UInt32, fn : UInt32) : Tuple(String, String)
        r3 = "#{gpr(rd)}, #{gpr(rs)}, #{gpr(rt)}"
        case fn
        when 0x00_u32 then {"madd", r3}
        when 0x01_u32 then {"maddu", r3}
        when 0x04_u32 then {"plzcw", "#{gpr(rd)}, #{gpr(rs)}"}
        when 0x08_u32 # MMI0
          m = MMI0_TABLE[sa]? || sprintf("mmi0_0x%x", sa)
          {m, r3}
        when 0x09_u32 # MMI2
          m = MMI2_TABLE[sa]? || sprintf("mmi2_0x%x", sa)
          {m, r3}
        when 0x10_u32 then {"mfhi1", gpr(rd)}
        when 0x11_u32 then {"mthi1", gpr(rs)}
        when 0x12_u32 then {"mflo1", gpr(rd)}
        when 0x13_u32 then {"mtlo1", gpr(rs)}
        when 0x18_u32 then {"mult1", r3}
        when 0x19_u32 then {"multu1", r3}
        when 0x1A_u32 then {"div1", "#{gpr(rs)}, #{gpr(rt)}"}
        when 0x1B_u32 then {"divu1", "#{gpr(rs)}, #{gpr(rt)}"}
        when 0x20_u32 then {"madd1", r3}
        when 0x21_u32 then {"maddu1", r3}
        when 0x28_u32 # MMI1
          m = MMI1_TABLE[sa]? || sprintf("mmi1_0x%x", sa)
          {m, r3}
        when 0x29_u32 # MMI3
          m = MMI3_TABLE[sa]? || sprintf("mmi3_0x%x", sa)
          {m, r3}
        when 0x30_u32 then {"pmfhl", gpr(rd)}
        when 0x31_u32 then {"pmthl", gpr(rs)}
        when 0x34_u32 then {"psllh", "#{gpr(rd)}, #{gpr(rt)}, #{sa}"}
        when 0x36_u32 then {"psrlh", "#{gpr(rd)}, #{gpr(rt)}, #{sa}"}
        when 0x37_u32 then {"psrah", "#{gpr(rd)}, #{gpr(rt)}, #{sa}"}
        when 0x3C_u32 then {"psllw", "#{gpr(rd)}, #{gpr(rt)}, #{sa}"}
        when 0x3E_u32 then {"psrlw", "#{gpr(rd)}, #{gpr(rt)}, #{sa}"}
        when 0x3F_u32 then {"psraw", "#{gpr(rd)}, #{gpr(rt)}, #{sa}"}
        else               {"mmi", sprintf("0x%08x", word)}
        end
      end
    end
  end
end
