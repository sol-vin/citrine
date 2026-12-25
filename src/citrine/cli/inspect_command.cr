require "../cradare2/ps2_dissector"
require "../debugger/radare2_bridge"
require "../parser/dsl_parser"
require "../compiler/bytecode_compiler"
require "../iso/elf_builder"

module Citrine
  module CLI
    class InspectCommand
      def self.run(args : Array(String))
        show_gif = args.includes?("--gif")
        disasm_target : String? = nil
        disasm_count = 25
        target : String? = nil

        i = 0
        while i < args.size
          arg = args[i]
          case arg
          when "--gif"
            show_gif = true
          when "--disasm", "-d"
            nxt = args[i + 1]?
            if nxt && !nxt.starts_with?("-")
              disasm_target = nxt
              i += 1
            else
              disasm_target = "main"
            end
          when "--count", "-n"
            if nxt = args[i + 1]?
              disasm_count = nxt.to_i? || 25
              i += 1
            end
          else
            if !arg.starts_with?("-") && target.nil?
              target = arg
            end
          end
          i += 1
        end

        unless target
          STDERR.puts "Usage: citrine inspect <file.elf | file.iso | file.cbc | file.cr> [--gif] [--disasm [sym]] [--count N]"
          exit(1)
        end

        unless File.exists?(target)
          STDERR.puts "[Citrine Inspect] ERROR: Target file not found: #{target}"
          exit(1)
        end

        elf_bytes, temp_elf_needed = load_elf_bytes(target)
        unless elf_bytes && elf_bytes.size >= 52 && elf_bytes[0, 4] == Bytes[0x7F, 0x45, 0x4C, 0x46]
          STDERR.puts "[Citrine Inspect] ERROR: Could not locate a valid PS2 ELF payload in '#{target}'."
          exit(1)
        end

        dissector = Cradare2::Ps2Dissector.new(elf_bytes)
        report = dissector.validate
        report.each { |line| puts line }

        puts "\n=== ELF Section Layout (Entry: 0x#{dissector.entry_point.to_s(16).rjust(8, '0').upcase}) ==="
        puts sprintf("  %-12s  %-12s  %-12s  %12s", "Section", "VMA", "File Offset", "Size (Bytes)")
        puts "  " + ("-" * 54)
        dissector.sections.values.sort_by(&.offset).each do |sec|
          puts sprintf("  %-12s  0x%08X    0x%08X    %12d", sec.name, sec.addr, sec.offset, sec.size)
        end

        if show_gif
          if rodata = dissector.sections[".rodata"]?
            tag = dissector.decode_giftag(elf_bytes[rodata.offset, 16])
            puts "\n=== Environment GIF Packet (.rodata @ +0x#{rodata.offset.to_s(16).upcase}, NLOOP=#{tag.nloop}, FLG=#{tag.flg}, EOP=#{tag.eop}) ==="
            dissector.dissect_gif_packet(rodata.offset, tag.nloop.to_i).each do |item|
              puts sprintf("  [%02d] +0x%04X %-12s %s", item.index, item.offset, item.reg_name, item.description)
            end
          end

          if splash = dissector.sections[".splash"]?
            if splash.offset + 16 <= elf_bytes.size
              tag = dissector.decode_giftag(elf_bytes[splash.offset, 16])
              puts "\n=== Draw GIF Packet (.splash @ +0x#{splash.offset.to_s(16).upcase}, NLOOP=#{tag.nloop}, FLG=#{tag.flg}, EOP=#{tag.eop}) ==="
              dissector.dissect_gif_packet(splash.offset, ::Math.min(tag.nloop.to_i, 32)).each do |item|
                puts sprintf("  [%02d] +0x%04X %-12s %s", item.index, item.offset, item.reg_name, item.description)
              end
            end
          end
        end

        if sym = disasm_target
          puts "\n=== MIPS R5900 Disassembly (#{sym}, #{disasm_count} instructions) ==="
          unless Debugger::Radare2Bridge.available?
            STDERR.puts "  [WARN] radare2 not found in PATH; install radare2 or run 'pwsh scripts/setup-dev.ps1'."
          else
            temp_path : String? = nil
            elf_file_for_r2 = if temp_elf_needed
                                tp = File.join(Dir.tempdir, "citrine_inspect_#{Process.pid}_#{Random.rand(1000..9999)}.elf")
                                File.write(tp, elf_bytes)
                                temp_path = tp
                                tp
                              else
                                target
                              end
            begin
              lines = Debugger::Radare2Bridge.disassemble(elf_file_for_r2, sym, disasm_count)
              lines.each { |l| puts "  #{l}" }
              audit = Debugger::Radare2Bridge.audit_delay_slots(elf_file_for_r2, sym, ::Math.max(disasm_count, 40))
              puts sprintf("\n  Branch Delay Slot Audit: %d branches (%d filled, %d nop)",
                audit[:branches], audit[:delay_slots_filled], audit[:delay_slots_nop])
            ensure
              if tp = temp_path
                File.delete(tp) rescue nil
              end
            end
          end
        end

        if report.any?(&.includes?("[FAIL]"))
          exit(1)
        end
      end

      private def self.load_elf_bytes(path : String) : Tuple(Bytes?, Bool)
        low = path.downcase
        if low.ends_with?(".cr")
          source = File.read(path)
          program = DslParser.new(path).parse(source)
          cbc = BytecodeCompiler.new(path).compile(program)
          return {ElfBuilder.build_default_runner_elf(cbc), true}
        elsif low.ends_with?(".cbc")
          cbc = File.read(path).to_slice
          return {ElfBuilder.build_default_runner_elf(cbc), true}
        elsif low.ends_with?(".iso")
          raw = File.read(path).to_slice
          return {extract_elf_from_iso(raw), true}
        else
          raw = File.read(path).to_slice
          if raw.size >= 4 && raw[0, 4] == Bytes[0x7F, 0x45, 0x4C, 0x46]
            return {raw, false}
          end
          return {extract_elf_from_iso(raw), true}
        end
      end

      private def self.extract_elf_from_iso(iso_bytes : Bytes) : Bytes?
        # Scan 2,048-byte ISO9660 sector boundaries for an embedded ELF32 MIPS binary
        sector = 16
        total_sectors = iso_bytes.size // 2048
        while sector < total_sectors
          off = sector * 2048
          if off + 52 <= iso_bytes.size &&
             iso_bytes[off] == 0x7F_u8 &&
             iso_bytes[off + 1] == 0x45_u8 &&
             iso_bytes[off + 2] == 0x4C_u8 &&
             iso_bytes[off + 3] == 0x46_u8 &&
             iso_bytes[off + 4] == 1_u8 &&
             iso_bytes[off + 18] == 8_u8
            e_shoff = IO::ByteFormat::LittleEndian.decode(UInt32, iso_bytes[off + 32, 4]).to_i
            e_shentsize = IO::ByteFormat::LittleEndian.decode(UInt16, iso_bytes[off + 46, 2]).to_i
            e_shnum = IO::ByteFormat::LittleEndian.decode(UInt16, iso_bytes[off + 48, 2]).to_i
            max_end = e_shoff + (e_shnum * e_shentsize)
            e_shnum.times do |i|
              sh_pos = off + e_shoff + (i * e_shentsize)
              next if sh_pos + 24 > iso_bytes.size
              sh_type = IO::ByteFormat::LittleEndian.decode(UInt32, iso_bytes[sh_pos + 4, 4])
              next if sh_type == 8_u32 # SHT_NOBITS (.bss)
              sh_offset = IO::ByteFormat::LittleEndian.decode(UInt32, iso_bytes[sh_pos + 16, 4]).to_i
              sh_size = IO::ByteFormat::LittleEndian.decode(UInt32, iso_bytes[sh_pos + 20, 4]).to_i
              sec_end = sh_offset + sh_size
              max_end = sec_end if sec_end > max_end
            end
            avail = ::Math.min(max_end, iso_bytes.size - off)
            return iso_bytes[off, avail] if avail >= 52
          end
          sector += 1
        end
        nil
      end
    end
  end
end
