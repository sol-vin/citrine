require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      HEAP_BASE          = Citrine::Runtime::MemoryMap::HEAP_BASE
      HEAP_LIMIT         = Citrine::Runtime::MemoryMap::HEAP_LIMIT
      SCRATCH_BASE       = Citrine::Runtime::MemoryMap::SCRATCH_BASE
      SCRATCH_LIMIT      = Citrine::Runtime::MemoryMap::SCRATCH_LIMIT
      REG_OVERFLOW_BASE  = Citrine::Runtime::MemoryMap::REG_OVERFLOW_BASE
      REG_OVERFLOW_LIM   = Citrine::Runtime::MemoryMap::REG_OVERFLOW_LIMIT
      MARK_STACK_BASE    = Citrine::Runtime::MemoryMap::MARK_STACK_BASE
      MARK_STACK_LIMIT   = Citrine::Runtime::MemoryMap::MARK_STACK_LIMIT
      MAGIC_ALIVE        = Citrine::Runtime::ObjectLayout::MAGIC_ALIVE
      MAGIC_MARKED       = Citrine::Runtime::ObjectLayout::MAGIC_MARKED
      MAGIC_FREED        = Citrine::Runtime::ObjectLayout::MAGIC_FREED
      FLAG_NO_SCAN       = Citrine::Runtime::ObjectLayout::FLAG_NO_SCAN
      FLAG_HAS_FINALIZER = Citrine::Runtime::ObjectLayout::FLAG_HAS_FINALIZER
      FLAG_IS_STRUCT     = Citrine::Runtime::ObjectLayout::FLAG_IS_STRUCT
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
        when "Citrine_PointerMallocAtomic" # A0 = byte_size -> V0 = 16B-aligned atomic leaf payload ptr
          emitter.li(A1, (FLAG_NO_SCAN | 0xF008_u32))
          emitter.jump("Citrine_HeapAlloc")
          emitter.nop
        when "Citrine_PointerMalloc" # A0 = byte_size -> V0 = 16B-aligned scannable payload ptr
          emitter.ori(A1, ZERO, 0xF008)
          emitter.label("Citrine_HeapAlloc")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)

          emitter.move(S1, A1)   # initial_tag_and_flags
          emitter.move(S2, ZERO) # did_gc_retry = 0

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
          # If inside a VM context arena (context_depth > 0), only reuse free blocks >= active watermark!
          emitter.move(T9, ZERO)
          emitter.lw(T1, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T1, "pm_wm_ready")
          emitter.nop
          emitter.addiu(T1, T1, -1)
          emitter.sll(T1, T1, 2)
          emitter.addu(T1, T0, T1)
          emitter.lw(T9, MM::SPRAM_CONTEXT_STACK, T1)
          emitter.label("pm_wm_ready")
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD) # T4 = &prev_next
          emitter.lw(V0, 0, T4)                           # V0 = curr payload ptr

          emitter.label("pm_free_loop")
          emitter.beqz(V0, "pm_bump_heap")
          emitter.nop
          emitter.lw(T2, -16, V0) # magic
          emitter.li(T3, MAGIC_FREED)
          emitter.bne(T2, T3, "pm_bump_heap")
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

          emitter.label("pm_reuse_block")
          emitter.lw(T5, -8, V0) # next_free
          # Check if block is large enough to split: avail_bytes >= req_bytes + 48
          emitter.addiu(T6, S0, 48)
          emitter.sltu(T7, T2, T6)
          emitter.bnez(T7, "pm_reuse_whole")
          emitter.nop

          # Split oversized free block into [V0: S0 bytes] + [rem_ptr: (T2 - S0 - 16) bytes]
          emitter.addu(T6, V0, S0)      # rem_hdr
          emitter.addiu(T7, T6, 16)     # rem_ptr (16B aligned)
          emitter.subu(T8, T2, S0)
          emitter.addiu(T8, T8, -16)    # rem_bytes
          emitter.li(T3, MAGIC_FREED)
          emitter.sw(T3, -16, T7)
          emitter.sw(T8, -12, T7)
          emitter.sw(T5, -8, T7)
          emitter.sw(ZERO, -4, T7)
          emitter.sw(T7, 0, T4)         # *prev_next = rem_ptr

          emitter.li(T3, MAGIC_ALIVE)
          emitter.sw(T3, -16, V0)
          emitter.sw(S0, -12, V0)
          emitter.sw(S1, -8, V0)
          emitter.sw(ZERO, -4, V0)

          emitter.addiu(T8, S0, 16)     # consumed from free_bytes = req_bytes + 16B split hdr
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
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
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

          # Valid live chunk: mark FREED, poison payload, link into free-list
          emitter.li(T3, MAGIC_FREED)
          emitter.sw(T3, -16, A0)
          emitter.lw(T4, 0xB0, T0)
          emitter.sw(T4, -8, A0)
          emitter.sw(A0, 0xB0, T0)

          # Track free-list byte total in 0x700000B4
          emitter.lw(T5, -12, A0)
          emitter.lw(T6, 0xB4, T0)
          emitter.addu(T6, T6, T5)
          emitter.sw(T6, 0xB4, T0)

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
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # src_ptr
          emitter.sw(S1, 20, SP) # dst_ptr
          emitter.sw(S2, 16, SP) # field_idx_bytes

          emitter.move(S0, A0)
          emitter.lw(A0, -12, S0) # payload_bytes
          emitter.call("Citrine_PointerMalloc")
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
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.addu(T5, S1, S2)
          emitter.sw(V0, 0, T5)
          emitter.addiu(S2, S2, 4)
          emitter.jump("pscr_copy_fields")
          emitter.nop

          emitter.label("pscr_done")
          emitter.move(V0, S1)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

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
          # Pop watermark from context stack, clamp new_top = min(heap_top, watermark),
          # poison reclaimed [new_top .. old_top) headers with MAGIC_FREED, and prune free-list >= new_top
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T8, MM::SPRAM_HEAP_TOP, T0) # T8 = old_top
          emitter.lw(T2, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T2, "ctx_clr_empty")
          emitter.nop
          emitter.addiu(T2, T2, -1)
          emitter.sw(T2, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.sll(T3, T2, 2)
          emitter.addu(T3, T0, T3)
          emitter.lw(T1, MM::SPRAM_CONTEXT_STACK, T3) # T1 = watermark
          emitter.jump("ctx_clr_apply")
          emitter.nop

          emitter.label("ctx_clr_empty")
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)

          emitter.label("ctx_clr_apply")
          # Guard against GC heap-top trim below watermark: new_top = min(old_top, watermark)
          emitter.beqz(T8, "ctx_clr_store_top")
          emitter.nop
          emitter.sltu(T7, T8, T1) # old_top < watermark?
          emitter.beqz(T7, "ctx_poison_init")
          emitter.nop
          emitter.move(T1, T8)
          emitter.jump("ctx_clr_store_top")
          emitter.nop

          # Stamp MAGIC_FREED on reclaimed chunk headers in [T1 + 16 .. T8) for deterministic UAF detection
          emitter.label("ctx_poison_init")
          emitter.addiu(T4, T1, 16)
          emitter.li(T9, MAGIC_FREED)
          emitter.label("ctx_poison_loop")
          emitter.sltu(T7, T4, T8)
          emitter.beqz(T7, "ctx_clr_store_top")
          emitter.nop
          emitter.lw(T5, -12, T4) # payload_bytes
          emitter.blez(T5, "ctx_clr_store_top")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "ctx_clr_store_top")
          emitter.nop
          emitter.sw(T9, -16, T4)
          emitter.addu(T4, T4, T5)
          emitter.addiu(T4, T4, 16)
          emitter.jump("ctx_poison_loop")
          emitter.nop

          emitter.label("ctx_clr_store_top")
          emitter.sw(T1, MM::SPRAM_HEAP_TOP, T0)
          # Prune free-list entries >= T1 and recompute free_bytes (SPRAM_FREE_BYTES)
          emitter.addiu(T4, T0, MM::SPRAM_FREE_LIST_HEAD)
          emitter.move(T6, ZERO)
          emitter.label("ctx_prune_loop")
          emitter.lw(T5, 0, T4)
          emitter.beqz(T5, "ctx_prune_done")
          emitter.nop
          emitter.sltu(T7, T5, T1) # node < new_top?
          emitter.beqz(T7, "ctx_unlink_node")
          emitter.nop
          emitter.lw(T7, -12, T5)
          emitter.addu(T6, T6, T7)
          emitter.addiu(T4, T5, -8)
          emitter.jump("ctx_prune_loop")
          emitter.nop
          emitter.label("ctx_unlink_node")
          emitter.lw(T7, -8, T5)
          emitter.sw(T7, 0, T4)
          emitter.jump("ctx_prune_loop")
          emitter.nop

          emitter.label("ctx_prune_done")
          emitter.sw(T6, MM::SPRAM_FREE_BYTES, T0)
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MemoryStats"
          # Live allocated heap bytes = (heap_ptr - HEAP_BASE) - free_list_bytes
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x8C, T0)
          emitter.lui(T2, (HEAP_BASE >> 16).to_i32)
          emitter.subu(V0, T1, T2)
          emitter.lw(T3, 0xB4, T0)
          emitter.subu(V0, V0, T3)
          emitter.bgez(V0, "ms_nonneg")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.label("ms_nonneg")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GCEnable"
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x58, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GCDisable"
          emitter.lui(T0, 0x7000)
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x58, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GCStats"
          # Returns 4-field GC::Stats struct in Tier-1 Scratch: {heap_size, free_bytes, unmapped_bytes, total_bytes}
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.ori(A0, ZERO, 0xF028)
          emitter.ori(A1, ZERO, 4)
          emitter.ori(A2, ZERO, 1) # Tier-1 Scratch struct
          emitter.call("Citrine_ObjectNew")
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x8C, T0) # heap_top
          emitter.bnez(T1, "gcs_ht_ok")
          emitter.nop
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)
          emitter.label("gcs_ht_ok")
          emitter.lui(T2, (HEAP_BASE >> 16).to_i32)
          emitter.subu(T3, T1, T2) # heap_size
          emitter.lw(T4, 0xB4, T0) # free_bytes
          emitter.lui(T5, (HEAP_LIMIT >> 16).to_i32)
          emitter.subu(T5, T5, T1) # unmapped_bytes
          emitter.lw(T6, 0x64, T0) # total_bytes
          emitter.sw(T3, 0, V0)
          emitter.sw(T4, 4, V0)
          emitter.sw(T5, 8, V0)
          emitter.sw(T6, 12, V0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_GCCycle"
          # Production Transitive Worklist Mark-and-Coalescing-Sweep Collector.
          # Save RA, FP, S0..S7 onto SP first so SP root scan automatically covers all callee-saved registers!
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(FP, 56, SP)
          emitter.sw(S0, 52, SP)
          emitter.sw(S1, 48, SP)
          emitter.sw(S2, 44, SP)
          emitter.sw(S3, 40, SP)
          emitter.sw(S4, 36, SP)
          emitter.sw(S5, 32, SP)
          emitter.sw(S6, 28, SP)
          emitter.sw(S7, 24, SP)

          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x68, T0) # re-entrancy guard: gc_in_progress
          emitter.bnez(T1, "gc_ret_zero")
          emitter.nop

          emitter.lw(S1, 0x8C, T0) # S1 = heap_top
          emitter.lui(S0, (HEAP_BASE >> 16).to_i32)
          emitter.sltu(T3, S0, S1)
          emitter.beqz(T3, "gc_ret_zero")
          emitter.nop
          emitter.addiu(S0, S0, 16) # S0 = first valid payload ptr (HEAP_BASE + 16)

          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, MM::SPRAM_GC_IN_PROGRESS, T0)
          emitter.lw(T2, MM::SPRAM_GC_CYCLES, T0)
          emitter.addiu(T2, T2, 1)
          emitter.sw(T2, MM::SPRAM_GC_CYCLES, T0)

          emitter.lui(S2, (MARK_STACK_BASE >> 16).to_i32)  # S2 = mark_sp
          emitter.lui(S3, (MARK_STACK_LIMIT >> 16).to_i32) # S3 = mark_limit

          # --- 1a. Scan Active SPRAM Virtual Registers (0x70000400 .. active_spram_end) ---
          emitter.lui(A0, 0x7000)
          emitter.ori(A0, A0, 0x0400)
          emitter.lw(A1, 0x6C, T0) # active_spram_end
          emitter.lw(T2, 0x84, T0) # current_fiber_idx
          emitter.bgez(T2, "gc_spram_in_fib")
          emitter.nop
          emitter.lui(T3, 0x7000)
          emitter.sltu(T3, FP, T3)
          emitter.bnez(T3, "gc_spram_clamp")
          emitter.nop
          emitter.addiu(T4, FP, 256)
          emitter.sltu(T5, A1, T4)
          emitter.beqz(T5, "gc_spram_clamp")
          emitter.nop
          emitter.move(A1, T4)
          emitter.jump("gc_spram_clamp")
          emitter.nop

          emitter.label("gc_spram_in_fib")
          emitter.lw(T4, 0x3D4, T0) # saved main FP
          emitter.addiu(T4, T4, 256)
          emitter.sltu(T5, A1, T4)
          emitter.beqz(T5, "gc_spram_clamp")
          emitter.nop
          emitter.move(A1, T4)

          emitter.label("gc_spram_clamp")
          emitter.lui(T4, 0x7000)
          emitter.ori(T4, T4, 0x2F00)
          emitter.sltu(T5, T4, A1)
          emitter.beqz(T5, "gc_spram_do")
          emitter.nop
          emitter.move(A1, T4)
          emitter.label("gc_spram_do")
          emitter.call("gc_mark_range")

          # --- 1b. Scan Saved Main Context, Active Exception Object & Unwind Frames in SPRAM ---
          emitter.lui(A0, MM::SPRAM_UPPER16)
          emitter.ori(A0, A0, MM::SPRAM_CURRENT_EXC)
          emitter.addiu(A1, A0, 8)
          emitter.call("gc_mark_range")
          emitter.lui(A0, MM::SPRAM_UPPER16)
          emitter.ori(A0, A0, MM::SPRAM_MAIN_SAVED_CTX)
          emitter.addiu(A1, A0, 48) # covers RA, SP, S0..S7, FP (0x03C0..0x03EC)
          emitter.call("gc_mark_range")
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_EXC_DEPTH, T0)
          emitter.blez(T1, "gc_skip_exc_frames")
          emitter.nop
          emitter.sll(T1, T1, 5)
          emitter.ori(A0, T0, MM::SPRAM_EXC_UNWIND_STACK)
          emitter.addu(A1, A0, T1)
          emitter.call("gc_mark_range")
          emitter.label("gc_skip_exc_frames")

          # --- 1c. Scan Overflow Virtual Register Stack (0x01C00000 .. overflow_top) ---
          emitter.lui(T0, 0x7000)
          emitter.lui(A0, (REG_OVERFLOW_BASE >> 16).to_i32)
          emitter.lw(A1, 0xA4, T0)
          emitter.call("gc_mark_range")

          # --- 1d. Scan Main EE Stack (and active Fiber stack if inside a Fiber) ---
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0x84, T0) # current_fiber_idx
          emitter.bgez(T2, "gc_stack_in_fib")
          emitter.nop
          emitter.move(A0, SP)
          emitter.lui(A1, 0x01FF)
          emitter.ori(A1, A1, 0xFFF0)
          emitter.call("gc_mark_range")
          emitter.jump("gc_scan_fibers_init")
          emitter.nop

          emitter.label("gc_stack_in_fib")
          emitter.move(A0, SP)
          emitter.lui(T3, 0xFFFF)
          emitter.ori(T3, T3, 0x8000)
          emitter.and_(A1, SP, T3)
          emitter.addiu(A1, A1, 0x7FF0)
          emitter.call("gc_mark_range")
          emitter.lui(T0, 0x7000)
          emitter.lw(A0, 0x3C4, T0)
          emitter.lui(A1, 0x01FF)
          emitter.ori(A1, A1, 0xFFF0)
          emitter.call("gc_mark_range")

          # --- 1e. Scan All Active Fiber Slots (0 .. fiber_count - 1 where FCB state != 0) ---
          emitter.label("gc_scan_fibers_init")
          emitter.move(S4, ZERO) # slot = 0
          emitter.label("gc_scan_fibers_loop")
          emitter.lui(T0, 0x7000)
          emitter.lw(S5, 0x88, T0) # fiber_count
          emitter.sltu(T1, S4, S5)
          emitter.beqz(T1, "gc_scan_bss_init")
          emitter.nop
          emitter.sll(T2, S4, 5)
          emitter.ori(S6, T0, 0x3400)
          emitter.addu(S6, S6, T2) # S6 = FCB addr
          emitter.lw(T3, 0, S6)    # state
          emitter.beqz(T3, "gc_scan_fibers_next")
          emitter.nop

          # Scan FCB saved S0/S1 (fcb + 24 .. fcb + 32)
          emitter.addiu(A0, S6, 24)
          emitter.addiu(A1, S6, 32)
          emitter.call("gc_mark_range")

          # Compute slot_base = 0x01D00000 + (S4 << 15)
          emitter.lui(S7, 0x01D0)
          emitter.sll(T2, S4, 15)
          emitter.addu(S7, S7, T2)

          # Scan fiber register window [slot_base .. fib_fp + 1024] (clamped to slot_base + 0x4000)
          emitter.lui(T0, 0x7000)
          emitter.lw(T3, 0x84, T0)
          emitter.bne(S4, T3, "gc_fib_saved_regs")
          emitter.nop
          emitter.lw(T4, 56, SP) # caller FP saved in our prologue
          emitter.move(T5, SP)
          emitter.jump("gc_fib_do_scan")
          emitter.nop

          emitter.label("gc_fib_saved_regs")
          emitter.lw(T4, 12, S6) # saved_fp
          emitter.lw(T5, 8, S6)  # saved_sp

          emitter.label("gc_fib_do_scan")
          emitter.move(A0, S7)
          emitter.addiu(A1, T4, 1024)
          emitter.addiu(T6, S7, 0x4000)
          emitter.sltu(T7, T6, A1)
          emitter.beqz(T7, "gc_fib_fp_ok")
          emitter.nop
          emitter.move(A1, T6)
          emitter.label("gc_fib_fp_ok")
          emitter.sw(T5, 20, SP)
          emitter.call("gc_mark_range")

          # Scan fiber MIPS stack [fib_sp .. slot_base + 0x7FF0]
          emitter.lw(A0, 20, SP)
          emitter.addiu(A1, S7, 0x7FF0)
          emitter.call("gc_mark_range")

          emitter.label("gc_scan_fibers_next")
          emitter.addiu(S4, S4, 1)
          emitter.jump("gc_scan_fibers_loop")
          emitter.nop

          # --- 1f. Scan Static .bss Class/Module Properties & Saved Unwind $s2..$s7 (0x002A0000..0x002AC200) ---
          emitter.label("gc_scan_bss_init")
          emitter.lui(A0, (MM::CLASS_PROP_BASE >> 16).to_i32)
          emitter.lui(A1, (MM::EXC_SAVED_REGS_LIMIT >> 16).to_i32)
          emitter.ori(A1, A1, (MM::EXC_SAVED_REGS_LIMIT & 0xFFFF).to_i32)
          emitter.call("gc_mark_range")

          # --- 1g. Scan Persistent & Live In-Frame Tier-1 Scratch Structs (0x00400000 .. max(watermark, scratch_ptr)) ---
          # At V-Blank (EndDrawing), scratch_ptr (0xA0) is already rewound to watermark (0xF4), avoiding false retention.
          # During mid-frame auto-GC (Citrine_HeapAlloc), scratch_ptr >= watermark so live in-frame structs stay rooted!
          emitter.lui(T0, 0x7000)
          emitter.lui(A0, (SCRATCH_BASE >> 16).to_i32)
          emitter.lw(A1, 0xF4, T0)
          emitter.lw(T1, 0xA0, T0)
          emitter.sltu(T2, A1, T1)
          emitter.beqz(T2, "gc_scr_wm_ready")
          emitter.nop
          emitter.move(A1, T1)
          emitter.label("gc_scr_wm_ready")
          emitter.call("gc_mark_range")

          # --- 2. Iterative Transitive Worklist Drain (O(V + E), zero stack recursion) ---
          emitter.label("gc_drain_loop")
          emitter.lui(T0, (MARK_STACK_BASE >> 16).to_i32)
          emitter.sltu(T1, T0, S2)
          emitter.beqz(T1, "gc_sweep_init")
          emitter.nop
          emitter.addiu(S2, S2, -4)
          emitter.lw(S4, 0, S2)
          emitter.lw(T2, -8, S4)
          emitter.bltz(T2, "gc_drain_loop") # FLAG_NO_SCAN (bit 31) -> atomic leaf!
          emitter.nop
          emitter.andi(T3, T2, 0xFFFF)

          # User Class / Heap Struct (< 0xF000) or Vector2 (0xF020)
          emitter.ori(T4, ZERO, 0xF000)
          emitter.sltu(T5, T3, T4)
          emitter.bnez(T5, "gc_trace_object")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF020)
          emitter.beq(T3, T4, "gc_trace_object")
          emitter.nop

          # Array (0xF006) or StaticArray (0xF007)
          emitter.ori(T4, ZERO, 0xF006)
          emitter.beq(T3, T4, "gc_trace_array")
          emitter.ori(T4, ZERO, 0xF007)
          emitter.beq(T3, T4, "gc_trace_array")
          emitter.nop

          # Hash (0xF024)
          emitter.ori(T4, ZERO, 0xF024)
          emitter.beq(T3, T4, "gc_trace_hash")
          emitter.nop

          # Box (0xF009) or Proc (0xF025)
          emitter.ori(T4, ZERO, 0xF009)
          emitter.beq(T3, T4, "gc_trace_box")
          emitter.ori(T4, ZERO, 0xF025)
          emitter.beq(T3, T4, "gc_trace_box")
          emitter.nop

          # Channel (0xF023)
          emitter.ori(T4, ZERO, 0xF023)
          emitter.beq(T3, T4, "gc_trace_channel")
          emitter.nop

          # MemoryIO (0xF022): mark 0(S4) backing buffer; Regex (0xF021): mark 0(S4) pattern & 4(S4) NFA states; Slice (0xF026): mark base & interior chunk!
          emitter.ori(T4, ZERO, 0xF022)
          emitter.beq(T3, T4, "gc_trace_buf0")
          emitter.ori(T4, ZERO, 0xF021)
          emitter.beq(T3, T4, "gc_trace_regex")
          emitter.ori(T4, ZERO, 0xF026)
          emitter.beq(T3, T4, "gc_trace_slice")
          emitter.nop

          # Scannable Pointer(T) (0xF008 without FLAG_NO_SCAN): scan full payload_bytes
          emitter.lw(T5, -12, S4)
          emitter.move(A0, S4)
          emitter.addu(A1, S4, T5)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          emitter.label("gc_trace_object")
          emitter.lw(T5, -4, S4) # field_count
          emitter.bgtz(T5, "gc_tobj_fc_ok")
          emitter.nop
          emitter.lw(T5, -12, S4)
          emitter.srl(T5, T5, 2)
          emitter.label("gc_tobj_fc_ok")
          emitter.sll(T5, T5, 2)
          emitter.move(A0, S4)
          emitter.addu(A1, S4, T5)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          emitter.label("gc_trace_array")
          emitter.lw(T5, 8, S4) # data_ptr
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.li(T7, MAGIC_MARKED)
          emitter.sw(T7, -16, T5)
          emitter.lw(T6, 0, S4) # size
          emitter.blez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sll(T6, T6, 2)
          emitter.move(A0, T5)
          emitter.addu(A1, T5, T6)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          emitter.label("gc_trace_hash")
          emitter.lw(T5, 8, S4) # entries_ptr (each entry = 16 bytes: state, hash, key, val)
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.li(T7, MAGIC_MARKED)
          emitter.sw(T7, -16, T5)
          emitter.lw(T6, 4, S4) # capacity
          emitter.blez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sll(T6, T6, 4) # capacity * 16 bytes
          emitter.move(S5, T5)
          emitter.addu(S6, T5, T6)
          emitter.label("gc_hash_slot_loop")
          emitter.sltu(T7, S5, S6)
          emitter.beqz(T7, "gc_drain_loop")
          emitter.nop
          emitter.lw(T7, 0, S5) # state (1 == occupied)
          emitter.ori(T8, ZERO, 1)
          emitter.bne(T7, T8, "gc_hash_slot_next")
          emitter.nop
          emitter.addiu(A0, S5, 8)  # &key
          emitter.addiu(A1, S5, 16) # &val + 4
          emitter.call("gc_mark_range")
          emitter.label("gc_hash_slot_next")
          emitter.addiu(S5, S5, 16)
          emitter.jump("gc_hash_slot_loop")
          emitter.nop

          emitter.label("gc_trace_box")
          emitter.move(A0, S4)
          emitter.addiu(A1, S4, 4)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          emitter.label("gc_trace_channel")
          emitter.lw(T5, 20, S4) # buf_ptr
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.li(T7, MAGIC_MARKED)
          emitter.sw(T7, -16, T5)
          emitter.lw(T6, 12, S4) # capacity
          emitter.blez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sll(T6, T6, 2)
          emitter.move(A0, T5)
          emitter.addu(A1, T5, T6)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          emitter.label("gc_trace_buf0")
          emitter.move(A0, S4)
          emitter.addiu(A1, S4, 4)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          emitter.label("gc_trace_regex")
          emitter.move(A0, S4)
          emitter.addiu(A1, S4, 8)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          # Slice (0xF026): scan 0(S4) (data_ptr) and 12(S4) (base_alloc_ptr), plus resolve interior heap pointers!
          emitter.label("gc_trace_slice")
          emitter.move(A0, S4)
          emitter.addiu(A1, S4, 16)
          emitter.call("gc_mark_range")
          emitter.lw(T5, 12, S4) # cached base_alloc_ptr already resolved?
          emitter.bnez(T5, "gc_drain_loop")
          emitter.nop
          emitter.lw(T5, 0, S4) # data_ptr
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_slice_find_chunk")
          emitter.nop
          emitter.lw(T6, -16, T5)
          emitter.li(T7, MAGIC_MARKED)
          emitter.beq(T6, T7, "gc_drain_loop")
          emitter.nop

          # Interior pointer into managed heap chunk: locate enclosing chunk and cache into 12(S4)!
          emitter.label("gc_slice_find_chunk")
          emitter.move(T6, S0)
          emitter.label("gc_slice_walk_loop")
          emitter.sltu(T7, T6, S1)
          emitter.beqz(T7, "gc_drain_loop")
          emitter.nop
          emitter.lw(T7, -12, T6) # payload_bytes
          emitter.blez(T7, "gc_drain_loop")
          emitter.nop
          emitter.addu(T8, T6, T7) # chunk_end
          emitter.sltu(T9, T5, T8) # data_ptr < chunk_end?
          emitter.bnez(T9, "gc_slice_found_chunk")
          emitter.nop
          emitter.addiu(T6, T8, 16)
          emitter.jump("gc_slice_walk_loop")
          emitter.nop

          emitter.label("gc_slice_found_chunk")
          emitter.sltu(T9, T5, T6)
          emitter.bnez(T9, "gc_drain_loop")
          emitter.nop
          emitter.sw(T6, 12, S4) # cache resolved base_alloc_ptr for O(1) future GC cycles
          emitter.addiu(A0, S4, 12)
          emitter.addiu(A1, S4, 16)
          emitter.call("gc_mark_range")
          emitter.jump("gc_drain_loop")
          emitter.nop

          # --- 3. Single-Pass Coalescing Sweep + Heap-Top Trim + Pending Finalizers ---
          emitter.label("gc_sweep_init")
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0xB0, T0) # reset free_list head
          emitter.sw(ZERO, 0xB4, T0) # reset free_bytes
          emitter.lui(S2, (MARK_STACK_BASE >> 16).to_i32) # reuse empty mark stack for pending finalizers!
          emitter.move(S4, S0)   # curr_ptr = HEAP_BASE + 16
          emitter.move(S5, ZERO) # prev_free_ptr = 0
          emitter.move(S6, ZERO) # reclaimed_bytes = 0
          emitter.move(S7, ZERO) # live_bytes = 0

          emitter.label("gc_sweep_loop")
          emitter.sltu(T6, S4, S1)
          emitter.beqz(T6, "gc_sweep_trim")
          emitter.nop
          emitter.lw(T7, -12, S4) # payload_bytes
          emitter.blez(T7, "gc_sweep_trim")
          emitter.nop
          emitter.lw(T8, -16, S4) # magic
          emitter.li(T9, MAGIC_MARKED)
          emitter.beq(T8, T9, "gc_unmark_live")
          emitter.nop
          emitter.li(T9, MAGIC_FREED)
          emitter.beq(T8, T9, "gc_coalesce_free")
          emitter.nop
          emitter.li(T9, MAGIC_ALIVE)
          emitter.bne(T8, T9, "gc_sweep_corrupt_break")
          emitter.nop

          # Unmarked ALIVE chunk: check FLAG_HAS_FINALIZER (bit 30 = 0x40000000)
          emitter.lw(T8, -8, S4)
          emitter.lui(T9, 0x4000)
          emitter.and_(T9, T8, T9)
          emitter.beqz(T9, "gc_reclaim_unmarked")
          emitter.nop

          # Queue finalizable object (strip FLAG_HAS_FINALIZER so it runs once, keep ALIVE during #finalize)
          emitter.lui(T9, 0xBFFF)
          emitter.ori(T9, T9, 0xFFFF)
          emitter.and_(T8, T8, T9)
          emitter.sw(T8, -8, S4)
          emitter.sltu(T9, S2, S3)
          emitter.beqz(T9, "gc_reclaim_unmarked")
          emitter.nop
          emitter.sw(S4, 0, S2)
          emitter.addiu(S2, S2, 4)
          emitter.move(S5, ZERO)
          emitter.jump("gc_sweep_advance")
          emitter.nop

          emitter.label("gc_reclaim_unmarked")
          emitter.addu(S6, S6, T7) # newly reclaimed_bytes += payload_bytes

          emitter.label("gc_coalesce_free")
          emitter.beqz(S5, "gc_new_free_run")
          emitter.nop
          # Never coalesce across an active VM context arena watermark (keeps post-watermark free runs reusable!)
          emitter.lw(T8, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T8, "gc_do_coalesce")
          emitter.nop
          emitter.label("gc_chk_ctx_split")
          emitter.addiu(T8, T8, -1)
          emitter.sll(T9, T8, 2)
          emitter.addu(T9, T0, T9)
          emitter.lw(T9, MM::SPRAM_CONTEXT_STACK, T9) # W_k (hdr watermark)
          emitter.sltu(A0, S5, T9)                    # S5 < W_k?
          emitter.beqz(A0, "gc_chk_ctx_next")
          emitter.nop
          emitter.sltu(A0, T9, S4)                    # W_k < S4?
          emitter.bnez(A0, "gc_new_free_run")
          emitter.nop
          emitter.label("gc_chk_ctx_next")
          emitter.bgtz(T8, "gc_chk_ctx_split")
          emitter.nop

          emitter.label("gc_do_coalesce")
          # Merge adjacent free chunk into S5: prev_bytes += payload_bytes + 16
          emitter.addiu(T8, T7, 16)
          emitter.lw(T9, -12, S5)
          emitter.addu(T9, T9, T8)
          emitter.sw(T9, -12, S5)
          emitter.lw(T9, 0xB4, T0)
          emitter.addu(T9, T9, T8)
          emitter.sw(T9, 0xB4, T0)
          emitter.jump("gc_sweep_advance")
          emitter.nop

          emitter.label("gc_new_free_run")
          emitter.li(T9, MAGIC_FREED)
          emitter.sw(T9, -16, S4)
          emitter.lw(T9, 0xB0, T0)
          emitter.sw(T9, -8, S4)
          emitter.sw(S4, 0xB0, T0)
          emitter.lw(T9, 0xB4, T0)
          emitter.addu(T9, T9, T7)
          emitter.sw(T9, 0xB4, T0)
          emitter.move(S5, S4)
          emitter.jump("gc_sweep_advance")
          emitter.nop

          emitter.label("gc_unmark_live")
          emitter.li(T9, MAGIC_ALIVE)
          emitter.sw(T9, -16, S4)
          emitter.addiu(T8, T7, 16)
          emitter.addu(S7, S7, T8) # live_bytes += payload_bytes + 16
          emitter.move(S5, ZERO)

          emitter.label("gc_sweep_advance")
          emitter.addu(S4, S4, T7)
          emitter.addiu(S4, S4, 16)
          emitter.jump("gc_sweep_loop")
          emitter.nop

          emitter.label("gc_sweep_corrupt_break")
          emitter.move(S5, ZERO)

          # Trim heap_top downward if the trailing free run S5 reaches heap_top!
          emitter.label("gc_sweep_trim")
          emitter.beqz(S5, "gc_update_watermark")
          emitter.nop
          emitter.lw(T7, -12, S5)   # trailing free run bytes
          emitter.lw(T8, -8, S5)    # next_free after S5
          emitter.sw(T8, 0xB0, T0)  # unlink S5 from head of free-list
          emitter.lw(T9, 0xB4, T0)
          emitter.subu(T9, T9, T7)
          emitter.bgez(T9, "gc_trim_fb_ok")
          emitter.nop
          emitter.move(T9, ZERO)
          emitter.label("gc_trim_fb_ok")
          emitter.sw(T9, 0xB4, T0)
          emitter.addiu(T8, S5, -16) # new heap_top = S5 - 16
          emitter.sw(T8, MM::SPRAM_HEAP_TOP, T0)
          # Clamp any active VM context watermarks > new heap_top so ContextClear never moves heap_top upward
          emitter.lw(T7, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T7, "gc_update_watermark")
          emitter.nop
          emitter.move(T6, ZERO)
          emitter.label("gc_clamp_ctx_loop")
          emitter.sltu(T9, T6, T7)
          emitter.beqz(T9, "gc_update_watermark")
          emitter.nop
          emitter.sll(T9, T6, 2)
          emitter.addu(T9, T0, T9)
          emitter.lw(T5, MM::SPRAM_CONTEXT_STACK, T9)
          emitter.sltu(T4, T8, T5) # new_heap_top < watermark?
          emitter.beqz(T4, "gc_clamp_ctx_next")
          emitter.nop
          emitter.sw(T8, MM::SPRAM_CONTEXT_STACK, T9)
          emitter.label("gc_clamp_ctx_next")
          emitter.addiu(T6, T6, 1)
          emitter.jump("gc_clamp_ctx_loop")
          emitter.nop

          emitter.label("gc_update_watermark")
          emitter.sw(ZERO, 0x60, T0) # gc_alloc_since_cycle = 0
          # gc_next_threshold = max(512 KB, live_bytes * 2)
          emitter.sll(T8, S7, 1)
          emitter.lui(T9, 0x0008) # 512 KB floor
          emitter.sltu(T7, T8, T9)
          emitter.beqz(T7, "gc_wm_store")
          emitter.nop
          emitter.move(T8, T9)
          emitter.label("gc_wm_store")
          emitter.sw(T8, 0x5C, T0)

          # --- 4. Run Pending Finalizers Safely Outside Sweep ---
          emitter.label("gc_fin_loop")
          emitter.lui(T0, (MARK_STACK_BASE >> 16).to_i32)
          emitter.sltu(T1, T0, S2)
          emitter.beqz(T1, "gc_finish")
          emitter.nop
          emitter.addiu(S2, S2, -4)
          emitter.lw(S4, 0, S2)
          emitter.move(A0, S4)
          emitter.call("citrine_dispatch_finalizer")
          emitter.lw(T7, -12, S4)
          emitter.addu(S6, S6, T7)
          emitter.move(A0, S4)
          emitter.call("Citrine_PointerFree")
          emitter.jump("gc_fin_loop")
          emitter.nop

          emitter.label("gc_finish")
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x68, T0) # gc_in_progress = 0
          emitter.move(V0, S6)
          emitter.jump("gc_epilogue")
          emitter.nop

          emitter.label("gc_ret_zero")
          emitter.move(V0, ZERO)

          emitter.label("gc_epilogue")
          emitter.lw(S7, 24, SP)
          emitter.lw(S6, 28, SP)
          emitter.lw(S5, 32, SP)
          emitter.lw(S4, 36, SP)
          emitter.lw(S3, 40, SP)
          emitter.lw(S2, 44, SP)
          emitter.lw(S1, 48, SP)
          emitter.lw(S0, 52, SP)
          emitter.lw(FP, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)

          # Internal Leaf Helper: gc_mark_range(A0 = start_addr, A1 = end_addr)
          # Uses S0 = HEAP_BASE+16, S1 = heap_top, S2 = mark_sp, S3 = mark_limit
          emitter.label("gc_mark_range")
          emitter.beqz(A0, "gcmr_done")
          emitter.nop
          emitter.addiu(T8, ZERO, -4)
          emitter.and_(T4, A0, T8)
          emitter.label("gcmr_loop")
          emitter.sltu(T6, T4, A1)
          emitter.beqz(T6, "gcmr_done")
          emitter.nop
          emitter.lw(T7, 0, T4)
          emitter.andi(T8, T7, 0xF)
          emitter.bnez(T8, "gcmr_next")
          emitter.nop
          emitter.sltu(T8, T7, S0)
          emitter.bnez(T8, "gcmr_next")
          emitter.nop
          emitter.sltu(T8, T7, S1)
          emitter.beqz(T8, "gcmr_next")
          emitter.nop
          emitter.lw(T8, -16, T7)
          emitter.li(T9, MAGIC_ALIVE)
          emitter.bne(T8, T9, "gcmr_next")
          emitter.nop
          emitter.li(T9, MAGIC_MARKED)
          emitter.sw(T9, -16, T7)
          emitter.lw(T8, -8, T7)
          emitter.bltz(T8, "gcmr_next") # FLAG_NO_SCAN -> atomic leaf, no worklist push needed!
          emitter.nop
          emitter.sltu(T9, S2, S3)
          emitter.beqz(T9, "gcmr_next")
          emitter.nop
          emitter.sw(T7, 0, S2)
          emitter.addiu(S2, S2, 4)
          emitter.label("gcmr_next")
          emitter.addiu(T4, T4, 4)
          emitter.jump("gcmr_loop")
          emitter.nop
          emitter.label("gcmr_done")
          emitter.jr(RA)
          emitter.nop
        else
          return false
        end
        true
      end
    end
  end
end
