require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      HEAP_BASE            = Citrine::Runtime::MemoryMap::HEAP_BASE
      HEAP_LIMIT           = Citrine::Runtime::MemoryMap::HEAP_LIMIT
      SCRATCH_BASE         = Citrine::Runtime::MemoryMap::SCRATCH_BASE
      SCRATCH_LIMIT        = Citrine::Runtime::MemoryMap::SCRATCH_LIMIT
      REG_OVERFLOW_BASE    = Citrine::Runtime::MemoryMap::REG_OVERFLOW_BASE
      REG_OVERFLOW_LIM     = Citrine::Runtime::MemoryMap::REG_OVERFLOW_LIMIT
      MARK_STACK_BASE      = Citrine::Runtime::MemoryMap::MARK_STACK_BASE
      MARK_STACK_LIMIT     = Citrine::Runtime::MemoryMap::MARK_STACK_LIMIT
      MAGIC_ALIVE          = Citrine::Runtime::ObjectLayout::MAGIC_ALIVE
      MAGIC_MARKED         = Citrine::Runtime::ObjectLayout::MAGIC_MARKED
      MAGIC_FREED          = Citrine::Runtime::ObjectLayout::MAGIC_FREED
      FLAG_NO_SCAN         = Citrine::Runtime::ObjectLayout::FLAG_NO_SCAN
      FLAG_HAS_FINALIZER   = Citrine::Runtime::ObjectLayout::FLAG_HAS_FINALIZER
      FLAG_IS_STRUCT       = Citrine::Runtime::ObjectLayout::FLAG_IS_STRUCT
      FLAG_EXPLICIT_MALLOC = Citrine::Runtime::ObjectLayout::FLAG_EXPLICIT_MALLOC
      alias MM = Citrine::Runtime::MemoryMap

      def self.emit_gc_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "citrine_vm_panic"
          # OOM-safe crash reporter: formats "[CITRINE PANIC] <msg> (RA: 0x0010XXXX)" into .bss emergency buffer
          # at 0x002BFF00 without allocating heap memory.
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)

          emitter.jump("panic_after_prefix")
          emitter.nop
          emitter.label("panic_prefix_str")
          emitter.emit_string("[CITRINE PANIC] ")
          emitter.label("panic_ra_sfx_str")
          emitter.emit_string(" (RA: 0x")
          emitter.label("panic_default_str")
          emitter.emit_string("Hardware VM Fault\n")
          emitter.label("panic_after_prefix")

          emitter.bnez(S0, "panic_print_msg")
          emitter.nop
          emitter.la(S0, "panic_default_str")

          emitter.label("panic_print_msg")
          emitter.lui(T2, (MM::PANIC_BUF_ADDR >> 16).to_i32)
          emitter.ori(T2, T2, (MM::PANIC_BUF_ADDR & 0xFFFF).to_i32)
          emitter.move(T5, T2)

          emitter.lbu(T0, 0, S0)
          emitter.ori(T1, ZERO, 0x5B) # '['
          emitter.beq(T0, T1, "panic_cpy_body_init")
          emitter.nop

          emitter.la(T3, "panic_prefix_str")
          emitter.label("panic_cpy_pfx")
          emitter.lbu(T4, 0, T3)
          emitter.beqz(T4, "panic_cpy_body_init")
          emitter.nop
          emitter.sb(T4, 0, T2)
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("panic_cpy_pfx")
          emitter.nop

          emitter.label("panic_cpy_body_init")
          emitter.ori(T6, ZERO, 212)
          emitter.label("panic_cpy_body")
          emitter.blez(T6, "panic_cpy_done")
          emitter.nop
          emitter.lbu(T4, 0, S0)
          emitter.beqz(T4, "panic_cpy_done")
          emitter.nop
          emitter.sb(T4, 0, T2)
          emitter.addiu(S0, S0, 1)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T6, T6, -1)
          emitter.jump("panic_cpy_body")
          emitter.nop

          emitter.label("panic_cpy_done")
          # Strip trailing '\n' before appending " (RA: 0xXXXXXXXX)\n"
          emitter.beq(T2, T5, "panic_append_ra")
          emitter.nop
          emitter.lbu(T4, -1, T2)
          emitter.ori(T1, ZERO, 0x0A)
          emitter.bne(T4, T1, "panic_append_ra")
          emitter.nop
          emitter.addiu(T2, T2, -1)

          emitter.label("panic_append_ra")
          emitter.la(T3, "panic_ra_sfx_str")
          emitter.label("panic_cpy_ra_lbl")
          emitter.lbu(T4, 0, T3)
          emitter.beqz(T4, "panic_fmt_ra_hex")
          emitter.nop
          emitter.sb(T4, 0, T2)
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("panic_cpy_ra_lbl")
          emitter.nop

          emitter.label("panic_fmt_ra_hex")
          emitter.lw(T7, 28, SP) # caller $ra
          emitter.ori(T6, ZERO, 28)
          emitter.label("panic_hex_loop")
          emitter.srlv(T4, T7, T6)
          emitter.andi(T4, T4, 0xF)
          emitter.sltiu(T1, T4, 10)
          emitter.beqz(T1, "panic_hex_af")
          emitter.nop
          emitter.addiu(T4, T4, 48) # '0'
          emitter.jump("panic_hex_put")
          emitter.nop
          emitter.label("panic_hex_af")
          emitter.addiu(T4, T4, 55) # 'A' - 10
          emitter.label("panic_hex_put")
          emitter.sb(T4, 0, T2)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T6, T6, -4)
          emitter.bgez(T6, "panic_hex_loop")
          emitter.nop

          emitter.ori(T4, ZERO, 0x29) # ')'
          emitter.sb(T4, 0, T2)
          emitter.ori(T4, ZERO, 0x0A) # '\n'
          emitter.sb(T4, 1, T2)
          emitter.sb(ZERO, 2, T2)
          emitter.move(A0, T5)
          emitter.call("debug_puts")

          emitter.label("panic_halt")
          emitter.vsync_wait("pnc")
          emitter.jump("panic_halt")
          emitter.nop
        when "Citrine_FrameAdvance"
          # Inputs: A0 = caller_bytes (16B aligned), A1 = callee_bytes (16B aligned)
          # Uses only V0, V1, T8, T9; returns V1 = callee_fp (zeroed & tracked for exact GC root bounds!)
          emitter.addu(V1, FP, A0) # candidate callee_fp
          emitter.addu(T8, V1, A1) # candidate callee_end

          # Check if current FP is in SPRAM (0x70000000..0x70003FFF)
          emitter.lui(T9, MM::SPRAM_UPPER16)
          emitter.sltu(T9, FP, T9)
          emitter.bnez(T9, "fa_in_rdram")
          emitter.nop

          # In SPRAM: keep in SPRAM if callee_end <= 0x70002F00
          emitter.lui(T9, MM::SPRAM_UPPER16)
          emitter.ori(T9, T9, MM::SPRAM_REG_WINDOW_LIMIT)
          emitter.sltu(T9, T9, T8)
          emitter.bnez(T9, "fa_spill_overflow")
          emitter.nop
          emitter.lui(T9, MM::SPRAM_UPPER16)
          emitter.sw(T8, MM::SPRAM_ACTIVE_REG_END, T9)
          emitter.jump("fa_zero_frame")
          emitter.nop

          emitter.label("fa_spill_overflow")
          # Spill to Overflow Virtual Register Stack: allocate at max(REG_OVERFLOW_BASE, [SPRAM_OVERFLOW_PTR])
          emitter.lui(T9, MM::SPRAM_UPPER16)
          emitter.lw(V1, MM::SPRAM_OVERFLOW_PTR, T9)
          emitter.lui(V0, (REG_OVERFLOW_BASE >> 16).to_i32)
          emitter.sltu(T8, V1, V0)
          emitter.beqz(T8, "fa_spill_base_ok")
          emitter.nop
          emitter.move(V1, V0)
          emitter.label("fa_spill_base_ok")
          emitter.addu(T8, V1, A1)
          emitter.lui(V0, (REG_OVERFLOW_LIM >> 16).to_i32)
          emitter.sltu(V0, T8, V0)
          emitter.beqz(V0, "fa_overflow_panic")
          emitter.nop
          emitter.sw(T8, MM::SPRAM_OVERFLOW_PTR, T9)
          emitter.jump("fa_zero_frame")
          emitter.nop

          emitter.label("fa_in_rdram")
          # Check if in Fiber slot (0x01D00000..0x01EFFFFF) vs Overflow Stack (0x01C00000..0x01CFFFFF)
          emitter.lui(T9, (MM::FIBER_SLOTS_BASE >> 16).to_i32)
          emitter.sltu(T9, FP, T9)
          emitter.beqz(T9, "fa_in_fiber")
          emitter.nop

          # In Overflow Stack: guard < 0x01D00000 and advance overflow_top = max(V1, overflow_top) + A1
          emitter.lui(T9, MM::SPRAM_UPPER16)
          emitter.lw(V0, MM::SPRAM_OVERFLOW_PTR, T9)
          emitter.sltu(T8, V1, V0)
          emitter.beqz(T8, "fa_ovf_cand_ok")
          emitter.nop
          emitter.move(V1, V0)
          emitter.label("fa_ovf_cand_ok")
          emitter.addu(T8, V1, A1)
          emitter.lui(V0, (REG_OVERFLOW_LIM >> 16).to_i32)
          emitter.sltu(V0, T8, V0)
          emitter.beqz(V0, "fa_overflow_panic")
          emitter.nop
          emitter.sw(T8, MM::SPRAM_OVERFLOW_PTR, T9)
          emitter.jump("fa_zero_frame")
          emitter.nop

          emitter.label("fa_in_fiber")
          # Each fiber slot is 32KB (0x8000): first 16KB (0x4000) is register window, upper 16KB is MIPS stack
          emitter.andi(T9, T8, 0x4000)
          emitter.bnez(T9, "fa_overflow_panic")
          emitter.nop
          emitter.jump("fa_zero_frame")
          emitter.nop

          emitter.label("fa_overflow_panic")
          emitter.jump("fa_after_so_msg")
          emitter.nop
          emitter.label("fa_so_msg")
          emitter.emit_string("Stack Overflow (> 64 frames)\n")
          emitter.label("fa_after_so_msg")
          emitter.la(A0, "fa_so_msg")
          emitter.call("citrine_vm_panic")

          # Zero callee register frame [V1 .. T8) via 128-bit SQ so dead values never cause false GC retention
          emitter.label("fa_zero_frame")
          emitter.move(V0, V1)
          emitter.label("fa_zero_loop")
          emitter.sltu(T9, V0, T8)
          emitter.beqz(T9, "fa_ok")
          emitter.nop
          emitter.sq(ZERO, 0, V0)
          emitter.addiu(V0, V0, 16)
          emitter.jump("fa_zero_loop")
          emitter.nop

          emitter.label("fa_ok")
          emitter.jr(RA)
          emitter.nop

          # Companion frame pop helper: Citrine_FrameRetreat(A0 = restored_caller_bytes)
          # MUST preserve V0 (callee return value)! Uses only T8, T9.
          emitter.label("Citrine_FrameRetreat")
          emitter.lui(T8, MM::SPRAM_UPPER16)
          emitter.sltu(T9, FP, T8)
          emitter.bnez(T9, "fr_in_rdram")
          emitter.nop
          emitter.addu(T9, FP, A0)
          emitter.sw(T9, MM::SPRAM_ACTIVE_REG_END, T8)
          emitter.lui(T9, (REG_OVERFLOW_BASE >> 16).to_i32)
          emitter.sw(T9, MM::SPRAM_OVERFLOW_PTR, T8)
          emitter.jr(RA)
          emitter.nop

          emitter.label("fr_in_rdram")
          emitter.lui(T9, (MM::FIBER_SLOTS_BASE >> 16).to_i32)
          emitter.sltu(T9, FP, T9)
          emitter.beqz(T9, "fr_ret_done")
          emitter.nop
          emitter.addu(T9, FP, A0)
          emitter.sw(T9, MM::SPRAM_OVERFLOW_PTR, T8)
          emitter.label("fr_ret_done")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_UafTrap"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.jump("uaf_after_msg")
          emitter.nop
          emitter.label("uaf_err_msg")
          emitter.emit_string("[CITRINE MEMORY ERROR] Use-after-free detected\n")
          emitter.label("uaf_after_msg")
          emitter.la(A0, "uaf_err_msg")
          emitter.call("debug_puts")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_BoundsTrap"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.jump("bnd_after_msg")
          emitter.nop
          emitter.label("bnd_err_msg")
          emitter.emit_string("[CITRINE MEMORY ERROR] Heap buffer out-of-bounds access\n")
          emitter.label("bnd_after_msg")
          emitter.la(A0, "bnd_err_msg")
          emitter.call("debug_puts")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_UserPointerMallocAtomic" # A0 = byte_size -> V0 = explicit user atomic payload ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.bgez(S0, "upma_sz_ok")
          emitter.nop
          emitter.move(S0, ZERO)
          emitter.label("upma_sz_ok")
          emitter.move(A0, S0)
          emitter.li(A1, (FLAG_NO_SCAN | FLAG_EXPLICIT_MALLOC | 0xF008_u32))
          emitter.call("Citrine_HeapAlloc")
          emitter.sw(S0, -4, V0)
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_UserPointerMalloc" # A0 = byte_size -> V0 = explicit user scannable payload ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.bgez(S0, "upm_sz_ok")
          emitter.nop
          emitter.move(S0, ZERO)
          emitter.label("upm_sz_ok")
          emitter.move(A0, S0)
          emitter.li(A1, (FLAG_EXPLICIT_MALLOC | 0xF008_u32))
          emitter.call("Citrine_HeapAlloc")
          emitter.sw(S0, -4, V0)
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_PointerMallocAtomic" # A0 = byte_size -> V0 = 16B-aligned atomic leaf payload ptr
          emitter.li(A1, (FLAG_NO_SCAN | 0xF008_u32))
          emitter.move(A2, ZERO)
          emitter.jump("Citrine_HeapAllocCore")
          emitter.nop
        when "Citrine_PointerMalloc" # A0 = byte_size -> V0 = 16B-aligned scannable payload ptr
          emitter.ori(A1, ZERO, 0xF008)
          emitter.label("Citrine_HeapAlloc")
          emitter.move(A2, ZERO)
          emitter.jump("Citrine_HeapAllocCore")
          emitter.nop
          emitter.label("Citrine_HeapAllocPreWm")
          emitter.ori(A2, ZERO, 1)
          emitter.label("Citrine_HeapAllocCore")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)

          emitter.move(S1, A1)   # initial_tag_and_flags
          emitter.move(S2, ZERO) # did_gc_retry = 0
          emitter.move(S3, A2)   # prefer_pre_wm (1 when promoting into a pre-watermark target object < W)

          emitter.blez(A0, "pm_min_size")
          emitter.nop
          emitter.addiu(T1, A0, 15)
          emitter.addiu(T2, ZERO, -16) # Full 32-bit ~15 mask (supports > 64 KB allocations!)
          emitter.and_(S0, T1, T2)
          emitter.jump("pm_chk_auto_gc")
          emitter.nop

          emitter.label("pm_min_size")
          emitter.ori(S0, ZERO, 16)

          # Dynamic heap watermark auto-GC check (when GC enabled & not already in GC)
          emitter.label("pm_chk_auto_gc")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_GC_DISABLED, T0)
          emitter.bnez(T1, "pm_search_free")
          emitter.nop
          emitter.lw(T1, MM::SPRAM_GC_IN_PROGRESS, T0)
          emitter.bnez(T1, "pm_search_free")
          emitter.nop
          emitter.lw(T2, MM::SPRAM_HEAP_TOP, T0)
          emitter.beqz(T2, "pm_search_free")
          emitter.nop
          emitter.lui(T3, (HEAP_BASE >> 16).to_i32)
          emitter.subu(T2, T2, T3) # mapped_bytes
          emitter.lw(T4, MM::SPRAM_FREE_BYTES, T0)
          emitter.subu(T2, T2, T4) # live_bytes
          emitter.addu(T2, T2, S0) # projected_live_bytes
          emitter.lw(T5, MM::SPRAM_GC_THRESHOLD, T0)
          emitter.blez(T5, "pm_search_free")
          emitter.nop
          emitter.sltu(T6, T2, T5)
          emitter.bnez(T6, "pm_search_free")
          emitter.nop
          emitter.ori(S2, ZERO, 1)
          emitter.call("Citrine_GCCycle")

          emitter.label("pm_search_free")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.move(T9, ZERO)
          emitter.lw(T1, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T1, "pm_wm_ready")
          emitter.nop
          emitter.addiu(T1, T1, -1)
          emitter.sll(T1, T1, 2)
          emitter.addu(T1, T0, T1)
          emitter.lw(T9, MM::SPRAM_CONTEXT_STACK, T1)
          emitter.label("pm_wm_ready")

          # Optional Pre-Watermark Pass (when promoting a Scratch struct into a pre-W container < W):
          # Recycle pre-W free holes (< T9) FIRST so host state mutations never pin the top of [W..heap_top)!
          emitter.beqz(S3, "pm_pass1_init")
          emitter.nop
          emitter.beqz(T9, "pm_pass1_init")
          emitter.nop
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD)
          emitter.lw(V0, 0, T4)
          emitter.label("pm_prewm_loop")
          emitter.beqz(V0, "pm_pass1_init")
          emitter.nop
          emitter.lw(T2, -16, V0)
          emitter.li(T3, MAGIC_FREED)
          emitter.bne(T2, T3, "pm_pass1_init")
          emitter.nop
          emitter.sltu(T3, V0, T9) # curr < W?
          emitter.beqz(T3, "pm_prewm_next")
          emitter.nop
          emitter.lw(T2, -12, V0)
          emitter.sltu(T3, T2, S0)
          emitter.beqz(T3, "pm_reuse_block")
          emitter.nop
          emitter.label("pm_prewm_next")
          emitter.addiu(T4, V0, -8)
          emitter.lw(V0, -8, V0)
          emitter.jump("pm_prewm_loop")
          emitter.nop

          # Pass 1: Prefer free blocks >= active watermark W (preserves contiguous post-W arena trimming)
          emitter.label("pm_pass1_init")
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD) # T4 = &prev_next
          emitter.lw(V0, 0, T4)                           # V0 = curr payload ptr

          emitter.label("pm_free_loop")
          emitter.beqz(V0, "pm_pass2_chk")
          emitter.nop
          emitter.lw(T2, -16, V0) # magic
          emitter.li(T3, MAGIC_FREED)
          emitter.bne(T2, T3, "pm_pass2_chk")
          emitter.nop
          emitter.sltu(T3, V0, T9) # curr < active_context_watermark?
          emitter.bnez(T3, "pm_skip_pre_wm")
          emitter.nop
          emitter.lw(T2, -12, V0)  # avail_bytes
          emitter.sltu(T3, T2, S0) # avail_bytes < req_bytes?
          emitter.beqz(T3, "pm_reuse_block")
          emitter.nop
          emitter.label("pm_skip_pre_wm")
          emitter.addiu(T4, V0, -8) # prev_next = &curr->next_free
          emitter.lw(V0, -8, V0)
          emitter.jump("pm_free_loop")
          emitter.nop

          # Pass 2: For GC-managed allocations (or emergency OOM retry), reuse free holes < W before bumping
          # SPRAM_HEAP_TOP so escaped survivors can never ratchet heap_top across overlay room transitions!
          emitter.label("pm_pass2_chk")
          emitter.beqz(T9, "pm_bump_heap") # T9 == 0 already scanned entire free list in Pass 1
          emitter.nop
          emitter.lw(T2, MM::SPRAM_FREE_BYTES, T0)
          emitter.sltu(T3, T2, S0)
          emitter.bnez(T3, "pm_bump_heap") # total free bytes < req_bytes
          emitter.nop
          emitter.lui(T2, (FLAG_EXPLICIT_MALLOC >> 16).to_i32)
          emitter.and_(T2, S1, T2)
          emitter.beqz(T2, "pm_pass2_scan") # GC-managed allocation -> reuse < W holes freely!
          emitter.nop
          emitter.beqz(S2, "pm_bump_heap") # Explicit Pointer.malloc keeps >= W unless OOM retry (S2 == 1)
          emitter.nop

          emitter.label("pm_pass2_scan")
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD)
          emitter.lw(V0, 0, T4)
          emitter.label("pm_pass2_loop")
          emitter.beqz(V0, "pm_bump_heap")
          emitter.nop
          emitter.lw(T2, -16, V0)
          emitter.li(T3, MAGIC_FREED)
          emitter.bne(T2, T3, "pm_bump_heap")
          emitter.nop
          emitter.lw(T2, -12, V0)
          emitter.sltu(T3, T2, S0)
          emitter.beqz(T3, "pm_reuse_block")
          emitter.nop
          emitter.addiu(T4, V0, -8)
          emitter.lw(V0, -8, V0)
          emitter.jump("pm_pass2_loop")
          emitter.nop

          emitter.label("pm_reuse_block")
          emitter.lw(T5, -8, V0) # next_free
          # Check if block is large enough to split: avail_bytes >= req_bytes + 48
          emitter.addiu(T6, S0, 48)
          emitter.sltu(T7, T2, T6)
          emitter.bnez(T7, "pm_reuse_whole")
          emitter.nop

          # Split oversized free block into [V0: S0 bytes] + [rem_ptr: (T2 - S0 - 16) bytes]
          emitter.addu(T6, V0, S0)  # rem_hdr
          emitter.addiu(T7, T6, 16) # rem_ptr (16B aligned)
          emitter.subu(T8, T2, S0)
          emitter.addiu(T8, T8, -16) # rem_bytes
          emitter.li(T3, MAGIC_FREED)
          emitter.sw(T3, -16, T7)
          emitter.sw(T8, -12, T7)
          emitter.sw(T5, -8, T7)
          emitter.sw(ZERO, -4, T7)
          emitter.sw(T7, 0, T4) # *prev_next = rem_ptr

          emitter.li(T3, MAGIC_ALIVE)
          emitter.sw(T3, -16, V0)
          emitter.sw(S0, -12, V0)
          emitter.sw(S1, -8, V0)
          emitter.sw(ZERO, -4, V0)

          emitter.addiu(T8, S0, 16) # consumed from free_bytes = req_bytes + 16B split hdr
          emitter.lw(T6, 0xB4, T0)
          emitter.subu(T6, T6, T8)
          emitter.bgez(T6, "pm_split_nonneg")
          emitter.nop
          emitter.move(T6, ZERO)
          emitter.label("pm_split_nonneg")
          emitter.sw(T6, 0xB4, T0)
          emitter.move(T1, S0)
          emitter.jump("pm_zero_payload")
          emitter.nop

          emitter.label("pm_reuse_whole")
          emitter.sw(T5, 0, T4) # *prev_next = next_free
          emitter.li(T3, MAGIC_ALIVE)
          emitter.sw(T3, -16, V0)
          emitter.sw(S1, -8, V0)
          emitter.sw(ZERO, -4, V0)
          emitter.lw(T6, 0xB4, T0)
          emitter.subu(T6, T6, T2)
          emitter.bgez(T6, "pm_reclaim_nonneg")
          emitter.nop
          emitter.move(T6, ZERO)
          emitter.label("pm_reclaim_nonneg")
          emitter.sw(T6, 0xB4, T0)
          emitter.move(T1, T2)
          emitter.jump("pm_zero_payload")
          emitter.nop

          emitter.label("pm_bump_heap")
          emitter.lw(T2, 0x8C, T0)
          emitter.bnez(T2, "pm_heap_init_ok")
          emitter.nop
          emitter.lui(T2, (HEAP_BASE >> 16).to_i32)
          emitter.label("pm_heap_init_ok")
          emitter.addiu(V0, T2, 16) # payload = hdr + 16 (16B aligned)
          emitter.addu(T3, V0, S0)  # next_heap_ptr = payload + req_bytes
          emitter.lui(T5, (HEAP_LIMIT >> 16).to_i32)
          emitter.sltu(T5, T3, T5)
          emitter.bnez(T5, "pm_heap_in_bounds")
          emitter.nop

          # OOM-Retry Safety Net: run full mark-coalesce-sweep GC once before panicking!
          emitter.bnez(S2, "pm_oom_trap")
          emitter.nop
          emitter.lw(T5, 0x68, T0) # gc_in_progress
          emitter.bnez(T5, "pm_oom_trap")
          emitter.nop
          emitter.ori(S2, ZERO, 1)
          emitter.call("Citrine_GCCycle")
          emitter.jump("pm_search_free")
          emitter.nop

          emitter.label("pm_oom_trap")
          emitter.jump("pm_after_oom")
          emitter.nop
          emitter.label("pm_oom_str")
          emitter.emit_string("Out of Heap Memory (18 MB limit exceeded)\n")
          emitter.label("pm_after_oom")
          emitter.la(A0, "pm_oom_str")
          emitter.call("citrine_vm_panic")

          emitter.label("pm_heap_in_bounds")
          emitter.sw(T3, 0x8C, T0)
          emitter.li(T5, MAGIC_ALIVE)
          emitter.sw(T5, -16, V0)
          emitter.sw(S0, -12, V0)
          emitter.sw(S1, -8, V0)
          emitter.sw(ZERO, -4, V0)
          emitter.move(T1, S0)

          emitter.label("pm_zero_payload")
          # Update GC allocation telemetry counters
          emitter.lw(T5, 0x60, T0)
          emitter.addu(T5, T5, T1)
          emitter.sw(T5, 0x60, T0) # gc_alloc_since_cycle
          emitter.lw(T5, 0x64, T0)
          emitter.addu(T5, T5, T1)
          emitter.sw(T5, 0x64, T0) # gc_total_bytes

          # Fast 128-bit quadword zeroing (V0 and T1 are guaranteed 16-byte aligned)
          emitter.move(T3, V0)
          emitter.move(T4, T1)
          emitter.label("pm_zero_loop")
          emitter.blez(T4, "pm_done")
          emitter.nop
          emitter.sq(ZERO, 0, T3)
          emitter.addiu(T3, T3, 16)
          emitter.addiu(T4, T4, -16)
          emitter.jump("pm_zero_loop")
          emitter.nop

          emitter.label("pm_done")
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_PointerFree" # A0 = payload ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)

          emitter.beqz(A0, "pf_unalloc")
          emitter.nop
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "pf_unalloc")
          emitter.nop
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)
          emitter.ori(T1, T1, 0x0010)
          emitter.sltu(T2, A0, T1)
          emitter.bnez(T2, "pf_unalloc")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x8C, T0)
          emitter.sltu(T2, A0, T1)
          emitter.beqz(T2, "pf_unalloc")
          emitter.nop

          emitter.lw(T2, -16, A0)
          emitter.li(T3, MAGIC_FREED)
          emitter.beq(T2, T3, "pf_double_free")
          emitter.nop
          emitter.li(T3, MAGIC_ALIVE)
          emitter.bne(T2, T3, "pf_unalloc")
          emitter.nop

          # Valid live chunk: decrement explicit alloc counter if flagged, mark FREED, poison payload, link into free-list
          emitter.lw(T4, -8, A0)
          emitter.lui(T5, (FLAG_EXPLICIT_MALLOC >> 16).to_i32)
          emitter.and_(T5, T4, T5)
          emitter.beqz(T5, "pf_no_exp_dec")
          emitter.nop
          emitter.lw(T5, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.blez(T5, "pf_no_exp_dec")
          emitter.nop
          emitter.addiu(T5, T5, -1)
          emitter.sw(T5, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.label("pf_no_exp_dec")

          emitter.li(T3, MAGIC_FREED)
          emitter.sw(T3, -16, A0)
          emitter.lw(T4, 0xB0, T0)
          emitter.sw(T4, -8, A0)
          emitter.sw(A0, 0xB0, T0)

          # Track free-list byte total in 0x700000B4 and poison freed payload with 0xDEADDEAD
          emitter.lw(T5, -12, A0)
          emitter.lw(T6, 0xB4, T0)
          emitter.addu(T6, T6, T5)
          emitter.sw(T6, 0xB4, T0)
          emitter.move(A1, T5)
          emitter.call("gc_poison_payload")

          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("pf_double_free")
          emitter.jump("pf_after_df_msg")
          emitter.nop
          emitter.label("pf_df_msg")
          emitter.emit_string("[CITRINE MEMORY ERROR] Double free detected\n")
          emitter.label("pf_after_df_msg")
          emitter.la(A0, "pf_df_msg")
          emitter.call("debug_puts")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("pf_unalloc")
          emitter.jump("pf_after_ua_msg")
          emitter.nop
          emitter.label("pf_ua_msg")
          emitter.emit_string("[CITRINE MEMORY ERROR] Free on unallocated pointer\n")
          emitter.label("pf_after_ua_msg")
          emitter.la(A0, "pf_ua_msg")
          emitter.call("debug_puts")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_PromoteScratchIfNeeded" # A0 = val -> V0 = heap-promoted copy if A0 is dynamic Tier-1 Scratch, else A0
          emitter.move(A1, ZERO)
          emitter.jump("Citrine_PromoteScratchCore")
          emitter.nop
          emitter.label("Citrine_PromoteScratchPreWm")
          emitter.ori(A1, ZERO, 1)
          emitter.label("Citrine_PromoteScratchCore")
          # Fast path: only dynamic Tier-1 Scratch ([0x700000F4] <= A0 < 0x00480000) needs promotion
          emitter.lui(T0, 0x0048)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "pscr_ret_same")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0xF4, T0) # post-init scratch watermark (0 before first BeginDrawing -> use 0x00400000 for container copy!)
          emitter.bnez(T2, "pscr_wm_ok")
          emitter.nop
          emitter.lui(T2, (SCRATCH_BASE >> 16).to_i32)
          emitter.label("pscr_wm_ok")
          emitter.sltu(T1, A0, T2)
          emitter.bnez(T1, "pscr_ret_same")
          emitter.nop
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "pscr_ret_same")
          emitter.nop
          emitter.lw(T1, -16, A0)
          emitter.li(T2, MAGIC_ALIVE)
          emitter.bne(T1, T2, "pscr_ret_same")
          emitter.nop

          # Slow path: clone scratch struct onto Managed GC Heap (and recursively promote nested scratch fields!)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # src_ptr
          emitter.sw(S1, 36, SP) # dst_ptr
          emitter.sw(S2, 32, SP) # field_idx_bytes
          emitter.sw(S3, 28, SP) # prefer_pre_wm (0 or 1)

          emitter.move(S0, A0)
          emitter.move(S3, A1)
          emitter.lw(A0, -12, S0) # payload_bytes
          emitter.lw(T0, -8, S0)
          emitter.bgez(T0, "pscr_scannable")
          emitter.nop
          # Atomic leaf in Scratch (e.g. Scratch String 0x8000F005): raw word copy without pointer recursion
          emitter.li(A1, (FLAG_NO_SCAN | 0xF008_u32))
          emitter.move(A2, S3)
          emitter.call("Citrine_HeapAllocCore")
          emitter.move(S1, V0)
          emitter.lw(T0, -8, S0)
          emitter.lw(T1, -4, S0)
          emitter.sw(T0, -8, S1)
          emitter.sw(T1, -4, S1)
          emitter.lw(T2, -12, S0)
          emitter.move(T3, S0)
          emitter.move(T4, S1)
          emitter.label("pscr_atomic_cpy")
          emitter.blez(T2, "pscr_done")
          emitter.nop
          emitter.lw(T5, 0, T3)
          emitter.sw(T5, 0, T4)
          emitter.addiu(T3, T3, 4)
          emitter.addiu(T4, T4, 4)
          emitter.addiu(T2, T2, -4)
          emitter.jump("pscr_atomic_cpy")
          emitter.nop

          emitter.label("pscr_scannable")
          emitter.ori(A1, ZERO, 0xF008)
          emitter.move(A2, S3)
          emitter.call("Citrine_HeapAllocCore")
          emitter.move(S1, V0)

          emitter.lw(T0, -8, S0) # class_id
          emitter.lw(T1, -4, S0) # field_count
          emitter.sw(T0, -8, S1)
          emitter.sw(T1, -4, S1)

          emitter.move(S2, ZERO)
          emitter.label("pscr_copy_fields")
          emitter.lw(T2, -12, S0) # reload payload_bytes (T2 is volatile across recursive call!)
          emitter.sltu(T3, S2, T2)
          emitter.beqz(T3, "pscr_done")
          emitter.nop
          emitter.addu(T4, S0, S2)
          emitter.lw(A0, 0, T4)
          emitter.move(A1, S3)
          emitter.call("Citrine_PromoteScratchCore")
          emitter.addu(T5, S1, S2)
          emitter.sw(V0, 0, T5)
          emitter.addiu(S2, S2, 4)
          emitter.jump("pscr_copy_fields")
          emitter.nop

          emitter.label("pscr_done")
          emitter.move(V0, S1)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)

          emitter.label("pscr_ret_same")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ContextSet"
          # Push current heap_ptr (SPRAM_HEAP_TOP) onto 8-deep context watermark stack (SPRAM_CONTEXT_STACK + depth*4)
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.bnez(T1, "ctx_set_hp_ok")
          emitter.nop
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)
          emitter.sw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.label("ctx_set_hp_ok")
          emitter.lw(T2, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.sltiu(T3, T2, MM::MAX_CONTEXT_DEPTH)
          emitter.beqz(T3, "ctx_set_ovf_panic")
          emitter.nop
          emitter.sll(T3, T2, 2)
          emitter.addu(T3, T0, T3)
          emitter.sw(T1, MM::SPRAM_CONTEXT_STACK, T3)
          emitter.addiu(T2, T2, 1)
          emitter.sw(T2, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("ctx_set_ovf_panic")
          emitter.jump("ctx_after_ovf_msg")
          emitter.nop
          emitter.label("ctx_ovf_msg")
          emitter.emit_string("VM Context Stack Overflow (> 8 nested arenas)\n")
          emitter.label("ctx_after_ovf_msg")
          emitter.la(A0, "ctx_ovf_msg")
          emitter.jump("citrine_vm_panic")
          emitter.nop
        when "Citrine_ContextClear"
          # Pop watermark W from context stack, transitively mark any post-W chunks ([W + 16 .. old_top))
          # that escaped into pre-context roots (.bss, persistent Scratch, or live pre-context Heap containers < W),
          # poison & reclaim all unreachable post-W chunks, and rewind heap_top to max(W, highest_survivor_end)!
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)
          emitter.sw(S4, 24, SP)
          emitter.sw(S5, 20, SP)
          emitter.sw(S6, 16, SP)
          emitter.sw(S7, 12, SP)

          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(S1, MM::SPRAM_HEAP_TOP, T0) # S1 = old_top
          emitter.sw(S1, 4, SP)                  # preserve initial old_top at 4(SP)
          emitter.lw(T2, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T2, "ctx_clr_empty")
          emitter.nop
          emitter.addiu(T2, T2, -1)
          emitter.sw(T2, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.sll(T3, T2, 2)
          emitter.addu(T3, T0, T3)
          emitter.lw(T1, MM::SPRAM_CONTEXT_STACK, T3) # T1 = W (watermark)
          emitter.jump("ctx_clr_apply")
          emitter.nop

          emitter.label("ctx_clr_empty")
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)

          emitter.label("ctx_clr_apply")
          emitter.sw(T1, 8, SP) # save W at 8(SP)
          emitter.beqz(S1, "ctx_clr_fast_store")
          emitter.nop
          emitter.sltu(T7, T1, S1) # W < old_top?
          emitter.bnez(T7, "ctx_mark_escaped")
          emitter.nop
          emitter.move(T1, S1)
          emitter.sw(T1, 8, SP)
          emitter.jump("ctx_clr_fast_store")
          emitter.nop

          # --- 1. Mark any post-watermark chunks ([W + 16 .. S1)) reachable from pre-context roots ---
          emitter.label("ctx_mark_escaped")
          emitter.addiu(S0, T1, 16)                        # S0 = W + 16 (first post-watermark payload ptr)
          emitter.lui(S2, (MARK_STACK_BASE >> 16).to_i32)  # S2 = mark_sp
          emitter.lui(S3, (MARK_STACK_LIMIT >> 16).to_i32) # S3 = mark_limit

          # 1a. Static .bss class/module variables, exception save slots & C callback Proc roots
          emitter.lui(A0, (MM::CLASS_PROP_BASE >> 16).to_i32)
          emitter.lui(A1, (MM::C_CALLBACK_PROCS_LIMIT >> 16).to_i32)
          emitter.ori(A1, A1, (MM::C_CALLBACK_PROCS_LIMIT & 0xFFFF).to_i32)
          emitter.call("gc_mark_range")

          # Root runtime-owned VFS DISC.TOC pointer (0x002B0104) & active overlay shared state (0x002B0158)
          emitter.lui(A0, (MM::PERIPH_BSS_BASE >> 16).to_i32)
          emitter.ori(A0, A0, ((MM::PERIPH_BSS_BASE & 0xFFFF) + 0x0104).to_i32)
          emitter.addiu(A1, A0, 0x5C)
          emitter.call("gc_mark_range")

          # Root active overlay .ovl_bss during inner make_vm_context blocks (already zeroed before outer OverlayUnload!)
          emitter.lui(T0, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T1, 0x00, T0)
          emitter.li(T2, MM::OVERLAY_HDR_MAGIC)
          emitter.bne(T1, T2, "ctx_skip_ovl_bss")
          emitter.nop
          emitter.lw(T1, 0x04, T0)
          emitter.beqz(T1, "ctx_skip_ovl_bss")
          emitter.nop
          emitter.lw(T3, 0x18, T0)
          emitter.blez(T3, "ctx_skip_ovl_bss")
          emitter.nop
          emitter.lui(A0, (MM::OVERLAY_BSS_BASE >> 16).to_i32)
          emitter.addu(A1, A0, T3)
          emitter.li(T4, MM::OVERLAY_BSS_SAFE_LIMIT)
          emitter.sltu(T5, T4, A1)
          emitter.beqz(T5, "ctx_ovl_bss_do")
          emitter.nop
          emitter.move(A1, T4)
          emitter.label("ctx_ovl_bss_do")
          emitter.call("gc_mark_range")
          emitter.label("ctx_skip_ovl_bss")

          # 1b. Persistent pre-init Tier-1 Scratch structs (0x00400000..[SPRAM_POST_INIT_MARK])
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(A1, MM::SPRAM_POST_INIT_MARK, T0)
          emitter.beqz(A1, "ctx_skip_perm_scr")
          emitter.nop
          emitter.lui(A0, (SCRATCH_BASE >> 16).to_i32)
          emitter.call("gc_mark_range")
          emitter.label("ctx_skip_perm_scr")
          emitter.call("gc_drain_worklist")

          # 1c. Live pre-context Managed Heap containers/objects ([HEAP_BASE + 16 .. W))
          emitter.lui(S7, (HEAP_BASE >> 16).to_i32)
          emitter.ori(S7, S7, 16)
          emitter.label("ctx_pre_heap_loop")
          emitter.lw(T1, 8, SP) # T1 = W
          emitter.sltu(T2, S7, T1)
          emitter.beqz(T2, "ctx_prune_pre_free")
          emitter.nop
          emitter.lw(T5, -12, S7) # payload_bytes
          emitter.blez(T5, "ctx_prune_pre_free")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "ctx_prune_pre_free")
          emitter.nop
          emitter.lw(T4, -16, S7)
          emitter.li(T6, MAGIC_ALIVE)
          emitter.bne(T4, T6, "ctx_pre_heap_next")
          emitter.nop
          emitter.lw(T4, -8, S7)
          emitter.bltz(T4, "ctx_pre_heap_next") # FLAG_NO_SCAN -> atomic leaf cannot reference post-W chunks
          emitter.nop
          emitter.sltu(T6, S2, S3)
          emitter.beqz(T6, "ctx_pre_heap_next")
          emitter.nop
          emitter.sw(S7, 0, S2)
          emitter.addiu(S2, S2, 4)
          emitter.call("gc_drain_worklist")
          emitter.lw(T5, -12, S7) # reload payload_bytes after drain
          emitter.label("ctx_pre_heap_next")
          emitter.addu(S7, S7, T5)
          emitter.addiu(S7, S7, 16)
          emitter.jump("ctx_pre_heap_loop")
          emitter.nop

          # --- 2. Prune existing free-list nodes >= W before sweeping [W + 16 .. S1) ---
          emitter.label("ctx_prune_pre_free")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, 8, SP) # W
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD)
          emitter.move(T6, ZERO)
          emitter.label("ctx_pre_prune_loop")
          emitter.lw(T5, 0, T4)
          emitter.beqz(T5, "ctx_pre_prune_done")
          emitter.nop
          emitter.sltu(T7, T5, T1)
          emitter.beqz(T7, "ctx_pre_unlink")
          emitter.nop
          emitter.lw(T7, -12, T5)
          emitter.addu(T6, T6, T7)
          emitter.addiu(T4, T5, -8)
          emitter.jump("ctx_pre_prune_loop")
          emitter.nop
          emitter.label("ctx_pre_unlink")
          emitter.lw(T7, -8, T5)
          emitter.sw(T7, 0, T4)
          emitter.jump("ctx_pre_prune_loop")
          emitter.nop
          emitter.label("ctx_pre_prune_done")
          emitter.sw(T6, MM::SPRAM_FREE_BYTES, T0)

          # --- 3. Sweep [W + 16 .. S1): keep MAGIC_MARKED survivors alive, poison & coalesce dead chunks ---
          emitter.move(S4, S0)   # curr = W + 16
          emitter.move(S5, ZERO) # trailing/active post-W free run
          emitter.label("ctx_sweep_loop")
          emitter.sltu(T6, S4, S1)
          emitter.beqz(T6, "ctx_sweep_trim")
          emitter.nop
          emitter.lw(T7, -12, S4) # payload_bytes
          emitter.blez(T7, "ctx_sweep_trim")
          emitter.nop
          emitter.andi(T6, T7, 0xF)
          emitter.bnez(T6, "ctx_sweep_trim")
          emitter.nop
          emitter.lw(T8, -16, S4)
          emitter.li(T9, MAGIC_MARKED)
          emitter.beq(T8, T9, "ctx_keep_survivor")
          emitter.nop
          emitter.li(T9, MAGIC_FREED)
          emitter.beq(T8, T9, "ctx_coalesce_dead")
          emitter.nop

          # Newly reclaimed MAGIC_ALIVE arena chunk: preserve explicit C malloc/new (FLAG_C_PINNED)
          emitter.lw(T8, -8, S4)
          emitter.lui(T9, (Citrine::Runtime::ObjectLayout::FLAG_C_PINNED >> 16).to_i32)
          emitter.and_(T9, T8, T9)
          emitter.bnez(T9, "ctx_keep_survivor")
          emitter.nop
          emitter.lui(T9, (FLAG_EXPLICIT_MALLOC >> 16).to_i32)
          emitter.and_(T9, T8, T9)
          emitter.beqz(T9, "ctx_no_exp_dec")
          emitter.nop
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T9, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.blez(T9, "ctx_no_exp_dec")
          emitter.nop
          emitter.addiu(T9, T9, -1)
          emitter.sw(T9, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.label("ctx_no_exp_dec")
          emitter.move(A0, S4)
          emitter.move(A1, T7)
          emitter.call("gc_poison_payload")
          emitter.lw(T7, -12, S4)

          emitter.label("ctx_coalesce_dead")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.beqz(S5, "ctx_new_free_run")
          emitter.nop
          emitter.addiu(T8, T7, 16)
          emitter.lw(T9, -12, S5)
          emitter.addu(T9, T9, T8)
          emitter.sw(T9, -12, S5)
          emitter.lw(T9, MM::SPRAM_FREE_BYTES, T0)
          emitter.addu(T9, T9, T8)
          emitter.sw(T9, MM::SPRAM_FREE_BYTES, T0)
          # Poison S4's absorbed 16B header so the entire merged payload is uniformly 0xDEADDEAD
          emitter.li(T9, MM::DEAD_PAYLOAD_POISON)
          emitter.sw(T9, -16, S4)
          emitter.sw(T9, -12, S4)
          emitter.sw(T9, -8, S4)
          emitter.sw(T9, -4, S4)
          emitter.jump("ctx_sweep_next")
          emitter.nop

          emitter.label("ctx_new_free_run")
          emitter.li(T9, MAGIC_FREED)
          emitter.sw(T9, -16, S4)
          emitter.lw(T9, MM::SPRAM_FREE_LIST_HEAD, T0)
          emitter.sw(T9, -8, S4)
          emitter.sw(S4, MM::SPRAM_FREE_LIST_HEAD, T0)
          emitter.lw(T9, MM::SPRAM_FREE_BYTES, T0)
          emitter.addu(T9, T9, T7)
          emitter.sw(T9, MM::SPRAM_FREE_BYTES, T0)
          emitter.move(S5, S4)
          emitter.jump("ctx_sweep_next")
          emitter.nop

          emitter.label("ctx_keep_survivor")
          emitter.li(T9, MAGIC_ALIVE)
          emitter.sw(T9, -16, S4)
          emitter.move(S5, ZERO)

          emitter.label("ctx_sweep_next")
          emitter.addu(S4, S4, T7)
          emitter.addiu(S4, S4, 16)
          emitter.jump("ctx_sweep_loop")
          emitter.nop

          # Trim trailing free run S5 off heap_top -> rewinds all the way to W when zero post-W chunks escaped!
          emitter.label("ctx_sweep_trim")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.beqz(S5, "ctx_clr_ret")
          emitter.nop
          emitter.lw(T7, -12, S5)
          emitter.lw(T8, -8, S5)
          emitter.sw(T8, MM::SPRAM_FREE_LIST_HEAD, T0)
          emitter.lw(T9, MM::SPRAM_FREE_BYTES, T0)
          emitter.subu(T9, T9, T7)
          emitter.bgez(T9, "ctx_trim_fb_ok")
          emitter.nop
          emitter.move(T9, ZERO)
          emitter.label("ctx_trim_fb_ok")
          emitter.sw(T9, MM::SPRAM_FREE_BYTES, T0)
          emitter.addiu(T1, S5, -16)
          emitter.sw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.jump("ctx_clr_ret")
          emitter.nop

          emitter.label("ctx_clr_fast_store")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, 8, SP)
          emitter.sw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD)
          emitter.move(T6, ZERO)
          emitter.label("ctx_fast_prune_loop")
          emitter.lw(T5, 0, T4)
          emitter.beqz(T5, "ctx_fast_prune_done")
          emitter.nop
          emitter.sltu(T7, T5, T1)
          emitter.beqz(T7, "ctx_fast_unlink")
          emitter.nop
          emitter.lw(T7, -12, T5)
          emitter.addu(T6, T6, T7)
          emitter.addiu(T4, T5, -8)
          emitter.jump("ctx_fast_prune_loop")
          emitter.nop
          emitter.label("ctx_fast_unlink")
          emitter.lw(T7, -8, T5)
          emitter.sw(T7, 0, T4)
          emitter.jump("ctx_fast_prune_loop")
          emitter.nop
          emitter.label("ctx_fast_prune_done")
          emitter.sw(T6, MM::SPRAM_FREE_BYTES, T0)

          emitter.label("ctx_clr_ret")
          # Zero any rewound unmapped tail [new_heap_top .. initial_old_top) (16B aligned)
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_HEAP_TOP, T0)
          emitter.lw(T2, 4, SP)
          emitter.beqz(T1, "ctx_clr_zdone")
          emitter.nop
          emitter.addiu(T3, ZERO, -16)
          emitter.addiu(T1, T1, 15)
          emitter.and_(T1, T1, T3)
          emitter.addiu(T2, T2, 15)
          emitter.and_(T2, T2, T3)
          emitter.label("ctx_clr_zloop")
          emitter.sltu(T4, T1, T2)
          emitter.beqz(T4, "ctx_clr_zdone")
          emitter.nop
          emitter.sq(ZERO, 0, T1)
          emitter.addiu(T1, T1, 16)
          emitter.j("ctx_clr_zloop")
          emitter.nop
          emitter.label("ctx_clr_zdone")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(S7, 12, SP)
          emitter.lw(S6, 16, SP)
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        else
          return emit_gc_mark_sweep_stub(sname, emitter, profile)
        end
        true
      end
    end
  end
end
