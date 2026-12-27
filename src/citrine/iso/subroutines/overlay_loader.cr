require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      # Native PlayStation 2 MIPS R5900 Dynamic Code Overlay Loader & Offloader ("COV1").
      #
      # Enforces strict 1-overlay-at-a-time memory residency:
      # - `.ovl_meta`   : 0x002C0000..0x002C003F (64B control header + 0xC1720F1A canary)
      # - `.ovl_text`   : 0x002C0040..0x003BFFFF (~1,024 KB executable MIPS R5900 machine code)
      # - `.ovl_bss`    : 0x003C0000..0x003DFFE0 (~128 KB isolated static/class vars + 0xC1720F1B canary at 0x003DFFF0)
      # - `.ovl_rodata` : 0x00780000..0x007FFFFF (512 KB constant strings & tables inside .rodata window)
      def self.emit_overlay_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_OverlayUnload"
          emitter.j("ovl_unload_entry")
          emitter.nop

          emit_overlay_internal_helpers(emitter)

          emitter.label("ovl_unload_entry")
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # meta_ptr (0x002C0000)
          emitter.sw(S1, 52, SP) # text_bytes
          emitter.sw(S2, 48, SP) # rodata_bytes
          emitter.sw(S3, 44, SP) # fn_shutdown
          emitter.sw(S4, 40, SP) # loop idx
          emitter.sw(S5, 36, SP) # pre_mask_lo
          emitter.sw(S6, 32, SP) # pre_mask_hi
          emitter.sw(S7, 28, SP) # highest_active_fib

          emitter.lui(S0, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T0, 0x00, S0) # magic
          emitter.lw(T1, 0x04, S0) # active_id
          emitter.li(T2, MM::OVERLAY_HDR_MAGIC)
          emitter.beq(T0, T2, "ovl_unl_active")
          emitter.nop
          emitter.bnez(T1, "ovl_unl_active")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.j("ovl_unl_ret")
          emitter.nop

          emitter.label("ovl_unl_active")
          emitter.lw(S1, 0x0C, S0) # text_bytes
          emitter.lw(S2, 0x14, S0) # rodata_bytes
          emitter.lw(S3, 0x28, S0) # fn_shutdown

          # 1. Wait for GS GIF DMA Channel 2 quiescence & reset 3D/CLUT/GL state flags
          emitter.call("dma02_wait")
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x0100, T0) # mode3d_active = 0
          emitter.lui(T0, PERIPH_UPPER)
          emitter.sw(ZERO, 0x0124, T0) # gs_active_clut_cbp = 0
          emitter.li(T0, MM::GL_STATE_BSS_BASE)
          emitter.sw(ZERO, 0x00, T0) # force fresh Citrine::GL matrix/blend state init on next use!

          # 2. Invoke overlay's __ovl_shutdown hook while its code & rodata are still mounted
          emitter.li(T0, MM::OVERLAY_HDR_MAGIC)
          emitter.lw(T1, 0x00, S0)
          emitter.bne(T0, T1, "ovl_unl_reap_fibers")
          emitter.nop
          emitter.move(A0, S3)
          emitter.move(A1, ZERO)
          emitter.move(A2, ZERO)
          emitter.call("ovl_invoke_entry")

          # 3. Reap any cooperative fibers owned by the overlay & compact SPRAM_FIBER_COUNT
          emitter.label("ovl_unl_reap_fibers")
          emitter.move(S4, ZERO) # slot = 0
          emitter.move(S7, ZERO) # new_high_water = 0
          emitter.label("ovl_unl_fib_loop")
          emitter.sltiu(T0, S4, MM::MAX_FIBERS)
          emitter.beqz(T0, "ovl_unl_fib_trim")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.sll(T1, S4, 5)
          emitter.ori(T2, T0, MM::SPRAM_FIBER_TABLE)
          emitter.addu(T2, T2, T1) # FCB ptr
          emitter.lw(T3, 0, T2)    # state
          emitter.beqz(T3, "ovl_unl_fib_next")
          emitter.nop

          # Check if resume_pc (4(T2)) or saved_ra (16(T2)) lies in [0x002C0000..0x003C0000)
          emitter.lui(T4, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lui(T5, (MM::OVERLAY_TEXT_LIMIT >> 16).to_i32)
          emitter.lw(T6, 4, T2)
          emitter.sltu(T7, T6, T4); emitter.bnez(T7, "ovl_unl_chk_fib_ra"); emitter.nop
          emitter.sltu(T7, T6, T5); emitter.bnez(T7, "ovl_unl_kill_fib"); emitter.nop

          emitter.label("ovl_unl_chk_fib_ra")
          emitter.lw(T6, 16, T2)
          emitter.sltu(T7, T6, T4); emitter.bnez(T7, "ovl_unl_keep_fib"); emitter.nop
          emitter.sltu(T7, T6, T5); emitter.bnez(T7, "ovl_unl_kill_fib"); emitter.nop

          emitter.label("ovl_unl_keep_fib")
          emitter.addiu(S7, S4, 1)
          emitter.j("ovl_unl_fib_next")
          emitter.nop

          emitter.label("ovl_unl_kill_fib")
          emitter.sq(ZERO, 0, T2)
          emitter.sq(ZERO, 16, T2)
          # Zero 32 KB fiber slot [0x01D00000 + (slot << 15) .. + 0x8000)
          emitter.lui(T4, (MM::FIBER_SLOTS_BASE >> 16).to_i32)
          emitter.sll(T5, S4, 15)
          emitter.addu(T4, T4, T5)
          emitter.addiu(T5, T4, 0x4000)
          emitter.addiu(T5, T5, 0x4000) # T4 + 0x8000
          emitter.label("ovl_unl_zfib")
          emitter.sq(ZERO, 0, T4)
          emitter.sq(ZERO, 16, T4)
          emitter.sq(ZERO, 32, T4)
          emitter.sq(ZERO, 48, T4)
          emitter.addiu(T4, T4, 64)
          emitter.sltu(T6, T4, T5)
          emitter.bnez(T6, "ovl_unl_zfib")
          emitter.nop

          emitter.label("ovl_unl_fib_next")
          emitter.addiu(S4, S4, 1)
          emitter.j("ovl_unl_fib_loop")
          emitter.nop

          # Zero any dead slots between S7 (new_high_water) and old fiber_count, then store S7
          emitter.label("ovl_unl_fib_trim")
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, MM::SPRAM_FIBER_COUNT, T0)
          emitter.sw(S7, MM::SPRAM_FIBER_COUNT, T0)
          emitter.sltu(T2, S7, T1)
          emitter.beqz(T2, "ovl_unl_reclaim_tex")
          emitter.nop
          emitter.lui(T4, (MM::FIBER_SLOTS_BASE >> 16).to_i32)
          emitter.sll(T5, S7, 15)
          emitter.addu(T4, T4, T5)
          emitter.lui(T6, (MM::FIBER_SLOTS_BASE >> 16).to_i32)
          emitter.sll(T5, T1, 15)
          emitter.addu(T6, T6, T5)
          emitter.label("ovl_unl_ztrail")
          emitter.sltu(T7, T4, T6)
          emitter.beqz(T7, "ovl_unl_reclaim_tex")
          emitter.nop
          emitter.sq(ZERO, 0, T4)
          emitter.sq(ZERO, 16, T4)
          emitter.sq(ZERO, 32, T4)
          emitter.sq(ZERO, 48, T4)
          emitter.addiu(T4, T4, 64)
          emitter.j("ovl_unl_ztrail")
          emitter.nop

          # 4. Free any GS VRAM texture slots allocated during overlay lifetime
          emitter.label("ovl_unl_reclaim_tex")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(S5, 0x0140, T0) # pre_mask_lo
          emitter.lw(S6, 0x0144, T0) # pre_mask_hi
          emitter.move(S4, ZERO)     # slot = 0..63
          emitter.label("ovl_unl_tex_loop")
          emitter.sltiu(T0, S4, 64)
          emitter.beqz(T0, "ovl_unl_reclaim_sfx")
          emitter.nop
          emitter.lui(T0, PERIPH_UPPER)
          emitter.li(T1, 0xC000)
          emitter.addu(T0, T0, T1)
          emitter.sll(T1, S4, 5)
          emitter.addu(T0, T0, T1)
          emitter.lw(T2, 0, T0) # in_use
          emitter.beqz(T2, "ovl_unl_tex_next")
          emitter.nop
          emitter.sltiu(T3, S4, 32)
          emitter.beqz(T3, "ovl_unl_tex_hi")
          emitter.nop
          emitter.srlv(T4, S5, S4)
          emitter.andi(T4, T4, 1)
          emitter.bnez(T4, "ovl_unl_tex_next")
          emitter.nop
          emitter.j("ovl_unl_do_untex")
          emitter.nop
          emitter.label("ovl_unl_tex_hi")
          emitter.addiu(T3, S4, -32)
          emitter.srlv(T4, S6, T3)
          emitter.andi(T4, T4, 1)
          emitter.bnez(T4, "ovl_unl_tex_next")
          emitter.nop
          emitter.label("ovl_unl_do_untex")
          emitter.addiu(A0, S4, 1) # 1-based texture handle
          emitter.call("Citrine_UnloadTexture")
          emitter.label("ovl_unl_tex_next")
          emitter.addiu(S4, S4, 1)
          emitter.j("ovl_unl_tex_loop")
          emitter.nop

          # 4b. Stop & unload any SPU2 .vag SFX handles (0x4001..0x4040) loaded during overlay lifetime
          emitter.label("ovl_unl_reclaim_sfx")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(S5, 0x0150, T0) # pre_sfx_mask_lo
          emitter.lw(S6, 0x0154, T0) # pre_sfx_mask_hi
          emitter.move(S4, ZERO)     # slot = 0..63
          emitter.label("ovl_unl_sfx_loop")
          emitter.sltiu(T0, S4, 64)
          emitter.beqz(T0, "ovl_unl_wipe_ram")
          emitter.nop
          emitter.lui(T0, PERIPH_UPPER)
          emitter.li(T1, 0xCC00)
          emitter.addu(T0, T0, T1)
          emitter.sll(T1, S4, 4)
          emitter.addu(T0, T0, T1)
          emitter.lw(T2, 0, T0) # spu_addr
          emitter.beqz(T2, "ovl_unl_sfx_next")
          emitter.nop
          emitter.sltiu(T3, S4, 32)
          emitter.beqz(T3, "ovl_unl_sfx_hi")
          emitter.nop
          emitter.srlv(T4, S5, S4)
          emitter.andi(T4, T4, 1)
          emitter.bnez(T4, "ovl_unl_sfx_next")
          emitter.nop
          emitter.j("ovl_unl_do_unsfx")
          emitter.nop
          emitter.label("ovl_unl_sfx_hi")
          emitter.addiu(T3, S4, -32)
          emitter.srlv(T4, S6, T3)
          emitter.andi(T4, T4, 1)
          emitter.bnez(T4, "ovl_unl_sfx_next")
          emitter.nop
          emitter.label("ovl_unl_do_unsfx")
          emitter.addiu(A0, S4, 0x4001)
          emitter.call("Citrine_UnloadSound")
          emitter.label("ovl_unl_sfx_next")
          emitter.addiu(S4, S4, 1)
          emitter.j("ovl_unl_sfx_loop")
          emitter.nop

          # 5. Zero .ovl_meta + .ovl_text, .ovl_rodata, and .ovl_bss so 0 bytes of unloaded code/data remain in RDRAM!
          emitter.label("ovl_unl_wipe_ram")
          # Clamp text_bytes S1 to [64 .. OVERLAY_TEXT_MAX_BYTES] (16B aligned)
          emitter.bgtz(S1, "ovl_unl_tb_pos")
          emitter.nop
          emitter.ori(S1, ZERO, 64)
          emitter.label("ovl_unl_tb_pos")
          emitter.li(T0, MM::OVERLAY_TEXT_MAX_BYTES)
          emitter.sltu(T1, T0, S1)
          emitter.beqz(T1, "ovl_unl_tb_ok")
          emitter.nop
          emitter.move(S1, T0)
          emitter.label("ovl_unl_tb_ok")
          emitter.addiu(S1, S1, 79) # +64B meta header +15B align
          emitter.addiu(T0, ZERO, -16)
          emitter.and_(S1, S1, T0)
          emitter.move(T1, S0) # 0x002C0000
          emitter.addu(T2, S0, S1)
          emitter.label("ovl_unl_ztext")
          emitter.sltu(T3, T1, T2)
          emitter.beqz(T3, "ovl_unl_zrodata_init")
          emitter.nop
          emitter.sq(ZERO, 0, T1)
          emitter.addiu(T1, T1, 16)
          emitter.j("ovl_unl_ztext")
          emitter.nop

          emitter.label("ovl_unl_zrodata_init")
          emitter.blez(S2, "ovl_unl_zbss_init")
          emitter.nop
          emitter.li(T0, MM::OVERLAY_RODATA_MAX)
          emitter.sltu(T1, T0, S2)
          emitter.beqz(T1, "ovl_unl_rb_ok")
          emitter.nop
          emitter.move(S2, T0)
          emitter.label("ovl_unl_rb_ok")
          emitter.addiu(S2, S2, 15)
          emitter.addiu(T0, ZERO, -16)
          emitter.and_(S2, S2, T0)
          emitter.lui(T1, (MM::OVERLAY_RODATA_BASE >> 16).to_i32)
          emitter.addu(T2, T1, S2)
          emitter.label("ovl_unl_zrodata")
          emitter.sltu(T3, T1, T2)
          emitter.beqz(T3, "ovl_unl_zbss_init")
          emitter.nop
          emitter.sq(ZERO, 0, T1)
          emitter.addiu(T1, T1, 16)
          emitter.j("ovl_unl_zrodata")
          emitter.nop

          emitter.label("ovl_unl_zbss_init")
          emitter.lui(T1, (MM::OVERLAY_BSS_BASE >> 16).to_i32)
          emitter.li(T2, MM::MARK_STACK_BASE) # clears 0x003C0000..0x003DFFFF including overlay canary
          emitter.label("ovl_unl_zbss")
          emitter.sq(ZERO, 0, T1)
          emitter.sq(ZERO, 16, T1)
          emitter.sq(ZERO, 32, T1)
          emitter.sq(ZERO, 48, T1)
          emitter.addiu(T1, T1, 64)
          emitter.sltu(T3, T1, T2)
          emitter.bnez(T3, "ovl_unl_zbss")
          emitter.nop

          # Flush D-Cache & Invalidate 16 KB R5900 I-Cache so offloaded instructions are purged from CPU cache!
          emitter.call("ovl_sync_caches")

          # 6. Pop Tier-2 VM Context Arena, run full GC cycle, and zero rewound heap tail up to peak watermark
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(S4, MM::SPRAM_HEAP_TOP, T0) # pre-rewind heap_top
          emitter.lui(T1, PERIPH_UPPER)
          emitter.lw(T2, 0x014C, T1) # historical peak overlay heap_top
          emitter.sltu(T3, S4, T2)
          emitter.beqz(T3, "ovl_unl_save_peak")
          emitter.nop
          emitter.move(S4, T2)
          emitter.label("ovl_unl_save_peak")
          emitter.sw(S4, 0x014C, T1)
          emitter.sw(ZERO, 0x0158, T1) # clear overlay_shared_state root

          emitter.lw(T2, 0x0148, T1)
          emitter.beqz(T2, "ovl_unl_done")
          emitter.nop
          emitter.sw(ZERO, 0x0148, T1)
          emitter.call("Citrine_ContextClear")
          emitter.call("Citrine_GCCycle")

          # Zero [new_heap_top .. peak_heap_top) (16B aligned) so 0 ghost bytes remain in unmapped heap tail!
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.addiu(T1, T1, 15)
          emitter.addiu(T2, ZERO, -16)
          emitter.and_(T1, T1, T2)
          emitter.addiu(S4, S4, 15)
          emitter.and_(S4, S4, T2)
          emitter.li(T3, MM::HEAP_LIMIT)
          emitter.sltu(T4, T3, S4)
          emitter.beqz(T4, "ovl_unl_zheap_loop")
          emitter.nop
          emitter.move(S4, T3)
          emitter.label("ovl_unl_zheap_loop")
          emitter.sltu(T4, T1, S4)
          emitter.beqz(T4, "ovl_unl_chk_rewound_tail")
          emitter.nop
          emitter.sq(ZERO, 0, T1)
          emitter.addiu(T1, T1, 16)
          emitter.j("ovl_unl_zheap_loop")
          emitter.nop

          # Also zero any trailing rewound MAGIC_FREED arena blocks sitting immediately above S4!
          emitter.label("ovl_unl_chk_rewound_tail")
          emitter.sltu(T4, T1, T3)
          emitter.beqz(T4, "ovl_unl_reset_peak")
          emitter.nop
          emitter.lw(T5, 0, T1)
          emitter.li(T6, MAGIC_FREED)
          emitter.bne(T5, T6, "ovl_unl_reset_peak")
          emitter.nop
          emitter.lw(T6, 4, T1) # payload_bytes
          emitter.blez(T6, "ovl_unl_reset_peak")
          emitter.nop
          emitter.addiu(T6, T6, 31)
          emitter.and_(T6, T6, T2)
          emitter.addu(S4, T1, T6)
          emitter.sltu(T4, T3, S4)
          emitter.beqz(T4, "ovl_unl_zheap_loop")
          emitter.nop
          emitter.move(S4, T3)
          emitter.j("ovl_unl_zheap_loop")
          emitter.nop

          emitter.label("ovl_unl_reset_peak")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.lui(T2, PERIPH_UPPER)
          emitter.sw(T1, 0x014C, T2)

          emitter.label("ovl_unl_done")
          emitter.ori(V0, ZERO, 1)

          emitter.label("ovl_unl_ret")
          emitter.lw(S7, 28, SP)
          emitter.lw(S6, 32, SP)
          emitter.lw(S5, 36, SP)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_OverlayLoad"
          # A0 = disc_path_str, A1 = seed_u32 -> V0 = 1 (loaded & initialized) or 0 (failed)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # disc_path_str
          emitter.sw(S1, 36, SP) # seed_u32
          emitter.sw(S2, 32, SP) # meta_ptr (0x002C0000)
          emitter.sw(S3, 28, SP) # text_bytes
          emitter.sw(S4, 24, SP) # rodata_bytes

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S0, T0)
          emitter.bnez(T0, "ovl_ld_fail_early")
          emitter.nop

          # 1. Offload any currently mounted overlay first (strictly 1 example in memory at a time!)
          emitter.call("Citrine_OverlayUnload")

          # 2. Read 64-byte COV1 header into 0x002C0000
          emitter.lui(S2, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.sq(ZERO, 0, S2)
          emitter.sq(ZERO, 16, S2)
          emitter.sq(ZERO, 32, S2)
          emitter.sq(ZERO, 48, S2)

          emitter.move(A0, S0)
          emitter.move(A1, ZERO)
          emitter.move(A2, S2)
          emitter.ori(A3, ZERO, 64)
          emitter.call("Citrine_FsReadChunk")
          emitter.ori(T0, ZERO, 64)
          emitter.bne(V0, T0, "ovl_ld_fail_wipe")
          emitter.nop

          # Validate COV1 magic, header canary, and segment sizes
          emitter.lw(T0, 0x00, S2)
          emitter.li(T1, MM::OVERLAY_HDR_MAGIC)
          emitter.bne(T0, T1, "ovl_ld_fail_wipe")
          emitter.nop
          emitter.lw(T0, 0x3C, S2)
          emitter.li(T1, MM::OVERLAY_HDR_CANARY)
          emitter.bne(T0, T1, "ovl_ld_fail_wipe")
          emitter.nop
          emitter.lw(T0, 0x08, S2)
          emitter.li(T1, MM::OVERLAY_TEXT_BASE)
          emitter.bne(T0, T1, "ovl_ld_fail_wipe")
          emitter.nop

          emitter.lw(S3, 0x0C, S2) # text_bytes
          emitter.blez(S3, "ovl_ld_fail_wipe")
          emitter.nop
          emitter.li(T1, MM::OVERLAY_TEXT_MAX_BYTES)
          emitter.sltu(T1, T1, S3)
          emitter.bnez(T1, "ovl_ld_fail_wipe")
          emitter.nop

          emitter.lw(S4, 0x14, S2) # rodata_bytes
          emitter.bltz(S4, "ovl_ld_fail_wipe")
          emitter.nop
          emitter.li(T1, MM::OVERLAY_RODATA_MAX)
          emitter.sltu(T1, T1, S4)
          emitter.bnez(T1, "ovl_ld_fail_wipe")
          emitter.nop

          # 3. Stream .ovl_text directly into 0x002C0040
          emitter.move(A0, S0)
          emitter.ori(A1, ZERO, 64)
          emitter.addiu(A2, S2, 0x0040)
          emitter.move(A3, S3)
          emitter.call("Citrine_FsReadChunk")
          emitter.bne(V0, S3, "ovl_ld_fail_wipe")
          emitter.nop

          # 4. Stream .ovl_rodata directly into 0x00780000 (if rodata_bytes > 0)
          emitter.blez(S4, "ovl_ld_verify_crc")
          emitter.nop
          emitter.move(A0, S0)
          emitter.addiu(A1, S3, 64)
          emitter.lui(A2, (MM::OVERLAY_RODATA_BASE >> 16).to_i32)
          emitter.move(A3, S4)
          emitter.call("Citrine_FsReadChunk")
          emitter.bne(V0, S4, "ovl_ld_fail_wipe")
          emitter.nop

          # 5. Verify 32-bit FNV-1a word checksum over .ovl_text + .ovl_rodata
          emitter.label("ovl_ld_verify_crc")
          emitter.li(T0, 0x811C9DC5_u32) # FNV offset basis
          emitter.li(T1, 0x01000193_u32) # FNV prime
          emitter.addiu(T2, S2, 0x0040)
          emitter.addu(T3, T2, S3)
          emitter.label("ovl_crc_text_loop")
          emitter.sltu(T4, T2, T3)
          emitter.beqz(T4, "ovl_crc_rodata_init")
          emitter.nop
          emitter.lw(T5, 0, T2)
          emitter.xor_(T0, T0, T5)
          emitter.multu(T0, T1)
          emitter.mflo(T0)
          emitter.addiu(T2, T2, 4)
          emitter.j("ovl_crc_text_loop")
          emitter.nop

          emitter.label("ovl_crc_rodata_init")
          emitter.blez(S4, "ovl_crc_check")
          emitter.nop
          emitter.lui(T2, (MM::OVERLAY_RODATA_BASE >> 16).to_i32)
          emitter.addu(T3, T2, S4)
          emitter.label("ovl_crc_ro_loop")
          emitter.sltu(T4, T2, T3)
          emitter.beqz(T4, "ovl_crc_check")
          emitter.nop
          emitter.lw(T5, 0, T2)
          emitter.xor_(T0, T0, T5)
          emitter.multu(T0, T1)
          emitter.mflo(T0)
          emitter.addiu(T2, T2, 4)
          emitter.j("ovl_crc_ro_loop")
          emitter.nop

          emitter.label("ovl_crc_check")
          emitter.lw(T6, 0x38, S2)
          emitter.bne(T0, T6, "ovl_ld_fail_wipe")
          emitter.nop

          # 6. Clear .ovl_bss (0x003C0000..0x003DFFF0, 16B aligned) & plant OVERLAY_CANARY_MAGIC at 0x003DFFF0
          emitter.lui(T1, (MM::OVERLAY_BSS_BASE >> 16).to_i32)
          emitter.li(T2, MM::OVERLAY_CANARY_ADDR)
          emitter.label("ovl_ld_zbss")
          emitter.sq(ZERO, 0, T1)
          emitter.addiu(T1, T1, 16)
          emitter.sltu(T3, T1, T2)
          emitter.bnez(T3, "ovl_ld_zbss")
          emitter.nop
          emitter.sq(ZERO, 0, T2)
          emitter.li(T3, MM::OVERLAY_CANARY_MAGIC)
          emitter.sw(T3, 0, T2)

          # 7. Snapshot pre-overlay GS VRAM texture slot bitmask & enter Tier-2 VM Context Arena
          emitter.move(T4, ZERO) # mask_lo
          emitter.move(T5, ZERO) # mask_hi
          emitter.lui(T0, PERIPH_UPPER)
          emitter.li(T1, 0xC000)
          emitter.addu(T0, T0, T1)
          emitter.move(T1, ZERO) # slot = 0..63
          emitter.ori(T6, ZERO, 1)
          emitter.label("ovl_snap_tex")
          emitter.sltiu(T2, T1, 64)
          emitter.beqz(T2, "ovl_snap_tex_done")
          emitter.nop
          emitter.lw(T3, 0, T0)
          emitter.beqz(T3, "ovl_snap_tex_nx")
          emitter.nop
          emitter.sltiu(T2, T1, 32)
          emitter.beqz(T2, "ovl_snap_tex_hi")
          emitter.nop
          emitter.sllv(T7, T6, T1)
          emitter.or_(T4, T4, T7)
          emitter.j("ovl_snap_tex_nx")
          emitter.nop
          emitter.label("ovl_snap_tex_hi")
          emitter.addiu(T2, T1, -32)
          emitter.sllv(T7, T6, T2)
          emitter.or_(T5, T5, T7)
          emitter.label("ovl_snap_tex_nx")
          emitter.addiu(T0, T0, 32)
          emitter.addiu(T1, T1, 1)
          emitter.j("ovl_snap_tex")
          emitter.nop

          emitter.label("ovl_snap_tex_done")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.sw(T4, 0x0140, T0)
          emitter.sw(T5, 0x0144, T0)

          # Snapshot pre-overlay SPU2 .vag SFX slot bitmask (0x002BCC00, 64 x 16B) & store shared state (0x0158)
          emitter.move(T4, ZERO) # sfx_mask_lo
          emitter.move(T5, ZERO) # sfx_mask_hi
          emitter.li(T1, 0xCC00)
          emitter.addu(T0, T0, T1)
          emitter.move(T1, ZERO) # slot = 0..63
          emitter.ori(T6, ZERO, 1)
          emitter.label("ovl_snap_sfx")
          emitter.sltiu(T2, T1, 64)
          emitter.beqz(T2, "ovl_snap_sfx_done")
          emitter.nop
          emitter.lw(T3, 0, T0)
          emitter.beqz(T3, "ovl_snap_sfx_nx")
          emitter.nop
          emitter.sltiu(T2, T1, 32)
          emitter.beqz(T2, "ovl_snap_sfx_hi")
          emitter.nop
          emitter.sllv(T7, T6, T1)
          emitter.or_(T4, T4, T7)
          emitter.j("ovl_snap_sfx_nx")
          emitter.nop
          emitter.label("ovl_snap_sfx_hi")
          emitter.addiu(T2, T1, -32)
          emitter.sllv(T7, T6, T2)
          emitter.or_(T5, T5, T7)
          emitter.label("ovl_snap_sfx_nx")
          emitter.addiu(T0, T0, 16)
          emitter.addiu(T1, T1, 1)
          emitter.j("ovl_snap_sfx")
          emitter.nop

          emitter.label("ovl_snap_sfx_done")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.sw(T4, 0x0150, T0)
          emitter.sw(T5, 0x0154, T0)
          emitter.sw(S1, 0x0158, T0) # root shared state object/seed at 0x002B0158
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x0148, T0) # ovl_ctx_entered = 1
          emitter.call("Citrine_ContextSet")

          # 8. Synchronize R5900 D-Cache & invalidate 16 KB I-Cache, then invoke __ovl_entry_init(seed)!
          emitter.call("ovl_sync_caches")

          emitter.lw(A0, 0x1C, S2) # fn_init_vaddr
          emitter.move(A1, S1)     # seed
          emitter.ori(A2, ZERO, 1) # pass seed in callee $r0
          emitter.call("ovl_invoke_entry")

          emitter.ori(V0, ZERO, 1)
          emitter.j("ovl_ld_ret")
          emitter.nop

          emitter.label("ovl_ld_fail_wipe")
          emitter.sq(ZERO, 0, S2)
          emitter.sq(ZERO, 16, S2)
          emitter.sq(ZERO, 32, S2)
          emitter.sq(ZERO, 48, S2)

          emitter.label("ovl_ld_fail_early")
          emitter.move(V0, ZERO)

          emitter.label("ovl_ld_ret")
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_OverlayCall"
          # A0 = op (0=step, 1=draw, 2=active_id, 3=code_bytes, 4=rodata_bytes, 5=shared_state,
          #          10=work_us, 11=frame_us, 12=gif_qwc, 13=live_heap_bytes, 14=free_heap_bytes,
          #          15=mapped_heap_bytes, 16=gc_cycles) -> V0
          emitter.sltiu(T4, A0, 10)
          emitter.beqz(T4, "ovl_sys_metrics")
          emitter.nop

          emitter.lui(T0, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T1, 0x00, T0) # magic
          emitter.li(T2, MM::OVERLAY_HDR_MAGIC)
          emitter.bne(T1, T2, "ovl_call_inactive")
          emitter.nop
          emitter.lw(T3, 0x04, T0) # active_id
          emitter.beqz(T3, "ovl_call_inactive")
          emitter.nop

          # Fast queries (op 2, 3, 4, 5)
          emitter.ori(T4, ZERO, 2)
          emitter.beq(A0, T4, "ovl_call_q_id")
          emitter.nop
          emitter.ori(T4, ZERO, 3)
          emitter.beq(A0, T4, "ovl_call_q_code")
          emitter.nop
          emitter.ori(T4, ZERO, 4)
          emitter.beq(A0, T4, "ovl_call_q_ro")
          emitter.nop
          emitter.ori(T4, ZERO, 5)
          emitter.beq(A0, T4, "ovl_call_q_state")
          emitter.nop

          # Verify both overlay guard canaries before executing step (op=0) or draw (op=1)!
          emitter.lw(T4, 0x3C, T0)
          emitter.li(T5, MM::OVERLAY_HDR_CANARY)
          emitter.bne(T4, T5, "ovl_call_canary_fault")
          emitter.nop
          emitter.li(T4, MM::OVERLAY_CANARY_ADDR)
          emitter.lw(T4, 0, T4)
          emitter.li(T5, MM::OVERLAY_CANARY_MAGIC)
          emitter.bne(T4, T5, "ovl_call_canary_fault")
          emitter.nop

          emitter.bnez(A0, "ovl_call_draw")
          emitter.nop
          # op == 0: __ovl_step
          emitter.lw(A0, 0x20, T0)
          emitter.move(A1, ZERO)
          emitter.move(A2, ZERO)
          emitter.j("ovl_invoke_entry")
          emitter.nop

          emitter.label("ovl_call_draw")
          emitter.ori(T4, ZERO, 1)
          emitter.bne(A0, T4, "ovl_call_inactive")
          emitter.nop
          # op == 1: __ovl_draw
          emitter.lw(A0, 0x24, T0)
          emitter.move(A1, ZERO)
          emitter.move(A2, ZERO)
          emitter.j("ovl_invoke_entry")
          emitter.nop

          emitter.label("ovl_call_q_id")
          emitter.move(V0, T3)
          emitter.jr(RA)
          emitter.nop

          emitter.label("ovl_call_q_code")
          emitter.lw(V0, 0x0C, T0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("ovl_call_q_ro")
          emitter.lw(V0, 0x14, T0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("ovl_call_q_state")
          emitter.lui(T4, PERIPH_UPPER)
          emitter.lw(V0, 0x0158, T4)
          emitter.jr(RA)
          emitter.nop

          emitter.label("ovl_sys_metrics")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.ori(T1, ZERO, 10)
          emitter.bne(A0, T1, "ovl_sys_m11")
          emitter.nop
          emitter.lw(V0, MM::SPRAM_LAST_WORK_US, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ovl_sys_m11")
          emitter.ori(T1, ZERO, 11)
          emitter.bne(A0, T1, "ovl_sys_m12")
          emitter.nop
          emitter.lw(V0, MM::SPRAM_LAST_FRAME_US, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ovl_sys_m12")
          emitter.ori(T1, ZERO, 12)
          emitter.bne(A0, T1, "ovl_sys_m13")
          emitter.nop
          emitter.lw(V0, MM::SPRAM_LAST_GIF_QWC, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ovl_sys_m13")
          emitter.ori(T1, ZERO, 13)
          emitter.bne(A0, T1, "ovl_sys_m14")
          emitter.nop
          emitter.lw(T2, MM::SPRAM_HEAP_TOP, T0)
          emitter.li(T3, MM::HEAP_BASE)
          emitter.sltu(T4, T3, T2)
          emitter.beqz(T4, "ovl_call_inactive")
          emitter.nop
          emitter.subu(T2, T2, T3)
          emitter.lw(T3, MM::SPRAM_FREE_BYTES, T0)
          emitter.sltu(T4, T3, T2)
          emitter.beqz(T4, "ovl_call_inactive")
          emitter.nop
          emitter.subu(V0, T2, T3)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ovl_sys_m14")
          emitter.ori(T1, ZERO, 14)
          emitter.bne(A0, T1, "ovl_sys_m15")
          emitter.nop
          emitter.lw(V0, MM::SPRAM_FREE_BYTES, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ovl_sys_m15")
          emitter.ori(T1, ZERO, 15)
          emitter.bne(A0, T1, "ovl_sys_m16")
          emitter.nop
          emitter.lw(T2, MM::SPRAM_HEAP_TOP, T0)
          emitter.li(T3, MM::HEAP_BASE)
          emitter.sltu(T4, T3, T2)
          emitter.beqz(T4, "ovl_call_inactive")
          emitter.nop
          emitter.subu(V0, T2, T3)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ovl_sys_m16")
          emitter.ori(T1, ZERO, 16)
          emitter.bne(A0, T1, "ovl_call_inactive")
          emitter.nop
          emitter.lw(V0, MM::SPRAM_GC_CYCLES, T0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("ovl_call_canary_fault")
          emitter.j("ovl_after_can_msg")
          emitter.nop
          emitter.label("ovl_can_err_str")
          emitter.emit_string("Overlay Guard Canary Corrupted\n")
          emitter.label("ovl_after_can_msg")
          emitter.la(A0, "ovl_can_err_str")
          emitter.j("citrine_vm_panic")
          emitter.nop

          emitter.label("ovl_call_inactive")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        else
          return false
        end
        true
      end

      private def self.emit_overlay_internal_helpers(emitter : MipsEmitter)
        # ---------------------------------------------------------------------
        # 1. ovl_sync_caches: FlushCache(0) D-Cache WB+Inv + FlushCache(2) I-Cache Inv + sync.p
        # ---------------------------------------------------------------------
        emitter.label("ovl_sync_caches")
        emitter.move(A0, ZERO)
        emitter.ori(V1, ZERO, 0x64)
        emitter.syscall_inst
        emitter.nop
        emitter.ori(A0, ZERO, 2)
        emitter.ori(V1, ZERO, 0x64)
        emitter.syscall_inst
        emitter.nop
        emitter.sync_p
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 2. ovl_invoke_entry(A0 = target_vaddr, A1 = arg0_u32, A2 = has_arg0) -> V0
        #    Safely advances the caller's SPRAM/RDRAM virtual register window, invokes the
        #    mounted overlay entrypoint, and restores caller FP & watermarks cleanly.
        # ---------------------------------------------------------------------
        emitter.label("ovl_invoke_entry")
        emitter.li(T0, MM::OVERLAY_TEXT_BASE)
        emitter.sltu(T1, A0, T0)
        emitter.bnez(T1, "ovl_inv_noop")
        emitter.nop
        emitter.li(T0, MM::OVERLAY_TEXT_LIMIT)
        emitter.sltu(T1, A0, T0)
        emitter.beqz(T1, "ovl_inv_noop")
        emitter.nop

        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(FP, 40, SP)
        emitter.sw(S0, 36, SP) # target_vaddr
        emitter.sw(S1, 32, SP) # arg0
        emitter.sw(S2, 28, SP) # has_arg0
        emitter.sw(S3, 24, SP) # saved SPRAM_ACTIVE_REG_END
        emitter.sw(S4, 20, SP) # saved SPRAM_OVERFLOW_PTR
        emitter.sw(S5, 16, SP) # caller_bytes

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)

        emitter.lui(T0, MM::SPRAM_UPPER16)
        emitter.lw(S3, MM::SPRAM_ACTIVE_REG_END, T0)
        emitter.lw(S4, MM::SPRAM_OVERFLOW_PTR, T0)

        # Compute safe caller_bytes in S5
        emitter.li(S5, 256)
        emitter.sltu(T1, FP, T0)
        emitter.bnez(T1, "ovl_inv_rdram")
        emitter.nop
        emitter.subu(T2, S3, FP)
        emitter.addiu(T2, T2, 15)
        emitter.addiu(T3, ZERO, -16)
        emitter.and_(T2, T2, T3)
        emitter.sltu(T1, S5, T2)
        emitter.beqz(T1, "ovl_inv_frame_go")
        emitter.nop
        emitter.move(S5, T2)
        emitter.j("ovl_inv_frame_go")
        emitter.nop

        emitter.label("ovl_inv_rdram")
        emitter.lui(T1, (MM::FIBER_SLOTS_BASE >> 16).to_i32)
        emitter.sltu(T1, FP, T1)
        emitter.beqz(T1, "ovl_inv_fiber")
        emitter.nop
        emitter.subu(T2, S4, FP)
        emitter.addiu(T2, T2, 15)
        emitter.addiu(T3, ZERO, -16)
        emitter.and_(T2, T2, T3)
        emitter.sltu(T1, S5, T2)
        emitter.beqz(T1, "ovl_inv_frame_go")
        emitter.nop
        emitter.move(S5, T2)
        emitter.j("ovl_inv_frame_go")
        emitter.nop

        emitter.label("ovl_inv_fiber")
        emitter.li(S5, 1024)

        emitter.label("ovl_inv_frame_go")
        emitter.lui(T0, (MM::OVERLAY_META_ADDR >> 16).to_i32)
        emitter.lw(T1, 0x34, T0)
        emitter.andi(A1, T1, 0xFFFF)
        emitter.sltiu(T2, A1, 256)
        emitter.beqz(T2, "ovl_inv_cb_ok")
        emitter.nop
        emitter.ori(A1, ZERO, 256)
        emitter.label("ovl_inv_cb_ok")
        emitter.move(A0, S5)
        emitter.call("Citrine_FrameAdvance") # V1 = callee_fp

        emitter.beqz(S2, "ovl_inv_call")
        emitter.nop
        emitter.sw(S1, 0, V1)

        emitter.label("ovl_inv_call")
        emitter.move(FP, V1)
        emitter.move(T9, S0)
        emitter.jalr(T9)
        emitter.nop

        emitter.lui(T0, MM::SPRAM_UPPER16)
        emitter.sw(S3, MM::SPRAM_ACTIVE_REG_END, T0)
        emitter.sw(S4, MM::SPRAM_OVERFLOW_PTR, T0)
        emitter.lw(S5, 16, SP)
        emitter.lw(S4, 20, SP)
        emitter.lw(S3, 24, SP)
        emitter.lw(S2, 28, SP)
        emitter.lw(S1, 32, SP)
        emitter.lw(S0, 36, SP)
        emitter.lw(FP, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        emitter.label("ovl_inv_noop")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end
    end
  end
end
