require "io/memory"
require "../parser/error"
require "../runtime/memory_map"
require "../mips/mips_emitter"
require "./program_profile"
require "./runtime_subroutines"
require "./elf_writer"

module Citrine
  module ISO
    # Pure-Crystal, 100% in-process `ELF32 EM_MIPS` Little-Endian relocatable object (`.o`)
    # and GNU `ar` static archive (`.a`) linker for PlayStation 2 Emotion Engine executables.
    #
    # Features:
    #   - Zero external CLI tools (`ld`, `ee-ld`, `lld` CLI never invoked; runs identically on desktop & WASM)
    #   - Demand-driven `.a` archive member extraction + `--gc-sections` dead section stripping
    #   - C++17 `STB_WEAK` inline/template COMDAT deduplication and `.init_array`/`.ctors` table generation
    #   - Isolated non-GC `.c_bss` placement (`SHT_NOBITS` right after `.data`, `< 0x00800000`)
    #   - Full MIPS O32 relocation patching: `R_MIPS_26`, paired `R_MIPS_HI16` + multi-`R_MIPS_LO16`,
    #     `R_MIPS_32`, and `R_MIPS_PC16` (supporting both `SHT_REL` and `SHT_RELA`)
    class CAbiLinker
      alias MM = Citrine::Runtime::MemoryMap
      alias MipsEmitter = Citrine::MIPS::MipsEmitter

      # ELF32 constants
      ET_REL  = 1_u16
      EM_MIPS = 8_u16

      SHT_PROGBITS   =  1_u32
      SHT_SYMTAB     =  2_u32
      SHT_STRTAB     =  3_u32
      SHT_RELA       =  4_u32
      SHT_NOTE       =  7_u32
      SHT_NOBITS     =  8_u32
      SHT_REL        =  9_u32
      SHT_INIT_ARRAY = 14_u32

      SHF_WRITE     = 0x1_u32
      SHF_ALLOC     = 0x2_u32
      SHF_EXECINSTR = 0x4_u32

      SHN_UNDEF  =      0_u16
      SHN_ABS    = 0xFFF1_u16
      SHN_COMMON = 0xFFF2_u16

      STB_LOCAL  = 0_u8
      STB_GLOBAL = 1_u8
      STB_WEAK   = 2_u8

      STT_NOTYPE  = 0_u8
      STT_OBJECT  = 1_u8
      STT_FUNC    = 2_u8
      STT_SECTION = 3_u8

      # MIPS O32 Relocation Types
      R_MIPS_NONE =  0_u8
      R_MIPS_16   =  1_u8
      R_MIPS_32   =  2_u8
      R_MIPS_26   =  4_u8
      R_MIPS_HI16 =  5_u8
      R_MIPS_LO16 =  6_u8
      R_MIPS_PC16 = 10_u8

      enum SecCategory
        Ignore
        Text
        Rodata
        Data
        Bss
        InitArray
      end

      class ObjReloc
        property offset : UInt32
        property sym_idx : UInt32
        property r_type : UInt8
        property has_explicit_addend : Bool
        property explicit_addend : Int32

        def initialize(
          @offset : UInt32,
          @sym_idx : UInt32,
          @r_type : UInt8,
          @has_explicit_addend : Bool = false,
          @explicit_addend : Int32 = 0,
        )
        end
      end

      class ObjSection
        property sec_idx : Int32
        property name : String
        property category : SecCategory
        property sh_type : UInt32
        property sh_flags : UInt32
        property align : UInt32
        property size : UInt32
        property bytes : Bytes
        property relocs : Array(ObjReloc)
        property live : Bool = false
        property final_vaddr : UInt32 = 0_u32
        property seg_offset : Int32 = 0 # word index in emitter.words for Text; byte offset in rodata/data/bss

        def initialize(
          @sec_idx : Int32,
          @name : String,
          @category : SecCategory,
          @sh_type : UInt32,
          @sh_flags : UInt32,
          @align : UInt32,
          @size : UInt32,
          @bytes : Bytes,
        )
          @relocs = [] of ObjReloc
        end
      end

      record ObjSymbol,
        name : String,
        value : UInt32,
        size : UInt32,
        bind : UInt8,
        sym_type : UInt8,
        shndx : UInt16

      class ObjUnit
        property origin : String
        property sections : Array(ObjSection)
        property symbols : Array(ObjSymbol)

        def initialize(@origin : String, @sections : Array(ObjSection), @symbols : Array(ObjSymbol))
        end
      end

      record GlobalDef,
        obj_idx : Int32,
        sym_idx : Int32,
        sec_idx : Int32, # >= 0 for regular section, -1 for SHN_ABS
        value : UInt32,
        size : UInt32,
        bind : UInt8,
        sym_type : UInt8

      class CommonDef
        property name : String
        property size : UInt32
        property align : UInt32
        property live : Bool = false
        property final_vaddr : UInt32 = 0_u32

        def initialize(@name : String, @size : UInt32, @align : UInt32)
        end
      end

      # Result plan holding linked C/C++ sections, symbols, shims, and segment buffers across `ElfBuilder`.
      class LinkPlan
        getter? active : Bool
        getter active_objs : Array(ObjUnit)
        getter global_defs : Hash(String, GlobalDef)
        getter common_defs : Hash(String, CommonDef)
        getter export_names : Set(String)
        getter referenced_exports : Set(String)
        getter needed_shims : Set(String)
        getter weak_undefs : Set(String)
        property rodata_bytes : Bytes = Bytes.empty
        property data_bytes : Bytes = Bytes.empty
        property data_vaddr : UInt32 = 0_u32
        property c_bss_vaddr : UInt32 = 0_u32
        property c_bss_size : UInt32 = 0_u32
        property init_array_vaddr : UInt32 = 0_u32
        property init_array_count : Int32 = 0
        property vag_data_offset : UInt32 = 16_u32
        property vag_transfer_size : Int32 = 0

        def initialize(
          @active : Bool = false,
          @active_objs = [] of ObjUnit,
          @global_defs = Hash(String, GlobalDef).new,
          @common_defs = Hash(String, CommonDef).new,
          @export_names = Set(String).new,
          @needed_shims = Set(String).new,
          @weak_undefs = Set(String).new,
          @referenced_exports = Set(String).new,
        )
        end

        def empty? : Bool
          !@active
        end

        # Returns the `MipsEmitter` call target label for an imported C function symbol.
        def call_label_for(c_sym : String) : String
          if @global_defs.has_key?(c_sym)
            "clnk_#{c_sym}"
          elsif @export_names.includes?(c_sym)
            "cexp_#{c_sym}"
          elsif RuntimeSubroutines.provides_c_shim?(c_sym)
            RuntimeSubroutines.c_shim_label(c_sym)
          else
            "clnk_#{c_sym}"
          end
        end

        # Returns the known static virtual address for a C global variable (`.data`, `.rodata`, `.c_bss`, or shim data),
        # or `nil` if the symbol lives in `.text` (resolved via label).
        def known_data_vaddr(c_sym : String) : UInt32?
          if gd = @global_defs[c_sym]?
            return gd.value if gd.sec_idx == -1
            sec = @active_objs[gd.obj_idx].sections[gd.sec_idx]
            if sec.category != SecCategory::Text && sec.final_vaddr > 0_u32
              return sec.final_vaddr &+ gd.value
            end
            return nil
          end
          if cd = @common_defs[c_sym]?
            return cd.final_vaddr if cd.final_vaddr > 0_u32
          end
          if d_addr = RuntimeSubroutines.c_shim_data_addr(c_sym)
            return d_addr
          end
          nil
        end

        # Appends all live C `.text*` sections to `emitter.words` and registers `"clnk_<sym>"` labels!
        def place_text_sections!(emitter : MipsEmitter)
          return unless @active

          @active_objs.each do |obj|
            obj.sections.each do |sec|
              next unless sec.live && sec.category == SecCategory::Text
              word_align = (::Math.max(sec.align.to_i32, 4) + 3) // 4
              while (emitter.words.size % word_align) != 0
                emitter.nop
              end
              sec.seg_offset = emitter.words.size
              sec.final_vaddr = emitter.base_vaddr &+ (emitter.words.size.to_u32 * 4_u32)

              n_bytes = sec.bytes.size
              i = 0
              while i < n_bytes
                b0 = sec.bytes[i].to_u32
                b1 = (i + 1 < n_bytes) ? sec.bytes[i + 1].to_u32 : 0_u32
                b2 = (i + 2 < n_bytes) ? sec.bytes[i + 2].to_u32 : 0_u32
                b3 = (i + 3 < n_bytes) ? sec.bytes[i + 3].to_u32 : 0_u32
                raw_word = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
                emitter.emit(CAbiLinker.sanitize_r5900_text_word(raw_word))
                i += 4
              end
            end
          end

          @global_defs.each do |sym_name, gd|
            next if gd.sec_idx < 0
            sec = @active_objs[gd.obj_idx].sections[gd.sec_idx]
            if sec.live && sec.category == SecCategory::Text
              emitter.labels["clnk_#{sym_name}"] = sec.final_vaddr &+ gd.value
            end
          end
        end

        # Resolves the final 32-bit virtual address of `obj.symbols[sym_idx]` after all segments are placed.
        def resolve_symbol_vaddr(obj_idx : Int32, sym_idx : UInt32, emitter : MipsEmitter) : UInt32
          obj = @active_objs[obj_idx]
          if sym_idx >= obj.symbols.size.to_u32
            raise CompileError.new("Invalid ELF symbol index #{sym_idx} in '#{obj.origin}'")
          end
          sym = obj.symbols[sym_idx]

          if sym.shndx == SHN_ABS
            return sym.value
          end

          if sym.bind == STB_LOCAL
            if sym.shndx == SHN_UNDEF
              return 0_u32
            end
            sec = obj.sections[sym.shndx.to_i32]?
            unless sec && sec.live
              return 0_u32
            end
            return sec.final_vaddr &+ sym.value
          end

          # Global or Weak symbol: resolve via canonical global table, common table, exports, or runtime shims
          sname = sym.name
          if gd = @global_defs[sname]?
            return gd.value if gd.sec_idx == -1
            sec = @active_objs[gd.obj_idx].sections[gd.sec_idx]
            return sec.final_vaddr &+ gd.value
          end
          if cd = @common_defs[sname]?
            return cd.final_vaddr
          end
          if @export_names.includes?(sname)
            return emitter.labels["cexp_#{sname}"]? || raise CompileError.new("Unresolved exported Crystal fun '#{sname}'")
          end
          if d_addr = RuntimeSubroutines.c_shim_data_addr(sname)
            return d_addr
          end
          if RuntimeSubroutines.provides_c_shim?(sname)
            lbl = RuntimeSubroutines.c_shim_label(sname)
            return emitter.labels[lbl]? || raise CompileError.new("Unresolved built-in C runtime shim '#{sname}'")
          end
          if sym.bind == STB_WEAK || @weak_undefs.includes?(sname)
            return 0_u32
          end

          raise CompileError.new("Undefined C symbol '#{sname}' referenced in '#{obj.origin}'")
        end

        # Applies all MIPS O32 relocations across linked `.text`, `.rodata`, `.data`, and `.init_array` sections!
        def apply_relocations!(emitter : MipsEmitter)
          return unless @active

          @active_objs.each_with_index do |obj, obj_idx|
            obj.sections.each do |sec|
              next unless sec.live && !sec.relocs.empty?

              rels = sec.relocs
              n_rels = rels.size
              ri = 0
              while ri < n_rels
                rel = rels[ri]
                s_val = resolve_symbol_vaddr(obj_idx, rel.sym_idx, emitter)
                p_addr = sec.final_vaddr &+ rel.offset
                orig_word = read_sec_u32(sec, rel.offset, emitter)

                case rel.r_type
                when R_MIPS_NONE
                  # No-op
                when R_MIPS_32
                  addend = rel.has_explicit_addend ? rel.explicit_addend : orig_word.to_i64.to_i32
                  patched = (s_val.to_i64 + addend.to_i64) & 0xFFFF_FFFF_i64
                  write_sec_u32(sec, rel.offset, patched.to_u32, emitter)
                when R_MIPS_26
                  addend = if rel.has_explicit_addend
                             rel.explicit_addend
                           else
                             raw28 = ((orig_word & 0x03FF_FFFF_u32) << 2).to_i32
                             (raw28 & 0x0800_0000) != 0 ? (raw28 - 0x1000_0000) : raw28
                           end
                  target = ((s_val.to_i64 + addend.to_i64) & 0xFFFF_FFFF_i64).to_u32
                  patched = (orig_word & 0xFC00_0000_u32) | ((target >> 2) & 0x03FF_FFFF_u32)
                  write_sec_u32(sec, rel.offset, patched, emitter)
                when R_MIPS_HI16
                  addend = if rel.has_explicit_addend
                             rel.explicit_addend
                           else
                             hi_imm = (orig_word & 0xFFFF_u32).to_i64
                             lo_signed = find_matching_lo16_imm(rels, ri, rel.sym_idx, sec, emitter)
                             ((hi_imm << 16) + lo_signed.to_i64).to_i32
                           end
                  val = s_val.to_i64 + addend.to_i64
                  hi_patched = (((val + 0x8000_i64) >> 16) & 0xFFFF_i64).to_u32
                  patched = (orig_word & 0xFFFF_0000_u32) | hi_patched
                  write_sec_u32(sec, rel.offset, patched, emitter)
                when R_MIPS_LO16
                  lo_add = rel.has_explicit_addend ? rel.explicit_addend : (orig_word & 0xFFFF_u32).to_i16.to_i32
                  lo_patched = ((s_val.to_i64 + lo_add.to_i64) & 0xFFFF_i64).to_u32
                  patched = (orig_word & 0xFFFF_0000_u32) | lo_patched
                  write_sec_u32(sec, rel.offset, patched, emitter)
                when R_MIPS_PC16
                  imm_add = rel.has_explicit_addend ? rel.explicit_addend : ((orig_word & 0xFFFF_u32).to_i16.to_i32 << 2)
                  disp = ((s_val.to_i64 + imm_add.to_i64 - p_addr.to_i64) >> 2)
                  patched = (orig_word & 0xFFFF_0000_u32) | ((disp & 0xFFFF_i64).to_u32)
                  write_sec_u32(sec, rel.offset, patched, emitter)
                when R_MIPS_16
                  imm_add = rel.has_explicit_addend ? rel.explicit_addend : (orig_word & 0xFFFF_u32).to_i16.to_i32
                  patched = (orig_word & 0xFFFF_0000_u32) | (((s_val.to_i64 + imm_add.to_i64) & 0xFFFF_i64).to_u32)
                  write_sec_u32(sec, rel.offset, patched, emitter)
                else
                  raise CompileError.new("Unsupported MIPS ELF relocation type #{rel.r_type} in '#{obj.origin}' (#{sec.name}+0x#{rel.offset.to_s(16)})")
                end

                ri += 1
              end
            end
          end
        end

        # Collects linked C/C++ function and object symbols for `BOOT.ELF` `.symtab` inspection.
        def collect_elf_symbols(
          raw_text_syms : Array(Tuple(String, UInt32)),
          data_syms : Array(ElfWriter::SymbolDef),
          existing_names : Set(String),
        )
          return unless @active

          @global_defs.each do |sname, gd|
            next if sname.empty? || existing_names.includes?(sname)
            next if gd.sec_idx < 0
            sec = @active_objs[gd.obj_idx].sections[gd.sec_idx]
            next unless sec.live
            vaddr = sec.final_vaddr &+ gd.value
            if sec.category == SecCategory::Text
              raw_text_syms << {sname, vaddr}
              existing_names << sname
            else
              sz = gd.size > 0_u32 ? gd.size : 4_u32
              data_syms << ElfWriter::SymbolDef.new(sname, vaddr, sz, ElfWriter::STT_OBJECT, ElfWriter::STB_GLOBAL, 4_u16)
              existing_names << sname
            end
          end

          @common_defs.each do |sname, cd|
            next unless cd.live
            next if sname.empty? || existing_names.includes?(sname)
            sz = cd.size > 0_u32 ? cd.size : 4_u32
            data_syms << ElfWriter::SymbolDef.new(sname, cd.final_vaddr, sz, ElfWriter::STT_OBJECT, ElfWriter::STB_GLOBAL, 4_u16)
            existing_names << sname
          end
        end

        private def find_matching_lo16_imm(
          rels : Array(ObjReloc),
          start_idx : Int32,
          sym_idx : UInt32,
          sec : ObjSection,
          emitter : MipsEmitter,
        ) : Int32
          j = start_idx + 1
          while j < rels.size
            cand = rels[j]
            if cand.r_type == R_MIPS_LO16 && cand.sym_idx == sym_idx
              lo_word = read_sec_u32(sec, cand.offset, emitter)
              return (lo_word & 0xFFFF_u32).to_i16.to_i32
            end
            j += 1
          end
          0
        end

        private def read_sec_u32(sec : ObjSection, rel_off : UInt32, emitter : MipsEmitter) : UInt32
          case sec.category
          when SecCategory::Text
            w_idx = sec.seg_offset + (rel_off.to_i32 // 4)
            emitter.words[w_idx]
          when SecCategory::Rodata
            read_le32(@rodata_bytes, sec.seg_offset + rel_off.to_i32)
          when SecCategory::Data, SecCategory::InitArray
            read_le32(@data_bytes, sec.seg_offset + rel_off.to_i32)
          else
            0_u32
          end
        end

        private def write_sec_u32(sec : ObjSection, rel_off : UInt32, val : UInt32, emitter : MipsEmitter)
          case sec.category
          when SecCategory::Text
            w_idx = sec.seg_offset + (rel_off.to_i32 // 4)
            emitter.words[w_idx] = val
          when SecCategory::Rodata
            write_le32(@rodata_bytes, sec.seg_offset + rel_off.to_i32, val)
          when SecCategory::Data, SecCategory::InitArray
            write_le32(@data_bytes, sec.seg_offset + rel_off.to_i32, val)
          end
        end

        private def read_le32(buf : Bytes, off : Int32) : UInt32
          buf[off].to_u32 | (buf[off + 1].to_u32 << 8) | (buf[off + 2].to_u32 << 16) | (buf[off + 3].to_u32 << 24)
        end

        private def write_le32(buf : Bytes, off : Int32, val : UInt32)
          buf[off] = (val & 0xFF_u32).to_u8
          buf[off + 1] = ((val >> 8) & 0xFF_u32).to_u8
          buf[off + 2] = ((val >> 16) & 0xFF_u32).to_u8
          buf[off + 3] = ((val >> 24) & 0xFF_u32).to_u8
        end
      end

      # Normalizes MIPS I-III COP1 single-precision instructions into PlayStation 2
      # Emotion Engine R5900 hardware equivalents:
      #   1. R5900 COP1 has no NaN/unordered states and only implements the 4 quiet
      #      ordered compare opcodes (`c.f.s` 0x30, `c.eq.s` 0x32, `c.olt.s` 0x34,
      #      `c.ole.s` 0x36). LLVM SelectionDAG's post-legalize `DAGCombiner` can fold
      #      inverted ordered compares back into `FCOND_OGE` (`c.ult.s` 0x35 + `bc1f`)
      #      or `FCOND_OGT` (`c.ule.s` 0x37 + `bc1f`); clearing signaling bit 3 and
      #      unordered bit 0 (`& ~0x09`) maps all 16 COP1 `.s` compare codes to the
      #      exact R5900 hardware instruction.
      #   2. Maps MIPS II `trunc.w.s fd, fs` (`0x4600_000D`) to R5900 `cvt.w.s fd, fs`
      #      (`0x4600_0024`), which truncates toward zero in R5900 hardware.
      def self.sanitize_r5900_text_word(word : UInt32) : UInt32
        if (word & 0xFFE0_07F0_u32) == 0x4600_0030_u32
          return word & ~0x09_u32
        elsif (word & 0xFFFF_003F_u32) == 0x4600_000D_u32
          return (word & ~0x3F_u32) | 0x24_u32
        end
        word
      end

      # Builds a complete `LinkPlan` (resolving `.o`/`.a` inputs, running `--gc-sections`,
      # and laying out `.rodata`, `.data`, `.init_array`, and `.c_bss` segments).
      def self.prepare(
        profile : ProgramProfile,
        base_rodata : Bytes,
        has_audio : Bool,
        vag_bytes : Bytes?,
        rodata_vaddr : UInt32 = MM::RODATA_BASE,
      ) : LinkPlan
        has_c_work = !profile.c_objects.empty? || !profile.c_imports.empty? ||
                     !profile.c_exports.empty? || !profile.c_extern_vars.empty? ||
                     !profile.c_callback_sigs.empty?

        # Build baseline `.data` bytes when no C-ABI features are used
        unless has_c_work
          plan = LinkPlan.new(active: false)
          plan.rodata_bytes = base_rodata
          data_io = IO::Memory.new
          data_io.write_bytes(0x70000000_u32, IO::ByteFormat::LittleEndian) # g_spram_base
          data_io.write_bytes(0x00000000_u32, IO::ByteFormat::LittleEndian) # g_citrine_vm
          if has_audio && vag_bytes && !vag_bytes.empty?
            data_io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
            data_io.write(vag_bytes)
            pad = (16 - (vag_bytes.size % 16)) % 16
            pad.times { data_io.write_byte(0_u8) }
            plan.vag_transfer_size = vag_bytes.size + pad
          end
          plan.data_bytes = data_io.to_slice
          plan.data_vaddr = ((rodata_vaddr + base_rodata.size.to_u32 + 0xFFF_u32) & ~0xFFF_u32)
          return plan
        end

        active_objs = [] of ObjUnit
        archive_members = [] of ObjUnit

        profile.c_objects.each do |obj_path|
          unless File.exists?(obj_path)
            raise CompileError.new("Linked C object/archive not found: '#{obj_path}'")
          end
          raw = File.read(obj_path).to_slice
          if raw.size >= 8 && String.new(raw[0, 8]) == "!<arch>\n"
            parse_ar_archive(raw, obj_path, archive_members)
          else
            active_objs << parse_elf_object(raw, obj_path)
          end
        end

        export_names = profile.c_exports.map(&.c_symbol).to_set
        referenced_exports = Set(String).new
        global_defs = Hash(String, GlobalDef).new
        common_defs = Hash(String, CommonDef).new
        needed_shims = Set(String).new
        weak_undefs = Set(String).new

        register_obj_globals = ->(obj_idx : Int32) {
          obj = active_objs[obj_idx]
          obj.symbols.each_with_index do |sym, sym_i|
            next if sym.bind == STB_LOCAL || sym.name.empty?
            if sym.shndx == SHN_UNDEF
              weak_undefs << sym.name if sym.bind == STB_WEAK
              next
            elsif sym.shndx == SHN_COMMON
              unless global_defs.has_key?(sym.name)
                al = sym.value > 0_u32 ? sym.value : 4_u32
                if existing_c = common_defs[sym.name]?
                  existing_c.size = sym.size if sym.size > existing_c.size
                  existing_c.align = al if al > existing_c.align
                else
                  common_defs[sym.name] = CommonDef.new(sym.name, sym.size, al)
                end
              end
            elsif sym.shndx == SHN_ABS
              if !global_defs.has_key?(sym.name) || (global_defs[sym.name].bind == STB_WEAK && sym.bind == STB_GLOBAL)
                global_defs[sym.name] = GlobalDef.new(obj_idx, sym_i, -1, sym.value, sym.size, sym.bind, sym.sym_type)
                common_defs.delete(sym.name)
              end
            elsif sym.shndx.to_i32 < obj.sections.size
              sec = obj.sections[sym.shndx.to_i32]
              next if sec.category == SecCategory::Ignore
              if existing_g = global_defs[sym.name]?
                if existing_g.bind == STB_GLOBAL && sym.bind == STB_GLOBAL
                  raise CompileError.new("Duplicate strong C symbol definition '#{sym.name}' in '#{obj.origin}' and '#{active_objs[existing_g.obj_idx].origin}'")
                elsif existing_g.bind == STB_WEAK && sym.bind == STB_GLOBAL
                  global_defs[sym.name] = GlobalDef.new(obj_idx, sym_i, sym.shndx.to_i32, sym.value, sym.size, sym.bind, sym.sym_type)
                  common_defs.delete(sym.name)
                end
              else
                global_defs[sym.name] = GlobalDef.new(obj_idx, sym_i, sym.shndx.to_i32, sym.value, sym.size, sym.bind, sym.sym_type)
                common_defs.delete(sym.name)
              end
            end
          end
        }

        active_objs.size.times { |idx| register_obj_globals.call(idx) }

        # Build index of archive member definitions for demand-driven static archive linking
        archive_sym_owner = Hash(String, Int32).new
        archive_members.each_with_index do |m_obj, m_idx|
          m_obj.symbols.each do |sym|
            next if sym.bind == STB_LOCAL || sym.name.empty? || sym.shndx == SHN_UNDEF
            archive_sym_owner[sym.name] ||= m_idx
          end
        end
        pulled_archive_indices = Set(Int32).new

        sec_queue = [] of Tuple(Int32, Int32)
        sym_queue = [] of String
        resolved_syms = Set(String).new

        mark_sec = ->(o_idx : Int32, s_idx : Int32) {
          sec = active_objs[o_idx].sections[s_idx]?
          if sec && sec.category != SecCategory::Ignore && !sec.live
            sec.live = true
            sec_queue << {o_idx, s_idx}
          end
        }

        # Seed initial roots: imported functions, extern variables, and explicit `.o` `.init_array`/`.ctors`
        profile.c_imports.each_value { |imp| sym_queue << imp.c_symbol }
        profile.c_extern_vars.each_value { |ev| sym_queue << ev.c_symbol }
        active_objs.each_with_index do |obj, o_idx|
          obj.sections.each_with_index do |sec, s_idx|
            mark_sec.call(o_idx, s_idx) if sec.category == SecCategory::InitArray
          end
        end

        while !sym_queue.empty? || !sec_queue.empty?
          while sname = sym_queue.pop?
            next if sname.empty? || !resolved_syms.add?(sname)

            if gd = global_defs[sname]?
              mark_sec.call(gd.obj_idx, gd.sec_idx) if gd.sec_idx >= 0
              next
            end
            if cd = common_defs[sname]?
              cd.live = true
              next
            end
            if m_idx = archive_sym_owner[sname]?
              unless pulled_archive_indices.includes?(m_idx)
                pulled_archive_indices << m_idx
                new_o_idx = active_objs.size
                active_objs << archive_members[m_idx]
                register_obj_globals.call(new_o_idx)
                active_objs[new_o_idx].sections.each_with_index do |sec, s_idx|
                  mark_sec.call(new_o_idx, s_idx) if sec.category == SecCategory::InitArray
                end
              end
              if gd2 = global_defs[sname]?
                mark_sec.call(gd2.obj_idx, gd2.sec_idx) if gd2.sec_idx >= 0
                next
              elsif cd2 = common_defs[sname]?
                cd2.live = true
                next
              end
            end
            if export_names.includes?(sname)
              referenced_exports << sname
              next
            end
            if RuntimeSubroutines.provides_c_shim?(sname)
              needed_shims << sname unless RuntimeSubroutines.c_shim_data_addr(sname)
              next
            end
            if weak_undefs.includes?(sname)
              next
            end

            raise CompileError.new("Undefined C symbol '#{sname}' referenced while linking PS2 ELF")
          end

          while pair = sec_queue.pop?
            o_idx, s_idx = pair
            obj = active_objs[o_idx]
            sec = obj.sections[s_idx]
            sec.relocs.each do |rel|
              next if rel.r_type == R_MIPS_NONE
              sym = obj.symbols[rel.sym_idx]?
              next unless sym
              if sym.bind == STB_LOCAL
                if sym.shndx != SHN_UNDEF && sym.shndx != SHN_ABS && sym.shndx.to_i32 < obj.sections.size
                  mark_sec.call(o_idx, sym.shndx.to_i32)
                end
              else
                weak_undefs << sym.name if sym.bind == STB_WEAK && sym.shndx == SHN_UNDEF
                sym_queue << sym.name unless sym.name.empty?
              end
            end
          end
        end

        # Assemble `.rodata`: base_rodata + live C `.rodata*`
        rodata_io = IO::Memory.new
        rodata_io.write(base_rodata)
        active_objs.each do |obj|
          obj.sections.each do |sec|
            next unless sec.live && sec.category == SecCategory::Rodata
            al = ::Math.max(sec.align.to_i32, 4)
            while (rodata_io.pos % al) != 0
              rodata_io.write_byte(0_u8)
            end
            sec.seg_offset = rodata_io.pos.to_i32
            sec.final_vaddr = rodata_vaddr &+ rodata_io.pos.to_u32
            rodata_io.write(sec.bytes)
          end
        end
        while (rodata_io.pos % 16) != 0
          rodata_io.write_byte(0_u8)
        end
        rodata_slice = Bytes.new(rodata_io.pos)
        rodata_io.to_slice.copy_to(rodata_slice)

        data_vaddr = ((rodata_vaddr &+ rodata_slice.size.to_u32 &+ 0xFFF_u32) & ~0xFFF_u32)

        # Assemble `.data`: fixed Citrine header + optional VAG payload + live C `.data*` + `.init_array`
        data_io = IO::Memory.new
        data_io.write_bytes(0x70000000_u32, IO::ByteFormat::LittleEndian) # g_spram_base
        data_io.write_bytes(0x00000000_u32, IO::ByteFormat::LittleEndian) # g_citrine_vm

        vag_transfer_size = 0
        if has_audio && vag_bytes && !vag_bytes.empty?
          data_io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
          data_io.write(vag_bytes)
          pad = (16 - (vag_bytes.size % 16)) % 16
          pad.times { data_io.write_byte(0_u8) }
          vag_transfer_size = vag_bytes.size + pad
        end

        active_objs.each do |obj|
          obj.sections.each do |sec|
            next unless sec.live && sec.category == SecCategory::Data
            al = ::Math.max(sec.align.to_i32, 4)
            while (data_io.pos % al) != 0
              data_io.write_byte(0_u8)
            end
            sec.seg_offset = data_io.pos.to_i32
            sec.final_vaddr = data_vaddr &+ data_io.pos.to_u32
            data_io.write(sec.bytes)
          end
        end

        # Place `.init_array` / `.ctors` contiguous 32-bit function pointer table at the end of `.data`
        init_array_vaddr = 0_u32
        init_array_bytes = 0
        active_objs.each do |obj|
          obj.sections.each do |sec|
            next unless sec.live && sec.category == SecCategory::InitArray && sec.bytes.size >= 4
            while (data_io.pos % 4) != 0
              data_io.write_byte(0_u8)
            end
            if init_array_vaddr == 0_u32
              init_array_vaddr = data_vaddr &+ data_io.pos.to_u32
            end
            sec.seg_offset = data_io.pos.to_i32
            sec.final_vaddr = data_vaddr &+ data_io.pos.to_u32
            data_io.write(sec.bytes)
            init_array_bytes += sec.bytes.size
          end
        end

        while (data_io.pos % 16) != 0
          data_io.write_byte(0_u8)
        end
        data_slice = Bytes.new(data_io.pos)
        data_io.to_slice.copy_to(data_slice)

        # Layout isolated non-GC `.c_bss` immediately after `.data` (`< 0x00800000` GIF DMA boundary)
        c_bss_vaddr = (data_vaddr &+ data_slice.size.to_u32 &+ 15_u32) & ~15_u32
        bss_cursor = 0_u32

        active_objs.each do |obj|
          obj.sections.each do |sec|
            next unless sec.live && sec.category == SecCategory::Bss && sec.size > 0_u32
            al = ::Math.max(sec.align, 4_u32)
            bss_cursor = (bss_cursor &+ al &- 1_u32) & ~(al &- 1_u32)
            sec.seg_offset = bss_cursor.to_i32
            sec.final_vaddr = c_bss_vaddr &+ bss_cursor
            bss_cursor &+= sec.size
          end
        end

        common_defs.each_value do |cd|
          next unless cd.live && cd.size > 0_u32
          al = ::Math.max(cd.align, 4_u32)
          bss_cursor = (bss_cursor &+ al &- 1_u32) & ~(al &- 1_u32)
          cd.final_vaddr = c_bss_vaddr &+ bss_cursor
          bss_cursor &+= cd.size
        end

        c_bss_size = (bss_cursor &+ 15_u32) & ~15_u32
        if c_bss_vaddr &+ c_bss_size > MM::RODATA_LIMIT
          raise CompileError.new(
            "Linked C/C++ .rodata + .data + .c_bss segments (ending at 0x#{(c_bss_vaddr &+ c_bss_size).to_s(16)}) exceed 0x00800000 PS2 GIF DMA boundary"
          )
        end

        plan = LinkPlan.new(
          active: true,
          active_objs: active_objs,
          global_defs: global_defs,
          common_defs: common_defs,
          export_names: export_names,
          needed_shims: needed_shims,
          weak_undefs: weak_undefs,
          referenced_exports: referenced_exports
        )
        plan.rodata_bytes = rodata_slice
        plan.data_bytes = data_slice
        plan.data_vaddr = data_vaddr
        plan.c_bss_vaddr = c_bss_vaddr
        plan.c_bss_size = c_bss_size
        plan.init_array_vaddr = init_array_vaddr
        plan.init_array_count = init_array_bytes // 4
        plan.vag_transfer_size = vag_transfer_size
        plan
      end

      # Parses a GNU / BSD `ar` archive (`.a`) into candidate `ObjUnit`s.
      def self.parse_ar_archive(bytes : Bytes, archive_path : String, out_units : Array(ObjUnit))
        pos = 8 # skip "!<arch>\n"
        gnu_strtab = Bytes.empty

        while pos + 60 <= bytes.size
          pos += 1 if (pos & 1) == 1
          break if pos + 60 > bytes.size

          raw_name = String.new(bytes[pos, 16]).rstrip(' ')
          size_str = String.new(bytes[pos + 48, 10]).strip
          mem_size = size_str.to_i32? || 0
          break if mem_size < 0 || pos + 60 + mem_size > bytes.size

          payload_off = pos + 60
          payload_len = mem_size
          pos = payload_off + mem_size

          if raw_name == "/" || raw_name == "/SYM64/" || raw_name == "__.SYMDEF" || raw_name == "__.SYMDEF SORTED"
            next
          elsif raw_name == "//"
            gnu_strtab = bytes[payload_off, payload_len]
            next
          end

          member_name = raw_name
          if raw_name.starts_with?("#1/")
            if nlen = raw_name[3..].to_i32?
              if nlen > 0 && nlen <= payload_len
                member_name = String.new(bytes[payload_off, nlen]).rstrip('\0')
                payload_off += nlen
                payload_len -= nlen
              end
            end
          elsif raw_name.starts_with?("/") && gnu_strtab.size > 0
            if noff = raw_name[1..].to_i32?
              if noff >= 0 && noff < gnu_strtab.size
                end_i = noff
                while end_i < gnu_strtab.size && gnu_strtab[end_i] != 0x2F_u8 && gnu_strtab[end_i] != 0x0A_u8 && gnu_strtab[end_i] != 0_u8
                  end_i += 1
                end
                member_name = String.new(gnu_strtab[noff, end_i - noff])
              end
            end
          else
            member_name = raw_name.rstrip('/')
          end

          next unless payload_len >= 52
          slice = bytes[payload_off, payload_len]
          if slice[0] == 0x7F_u8 && slice[1] == 0x45_u8 && slice[2] == 0x4C_u8 && slice[3] == 0x46_u8
            out_units << parse_elf_object(slice, "#{archive_path}(#{member_name})")
          end
        end
      end

      # Parses a 32-bit Little-Endian MIPS (`ELF32 EM_MIPS ET_REL`) `.o` buffer.
      def self.parse_elf_object(bytes : Bytes, origin : String) : ObjUnit
        if bytes.size < 52 || bytes[0] != 0x7F_u8 || bytes[1] != 0x45_u8 || bytes[2] != 0x4C_u8 || bytes[3] != 0x46_u8
          raise CompileError.new("Invalid ELF header in '#{origin}'")
        end
        if bytes[4] != 1_u8 || bytes[5] != 1_u8
          raise CompileError.new("Expected 32-bit Little-Endian ELF object in '#{origin}' (got class=#{bytes[4]}, data=#{bytes[5]})")
        end

        e_type = u16_le(bytes, 16)
        e_machine = u16_le(bytes, 18)
        if e_type != ET_REL || e_machine != EM_MIPS
          raise CompileError.new("Expected relocatable MIPS ELF object (ET_REL/EM_MIPS) in '#{origin}' (got type=#{e_type}, machine=#{e_machine})")
        end

        e_shoff = u32_le(bytes, 32).to_i32
        e_shentsize = u16_le(bytes, 46).to_i32
        e_shnum = u16_le(bytes, 48).to_i32
        e_shstrndx = u16_le(bytes, 50).to_i32

        if e_shoff <= 0 || e_shentsize < 40 || e_shnum <= 0 || (e_shoff + e_shnum * e_shentsize) > bytes.size
          raise CompileError.new("Corrupt ELF section header table in '#{origin}'")
        end

        shstr_tab = Bytes.empty
        if e_shstrndx >= 0 && e_shstrndx < e_shnum
          sh_str_hdr = e_shoff + e_shstrndx * e_shentsize
          str_off = u32_le(bytes, sh_str_hdr + 16).to_i32
          str_sz = u32_le(bytes, sh_str_hdr + 20).to_i32
          if str_off >= 0 && str_sz >= 0 && str_off + str_sz <= bytes.size
            shstr_tab = bytes[str_off, str_sz]
          end
        end

        sections = Array(ObjSection).new(e_shnum)
        symtab_hdr_idx = -1
        rel_sec_indices = [] of Int32

        e_shnum.times do |idx|
          hdr = e_shoff + idx * e_shentsize
          name_off = u32_le(bytes, hdr).to_i32
          sh_type = u32_le(bytes, hdr + 4)
          sh_flags = u32_le(bytes, hdr + 8)
          sh_offset = u32_le(bytes, hdr + 16).to_i32
          sh_size = u32_le(bytes, hdr + 20)
          sh_align = u32_le(bytes, hdr + 32)
          sh_align = 1_u32 if sh_align == 0_u32

          sname = read_cstr(shstr_tab, name_off)
          symtab_hdr_idx = idx if sh_type == SHT_SYMTAB
          rel_sec_indices << idx if sh_type == SHT_REL || sh_type == SHT_RELA

          cat = classify_section(sname, sh_type, sh_flags)
          sec_bytes = if cat == SecCategory::Ignore || cat == SecCategory::Bss || sh_type == SHT_NOBITS || sh_size == 0_u32
                        Bytes.empty
                      else
                        if sh_offset < 0 || sh_offset + sh_size.to_i32 > bytes.size
                          raise CompileError.new("Section '#{sname}' out of bounds in '#{origin}'")
                        end
                        copy = Bytes.new(sh_size.to_i32)
                        bytes[sh_offset, sh_size.to_i32].copy_to(copy)
                        copy
                      end

          sections << ObjSection.new(idx, sname, cat, sh_type, sh_flags, sh_align, sh_size, sec_bytes)
        end

        # Parse `.symtab`
        symbols = [] of ObjSymbol
        if symtab_hdr_idx >= 0
          sh_hdr = e_shoff + symtab_hdr_idx * e_shentsize
          sym_off = u32_le(bytes, sh_hdr + 16).to_i32
          sym_sz = u32_le(bytes, sh_hdr + 20).to_i32
          str_sec_idx = u32_le(bytes, sh_hdr + 24).to_i32
          ent_sz = u32_le(bytes, sh_hdr + 36).to_i32
          ent_sz = 16 if ent_sz <= 0

          sym_strtab = Bytes.empty
          if str_sec_idx >= 0 && str_sec_idx < e_shnum
            st_hdr = e_shoff + str_sec_idx * e_shentsize
            st_off = u32_le(bytes, st_hdr + 16).to_i32
            st_sz = u32_le(bytes, st_hdr + 20).to_i32
            if st_off >= 0 && st_sz >= 0 && st_off + st_sz <= bytes.size
              sym_strtab = bytes[st_off, st_sz]
            end
          end

          count = sym_sz // ent_sz
          count.times do |si|
            soff = sym_off + si * ent_sz
            break if soff + 16 > bytes.size
            st_name = u32_le(bytes, soff).to_i32
            st_val = u32_le(bytes, soff + 4)
            st_size = u32_le(bytes, soff + 8)
            st_info = bytes[soff + 12]
            st_shndx = u16_le(bytes, soff + 14)
            symbols << ObjSymbol.new(
              name: read_cstr(sym_strtab, st_name),
              value: st_val,
              size: st_size,
              bind: st_info >> 4,
              sym_type: st_info & 0xF_u8,
              shndx: st_shndx
            )
          end
        end

        # Parse `SHT_REL` and `SHT_RELA` sections
        rel_sec_indices.each do |r_idx|
          rhdr = e_shoff + r_idx * e_shentsize
          r_type_sec = u32_le(bytes, rhdr + 4)
          r_off = u32_le(bytes, rhdr + 16).to_i32
          r_sz = u32_le(bytes, rhdr + 20).to_i32
          target_sec_idx = u32_le(bytes, rhdr + 28).to_i32
          next unless target_sec_idx >= 0 && target_sec_idx < sections.size

          target_sec = sections[target_sec_idx]
          next if target_sec.category == SecCategory::Ignore

          is_rela = (r_type_sec == SHT_RELA)
          stride = is_rela ? 12 : 8
          rcount = r_sz // stride
          rcount.times do |ri|
            eoff = r_off + ri * stride
            break if eoff + stride > bytes.size
            rel_offset = u32_le(bytes, eoff)
            rel_info = u32_le(bytes, eoff + 4)
            exp_add = is_rela ? u32_le(bytes, eoff + 8).to_i64.to_i32 : 0
            target_sec.relocs << ObjReloc.new(
              offset: rel_offset,
              sym_idx: rel_info >> 8,
              r_type: (rel_info & 0xFF_u32).to_u8,
              has_explicit_addend: is_rela,
              explicit_addend: exp_add
            )
          end
        end

        ObjUnit.new(origin, sections, symbols)
      end

      private def self.classify_section(name : String, sh_type : UInt32, sh_flags : UInt32) : SecCategory
        return SecCategory::Ignore if (sh_flags & SHF_ALLOC) == 0_u32
        return SecCategory::Ignore if sh_type >= 0x70000000_u32 || sh_type == SHT_NOTE
        return SecCategory::Ignore if name == ".reginfo" || name == ".MIPS.abiflags" || name == ".pdr" ||
                                      name.starts_with?(".eh_frame") || name.starts_with?(".comment") ||
                                      name.starts_with?(".note") || name.starts_with?(".debug")

        if sh_type == SHT_INIT_ARRAY || name.starts_with?(".init_array") || name.starts_with?(".ctors")
          SecCategory::InitArray
        elsif (sh_flags & SHF_EXECINSTR) != 0_u32
          SecCategory::Text
        elsif sh_type == SHT_NOBITS || name.starts_with?(".bss") || name.starts_with?(".sbss")
          SecCategory::Bss
        elsif (sh_flags & SHF_WRITE) != 0_u32
          SecCategory::Data
        else
          SecCategory::Rodata
        end
      end

      private def self.u16_le(bytes : Bytes, off : Int32) : UInt16
        bytes[off].to_u16 | (bytes[off + 1].to_u16 << 8)
      end

      private def self.u32_le(bytes : Bytes, off : Int32) : UInt32
        bytes[off].to_u32 | (bytes[off + 1].to_u32 << 8) | (bytes[off + 2].to_u32 << 16) | (bytes[off + 3].to_u32 << 24)
      end

      private def self.read_cstr(tab : Bytes, off : Int32) : String
        return "" if off < 0 || off >= tab.size
        end_i = off
        while end_i < tab.size && tab[end_i] != 0_u8
          end_i += 1
        end
        String.new(tab[off, end_i - off])
      end
    end
  end
end
