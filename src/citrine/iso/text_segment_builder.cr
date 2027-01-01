require "../mips/mips_emitter"
require "../runtime/memory_map"
require "./program_profile"
require "./rodata_segment_builder"
require "./runtime_subroutines"
require "./pad_runtime_payload"
require "./mips_compiler"
require "./c_abi_linker"
require "./splash_screen_builder"

module Citrine
  module ISO
    # Builds the PlayStation 2 MIPS R5900 `.text` segment with fixed-point
    # link-time dead subroutine tree-shaking so active code stays L1 I-Cache friendly.
    class TextSegmentBuilder
      alias MipsEmitter = Citrine::MIPS::MipsEmitter
      alias MemoryMap = Citrine::Runtime::MemoryMap
      include Citrine::MIPS

      TEXT_MIN_SIZE     = 16384_u32
      SPLASH_VADDR      = MemoryMap::SPLASH_VADDR
      SCRATCH_BASE      = MemoryMap::SCRATCH_BASE
      HEAP_BASE         = MemoryMap::HEAP_BASE
      REG_OVERFLOW_BASE = MemoryMap::REG_OVERFLOW_BASE

      getter profile : ProgramProfile
      getter rodata : RodataResult
      getter mips_compiler : MipsCompiler? = nil
      getter c_plan : CAbiLinker::LinkPlan? = nil
      getter active_code_bytes : Int32 = 0
      property keep_all_stubs : Bool

      def self.build(profile : ProgramProfile, rodata : RodataResult, keep_all_stubs : Bool = true) : Tuple(Bytes, MipsEmitter)
        builder = new(profile, rodata, nil, keep_all_stubs: keep_all_stubs)
        builder.build
      end

      def self.build(
        profile : ProgramProfile,
        rodata : RodataResult,
        cbc_bytes : Bytes?,
        keep_all_stubs : Bool? = nil,
        c_plan : CAbiLinker::LinkPlan? = nil,
      ) : Tuple(Bytes, MipsEmitter, MipsCompiler?)
        effective_keep = keep_all_stubs.nil? ? cbc_bytes.nil? : keep_all_stubs
        builder = new(profile, rodata, cbc_bytes, keep_all_stubs: effective_keep, c_plan: c_plan)
        bytes, emitter = builder.build
        {bytes, emitter, builder.mips_compiler}
      end

      def initialize(
        @profile : ProgramProfile,
        @rodata : RodataResult,
        @cbc_bytes : Bytes? = nil,
        @keep_all_stubs : Bool = false,
        @c_plan : CAbiLinker::LinkPlan? = nil,
      )
        if bytes = @cbc_bytes
          compiler = MipsCompiler.new
          compiler.profile = @profile
          compiler.c_link_plan = @c_plan
          compiler.release_mode = @profile.release_mode
          compiler.load_cbc(bytes)
          @mips_compiler = compiler
        end
      end

      def build : Tuple(Bytes, MipsEmitter)
        emitter = MipsEmitter.new

        # -------------------------------------------------------------
        # 1. Entry Point: _start
        # -------------------------------------------------------------
        emitter.label("_start")
        emitter.lui(SP, (MemoryMap::MAIN_STACK_TOP >> 16).to_i32)
        emitter.ori(SP, SP, (MemoryMap::MAIN_STACK_TOP & 0xFFFF).to_i32)

        # Zero 16 KB Scratchpad RAM (0x70000000..0x70003FFF) via 128-bit SQ
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.ori(T1, ZERO, 256)
        emitter.label("spram_clear_loop")
        emitter.sq(ZERO, 0, T0)
        emitter.sq(ZERO, 16, T0)
        emitter.sq(ZERO, 32, T0)
        emitter.sq(ZERO, 48, T0)
        emitter.addiu(T0, T0, 64)
        emitter.addiu(T1, T1, -1)
        emitter.bnez(T1, "spram_clear_loop")
        emitter.nop

        # Clear static class property & peripheral BSS region (0x002A0000..0x002BFFFF, 128 KB)
        emitter.lui(T0, (MemoryMap::CLASS_PROP_BASE >> 16).to_i32)
        emitter.ori(T1, ZERO, 2048)
        emitter.label("bss_clear_loop")
        emitter.sq(ZERO, 0, T0)
        emitter.sq(ZERO, 16, T0)
        emitter.sq(ZERO, 32, T0)
        emitter.sq(ZERO, 48, T0)
        emitter.addiu(T0, T0, 64)
        emitter.addiu(T1, T1, -1)
        emitter.bnez(T1, "bss_clear_loop")
        emitter.nop

        # Clear isolated non-GC C/C++ `.c_bss` region when linked C/C++ globals are present
        if (cp = @c_plan) && cp.c_bss_size > 0_u32
          emitter.li(T0, cp.c_bss_vaddr)
          emitter.li(T1, cp.c_bss_size // 16_u32)
          emitter.label("c_bss_clear_loop")
          emitter.sq(ZERO, 0, T0)
          emitter.addiu(T0, T0, 16)
          emitter.addiu(T1, T1, -1)
          emitter.bnez(T1, "c_bss_clear_loop")
          emitter.nop
        end

        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)

        # Write SPRAM Primary Canary (0xDEADBEEF), Mid-Canary (0xCAFEBABE), End-Canary (0xDEADC0DE),
        # Tier-1 Scratch/Pad Boundary Canary (0xC1725C2A at 0x0047FFF0),
        # and Main EE Stack Bottom Canary (0xBEEFCAFE at 0x01F00000)
        emitter.li(T1, MemoryMap::PRIMARY_CANARY_MAGIC)
        emitter.sw(T1, MemoryMap::SPRAM_PRIMARY_CANARY, T0)
        emitter.li(T1, MemoryMap::MID_CANARY_MAGIC)
        emitter.sw(T1, MemoryMap::SPRAM_MID_CANARY, T0)
        emitter.li(T1, MemoryMap::END_CANARY_MAGIC)
        emitter.sw(T1, MemoryMap::SPRAM_END_CANARY, T0)
        emitter.lui(T2, (MemoryMap::SCRATCH_LIMIT >> 16).to_i32)
        emitter.li(T1, MemoryMap::SCRATCH_CANARY_MAGIC)
        emitter.sw(T1, -16, T2)
        emitter.lui(T2, (MemoryMap::MAIN_STACK_BOTTOM >> 16).to_i32)
        emitter.li(T1, MemoryMap::STACK_CANARY_MAGIC)
        emitter.sw(T1, 0, T2)

        # Initialize Memory Tier & GC Control Pointers in SPRAM
        emitter.lui(T1, 0x0008) # 512 KB initial GC threshold
        emitter.sw(T1, MemoryMap::SPRAM_GC_THRESHOLD, T0)
        emitter.lui(T1, MemoryMap::SPRAM_UPPER16)
        emitter.ori(T1, T1, 0x0800)
        emitter.sw(T1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
        emitter.lui(T1, (HEAP_BASE >> 16).to_i32)
        emitter.sw(T1, MemoryMap::SPRAM_HEAP_TOP, T0)
        emitter.lui(T1, (SCRATCH_BASE >> 16).to_i32)
        emitter.sw(T1, MemoryMap::SPRAM_SCRATCH_PTR, T0)
        emitter.lui(T1, (REG_OVERFLOW_BASE >> 16).to_i32)
        emitter.sw(T1, MemoryMap::SPRAM_OVERFLOW_PTR, T0)

        # Initialize fiber scheduler state
        emitter.sw(ZERO, MemoryMap::SPRAM_FIBER_COUNT, T0)
        emitter.li(T1, -1)
        emitter.sw(T1, MemoryMap::SPRAM_CURRENT_FIBER, T0)

        # Neutral DualShock 2 analog sticks (0x80808080)
        emitter.lui(T1, 0x8080)
        emitter.ori(T1, T1, 0x8080)
        emitter.sw(T1, MemoryMap::SPRAM_ANALOG_NEUTRAL, T0)

        # Enable COP1 FPU (CU1 = bit 29) and COP2 VU0 Macro Mode (CU2 = bit 30) in COP0 Status (0x60000000)
        emitter.emit((0x10_u32 << 26) | (0_u32 << 21) | (8_u32 << 16) | (12_u32 << 11))
        emitter.lui(T1, 0x6000)
        emitter.or_(T0, T0, T1)
        emitter.emit((0x10_u32 << 26) | (4_u32 << 21) | (8_u32 << 16) | (12_u32 << 11))
        emitter.nop

        # Initialize DualShock 2 Pad Driver & Sound Driver in IOP
        emitter.li(T9, PadRuntimePayload::INIT_ENTRY)
        emitter.jalr(T9)
        emitter.nop

        if @profile.has_audio && !@profile.boot_screen
          emitter.li(A0, 0x10F0)
          emitter.li(T9, PadRuntimePayload::SOUND_PLAY_ENTRY)
          emitter.jalr(T9)
          emitter.nop
        end

        emitter.call("dma_reset")

        # -------------------------------------------------------------
        # 2. Main Entry Point: Hardware GS Initialization
        # -------------------------------------------------------------
        emitter.label("main")

        emitter.lui(T0, 0x1200)
        emitter.ori(T0, T0, 0x1000)
        emitter.ori(T1, ZERO, 0x0100)
        emitter.sd(T1, 0, T0)

        emitter.ori(A0, ZERO, 0xFF00)
        emitter.ori(V1, ZERO, 0x71)
        emitter.syscall_inst
        emitter.nop

        # GsSetCrt(interlace = 0 [NONINTERLACED], mode = 0x50 [EDTV 480p Progressive], ffmd = 0 [FRAME])
        emitter.move(A0, ZERO)
        emitter.ori(A1, ZERO, 0x0050)
        emitter.move(A2, ZERO)
        emitter.ori(V1, ZERO, 2)
        emitter.syscall_inst
        emitter.nop

        emitter.lui(T0, 0x1200)
        emitter.ori(T1, ZERO, 0xFF65)
        emitter.sd(T1, 0, T0)
        emitter.ori(T1, ZERO, 0x1400)
        emitter.sd(T1, 0x70, T0)
        emitter.sd(T1, 0x90, T0)
        # DISPLAY1/2 = 0x001bf4ff_008230e8 (640x448 EDTV 480p Progressive: MAGH=1, DW=1279, DH=447, DX=232, DY=35)
        emitter.lui(T1, 0x001b)
        emitter.ori(T1, T1, 0xf4ff)
        emitter.dsll32(T1, T1, 0)
        emitter.lui(T2, 0x0082)
        emitter.ori(T2, T2, 0x30e8)
        emitter.or_(T1, T1, T2)
        emitter.sd(T1, 0x80, T0)
        emitter.sd(T1, 0xa0, T0)
        emitter.sd(ZERO, 0xe0, T0)
        emitter.emit(0x0000000F_u32) # sync.l

        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.ori(T1, ZERO, 1)
        emitter.sw(T1, MemoryMap::SPRAM_TARGET_VBLANKS, T0)
        emitter.sw(ZERO, MemoryMap::SPRAM_VIDEO_MODE, T0)

        emitter.dma02_kick(@rodata.env_packet_addr, @rodata.env_packet_qwc)

        emitter.li(A0, @rodata.banner_addr)
        emitter.call("debug_puts")

        build_entropy = Random::Secure.rand(UInt32)
        build_entropy = 0x517cc1b7_u32 if build_entropy == 0_u32
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.li(T1, build_entropy)
        emitter.sw(T1, MemoryMap::SPRAM_ENTROPY_POOL, T0)

        has_startup_audio = File.exists?("startup.wav") || File.exists?(File.join(Dir.current, "startup.wav"))

        if @profile.boot_screen
          splash_qwc = (SplashScreenBuilder.build_packet.size // 16).to_i32
          emitter.dma02_kick(SPLASH_VADDR, splash_qwc)
          emitter.ori(S0, ZERO, 120)

          emitter.label("splash_loop")
          emitter.vsync_wait("spl")

          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.sw(ZERO, MemoryMap::SPRAM_PAD_BUTTONS, T0)
          emitter.sw(ZERO, 36, T0)
          emitter.li(T9, PadRuntimePayload::POLL_ENTRY)
          emitter.jalr(T9)
          emitter.nop

          emitter.emit((0x10_u32 << 26) | (2_u32 << 16) | (9_u32 << 11))
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(T1, MemoryMap::SPRAM_PAD_BUTTONS, T0)
          emitter.xor_(V0, V0, T1)
          emitter.lui(T2, 0x1000)
          emitter.lw(T3, 0x0800, T2)
          emitter.xor_(V0, V0, T3)
          emitter.lui(T2, 0x1200)
          emitter.lw(T3, 0x1000, T2)
          emitter.xor_(V0, V0, T3)
          emitter.lw(T4, MemoryMap::SPRAM_ENTROPY_POOL, T0)
          emitter.xor_(T4, T4, V0)
          emitter.lui(T5, 0x9E37)
          emitter.ori(T5, T5, 0x79B9)
          emitter.multu(T4, T5)
          emitter.mflo(T4)
          emitter.sw(T4, MemoryMap::SPRAM_ENTROPY_POOL, T0)

          emitter.ori(T2, ZERO, 60)
          emitter.sltu(T2, S0, T2)
          emitter.beqz(T2, "splash_no_skip")
          emitter.nop
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(T1, MemoryMap::SPRAM_PAD_BUTTONS, T0)
          emitter.ori(T2, ZERO, 0xFFFF)
          emitter.beq(T1, T2, "splash_no_skip")
          emitter.nop
          emitter.andi(T2, T1, 0x0008)
          emitter.bnez(T2, "splash_done")
          emitter.nop

          emitter.label("splash_no_skip")
          emitter.addiu(S0, S0, -1)
          emitter.bgtz(S0, "splash_loop")
          emitter.nop

          emitter.label("splash_done")
          if has_startup_audio
            emitter.li(T9, PadRuntimePayload::SOUND_STOP_ENTRY)
            emitter.jalr(T9)
            emitter.nop
          end

          emitter.call("Citrine_BeginDrawing")
          emitter.move(A0, ZERO)
          emitter.call("Citrine_ClearBackground")
          emitter.call("Citrine_EndDrawing")
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.sw(ZERO, MemoryMap::SPRAM_POST_INIT_MARK, T0)
        else
          emitter.emit((0x10_u32 << 26) | (2_u32 << 16) | (9_u32 << 11))
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lui(T2, 0x1000)
          emitter.lw(T3, 0x0800, T2)
          emitter.xor_(V0, V0, T3)
          emitter.lw(T4, MemoryMap::SPRAM_ENTROPY_POOL, T0)
          emitter.xor_(T4, T4, V0)
          emitter.lui(T5, 0x9E37)
          emitter.ori(T5, T5, 0x79B9)
          emitter.multu(T4, T5)
          emitter.mflo(T4)
          emitter.sw(T4, MemoryMap::SPRAM_ENTROPY_POOL, T0)
        end

        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.lw(T1, MemoryMap::SPRAM_ENTROPY_POOL, T0)
        emitter.sw(T1, MemoryMap::SPRAM_RNG_SEED, T0)

        # -------------------------------------------------------------
        # 3. Execute Compiled Crystal Entry Point (`fn___main__`)
        # -------------------------------------------------------------
        if compiler = @mips_compiler
          if main_fn_idx = compiler.main_fn_idx
            emitter.lui(FP, MemoryMap::SPRAM_UPPER16)
            emitter.ori(FP, FP, MemoryMap::SPRAM_REG_WINDOW_BASE)
            main_regs = compiler.fns[main_fn_idx].num_regs.to_i32
            main_bytes = ((Math.max(main_regs, 1) * 4) + 15) & ~15
            emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
            emitter.addiu(T1, FP, main_bytes)
            emitter.sw(T1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
            emitter.sw(FP, MemoryMap::SPRAM_C_SAVED_FP, T0)

            # Run C++17 `.init_array` / `.ctors` static constructors after heap & SPRAM initialization
            if (cp = @c_plan) && cp.init_array_count > 0 && cp.init_array_vaddr > 0_u32
              emitter.li(S0, cp.init_array_vaddr)
              emitter.li(S1, cp.init_array_count)
              emitter.label("c_init_array_loop")
              emitter.lw(T9, 0, S0)
              emitter.beqz(T9, "c_init_array_next")
              emitter.nop
              emitter.addiu(T2, T9, 1)
              emitter.beqz(T2, "c_init_array_next")
              emitter.nop
              emitter.jalr(T9)
              emitter.nop
              emitter.label("c_init_array_next")
              emitter.addiu(S0, S0, 4)
              emitter.addiu(S1, S1, -1)
              emitter.bgtz(S1, "c_init_array_loop")
              emitter.nop
              emitter.lui(FP, MemoryMap::SPRAM_UPPER16)
              emitter.ori(FP, FP, MemoryMap::SPRAM_REG_WINDOW_BASE)
            end

            emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
            [16, 20, 24, 28, 36, 40, 44, 48].each do |off|
              emitter.sw(ZERO, off, T0)
            end
            emitter.li(T1, 0x80808080_u32)
            emitter.sw(T1, MemoryMap::SPRAM_ANALOG_NEUTRAL, T0)
            emitter.sw(T1, MemoryMap::SPRAM_PAD2_ANALOG, T0)
            emitter.sw(T1, MemoryMap::SPRAM_PAD3_ANALOG, T0)
            emitter.sw(T1, MemoryMap::SPRAM_PAD4_ANALOG, T0)

            emitter.li(A0, @rodata.entering_main_addr)
            emitter.call("debug_puts")

            emitter.jal("fn_#{main_fn_idx}")
            emitter.nop

            emitter.call("Citrine_CheckCanary")
          end
        end

        # -------------------------------------------------------------
        # 4. Post-Main Idle VSync Loop
        # -------------------------------------------------------------
        emitter.label("frame_loop")
        emitter.vsync_wait("fl")
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.lw(T1, MemoryMap::SPRAM_FRAME_COUNTER, T0)
        emitter.addiu(T1, T1, 1)
        emitter.sw(T1, MemoryMap::SPRAM_FRAME_COUNTER, T0)
        emitter.jump("frame_loop")
        emitter.nop

        # -------------------------------------------------------------
        # 5. Core Hardware Primitives
        # -------------------------------------------------------------
        RuntimeSubroutines.emit_dma02_wait(emitter)
        RuntimeSubroutines.emit_dma_reset(emitter)
        RuntimeSubroutines.emit_debug_puts(emitter)
        RuntimeSubroutines.emit_canary_check(emitter, @rodata.canary_err_addr)

        # -------------------------------------------------------------
        # 6. Compiled Bytecode Functions + Fixed-Point Subroutine Linker
        # -------------------------------------------------------------
        if @keep_all_stubs
          RuntimeSubroutines.emit_native_stubs(
            emitter,
            @profile,
            @rodata.digit_table_addr,
            @rodata.sched_addr,
            @rodata.button_msg_addrs,
            @rodata.font_table_addr,
            @rodata.texture_table_addr
          )
          RuntimeSubroutines.emit_inline_asm(emitter, @profile.inline_asm_words)
          RuntimeSubroutines.emit_digit_quad_updater(emitter, @rodata.digit_table_addr)
          if compiler = @mips_compiler
            compiler.compile_all(emitter, @rodata)
          end
          if cp = @c_plan
            cp.needed_shims.each do |c_sym|
              RuntimeSubroutines.emit_single_stub(
                RuntimeSubroutines.c_shim_label(c_sym),
                emitter,
                @profile,
                @rodata.digit_table_addr,
                @rodata.sched_addr,
                @rodata.button_msg_addrs,
                @rodata.font_table_addr,
                @rodata.texture_table_addr
              )
            end
          end
          link_reachable_subroutines(emitter)
        else
          if compiler = @mips_compiler
            compiler.compile_all(emitter, @rodata)
          end
          RuntimeSubroutines.emit_inline_asm(emitter, @profile.inline_asm_words)
          if cp = @c_plan
            cp.needed_shims.each do |c_sym|
              RuntimeSubroutines.emit_single_stub(
                RuntimeSubroutines.c_shim_label(c_sym),
                emitter,
                @profile,
                @rodata.digit_table_addr,
                @rodata.sched_addr,
                @rodata.button_msg_addrs,
                @rodata.font_table_addr,
                @rodata.texture_table_addr
              )
            end
          end
          link_reachable_subroutines(emitter)
        end

        unless emitter.labels.has_key?("cabi_dispatch_c_proc")
          emitter.label("cabi_dispatch_c_proc")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        end

        unless emitter.labels.has_key?("citrine_func_table")
          emitter.label("citrine_func_table")
          emitter.jr(RA)
          emitter.nop
        end

        unless emitter.labels.has_key?("citrine_func_frame_bytes")
          emitter.label("citrine_func_frame_bytes")
          emitter.emit(256_u32)
        end

        unless emitter.labels.has_key?("citrine_dispatch_finalizer")
          emitter.label("citrine_dispatch_finalizer")
          emitter.jr(RA)
          emitter.nop
        end

        if cp = @c_plan
          cp.place_text_sections!(emitter)
        end

        curr_bytes = emitter.words.size * 4
        @active_code_bytes = curr_bytes
        if curr_bytes > MemoryMap::TEXT_MAX_BYTES.to_i32
          raise "Compiled .text segment (#{curr_bytes} bytes) exceeds 1.5 MB R5900 code budget."
        end
        target_size = {TEXT_MIN_SIZE.to_i32, ((curr_bytes + 15) & ~15)}.max
        emitter.pad_to(target_size)
        emitter.resolve!
        if cp = @c_plan
          cp.apply_relocations!(emitter)
        end
        {emitter.to_slice, emitter}
      end

      # Iteratively resolves `emitter.fixups` to a fixed point, emitting only runtime subroutines
      # transitively reachable from `_start`, `main`, or compiled user functions.
      private def link_reachable_subroutines(emitter : MipsEmitter)
        scan_cursor = 0
        while scan_cursor < emitter.fixups.size
          end_idx = emitter.fixups.size
          while scan_cursor < end_idx
            target_lbl = emitter.fixups[scan_cursor][1]
            scan_cursor += 1
            next if emitter.labels.has_key?(target_lbl)

            if target_lbl == "update_digit_quads"
              RuntimeSubroutines.emit_digit_quad_updater(emitter, @rodata.digit_table_addr)
            elsif owner = RuntimeSubroutines.resolve_stub_owner(target_lbl)
              RuntimeSubroutines.emit_single_stub(
                owner,
                emitter,
                @profile,
                @rodata.digit_table_addr,
                @rodata.sched_addr,
                @rodata.button_msg_addrs,
                @rodata.font_table_addr,
                @rodata.texture_table_addr
              )
            end
          end
        end
      end
    end
  end
end
