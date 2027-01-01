require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      def self.emit_gc_mark_sweep_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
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

          # --- 1f. Scan Static .bss Class/Module Properties, Saved Unwind $s2..$s7 & C Callback Proc Roots ---
          emitter.label("gc_scan_bss_init")
          emitter.lui(A0, (MM::CLASS_PROP_BASE >> 16).to_i32)
          emitter.lui(A1, (MM::C_CALLBACK_PROCS_LIMIT >> 16).to_i32)
          emitter.ori(A1, A1, (MM::C_CALLBACK_PROCS_LIMIT & 0xFFFF).to_i32)
          emitter.call("gc_mark_range")

          # Root runtime-owned VFS DISC.TOC pointer (0x002B0104) & active overlay shared state (0x002B0158)
          emitter.lui(A0, (MM::PERIPH_BSS_BASE >> 16).to_i32)
          emitter.ori(A0, A0, ((MM::PERIPH_BSS_BASE & 0xFFFF) + 0x0104).to_i32)
          emitter.addiu(A1, A0, 0x5C)
          emitter.call("gc_mark_range")

          # Root active overlay .ovl_bss (0x003C0000..+bss_bytes) ONLY while an overlay is mounted
          emitter.lui(T0, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T1, 0x00, T0)
          emitter.li(T2, MM::OVERLAY_HDR_MAGIC)
          emitter.bne(T1, T2, "gc_skip_ovl_bss")
          emitter.nop
          emitter.lw(T1, 0x04, T0)
          emitter.beqz(T1, "gc_skip_ovl_bss")
          emitter.nop
          emitter.lw(T3, 0x18, T0) # bss_clear_bytes
          emitter.blez(T3, "gc_skip_ovl_bss")
          emitter.nop
          emitter.lui(A0, (MM::OVERLAY_BSS_BASE >> 16).to_i32)
          emitter.addu(A1, A0, T3)
          emitter.li(T4, MM::OVERLAY_BSS_SAFE_LIMIT)
          emitter.sltu(T5, T4, A1)
          emitter.beqz(T5, "gc_ovl_bss_do")
          emitter.nop
          emitter.move(A1, T4)
          emitter.label("gc_ovl_bss_do")
          emitter.call("gc_mark_range")
          emitter.label("gc_skip_ovl_bss")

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

          # --- 2. Drain Iterative Transitive Worklist ---
          emitter.call("gc_drain_worklist")
          emitter.jump("gc_sweep_init")
          emitter.nop

          # Shared Iterative Transitive Worklist Drain (O(V + E), zero stack recursion)
          # Expects S0 = min_mark_payload_ptr, S1 = heap_top, S2 = mark_sp, S3 = mark_limit
          emitter.label("gc_drain_worklist")
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.label("gc_drain_loop")
          emitter.lui(T0, (MARK_STACK_BASE >> 16).to_i32)
          emitter.sltu(T1, T0, S2)
          emitter.beqz(T1, "gc_drain_done")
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
          emitter.lui(T6, (HEAP_BASE >> 16).to_i32)
          emitter.ori(T6, T6, 16)
          emitter.sltu(T6, T5, T6)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_tarr_scan_elems")
          emitter.nop
          emitter.li(T7, MAGIC_MARKED)
          emitter.sw(T7, -16, T5)
          emitter.label("gc_tarr_scan_elems")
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
          emitter.lui(T6, (HEAP_BASE >> 16).to_i32)
          emitter.ori(T6, T6, 16)
          emitter.sltu(T6, T5, T6)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_thash_scan_slots")
          emitter.nop
          emitter.li(T7, MAGIC_MARKED)
          emitter.sw(T7, -16, T5)
          emitter.label("gc_thash_scan_slots")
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
          emitter.lui(T6, (HEAP_BASE >> 16).to_i32)
          emitter.ori(T6, T6, 16)
          emitter.sltu(T6, T5, T6)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S1)
          emitter.beqz(T6, "gc_drain_loop")
          emitter.nop
          emitter.andi(T6, T5, 0xF)
          emitter.bnez(T6, "gc_drain_loop")
          emitter.nop
          emitter.sltu(T6, T5, S0)
          emitter.bnez(T6, "gc_tchan_scan_buf")
          emitter.nop
          emitter.li(T7, MAGIC_MARKED)
          emitter.sw(T7, -16, T5)
          emitter.label("gc_tchan_scan_buf")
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

          emitter.label("gc_drain_done")
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)

          # --- 3. Single-Pass Coalescing Sweep + Heap-Top Trim + Pending Finalizers ---
          emitter.label("gc_sweep_init")
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0xB0, T0)                      # reset free_list head
          emitter.sw(ZERO, 0xB4, T0)                      # reset free_bytes
          emitter.lui(S2, (MARK_STACK_BASE >> 16).to_i32) # reuse empty mark stack for pending finalizers!
          emitter.move(S4, S0)                            # curr_ptr = HEAP_BASE + 16
          emitter.move(S5, ZERO)                          # prev_free_ptr = 0
          emitter.move(S6, ZERO)                          # reclaimed_bytes = 0
          emitter.move(S7, ZERO)                          # live_bytes = 0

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

          # Unmarked ALIVE chunk: keep C/C++ manual-lifetime allocations (FLAG_C_PINNED = 0x08000000) alive until free()/delete!
          emitter.lw(T8, -8, S4)
          emitter.lui(T9, (Citrine::Runtime::ObjectLayout::FLAG_C_PINNED >> 16).to_i32)
          emitter.and_(T9, T8, T9)
          emitter.bnez(T9, "gc_unmark_live")
          emitter.nop

          # Check FLAG_HAS_FINALIZER (bit 30 = 0x40000000)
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
          emitter.lw(T8, -8, S4)
          emitter.lui(T9, (FLAG_EXPLICIT_MALLOC >> 16).to_i32)
          emitter.and_(T9, T8, T9)
          emitter.beqz(T9, "gc_no_exp_dec")
          emitter.nop
          emitter.lw(T9, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.blez(T9, "gc_no_exp_dec")
          emitter.nop
          emitter.addiu(T9, T9, -1)
          emitter.sw(T9, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.label("gc_no_exp_dec")
          emitter.move(A0, S4)
          emitter.move(A1, T7)
          emitter.call("gc_poison_payload")
          emitter.lw(T7, -12, S4)
          emitter.lui(T0, 0x7000)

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
          emitter.sltu(A0, T9, S4) # W_k < S4?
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
          # Poison S4's absorbed 16B header so the entire merged payload is uniformly 0xDEADDEAD
          emitter.li(T9, MM::DEAD_PAYLOAD_POISON)
          emitter.sw(T9, -16, S4)
          emitter.sw(T9, -12, S4)
          emitter.sw(T9, -8, S4)
          emitter.sw(T9, -4, S4)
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
          emitter.lw(T7, -12, S5)  # trailing free run bytes
          emitter.lw(T8, -8, S5)   # next_free after S5
          emitter.sw(T8, 0xB0, T0) # unlink S5 from head of free-list
          emitter.lw(T9, 0xB4, T0)
          emitter.subu(T9, T9, T7)
          emitter.bgez(T9, "gc_trim_fb_ok")
          emitter.nop
          emitter.move(T9, ZERO)
          emitter.label("gc_trim_fb_ok")
          emitter.sw(T9, 0xB4, T0)
          emitter.addiu(T8, S5, -16)             # new heap_top = S5 - 16
          emitter.lw(T4, MM::SPRAM_HEAP_TOP, T0) # old heap_top
          emitter.sw(T8, MM::SPRAM_HEAP_TOP, T0)
          # Zero rewound unmapped tail [T8 .. T4) (16B aligned) so unmapped tail remains 100% zero
          emitter.addiu(T5, T8, 15)
          emitter.addiu(T6, ZERO, -16)
          emitter.and_(T5, T5, T6)
          emitter.addiu(T4, T4, 15)
          emitter.and_(T4, T4, T6)
          emitter.label("gc_trim_zero_loop")
          emitter.sltu(T7, T5, T4)
          emitter.beqz(T7, "gc_trim_zero_done")
          emitter.nop
          emitter.sq(ZERO, 0, T5)
          emitter.addiu(T5, T5, 16)
          emitter.j("gc_trim_zero_loop")
          emitter.nop
          emitter.label("gc_trim_zero_done")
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

          # Internal Leaf Helper: gc_poison_payload(A0 = payload_ptr, A1 = payload_bytes)
          # Stamps 0xDEADDEAD across every 32-bit word of [A0 .. A0 + A1); uses only T6..T9.
          emitter.label("gc_poison_payload")
          emitter.blez(A1, "gcpp_done")
          emitter.nop
          emitter.move(T6, A0)
          emitter.addu(T7, A0, A1)
          emitter.li(T8, MM::DEAD_PAYLOAD_POISON)
          emitter.label("gcpp_loop")
          emitter.sltu(T9, T6, T7)
          emitter.beqz(T9, "gcpp_done")
          emitter.nop
          emitter.sw(T8, 0, T6)
          emitter.sw(T8, 4, T6)
          emitter.sw(T8, 8, T6)
          emitter.sw(T8, 12, T6)
          emitter.addiu(T6, T6, 16)
          emitter.jump("gcpp_loop")
          emitter.nop
          emitter.label("gcpp_done")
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
