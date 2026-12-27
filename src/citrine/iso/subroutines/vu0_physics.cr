module Citrine
  module ISO
    class RuntimeSubroutines
      # General-purpose PS2 Emotion Engine COP2 (VU0 Macro Mode) and 128-bit MMI
      # SoA physics acceleration kernels (`Citrine_VU0VerletIntegrate`, `Citrine_SpatialGridStep`).
      #
      # Descriptor layouts (16-byte aligned `Pointer(UInt32)` allocated once by the caller):
      #   Pool Descriptor (10 x 4B = 40B):
      #     +0:  capacity (Int32; backing buffers padded to multiple of 4 elements)
      #     +4:  x_ptr (Float32*)
      #     +8:  y_ptr (Float32*)
      #     +12: old_x_ptr (Float32*)
      #     +16: old_y_ptr (Float32*)
      #     +20: ax_ptr (Float32*)
      #     +24: ay_ptr (Float32*)
      #     +28: dist_moved_ptr (Float32*)
      #     +32: active_ptr (Int32*)
      #     +36: radius_ptr (Float32*)
      #
      #   Grid Descriptor (8 x 4B = 32B):
      #     +0:  cols (Int32)
      #     +4:  rows (Int32)
      #     +8:  total_cells (Int32; cell_head padded to multiple of 4 ints)
      #     +12: origin_x (Float32 bits)
      #     +16: origin_y (Float32 bits)
      #     +20: inv_cell (Float32 bits)
      #     +24: cell_head (Int32*, 16B aligned)
      #     +28: next_idx (Int32*, 16B aligned)
      def self.emit_vu0_physics_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_VU0VerletIntegrate"
          emit_vu0_verlet_integrate(emitter)
          true
        when "Citrine_SpatialGridStep"
          emit_spatial_grid_step(emitter)
          true
        else
          false
        end
      end

      # Citrine_VU0VerletIntegrate(A0=pool_desc, A1=dt_sq, A2=gx, A3=gy, 16(SP)=damping, 20(SP)=max_step) -> V0=1
      # Processes 4 bodies per iteration in COP2 VU0 Macro Mode (4x Float32 SIMD).
      private def self.emit_vu0_verlet_integrate(emitter : MipsEmitter)
        # Validate non-null descriptor (>= 0x00100000)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0)
        emitter.bnez(T1, "vu0_vi_ret_zero")
        emitter.nop

        # Load stack args BEFORE adjusting SP
        emitter.lw(T0, 16, SP) # damping (f32 bits)
        emitter.lw(T1, 20, SP) # max_step (f32 bits)

        # Allocate 128-byte 16B-aligned frame:
        #   0..15(SP)  : vf20 params {dt_sq, gx, gy, damping}
        #   16..31(SP) : vf21 clamp  {max_step, max_sq, 0.0, 0.0}
        #   32..47(SP) : scratch quad A (vx / nx)
        #   48..63(SP) : scratch quad B (vy / ny)
        #   64..79(SP) : scratch quad C (v_sq / ndist)
        #   80..111(SP): saved S0..S7
        emitter.addiu(SP, SP, -128)
        emitter.sw(S0, 80, SP)
        emitter.sw(S1, 84, SP)
        emitter.sw(S2, 88, SP)
        emitter.sw(S3, 92, SP)
        emitter.sw(S4, 96, SP)
        emitter.sw(S5, 100, SP)
        emitter.sw(S6, 104, SP)
        emitter.sw(S7, 108, SP)

        # Populate vf20 = {dt_sq, gx, gy, damping}
        emitter.sw(A1, 0, SP)
        emitter.sw(A2, 4, SP)
        emitter.sw(A3, 8, SP)
        emitter.sw(T0, 12, SP)
        emitter.lqc2(20, 0, SP)

        # Compute max_sq = max_step * max_step on COP1 FPU, keep F20=max_step, F21=max_sq
        emitter.mtc1(T1, F20)
        emitter.mul_s(F21, F20, F20)
        emitter.swc1(F20, 16, SP)
        emitter.swc1(F21, 20, SP)
        emitter.sw(ZERO, 24, SP)
        emitter.sw(ZERO, 28, SP)
        emitter.lqc2(21, 16, SP)

        # vf22 = {0.0, 0.0, 0.0, 0.0} (avoids vf0.w = 1.0 pitfall!)
        emitter.vsub(22, 0, 0)
        # Broadcast max_sq (vf21.y) into all 4 lanes of vf21
        emitter.vadd_bc(21, 22, 21, 1)

        # Load capacity & SoA pointers from descriptor
        emitter.lw(T8, 0, A0) # capacity
        emitter.blez(T8, "vu0_vi_done")
        emitter.nop
        emitter.addiu(T8, T8, 3)
        emitter.srl(T8, T8, 2) # T8 = quad count = (cap + 3) >> 2

        emitter.lw(S0, 4, A0)  # x_ptr
        emitter.lw(S1, 8, A0)  # y_ptr
        emitter.lw(S2, 12, A0) # old_x_ptr
        emitter.lw(S3, 16, A0) # old_y_ptr
        emitter.lw(S4, 20, A0) # ax_ptr
        emitter.lw(S5, 24, A0) # ay_ptr
        emitter.lw(S6, 28, A0) # dist_moved_ptr
        emitter.lw(S7, 32, A0) # active_ptr

        emitter.label("vu0_vi_loop")
        # Load 4 active flags for this quadword
        emitter.lw(T0, 0, S7)
        emitter.lw(T1, 4, S7)
        emitter.lw(T2, 8, S7)
        emitter.lw(T3, 12, S7)
        emitter.or_(T4, T0, T1)
        emitter.or_(T5, T2, T3)
        emitter.or_(T4, T4, T5)
        emitter.beqz(T4, "vu0_vi_next")
        emitter.nop

        # Load 4x Float32 SoA vectors into VU0 registers (128-bit single-cycle LQC2)
        emitter.lqc2(1, 0, S0)  # vf1  = cx[0..3]
        emitter.lqc2(2, 0, S2)  # vf2  = old_x[0..3]
        emitter.lqc2(3, 0, S4)  # vf3  = ax[0..3]
        emitter.lqc2(4, 0, S1)  # vf4  = cy[0..3]
        emitter.lqc2(5, 0, S3)  # vf5  = old_y[0..3]
        emitter.lqc2(6, 0, S5)  # vf6  = ay[0..3]
        emitter.lqc2(15, 0, S6) # vf15 = dist_moved[0..3]

        # 4-wide implicit damped velocity: vx = (cx - old_x) * damping, vy = (cy - old_y) * damping
        emitter.vsub(7, 1, 2)        # vf7 = cx - old_x
        emitter.vsub(8, 4, 5)        # vf8 = cy - old_y
        emitter.vmul_bc(7, 7, 20, 3) # vf7 = vx * damping (vf20.w)
        emitter.vmul_bc(8, 8, 20, 3) # vf8 = vy * damping (vf20.w)

        # 4-wide squared speed: vf9 = vx*vx + vy*vy; test vf10 = max_sq - v_sq
        emitter.vmula(7, 7)     # ACC = vx * vx
        emitter.vmadd(9, 8, 8)  # vf9 = v_sq
        emitter.vsub(10, 21, 9) # vf10 = max_sq - v_sq (negative lane => MAC sign bit = 1)

        # Compute all-4-active mask while VU0 pipeline computes MAC flags (hides 4-cycle latency)
        emitter.sltu(T4, ZERO, T0)
        emitter.sltu(T5, ZERO, T1)
        emitter.and_(T9, T4, T5)
        emitter.sltu(T4, ZERO, T2)
        emitter.sltu(T5, ZERO, T3)
        emitter.and_(T4, T4, T5)
        emitter.and_(T9, T9, T4) # T9 = 1 iff all 4 lanes active

        # Check VU0 MAC sign bits [7:4] (x=bit7, y=bit6, z=bit5, w=bit4).
        # Emit 4 VU0 `vnop` cycles so the 4-stage COP2 MAC pipeline commits `vsub`
        # cleanly on both real PS2 silicon and PCSX2 without stale-flag hazards.
        4.times { emitter.vnop }
        emitter.cfc2(T6, 17)
        emitter.andi(T6, T6, 0xF0)
        emitter.beqz(T6, "vu0_vi_no_clamp")
        emitter.nop

        # Rare path: at least one lane exceeded max_step -> clamp only overflowing lanes via COP1 sqrt.s
        emitter.sqc2(7, 32, SP)
        emitter.sqc2(8, 48, SP)
        emitter.sqc2(9, 64, SP)
        4.times do |lane|
          off = lane * 4
          lbl_ok = "vu0_vi_cl_ok_#{lane}"
          emitter.lwc1(F0, 64 + off, SP) # v_sq[lane]
          emitter.c_le_s(F0, F21)        # v_sq <= max_sq?
          emitter.bc1t(lbl_ok)
          emitter.nop
          emitter.sqrt_s(F1, F0)         # sqrt(v_sq)
          emitter.div_s_fpu(F2, F20, F1) # scale = max_step / sqrt(v_sq)
          emitter.lwc1(F3, 32 + off, SP)
          emitter.lwc1(F4, 48 + off, SP)
          emitter.mul_s(F3, F3, F2)
          emitter.mul_s(F4, F4, F2)
          emitter.swc1(F3, 32 + off, SP)
          emitter.swc1(F4, 48 + off, SP)
          emitter.label(lbl_ok)
        end
        emitter.lqc2(7, 32, SP)
        emitter.lqc2(8, 48, SP)

        emitter.label("vu0_vi_no_clamp")
        # 4-wide Verlet position step:
        #   nx = cx + vx + (ax + gx) * dt_sq
        #   ny = cy + vy + (ay + gy) * dt_sq
        emitter.vadd_bc(3, 3, 20, 1) # vf3 = ax + gx (vf20.y)
        emitter.vadd_bc(6, 6, 20, 2) # vf6 = ay + gy (vf20.z)
        emitter.vmul_bc(3, 3, 20, 0) # vf3 = (ax + gx) * dt_sq (vf20.x)
        emitter.vmul_bc(6, 6, 20, 0) # vf6 = (ay + gy) * dt_sq (vf20.x)
        emitter.vadd(11, 1, 7)       # vf11 = cx + vx
        emitter.vadd(12, 4, 8)       # vf12 = cy + vy
        emitter.vadd(11, 11, 3)      # vf11 = nx
        emitter.vadd(12, 12, 6)      # vf12 = ny

        # 4-wide Manhattan displacement: dist_moved += |nx - cx| + |ny - cy|
        emitter.vsub(13, 11, 1)  # vf13 = nx - cx
        emitter.vsub(14, 12, 4)  # vf14 = ny - cy
        emitter.vabs(13, 13)     # vf13 = |nx - cx|
        emitter.vabs(14, 14)     # vf14 = |ny - cy|
        emitter.vadd(13, 13, 14) # vf13 = |nx - cx| + |ny - cy|
        emitter.vadd(15, 15, 13) # vf15 = dist_moved + delta

        # Fast path: if all 4 lanes active, commit all 7 arrays with 7 x 128-bit stores!
        emitter.beqz(T9, "vu0_vi_partial")
        emitter.nop
        emitter.sqc2(1, 0, S2)  # old_x = cx
        emitter.sqc2(4, 0, S3)  # old_y = cy
        emitter.sqc2(11, 0, S0) # x = nx
        emitter.sqc2(12, 0, S1) # y = ny
        emitter.sq(ZERO, 0, S4) # ax = 0
        emitter.sq(ZERO, 0, S5) # ay = 0
        emitter.sqc2(15, 0, S6) # dist_moved
        emitter.j("vu0_vi_next")
        emitter.nop

        # Partial quad (1..3 active lanes): write back only active lanes cleanly
        emitter.label("vu0_vi_partial")
        emitter.sqc2(11, 32, SP) # nx[0..3]
        emitter.sqc2(12, 48, SP) # ny[0..3]
        emitter.sqc2(15, 64, SP) # ndist[0..3]
        [T0, T1, T2, T3].each_with_index do |areg, lane|
          off = lane * 4
          lbl_skip = "vu0_vi_p_skip_#{lane}"
          emitter.beqz(areg, lbl_skip)
          emitter.nop
          emitter.lw(T4, off, S0)      # cx
          emitter.lw(T5, off, S1)      # cy
          emitter.sw(T4, off, S2)      # old_x = cx
          emitter.sw(T5, off, S3)      # old_y = cy
          emitter.lw(T4, 32 + off, SP) # nx
          emitter.lw(T5, 48 + off, SP) # ny
          emitter.lw(T6, 64 + off, SP) # ndist
          emitter.sw(T4, off, S0)
          emitter.sw(T5, off, S1)
          emitter.sw(ZERO, off, S4)
          emitter.sw(ZERO, off, S5)
          emitter.sw(T6, off, S6)
          emitter.label(lbl_skip)
        end

        emitter.label("vu0_vi_next")
        emitter.addiu(S0, S0, 16)
        emitter.addiu(S1, S1, 16)
        emitter.addiu(S2, S2, 16)
        emitter.addiu(S3, S3, 16)
        emitter.addiu(S4, S4, 16)
        emitter.addiu(S5, S5, 16)
        emitter.addiu(S6, S6, 16)
        emitter.addiu(S7, S7, 16)
        emitter.addiu(T8, T8, -1)
        emitter.bnez(T8, "vu0_vi_loop")
        emitter.nop

        emitter.label("vu0_vi_done")
        emitter.lw(S7, 108, SP)
        emitter.lw(S6, 104, SP)
        emitter.lw(S5, 100, SP)
        emitter.lw(S4, 96, SP)
        emitter.lw(S3, 92, SP)
        emitter.lw(S2, 88, SP)
        emitter.lw(S1, 84, SP)
        emitter.lw(S0, 80, SP)
        emitter.addiu(SP, SP, 128)
        emitter.ori(V0, ZERO, 1)
        emitter.jr(RA)
        emitter.nop

        emitter.label("vu0_vi_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end

      # Citrine_SpatialGridStep(A0=grid_desc, A1=pool_desc, A2=response_f32) -> V0=1
      # Rebuilds the uniform spatial hash grid (using 128-bit MMI `pnor` + `sq` clear)
      # and resolves all overlapping circle pairs in the 3x3 cell neighborhood using
      # native MIPS R5900 + COP1 FPU (`sqrt.s`) with zero VM frame/field overhead.
      private def self.emit_spatial_grid_step(emitter : MipsEmitter)
        # Validate non-null descriptors
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0)
        emitter.bnez(T1, "sg_ret_zero")
        emitter.nop
        emitter.sltu(T1, A1, T0)
        emitter.bnez(T1, "sg_ret_zero")
        emitter.nop

        # Stack layout (96 bytes, 16B aligned):
        #   0(SP)  : cols
        #   4(SP)  : rows
        #   8(SP)  : cols - 1
        #   12(SP) : rows - 1
        #   16(SP) : capacity
        #   20(SP) : min_gx
        #   24(SP) : max_gx
        #   28(SP) : max_gy
        #   32(SP) : ny
        #   36(SP) : row_off (ny * cols)
        #   40(SP) : nx_cell
        #   44(SP) : modified_flag
        #   48..79(SP): saved S0..S7
        emitter.addiu(SP, SP, -96)
        emitter.sw(S0, 48, SP)
        emitter.sw(S1, 52, SP)
        emitter.sw(S2, 56, SP)
        emitter.sw(S3, 60, SP)
        emitter.sw(S4, 64, SP)
        emitter.sw(S5, 68, SP)
        emitter.sw(S6, 72, SP)
        emitter.sw(S7, 76, SP)

        # Load grid constants
        emitter.lw(T0, 0, A0) # cols
        emitter.lw(T1, 4, A0) # rows
        emitter.lw(T2, 8, A0) # total_cells
        emitter.sw(T0, 0, SP)
        emitter.sw(T1, 4, SP)
        emitter.addiu(T3, T0, -1)
        emitter.addiu(T4, T1, -1)
        emitter.sw(T3, 8, SP)
        emitter.sw(T4, 12, SP)

        # Load pool capacity
        emitter.lw(T5, 0, A1)
        emitter.blez(T5, "sg_done")
        emitter.nop
        emitter.sw(T5, 16, SP)

        # Load float constants into COP1 FPU registers:
        #   F20 = origin_x, F21 = origin_y, F22 = inv_cell
        #   F23 = 0.5 * response, F24 = 0.0001f (eps), F25 = 0.5f
        emitter.lwc1(F20, 12, A0)
        emitter.lwc1(F21, 16, A0)
        emitter.lwc1(F22, 20, A0)
        emitter.lui(T6, 0x3F00) # 0.5f
        emitter.mtc1(T6, F25)
        emitter.mtc1(A2, F0)
        emitter.mul_s(F23, F0, F25) # F23 = 0.5f * response
        emitter.lui(T6, 0x38D1)
        emitter.ori(T6, T6, 0xB717) # 0.0001f
        emitter.mtc1(T6, F24)

        # Keep hot base pointers in callee-saved S0..S5 across both phases:
        #   S0 = cell_head, S1 = next_idx, S2 = x_ptr, S3 = y_ptr, S4 = radius_ptr, S5 = active_ptr
        emitter.lw(S0, 24, A0)
        emitter.lw(S1, 28, A0)
        emitter.lw(S2, 4, A1)
        emitter.lw(S3, 8, A1)
        emitter.lw(S4, 36, A1)
        emitter.lw(S5, 32, A1)

        # ------------------------------------------------------------------
        # Phase A: Clear cell_head to -1 via 128-bit MMI `pnor` + `sq` (4 cells/store!)
        # ------------------------------------------------------------------
        emitter.blez(T2, "sg_done")
        emitter.nop
        emitter.pnor(T6, ZERO, ZERO) # T6[127:0] = all 1s (-1, -1, -1, -1)
        emitter.move(T7, S0)
        emitter.addiu(T8, T2, 3)
        emitter.srl(T8, T8, 2) # quad count = (total_cells + 3) >> 2
        emitter.label("sg_clr_loop")
        emitter.sq(T6, 0, T7)
        emitter.addiu(T7, T7, 16)
        emitter.addiu(T8, T8, -1)
        emitter.bnez(T8, "sg_clr_loop")
        emitter.nop

        # ------------------------------------------------------------------
        # Phase B: Insert active bodies into spatial hash buckets
        #   S6 = i (0...cap), S7 = cap
        # ------------------------------------------------------------------
        emitter.move(S6, ZERO)
        emitter.lw(S7, 16, SP)
        emitter.lw(T8, 0, SP)  # cols
        emitter.lw(T9, 8, SP)  # cols - 1
        emitter.lw(A3, 12, SP) # rows - 1
        emitter.addiu(A2, ZERO, -1)

        emitter.label("sg_ins_loop")
        emitter.sll(T0, S6, 2)
        emitter.addu(T1, S5, T0)
        emitter.lw(T2, 0, T1) # active[i]
        emitter.beqz(T2, "sg_ins_inactive")
        emitter.nop

        emitter.addu(T1, S2, T0)
        emitter.lwc1(F0, 0, T1) # x[i]
        emitter.addu(T1, S3, T0)
        emitter.lwc1(F1, 0, T1) # y[i]
        emitter.sub_s(F0, F0, F20)
        emitter.mul_s(F0, F0, F22)
        emitter.cvt_w_s(F0, F0)
        emitter.mfc1(T3, F0) # gx

        emitter.sub_s(F1, F1, F21)
        emitter.mul_s(F1, F1, F22)
        emitter.cvt_w_s(F1, F1)
        emitter.mfc1(T4, F1) # gy

        # Clamp gx to [0, cols - 1]
        emitter.bgez(T3, "sg_ins_gx_lo")
        emitter.nop
        emitter.move(T3, ZERO)
        emitter.label("sg_ins_gx_lo")
        emitter.slt(T5, T9, T3)
        emitter.beqz(T5, "sg_ins_gx_hi")
        emitter.nop
        emitter.move(T3, T9)
        emitter.label("sg_ins_gx_hi")

        # Clamp gy to [0, rows - 1]
        emitter.bgez(T4, "sg_ins_gy_lo")
        emitter.nop
        emitter.move(T4, ZERO)
        emitter.label("sg_ins_gy_lo")
        emitter.slt(T5, A3, T4)
        emitter.beqz(T5, "sg_ins_gy_hi")
        emitter.nop
        emitter.move(T4, A3)
        emitter.label("sg_ins_gy_hi")

        # cell = gy * cols + gx
        emitter.mult(T4, T8)
        emitter.mflo(T5)
        emitter.addu(T5, T5, T3)
        emitter.sll(T5, T5, 2)
        emitter.addu(T5, S0, T5) # &cell_head[cell]
        emitter.lw(T6, 0, T5)    # old head
        emitter.addu(T7, S1, T0) # &next_idx[i]
        emitter.sw(T6, 0, T7)    # next_idx[i] = old head
        emitter.sw(S6, 0, T5)    # cell_head[cell] = i
        emitter.j("sg_ins_next")
        emitter.nop

        emitter.label("sg_ins_inactive")
        emitter.addu(T7, S1, T0)
        emitter.sw(A2, 0, T7) # next_idx[i] = -1

        emitter.label("sg_ins_next")
        emitter.addiu(S6, S6, 1)
        emitter.bne(S6, S7, "sg_ins_loop")
        emitter.nop

        # ------------------------------------------------------------------
        # Phase C: 3x3 Neighborhood Circle-Circle Resolution
        #   S6 = i, S7 = cap
        #   F10 = xi, F11 = yi, F12 = ri (kept in registers across all neighbors!)
        # ------------------------------------------------------------------
        emitter.move(S6, ZERO)

        emitter.label("sg_res_i_loop")
        emitter.sll(T0, S6, 2) # byte offset for i
        emitter.addu(T1, S5, T0)
        emitter.lw(T2, 0, T1) # active[i]
        emitter.beqz(T2, "sg_res_i_next")
        emitter.nop

        emitter.addu(A0, S2, T0) # &x[i]
        emitter.addu(A1, S3, T0) # &y[i]
        emitter.lwc1(F10, 0, A0) # xi
        emitter.lwc1(F11, 0, A1) # yi
        emitter.addu(T1, S4, T0)
        emitter.lwc1(F12, 0, T1) # ri
        emitter.sw(ZERO, 44, SP) # modified = 0

        # Compute clamped cell (cx, cy)
        emitter.sub_s(F0, F10, F20)
        emitter.mul_s(F0, F0, F22)
        emitter.cvt_w_s(F0, F0)
        emitter.mfc1(T3, F0) # cx

        emitter.sub_s(F1, F11, F21)
        emitter.mul_s(F1, F1, F22)
        emitter.cvt_w_s(F1, F1)
        emitter.mfc1(T4, F1) # cy

        emitter.lw(T9, 8, SP)  # cols - 1
        emitter.lw(A3, 12, SP) # rows - 1

        emitter.bgez(T3, "sg_rcx_lo")
        emitter.nop
        emitter.move(T3, ZERO)
        emitter.label("sg_rcx_lo")
        emitter.slt(T5, T9, T3)
        emitter.beqz(T5, "sg_rcx_hi")
        emitter.nop
        emitter.move(T3, T9)
        emitter.label("sg_rcx_hi")

        emitter.bgez(T4, "sg_rcy_lo")
        emitter.nop
        emitter.move(T4, ZERO)
        emitter.label("sg_rcy_lo")
        emitter.slt(T5, A3, T4)
        emitter.beqz(T5, "sg_rcy_hi")
        emitter.nop
        emitter.move(T4, A3)
        emitter.label("sg_rcy_hi")

        # min_gx = max(cx - 1, 0), max_gx = min(cx + 1, cols - 1)
        emitter.addiu(T5, T3, -1)
        emitter.bgez(T5, "sg_mingx_ok")
        emitter.nop
        emitter.move(T5, ZERO)
        emitter.label("sg_mingx_ok")
        emitter.sw(T5, 20, SP)

        emitter.addiu(T5, T3, 1)
        emitter.slt(T6, T9, T5)
        emitter.beqz(T6, "sg_maxgx_ok")
        emitter.nop
        emitter.move(T5, T9)
        emitter.label("sg_maxgx_ok")
        emitter.sw(T5, 24, SP)

        # min_gy = max(cy - 1, 0), max_gy = min(cy + 1, rows - 1)
        emitter.addiu(T5, T4, -1)
        emitter.bgez(T5, "sg_mingy_ok")
        emitter.nop
        emitter.move(T5, ZERO)
        emitter.label("sg_mingy_ok")
        emitter.sw(T5, 32, SP) # ny = min_gy

        emitter.addiu(T6, T4, 1)
        emitter.slt(T7, A3, T6)
        emitter.beqz(T7, "sg_maxgy_ok")
        emitter.nop
        emitter.move(T6, A3)
        emitter.label("sg_maxgy_ok")
        emitter.sw(T6, 28, SP) # max_gy

        # row_off = ny * cols
        emitter.lw(T8, 0, SP) # cols
        emitter.mult(T5, T8)
        emitter.mflo(T7)
        emitter.sw(T7, 36, SP)

        emitter.label("sg_ny_loop")
        emitter.lw(T7, 36, SP) # row_off
        emitter.lw(T3, 20, SP) # nx_cell = min_gx
        emitter.lw(T4, 24, SP) # max_gx

        emitter.label("sg_nx_loop")
        emitter.addu(T5, T7, T3) # cell = row_off + nx_cell
        emitter.sll(T5, T5, 2)
        emitter.addu(T5, S0, T5)
        emitter.lw(T0, 0, T5) # j = cell_head[cell]

        emitter.label("sg_j_loop")
        emitter.bltz(T0, "sg_nx_next")
        emitter.nop

        # Only resolve pair once: require j > i (i < j)
        emitter.slt(T1, S6, T0)
        emitter.beqz(T1, "sg_j_next")
        emitter.nop

        emitter.sll(T2, T0, 2)   # j * 4
        emitter.addu(T6, S2, T2) # &x[j]
        emitter.addu(T9, S3, T2) # &y[j]
        emitter.addu(A2, S4, T2) # &radius[j]
        emitter.lwc1(F0, 0, T6)  # xj
        emitter.lwc1(F1, 0, T9)  # yj
        emitter.lwc1(F2, 0, A2)  # rj

        emitter.sub_s(F3, F10, F0) # dx = xi - xj
        emitter.sub_s(F4, F11, F1) # dy = yi - yj
        emitter.add_s(F5, F12, F2) # min_d = ri + rj
        emitter.mul_s(F6, F3, F3)  # dx*dx
        emitter.mul_s(F7, F4, F4)  # dy*dy
        emitter.add_s(F6, F6, F7)  # dist_sq
        emitter.mul_s(F7, F5, F5)  # min_d * min_d

        # Fast non-overlapping reject
        emitter.c_lt_s(F6, F7)
        emitter.bc1f("sg_j_next")
        emitter.nop

        # Mark i modified
        emitter.ori(T1, ZERO, 1)
        emitter.sw(T1, 44, SP)

        # Check coincident centers (dist_sq <= 0.0001f)
        emitter.c_lt_s(F24, F6) # 0.0001f < dist_sq?
        emitter.bc1f("sg_j_coinc")
        emitter.nop

        # Standard separation: factor = (min_d - dist) * (0.5 * response) / dist
        emitter.sqrt_s(F7, F6)        # dist
        emitter.sub_s(F8, F5, F7)     # min_d - dist
        emitter.mul_s(F8, F8, F23)    # (min_d - dist) * 0.5 * response
        emitter.div_s_fpu(F8, F8, F7) # factor
        emitter.mul_s(F3, F3, F8)     # ox
        emitter.mul_s(F4, F4, F8)     # oy
        emitter.add_s(F10, F10, F3)   # xi += ox
        emitter.add_s(F11, F11, F4)   # yi += oy
        emitter.sub_s(F0, F0, F3)     # xj -= ox
        emitter.sub_s(F1, F1, F4)     # yj -= oy
        emitter.swc1(F0, 0, T6)
        emitter.swc1(F1, 0, T9)
        emitter.j("sg_j_next")
        emitter.nop

        emitter.label("sg_j_coinc")
        emitter.mul_s(F8, F5, F25) # sep = min_d * 0.5f
        emitter.add_s(F10, F10, F8)
        emitter.sub_s(F0, F0, F8)
        emitter.swc1(F0, 0, T6)

        emitter.label("sg_j_next")
        emitter.sll(T2, T0, 2)
        emitter.addu(T2, S1, T2)
        emitter.lw(T0, 0, T2) # j = next_idx[j]
        emitter.j("sg_j_loop")
        emitter.nop

        emitter.label("sg_nx_next")
        emitter.addiu(T3, T3, 1)
        emitter.slt(T5, T4, T3) # max_gx < nx_cell?
        emitter.beqz(T5, "sg_nx_loop")
        emitter.nop

        # Advance ny & row_off += cols
        emitter.lw(T5, 32, SP) # ny
        emitter.lw(T6, 28, SP) # max_gy
        emitter.addiu(T5, T5, 1)
        emitter.slt(T1, T6, T5) # max_gy < ny?
        emitter.bnez(T1, "sg_res_i_commit")
        emitter.nop
        emitter.sw(T5, 32, SP)
        emitter.lw(T7, 36, SP)
        emitter.lw(T8, 0, SP) # cols
        emitter.addu(T7, T7, T8)
        emitter.sw(T7, 36, SP)
        emitter.j("sg_ny_loop")
        emitter.nop

        emitter.label("sg_res_i_commit")
        emitter.lw(T1, 44, SP)
        emitter.beqz(T1, "sg_res_i_next")
        emitter.nop
        emitter.swc1(F10, 0, A0) # x[i] = xi
        emitter.swc1(F11, 0, A1) # y[i] = yi

        emitter.label("sg_res_i_next")
        emitter.addiu(S6, S6, 1)
        emitter.bne(S6, S7, "sg_res_i_loop")
        emitter.nop

        emitter.label("sg_done")
        emitter.lw(S7, 76, SP)
        emitter.lw(S6, 72, SP)
        emitter.lw(S5, 68, SP)
        emitter.lw(S4, 64, SP)
        emitter.lw(S3, 60, SP)
        emitter.lw(S2, 56, SP)
        emitter.lw(S1, 52, SP)
        emitter.lw(S0, 48, SP)
        emitter.addiu(SP, SP, 96)
        emitter.ori(V0, ZERO, 1)
        emitter.jr(RA)
        emitter.nop

        emitter.label("sg_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end
    end
  end
end
