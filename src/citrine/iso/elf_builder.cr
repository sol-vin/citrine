require "../mips/mips_emitter"
require "./elf_writer"
require "./pad_runtime_payload"
require "./program_profile"
require "./rodata_segment_builder"
require "./text_segment_builder"
require "./c_abi_linker"
require "./runtime_subroutines"
require "./splash_screen_builder"

module Citrine
  alias VirtualInput = Citrine::ISO::VirtualInput

  # Constructs standard ELF executables bootable on PlayStation 2 (Emotion Engine R5900).
  # Complies with ELF32 MIPS little-endian specification.
  class ElfBuilder
    alias MipsEmitter = Citrine::MIPS::MipsEmitter
    alias VirtualInput = Citrine::ISO::VirtualInput
    include Citrine::MIPS
    include Citrine::ISO

    alias SymbolEntry = ElfWriter::SymbolDef
    STT_FUNC   = ElfWriter::STT_FUNC
    STB_GLOBAL = ElfWriter::STB_GLOBAL
    STT_OBJECT = ElfWriter::STT_OBJECT

    RODATA_VADDR = 0x00500000_u32
    SPLASH_VADDR = 0x002C0000_u32

    getter has_audio : Bool = false
    getter has_button_checks : Bool = false
    getter is_inline_assembly : Bool = false
    getter inline_asm_words : Array(UInt32) = [] of UInt32
    getter host_labels : Hash(String, UInt32) = Hash(String, UInt32).new

    @@last_host_labels : Hash(String, UInt32) = Hash(String, UInt32).new

    def self.last_host_labels : Hash(String, UInt32)
      @@last_host_labels
    end

    def self.build_default_runner_elf(
      cbc_bytes : Bytes? = nil,
      input_schedule : Array(VirtualInput) = [] of VirtualInput,
      vag_bytes : Bytes? = nil,
      vag_tracks : Array(Bytes) = [] of Bytes,
      boot_screen : Bool? = nil,
    ) : Bytes
      builder = new
      builder.generate(cbc_bytes, input_schedule, vag_bytes, vag_tracks, boot_screen)
    end

    def generate(
      cbc_bytes : Bytes? = nil,
      input_schedule : Array(VirtualInput) = [] of VirtualInput,
      vag_bytes : Bytes? = nil,
      vag_tracks : Array(Bytes) = [] of Bytes,
      boot_screen : Bool? = nil,
    ) : Bytes
      profile = ProgramProfile.from_cbc(cbc_bytes)
      if !boot_screen.nil?
        profile.boot_screen = boot_screen
      elsif !input_schedule.empty?
        profile.boot_screen = false
      end

      has_startup_audio = profile.boot_screen && (File.exists?("startup.wav") || File.exists?(File.join(Dir.current, "startup.wav")))
      @has_audio = profile.has_audio || !vag_tracks.empty? || (vag_bytes.try(&.empty?) == false) || has_startup_audio
      profile.has_audio = @has_audio
      profile.num_tracks = !vag_tracks.empty? ? vag_tracks.size : 1
      @has_button_checks = profile.has_button_checks
      @is_inline_assembly = profile.is_inline_assembly
      @inline_asm_words = profile.inline_asm_words

      # 1. Build .rodata Segment & link C/C++ ELF32 EM_MIPS objects/archives
      rodata = RodataSegmentBuilder.build(profile, input_schedule)
      c_plan = CAbiLinker.prepare(profile, rodata.data, @has_audio, vag_bytes, RODATA_VADDR)

      # 2. Build .text Segment (link full RuntimeSubroutines table if host dynamically mounts COV1 code overlays)
      keep_stubs = (profile.has_overlays || !DiscManifest.current.overlays.empty?) ? true : nil
      text_data, emitter, compiler = TextSegmentBuilder.build(profile, rodata, cbc_bytes, keep_all_stubs: keep_stubs, c_plan: c_plan)
      @host_labels = emitter.labels.dup
      @@last_host_labels = @host_labels

      # 3. Finalized .rodata & .data Segments (relocated by CAbiLinker inside TextSegmentBuilder)
      final_rodata_data = c_plan.rodata_bytes
      data_data = c_plan.data_bytes
      vag_transfer_size = c_plan.vag_transfer_size

      # 4. Symbol Table Layout (sorted by emitted virtual address with exact MIPS byte spans)
      text_end_addr = 0x00100000_u32 + (emitter.words.size.to_u32 * 4)
      raw_text_syms = [] of Tuple(String, UInt32)
      seen_sym_names = Set(String).new
      ["_start", "main", "frame_loop", "dma02_wait", "dma_reset", "debug_puts", "Citrine_CheckCanary", "Citrine_FrameRetreat", "Citrine_HeapAlloc"].each do |core_sym|
        if addr = emitter.labels[core_sym]?
          raw_text_syms << {core_sym, addr}
          seen_sym_names << core_sym
        end
      end
      RuntimeSubroutines::STUB_NAMES.each do |sname|
        if addr = emitter.labels[sname]?
          raw_text_syms << {sname, addr}
          seen_sym_names << sname
        end
      end
      ["Citrine_FixedDiv16", "Citrine_EncodeAdpcmBlocks"].each do |sname|
        if addr = emitter.labels[sname]?
          raw_text_syms << {sname, addr}
          seen_sym_names << sname
        end
      end
      if comp = compiler
        comp.fns.each_with_index do |f, i|
          if addr = emitter.labels["fn_#{i}"]?
            raw_text_syms << {f.name, addr}
            seen_sym_names << f.name
          end
        end
      end

      extra_c_data_syms = [] of SymbolEntry
      c_plan.collect_elf_symbols(raw_text_syms, extra_c_data_syms, seen_sym_names)

      profile.c_exports.each do |exp|
        if (addr = emitter.labels["cexp_#{exp.c_symbol}"]?) && !seen_sym_names.includes?(exp.c_symbol)
          raw_text_syms << {exp.c_symbol, addr}
          seen_sym_names << exp.c_symbol
        end
      end

      emitter.labels.each do |lname, laddr|
        if lname.starts_with?("cshim_")
          csym = lname[6..]
          if !csym.empty? && !seen_sym_names.includes?(csym)
            raw_text_syms << {csym, laddr}
            seen_sym_names << csym
          end
        end
      end

      raw_text_syms.sort_by! { |(_, addr)| addr }

      symbols = Array(SymbolEntry).new(raw_text_syms.size + extra_c_data_syms.size + 16)
      raw_text_syms.each_with_index do |(sym_name, sym_addr), idx|
        next_addr = (idx + 1 < raw_text_syms.size) ? raw_text_syms[idx + 1][1] : text_end_addr
        sym_len = next_addr > sym_addr ? (next_addr - sym_addr) : 4_u32
        symbols << SymbolEntry.new(sym_name, sym_addr, sym_len, STT_FUNC, STB_GLOBAL, 1_u16)
      end
      symbols.concat(extra_c_data_syms)

      symbols << SymbolEntry.new("citrine_pad_init", PadRuntimePayload::INIT_ENTRY, 16_u32, STT_FUNC, STB_GLOBAL, 3_u16)
      symbols << SymbolEntry.new("citrine_pad_poll", PadRuntimePayload::POLL_ENTRY, 16_u32, STT_FUNC, STB_GLOBAL, 3_u16)
      symbols << SymbolEntry.new("citrine_sound_play", PadRuntimePayload::SOUND_PLAY_ENTRY, 16_u32, STT_FUNC, STB_GLOBAL, 3_u16)
      symbols << SymbolEntry.new("citrine_sound_stop", PadRuntimePayload::SOUND_STOP_ENTRY, 16_u32, STT_FUNC, STB_GLOBAL, 3_u16)
      symbols << SymbolEntry.new("g_bss_class_props", Runtime::MemoryMap::CLASS_PROP_BASE, 4_u32, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_citrine_vm", 0x002A0004_u32, 512_u32, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_periph_bss", Runtime::MemoryMap::PERIPH_BSS_BASE, 49152_u32, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_mark_stack", Runtime::MemoryMap::MARK_STACK_BASE, Runtime::MemoryMap::MARK_STACK_LIMIT - Runtime::MemoryMap::MARK_STACK_BASE, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_scratch_pool", Runtime::MemoryMap::SCRATCH_BASE, Runtime::MemoryMap::SCRATCH_SAFE_LIMIT - Runtime::MemoryMap::SCRATCH_BASE, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_scratch_canary", Runtime::MemoryMap::SCRATCH_CANARY_ADDR, 16_u32, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_gif_dma_ring", Runtime::MemoryMap::GIF_DMA_PHYS_BASE, Runtime::MemoryMap::GIF_DMA_PHYS_LIMIT - Runtime::MemoryMap::GIF_DMA_PHYS_BASE, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_managed_heap", Runtime::MemoryMap::HEAP_BASE, Runtime::MemoryMap::HEAP_LIMIT - Runtime::MemoryMap::HEAP_BASE, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_vreg_overflow", Runtime::MemoryMap::REG_OVERFLOW_BASE, Runtime::MemoryMap::REG_OVERFLOW_LIMIT - Runtime::MemoryMap::REG_OVERFLOW_BASE, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_fiber_slots", Runtime::MemoryMap::FIBER_SLOTS_BASE, Runtime::MemoryMap::FIBER_SLOTS_LIMIT - Runtime::MemoryMap::FIBER_SLOTS_BASE, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_main_stack", Runtime::MemoryMap::MAIN_STACK_BOTTOM, Runtime::MemoryMap::RDRAM_LIMIT - Runtime::MemoryMap::MAIN_STACK_BOTTOM, STT_OBJECT, STB_GLOBAL, 2_u16)
      symbols << SymbolEntry.new("g_spram_base", Runtime::MemoryMap::SPRAM_BASE, Runtime::MemoryMap::SPRAM_SIZE, STT_OBJECT, STB_GLOBAL, 5_u16)

      vag_slice = vag_bytes
      if @has_audio && vag_slice && !vag_slice.empty?
        data_vaddr = ((RODATA_VADDR + final_rodata_data.size.to_u32 + 0xFFF) & ~0xFFF_u32)
        symbols << SymbolEntry.new("g_audio_theme_vag", data_vaddr + 16_u32, vag_transfer_size.to_u32, STT_OBJECT, STB_GLOBAL, 4_u16)
      end

      if !@inline_asm_words.empty? && emitter.labels.has_key?("Citrine_InlineAsm_Block")
        symbols << SymbolEntry.new("Citrine_InlineAsm_Block", emitter.labels["Citrine_InlineAsm_Block"], (@inline_asm_words.size.to_u32 * 4) + 8, STT_FUNC, STB_GLOBAL, 1_u16)
      end

      splash_payload = profile.boot_screen ? SplashScreenBuilder.build_packet : nil

      ElfWriter.write(
        text_data,
        final_rodata_data,
        data_data,
        symbols,
        0x00100000_u32,
        rodata_vaddr: RODATA_VADDR,
        splash_payload: splash_payload,
        splash_vaddr: SPLASH_VADDR,
        c_bss_size: c_plan.c_bss_size
      )
    end

    def build_headless_elf(boot_messages : Array(String) = [] of String) : Bytes
      emitter = MipsEmitter.new
      emitter.lui(SP, 0x01FF)
      emitter.ori(SP, SP, 0xFFF0)
      emitter.label("headless_loop")
      emitter.jump("headless_loop")
      emitter.nop

      text_slice = emitter.to_slice
      symbols = [
        SymbolEntry.new("_start", 0x00100000_u32, 8_u32, STT_FUNC, STB_GLOBAL, 1_u16),
        SymbolEntry.new("main", 0x00100000_u32, text_slice.size.to_u32, STT_FUNC, STB_GLOBAL, 1_u16),
      ]
      ElfWriter.write(text_slice, Bytes.empty, Bytes.empty, symbols, 0x00100000_u32, nil, rodata_vaddr: RODATA_VADDR)
    end
  end
end
