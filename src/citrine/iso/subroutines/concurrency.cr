module Citrine
  module ISO
    class RuntimeSubroutines
      # Fiber Control Block (32 bytes at 0x70003400 + slot * 32, max 64 concurrent fibers):
      #   +0:  state (0 = FREE/DONE, 1 = READY, 2 = SLEEPING)
      #   +4:  resume_pc
      #   +8:  saved_sp
      #   +12: saved_fp
      #   +16: saved_ra
      #   +20: sleep_frames
      #   +24: saved_s0
      #   +28: saved_s1
      #
      # Dedicated 32 KB Fiber Memory Slot (0x01D00000 + slot * 0x8000):
      #   [base + 0x0000 .. base + 0x3FFF]: 16 KB Virtual Register Window ($fp)
      #   [base + 0x4000 .. base + 0x7FF0]: 16 KB MIPS Execution Stack ($sp)
      FIBER_FCB_OFFSET = 0x3400
      FIBER_MEM_UPPER  = 0x01D0
      MAX_FIBERS       =     64

      def self.emit_concurrency_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?, sched_addr : UInt32) : Bool
        case sname
        when "Citrine_FiberSpawn" # A0 = func_idx, A1 = arg_ptr_or_val, A2 = argc
          emitter.lui(T0, 0x7000)

          # Find first free slot (0..63) with state == 0, recycling finished fibers!
          emitter.move(T1, ZERO)
          emitter.ori(T6, ZERO, MAX_FIBERS)
          emitter.label("fib_find_slot")
          emitter.sltu(T3, T1, T6)
          emitter.beqz(T3, "fib_no_slot")
          emitter.nop
          emitter.sll(T2, T1, 5)
          emitter.ori(T3, T0, FIBER_FCB_OFFSET)
          emitter.addu(T3, T3, T2)
          emitter.lw(T4, 0, T3) # state
          emitter.beqz(T4, "fib_init_slot")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.jump("fib_find_slot")
          emitter.nop

          emitter.label("fib_no_slot")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("fib_init_slot")
          # Update high-water fiber_count (0x70000088) if T1 + 1 > fiber_count
          emitter.addiu(T5, T1, 1)
          emitter.lw(T6, 0x88, T0)
          emitter.sltu(T7, T6, T5)
          emitter.beqz(T7, "fib_hw_ok")
          emitter.nop
          emitter.sw(T5, 0x88, T0)
          emitter.label("fib_hw_ok")

          # Compute 32 KB fiber slot base: 0x01D00000 + (slot << 15)
          emitter.lui(T4, FIBER_MEM_UPPER)
          emitter.sll(T5, T1, 15)
          emitter.addu(T4, T4, T5) # T4 = initial fiber_fp (16 KB reg window)

          # Zero full initial 256-register frame [T4 .. T4 + 1024) via 128-bit SQ so GC never scans stale data
          emitter.move(T6, T4)
          emitter.addiu(T7, T4, 1024)
          emitter.label("fib_zero_regs")
          emitter.sq(ZERO, 0, T6)
          emitter.addiu(T6, T6, 16)
          emitter.bne(T6, T7, "fib_zero_regs")
          emitter.nop

          # Write stack-bottom canary at T4 + 0x4000 and reserve 32B initial $s0..$s7 pop frame at top of 16 KB stack
          emitter.addiu(T6, T4, 0x4000)
          emitter.li(T7, Citrine::Runtime::MemoryMap::STACK_CANARY_MAGIC)
          emitter.sw(T7, 0, T6)
          emitter.addiu(T5, T4, 0x7FD0) # T5 = (T4 + 0x7FF0) - 32 (16B aligned)
          emitter.sq(ZERO, 0, T5)
          emitter.sq(ZERO, 16, T5)

          # Copy captured arguments into fiber_fp:
          # If A2 <= 1, A1 is direct $r0 value; if A2 > 1, A1 is pointer to captured regs in caller frame
          emitter.ori(T6, ZERO, 1)
          emitter.sltu(T7, T6, A2) # 1 < argc?
          emitter.bnez(T7, "fib_copy_multi")
          emitter.nop
          emitter.sw(A1, 0, T4)
          emitter.jump("fib_args_done")
          emitter.nop

          emitter.label("fib_copy_multi")
          emitter.move(T6, A1)
          emitter.move(T7, T4)
          emitter.move(T8, A2)
          emitter.label("fib_copy_loop")
          emitter.blez(T8, "fib_args_done")
          emitter.nop
          emitter.lw(T9, 0, T6)
          emitter.sw(T9, 0, T7)
          emitter.addiu(T6, T6, 4)
          emitter.addiu(T7, T7, 4)
          emitter.addiu(T8, T8, -1)
          emitter.jump("fib_copy_loop")
          emitter.nop

          emitter.label("fib_args_done")
          # Initial PC = citrine_func_table (or active overlay func_table when A0 & 0x8000 != 0) + ((func_idx & 0x7FFF) * 8)
          emitter.andi(T8, A0, Citrine::Runtime::MemoryMap::OVERLAY_FN_TAG_BIT.to_i32)
          emitter.beqz(T8, "fib_host_ftab")
          emitter.nop
          emitter.lui(T8, (Citrine::Runtime::MemoryMap::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T9, 0x00, T8)
          emitter.li(T7, Citrine::Runtime::MemoryMap::OVERLAY_HDR_MAGIC)
          emitter.bne(T9, T7, "fib_no_slot")
          emitter.nop
          emitter.lw(T9, 0x04, T8)
          emitter.beqz(T9, "fib_no_slot")
          emitter.nop
          emitter.lw(T6, 0x2C, T8) # ovl_func_table
          emitter.andi(T7, A0, 0x7FFF)
          emitter.sll(T7, T7, 3)
          emitter.addu(T6, T6, T7)
          emitter.j("fib_pc_ready")
          emitter.nop

          emitter.label("fib_host_ftab")
          emitter.la(T6, "citrine_func_table")
          emitter.sll(T7, A0, 3)
          emitter.addu(T6, T6, T7)
          emitter.label("fib_pc_ready")

          emitter.la(T7, "citrine_fiber_exit")

          emitter.ori(T8, ZERO, 1)
          emitter.sw(T8, 0, T3)    # state = 1 (READY)
          emitter.sw(T6, 4, T3)    # resume_pc
          emitter.sw(T5, 8, T3)    # saved_sp
          emitter.sw(T4, 12, T3)   # saved_fp
          emitter.sw(T7, 16, T3)   # saved_ra = citrine_fiber_exit
          emitter.sw(ZERO, 20, T3) # sleep_frames = 0
          emitter.sw(ZERO, 24, T3)
          emitter.sw(ZERO, 28, T3)

          emitter.addiu(V0, T1, 1) # return 1-based fiber handle
          emitter.jr(RA)
          emitter.nop
        when "Citrine_FiberYield"
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x84, T0) # current_fiber_idx
          emitter.bltz(T1, "fib_yield_main")
          emitter.nop

          # Push all callee-saved GPRs $s0..$s7 onto fiber's MIPS stack (GC-scanned via saved_sp!)
          emitter.addiu(SP, SP, -32)
          emitter.sw(S0, 0, SP)
          emitter.sw(S1, 4, SP)
          emitter.sw(S2, 8, SP)
          emitter.sw(S3, 12, SP)
          emitter.sw(S4, 16, SP)
          emitter.sw(S5, 20, SP)
          emitter.sw(S6, 24, SP)
          emitter.sw(S7, 28, SP)

          # Save fiber's execution state into its FCB (including its live RA!)
          emitter.sll(T2, T1, 5)
          emitter.ori(T3, T0, FIBER_FCB_OFFSET)
          emitter.addu(T3, T3, T2)
          emitter.sw(RA, 4, T3) # resume_pc = return address of Citrine_FiberYield!
          emitter.sw(SP, 8, T3)
          emitter.sw(FP, 12, T3)
          emitter.sw(RA, 16, T3)
          emitter.sw(S0, 24, T3)
          emitter.sw(S1, 28, T3)

          # Restore full scheduler context ($ra, $sp, $s0..$s7, $fp) from 0x700003C0..0x700003E8
          emitter.lw(RA, 0x3C0, T0)
          emitter.lw(SP, 0x3C4, T0)
          emitter.lw(S0, 0x3C8, T0)
          emitter.lw(S1, 0x3CC, T0)
          emitter.lw(S2, 0x3D0, T0)
          emitter.lw(FP, 0x3D4, T0)
          emitter.lw(S3, 0x3D8, T0)
          emitter.lw(S4, 0x3DC, T0)
          emitter.lw(S5, 0x3E0, T0)
          emitter.lw(S6, 0x3E4, T0)
          emitter.lw(S7, 0x3E8, T0)
          emitter.jump("step_fib_next")
          emitter.nop

          # If Citrine.yield is called from the main thread, step all ready fibers!
          emitter.label("fib_yield_main")
          emitter.jump("Citrine_StepFibers")
          emitter.nop
        when "Citrine_StepFibers"
          emitter.lui(T0, 0x7000)
          # Guard against re-entrant StepFibers if already inside a fiber
          emitter.lw(T1, 0x84, T0)
          emitter.bgez(T1, "step_fib_ret_noop")
          emitter.nop

          # Save full main/scheduler context ($ra, $sp, $s0..$s7, $fp) at 0x700003C0..0x700003E8
          emitter.sw(RA, 0x3C0, T0)
          emitter.sw(SP, 0x3C4, T0)
          emitter.sw(S0, 0x3C8, T0)
          emitter.sw(S1, 0x3CC, T0)
          emitter.sw(S2, 0x3D0, T0)
          emitter.sw(FP, 0x3D4, T0)
          emitter.sw(S3, 0x3D8, T0)
          emitter.sw(S4, 0x3DC, T0)
          emitter.sw(S5, 0x3E0, T0)
          emitter.sw(S6, 0x3E4, T0)
          emitter.sw(S7, 0x3E8, T0)

          emitter.move(S0, ZERO) # slot = 0

          emitter.label("step_fib_loop")
          emitter.lui(T0, 0x7000)
          emitter.lw(S1, 0x88, T0) # high-water fiber_count
          emitter.sltu(T2, S0, S1)
          emitter.beqz(T2, "step_fib_done")
          emitter.nop

          emitter.sll(T2, S0, 5)
          emitter.ori(T3, T0, FIBER_FCB_OFFSET)
          emitter.addu(T3, T3, T2)
          emitter.lw(T4, 0, T3) # state
          emitter.beqz(T4, "step_fib_advance")
          emitter.nop

          # Handle sleeping fibers (state == 2)
          emitter.ori(T5, ZERO, 2)
          emitter.bne(T4, T5, "step_fib_run")
          emitter.nop
          emitter.lw(T6, 20, T3) # sleep_frames
          emitter.addiu(T6, T6, -1)
          emitter.sw(T6, 20, T3)
          emitter.bgtz(T6, "step_fib_advance")
          emitter.nop
          emitter.ori(T4, ZERO, 1)
          emitter.sw(T4, 0, T3) # wake up!

          emitter.label("step_fib_run")
          emitter.sw(S0, 0x84, T0) # current_fiber_idx = S0
          emitter.lw(T9, 4, T3)    # resume_pc
          emitter.lw(SP, 8, T3)    # saved_sp (points to 32B $s0..$s7 save block)
          emitter.lw(FP, 12, T3)   # saved_fp
          emitter.lw(RA, 16, T3)   # saved_ra (citrine_fiber_exit on initial launch!)
          emitter.lw(S0, 0, SP)
          emitter.lw(S1, 4, SP)
          emitter.lw(S2, 8, SP)
          emitter.lw(S3, 12, SP)
          emitter.lw(S4, 16, SP)
          emitter.lw(S5, 20, SP)
          emitter.lw(S6, 24, SP)
          emitter.lw(S7, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.jr(T9)
          emitter.nop

          emitter.label("step_fib_next")
          emitter.lui(T0, 0x7000)
          emitter.lw(S0, 0x84, T0)
          emitter.label("step_fib_advance")
          emitter.addiu(S0, S0, 1)
          emitter.jump("step_fib_loop")
          emitter.nop

          emitter.label("step_fib_done")
          emitter.lui(T0, 0x7000)
          emitter.li(T1, -1)
          emitter.sw(T1, 0x84, T0)
          emitter.lw(RA, 0x3C0, T0)
          emitter.lw(SP, 0x3C4, T0)
          emitter.lw(S0, 0x3C8, T0)
          emitter.lw(S1, 0x3CC, T0)
          emitter.lw(S2, 0x3D0, T0)
          emitter.lw(FP, 0x3D4, T0)
          emitter.lw(S3, 0x3D8, T0)
          emitter.lw(S4, 0x3DC, T0)
          emitter.lw(S5, 0x3E0, T0)
          emitter.lw(S6, 0x3E4, T0)
          emitter.lw(S7, 0x3E8, T0)
          emitter.label("step_fib_ret_noop")
          emitter.jr(RA)
          emitter.nop

          emitter.label("citrine_fiber_exit")
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x84, T0)
          emitter.bltz(T1, "step_fib_done")
          emitter.nop
          emitter.sll(T2, T1, 5)
          emitter.ori(T3, T0, FIBER_FCB_OFFSET)
          emitter.addu(T3, T3, T2)
          emitter.sw(ZERO, 0, T3) # state = 0 (FREE/DONE)
          emitter.lw(RA, 0x3C0, T0)
          emitter.lw(SP, 0x3C4, T0)
          emitter.lw(S0, 0x3C8, T0)
          emitter.lw(S1, 0x3CC, T0)
          emitter.lw(S2, 0x3D0, T0)
          emitter.lw(FP, 0x3D4, T0)
          emitter.lw(S3, 0x3D8, T0)
          emitter.lw(S4, 0x3DC, T0)
          emitter.lw(S5, 0x3E0, T0)
          emitter.lw(S6, 0x3E4, T0)
          emitter.lw(S7, 0x3E8, T0)
          emitter.jump("step_fib_next")
          emitter.nop
        when "Citrine_ChannelNew" # A0 = capacity -> V0 = chan_ptr
          # Channel layout (32 bytes):
          #   0(ch): head, 4(ch): tail, 8(ch): count, 12(ch): capacity, 16(ch): closed, 20(ch): buf_ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)

          emitter.bgtz(A0, "ch_cap_pos")
          emitter.nop
          emitter.ori(A0, ZERO, 64) # Unbuffered/0 defaults to 64-slot cooperative queue
          emitter.label("ch_cap_pos")
          emitter.move(S0, A0)

          emitter.ori(A0, ZERO, 32)
          emitter.call("Citrine_PointerMalloc")
          emitter.move(S1, V0)
          emitter.ori(T0, ZERO, 0xF023) # TypeKind::Channel (traced by GC!)
          emitter.sw(T0, -8, S1)

          emitter.sll(A0, S0, 2)
          emitter.call("Citrine_PointerMallocAtomic")

          emitter.sw(ZERO, 0, S1) # head = 0
          emitter.sw(ZERO, 4, S1) # tail = 0
          emitter.sw(ZERO, 8, S1) # count = 0
          emitter.sw(S0, 12, S1)  # capacity = S0
          emitter.sw(ZERO, 16, S1)
          emitter.sw(V0, 20, S1) # buf_ptr

          emitter.move(V0, S1)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_ChannelSend" # A0 = ch, A1 = val
          emitter.beqz(A0, "ch_send_ret")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A0)
          emitter.move(A0, A1)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.move(S1, V0)
          emitter.ori(S2, ZERO, 256) # cooperative yield spin bound

          emitter.label("ch_send_wait")
          emitter.lw(T0, 8, S0)  # count
          emitter.lw(T1, 12, S0) # capacity
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "ch_send_push")
          emitter.nop
          emitter.blez(S2, "ch_send_done")
          emitter.nop
          emitter.addiu(S2, S2, -1)
          emitter.call("Citrine_FiberYield")
          emitter.jump("ch_send_wait")
          emitter.nop

          emitter.label("ch_send_push")
          emitter.lw(T2, 4, S0)  # tail
          emitter.lw(T3, 20, S0) # buf_ptr
          emitter.sll(T4, T2, 2)
          emitter.addu(T4, T3, T4)
          emitter.sw(S1, 0, T4)
          emitter.addiu(T2, T2, 1)
          emitter.divu(T2, T1)
          emitter.mfhi(T2) # (tail + 1) % capacity
          emitter.sw(T2, 4, S0)
          emitter.lw(T0, 8, S0)
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 8, S0)

          emitter.label("ch_send_done")
          emitter.move(V0, S1)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("ch_send_ret")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ChannelRecv" # A0 = ch -> V0 = val
          emitter.beqz(A0, "ch_recv_null")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.ori(S1, ZERO, 256)

          emitter.label("ch_recv_wait")
          emitter.lw(T0, 8, S0) # count
          emitter.bgtz(T0, "ch_recv_pop")
          emitter.nop
          emitter.blez(S1, "ch_recv_empty")
          emitter.nop
          emitter.addiu(S1, S1, -1)
          emitter.call("Citrine_FiberYield")
          emitter.jump("ch_recv_wait")
          emitter.nop

          emitter.label("ch_recv_pop")
          emitter.lw(T1, 0, S0)  # head
          emitter.lw(T2, 12, S0) # capacity
          emitter.lw(T3, 20, S0) # buf_ptr
          emitter.sll(T4, T1, 2)
          emitter.addu(T4, T3, T4)
          emitter.lw(V0, 0, T4)
          emitter.sw(ZERO, 0, T4) # clear popped slot so GC never retains dead refs
          emitter.addiu(T1, T1, 1)
          emitter.divu(T1, T2)
          emitter.mfhi(T1)
          emitter.sw(T1, 0, S0)
          emitter.addiu(T0, T0, -1)
          emitter.sw(T0, 8, S0)
          emitter.jump("ch_recv_done")
          emitter.nop

          emitter.label("ch_recv_empty")
          emitter.move(V0, ZERO)

          emitter.label("ch_recv_done")
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("ch_recv_null")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ChannelTryRecv" # A0 = ch -> V0 = val (0 if empty)
          emitter.beqz(A0, "ch_tr_empty")
          emitter.nop
          emitter.lw(T0, 8, A0)
          emitter.blez(T0, "ch_tr_empty")
          emitter.nop
          emitter.lw(T1, 0, A0)
          emitter.lw(T2, 12, A0)
          emitter.lw(T3, 20, A0)
          emitter.sll(T4, T1, 2)
          emitter.addu(T4, T3, T4)
          emitter.lw(V0, 0, T4)
          emitter.sw(ZERO, 0, T4) # clear popped slot so GC never retains dead refs
          emitter.addiu(T1, T1, 1)
          emitter.divu(T1, T2)
          emitter.mfhi(T1)
          emitter.sw(T1, 0, A0)
          emitter.addiu(T0, T0, -1)
          emitter.sw(T0, 8, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ch_tr_empty")
          emitter.move(V0, ZERO)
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
