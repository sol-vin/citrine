require "io/memory"
require "../parser/dsl_parser"
require "../compiler/bytecode_compiler"
require "../runtime/memory_map"
require "../mips/mips_emitter"
require "./program_profile"
require "./rodata_segment_builder"
require "./runtime_subroutines"
require "./mips_compiler"

module Citrine
  module ISO
    # Compiles a standalone Citrine source file (`overlay.cr`) into a dynamically
    # loadable PlayStation 2 MIPS R5900 code overlay binary (`COV1`).
    #
    # Layout of a `.OVL` (`COV1`) file on disc:
    # - `[0x00 .. 0x3F]` : 64-byte `COV1` header (loaded directly into `0x002C0000`)
    # - `[0x40 .. +text]`: 16B-aligned `.ovl_text` MIPS R5900 code (loaded into `0x002C0040`)
    # - `[+rodata]`      : 16B-aligned `.ovl_rodata` constant pool (loaded into `0x00780000`)
    class OverlayBuilder
      alias MM = Citrine::Runtime::MemoryMap
      alias MipsEmitter = Citrine::MIPS::MipsEmitter
      include Citrine::MIPS

      ENTRY_NAMES = ["__ovl_init", "__ovl_step", "__ovl_draw", "__ovl_shutdown"]

      CORE_HOST_LABELS = Set{
        "frame_loop", "dma02_wait", "dma_reset", "debug_puts",
        "Citrine_CheckCanary", "Citrine_FrameRetreat", "Citrine_HeapAlloc",
      }

      record BuiltOverlay,
        id : UInt16,
        target_name : String,
        bytes : Bytes,
        text_bytes : Int32,
        rodata_bytes : Int32,
        bss_bytes : Int32,
        function_count : Int32

      def self.build(
        overlay_id : UInt16,
        target_name : String,
        source_path : String,
        host_labels : Hash(String, UInt32),
        release : Bool = false,
      ) : BuiltOverlay
        new.build(overlay_id, target_name, source_path, host_labels, release)
      end

      def build(
        overlay_id : UInt16,
        target_name : String,
        source_path : String,
        host_labels : Hash(String, UInt32),
        release : Bool = false,
      ) : BuiltOverlay
        unless File.exists?(source_path)
          raise "Overlay source file not found: #{source_path}"
        end

        # 1. Parse & compile Crystal source into CBC2 bytecode using isolated OVERLAY_BSS_BASE (0x003C0000)
        src = File.read(source_path)
        parser = Citrine::DslParser.new(filename: source_path)
        program = parser.parse(src)

        bc = Citrine::BytecodeCompiler.new(filename: source_path)
        bc.release_mode = release
        bc.class_prop_base = MM::OVERLAY_BSS_BASE
        cbc_bytes = bc.compile(program)

        raw_bss = (bc.class_prop_offsets.size * 4) + 64
        bss_bytes = ((raw_bss + 15) & ~15)
        max_bss = (MM::OVERLAY_BSS_SAFE_LIMIT - MM::OVERLAY_BSS_BASE).to_i32
        if bss_bytes > max_bss
          raise "Overlay #{target_name} .ovl_bss (#{bss_bytes} B) exceeds #{max_bss} B limit"
        end

        profile = ProgramProfile.from_cbc(cbc_bytes)

        # 2. Build .ovl_rodata at OVERLAY_RODATA_BASE (0x00780000)
        ovl_rodata = build_overlay_rodata(profile)

        # 3. Build .ovl_text at OVERLAY_TEXT_BASE (0x002C0040) linked strictly against resident host RuntimeSubroutines
        emitter = MipsEmitter.new(MM::OVERLAY_TEXT_BASE)
        host_labels.each do |lbl, vaddr|
          if RuntimeSubroutines::STUB_SET.includes?(lbl) || CORE_HOST_LABELS.includes?(lbl)
            emitter.labels[lbl] = vaddr
          end
        end

        mc = MipsCompiler.new
        mc.overlay_mode = true
        mc.extra_root_names = ENTRY_NAMES
        mc.load_cbc(cbc_bytes)

        main_idx = mc.main_fn_idx
        init_idx = mc.fns.index { |f| f.name == "__ovl_init" }
        step_idx = mc.fns.index { |f| f.name == "__ovl_step" }
        draw_idx = mc.fns.index { |f| f.name == "__ovl_draw" }
        shut_idx = mc.fns.index { |f| f.name == "__ovl_shutdown" }

        # Entry trampoline at 0x002C0040: executes fn___main__ (initializing top-level constants & @@class_vars)
        # and then invokes fn___ovl_init(seed) with seed in $r0!
        emitter.label("__ovl_entry_init")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(S1, 20, SP)
        emitter.move(S0, FP)
        emitter.lw(S1, 0, FP)
        if m_i = main_idx
          emitter.jal("fn_#{m_i}")
          emitter.nop
        end
        if i_i = init_idx
          emitter.move(FP, S0)
          emitter.sw(S1, 0, FP)
          emitter.jal("fn_#{i_i}")
          emitter.nop
        else
          emitter.ori(V0, ZERO, 1)
        end
        emitter.lw(S1, 20, SP)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        emitter.label("__ovl_noop")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        mc.compile_all(emitter, ovl_rodata)
        RuntimeSubroutines.emit_inline_asm(emitter, profile.inline_asm_words)

        unless emitter.labels.has_key?("citrine_func_table")
          emitter.label("citrine_func_table")
          emitter.jr(RA)
          emitter.nop
        end
        unless emitter.labels.has_key?("citrine_func_frame_bytes")
          emitter.label("citrine_func_frame_bytes")
          emitter.emit(256_u32)
        end

        aligned_text_bytes = ((emitter.words.size * 4) + 15) & ~15
        aligned_text_bytes = 64 if aligned_text_bytes < 64
        if aligned_text_bytes > MM::OVERLAY_TEXT_MAX_BYTES.to_i32
          raise "Overlay #{target_name} .ovl_text (#{aligned_text_bytes} B) exceeds #{MM::OVERLAY_TEXT_MAX_BYTES} B budget"
        end
        emitter.pad_to(aligned_text_bytes)
        emitter.resolve!
        text_slice = emitter.to_slice
        rodata_slice = ovl_rodata.data

        noop_vaddr = emitter.labels["__ovl_noop"]
        fn_init_vaddr = emitter.labels["__ovl_entry_init"]
        fn_step_vaddr = step_idx ? (emitter.labels["fn_#{step_idx}"]? || noop_vaddr) : noop_vaddr
        fn_draw_vaddr = draw_idx ? (emitter.labels["fn_#{draw_idx}"]? || noop_vaddr) : noop_vaddr
        fn_shut_vaddr = shut_idx ? (emitter.labels["fn_#{shut_idx}"]? || noop_vaddr) : noop_vaddr
        ftab_vaddr = emitter.labels["citrine_func_table"]
        fbytes_vaddr = emitter.labels["citrine_func_frame_bytes"]

        max_regs = 64
        [main_idx, init_idx, step_idx, draw_idx, shut_idx].compact.each do |fidx|
          r = mc.fns[fidx].num_regs.to_i32 + 8
          max_regs = r if r > max_regs
        end
        max_entry_bytes = (((max_regs * 4) + 15) & ~15).clamp(256, 16384)
        entry_frame_word = ((mc.fns.size.to_u32 & 0xFFFF_u32) << 16) | (max_entry_bytes.to_u32 & 0xFFFF_u32)

        checksum = compute_fnv1a_words(text_slice, rodata_slice)

        out_io = IO::Memory.new(64 + text_slice.size + rodata_slice.size)
        # 64-byte COV1 Header
        out_io.write_bytes(MM::OVERLAY_HDR_MAGIC, IO::ByteFormat::LittleEndian)    # +0x00 magic "COV1"
        out_io.write_bytes(overlay_id.to_u32, IO::ByteFormat::LittleEndian)        # +0x04 active_id
        out_io.write_bytes(MM::OVERLAY_TEXT_BASE, IO::ByteFormat::LittleEndian)    # +0x08 text_vaddr
        out_io.write_bytes(text_slice.size.to_u32, IO::ByteFormat::LittleEndian)   # +0x0C text_bytes
        out_io.write_bytes(MM::OVERLAY_RODATA_BASE, IO::ByteFormat::LittleEndian)  # +0x10 rodata_vaddr
        out_io.write_bytes(rodata_slice.size.to_u32, IO::ByteFormat::LittleEndian) # +0x14 rodata_bytes
        out_io.write_bytes(bss_bytes.to_u32, IO::ByteFormat::LittleEndian)         # +0x18 bss_clear_bytes
        out_io.write_bytes(fn_init_vaddr, IO::ByteFormat::LittleEndian)            # +0x1C fn_init_vaddr
        out_io.write_bytes(fn_step_vaddr, IO::ByteFormat::LittleEndian)            # +0x20 fn_step_vaddr
        out_io.write_bytes(fn_draw_vaddr, IO::ByteFormat::LittleEndian)            # +0x24 fn_draw_vaddr
        out_io.write_bytes(fn_shut_vaddr, IO::ByteFormat::LittleEndian)            # +0x28 fn_shutdown_vaddr
        out_io.write_bytes(ftab_vaddr, IO::ByteFormat::LittleEndian)               # +0x2C func_table_vaddr
        out_io.write_bytes(fbytes_vaddr, IO::ByteFormat::LittleEndian)             # +0x30 frame_bytes_vaddr
        out_io.write_bytes(entry_frame_word, IO::ByteFormat::LittleEndian)         # +0x34 (fn_cnt<<16)|entry_bytes
        out_io.write_bytes(checksum, IO::ByteFormat::LittleEndian)                 # +0x38 crc32 / fnv1a_words
        out_io.write_bytes(MM::OVERLAY_HDR_CANARY, IO::ByteFormat::LittleEndian)   # +0x3C header_canary

        out_io.write(text_slice)
        out_io.write(rodata_slice)

        BuiltOverlay.new(
          id: overlay_id,
          target_name: target_name,
          bytes: out_io.to_slice,
          text_bytes: text_slice.size,
          rodata_bytes: rodata_slice.size,
          bss_bytes: bss_bytes,
          function_count: mc.fns.size
        )
      end

      private def build_overlay_rodata(profile : ProgramProfile) : RodataResult
        mem = IO::Memory.new
        const_str_addrs = Hash(Int32, UInt32).new
        dedup = Hash(String, UInt32).new

        profile.constants.each_with_index do |cm, idx|
          next unless cm.type == 6_u8
          if existing = dedup[cm.str_val]?
            const_str_addrs[idx] = existing
          else
            pad4 = (4 - (mem.size % 4)) % 4
            pad4.times { mem.write_byte(0_u8) }
            bytes = cm.str_val.to_slice
            mem.write_bytes(0x8000F005_u32, IO::ByteFormat::LittleEndian)
            mem.write_bytes(bytes.size.to_u32, IO::ByteFormat::LittleEndian)
            s_addr = MM::OVERLAY_RODATA_BASE + mem.size.to_u32
            mem.write(bytes)
            mem.write_byte(0_u8)
            dedup[cm.str_val] = s_addr
            const_str_addrs[idx] = s_addr
          end
        end

        if mem.size > 0
          pad16 = (16 - (mem.size % 16)) % 16
          pad16.times { mem.write_byte(0_u8) }
        end

        if mem.size > MM::OVERLAY_RODATA_MAX.to_i32
          raise "Overlay .ovl_rodata (#{mem.size} B) exceeds #{MM::OVERLAY_RODATA_MAX} B limit"
        end

        RodataResult.new(data: mem.to_slice, const_str_addrs: const_str_addrs)
      end

      def self.compute_fnv1a_words(text_slice : Bytes, rodata_slice : Bytes) : UInt32
        h = 0x811C9DC5_u32
        i = 0
        while i + 3 < text_slice.size
          w = IO::ByteFormat::LittleEndian.decode(UInt32, text_slice[i, 4])
          h = (h ^ w) &* 0x01000193_u32
          i += 4
        end
        j = 0
        while j + 3 < rodata_slice.size
          w = IO::ByteFormat::LittleEndian.decode(UInt32, rodata_slice[j, 4])
          h = (h ^ w) &* 0x01000193_u32
          j += 4
        end
        h
      end

      private def compute_fnv1a_words(text_slice : Bytes, rodata_slice : Bytes) : UInt32
        self.class.compute_fnv1a_words(text_slice, rodata_slice)
      end
    end
  end
end
