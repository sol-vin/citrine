module Citrine
  module ISO
    class RuntimeSubroutines
      # General-purpose PS2 Emotion Engine COP2 (VU0 Macro Mode) 3D Physics & Particle Kernels:
      #   - `Citrine_VU0Verlet3DIntegrate`: 4-wide 3D Verlet integration on 16B-aligned SoA buffers
      #   - `Citrine_Verlet3DSolveConstraints`: Native R5900/COP1 3D distance constraint relaxation
      #   - `Citrine_VU0ParticleStep3D`: 4-wide 3D force-field particle integrator + auto-respawn
      #   - `Citrine_GSFlushParticles3D`: Direct UCAB GIF DMA additive perspective 3D sprite emitter
      def self.emit_vu0_3d_kernels_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_VU0Verlet3DIntegrate"
          emit_vu0_verlet_3d_integrate(emitter)
          true
        when "Citrine_Verlet3DSolveConstraints"
          emit_verlet_3d_solve_constraints(emitter)
          true
        when "Citrine_VU0ParticleStep3D"
          emit_vu0_particle_step_3d(emitter)
          true
        when "Citrine_GSFlushParticles3D"
          emit_gs_flush_particles_3d(emitter)
          true
        else
          false
        end
      end

      # Citrine_VU0Verlet3DIntegrate(A0=desc, A1=dt_sq, A2=gx, A3=gy, 16(SP)=gz, 20(SP)=damping) -> V0=1
      # Descriptor (11 x 4B = 44B):
      #   +0:count, +4:x, +8:y, +12:z, +16:old_x, +20:old_y, +24:old_z, +28:ax, +32:ay, +36:az, +40:pinned
      private def self.emit_vu0_verlet_3d_integrate(emitter : MipsEmitter)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0)
        emitter.bnez(T1, "v3i_ret_zero")
        emitter.nop

        emitter.lw(T0, 16, SP) # gz
        emitter.lw(T1, 20, SP) # damping

        # 144-byte 16B-aligned frame:
        #   0..15(SP)  : vf20 = {dt_sq, gx, gy, gz}
        #   16..31(SP) : vf21 = {damping, 0, 0, 0}
        #   32..47(SP) : scratch nx[0..3]
        #   48..63(SP) : scratch ny[0..3]
        #   64..79(SP) : scratch nz[0..3]
        #   80..111(SP): saved S0..S7
        #   112(SP)    : ax_ptr, 116(SP): ay_ptr, 120(SP): az_ptr
        emitter.addiu(SP, SP, -144)
        emitter.sw(S0, 80, SP); emitter.sw(S1, 84, SP); emitter.sw(S2, 88, SP); emitter.sw(S3, 92, SP)
        emitter.sw(S4, 96, SP); emitter.sw(S5, 100, SP); emitter.sw(S6, 104, SP); emitter.sw(S7, 108, SP)

        emitter.sw(A1, 0, SP); emitter.sw(A2, 4, SP); emitter.sw(A3, 8, SP); emitter.sw(T0, 12, SP)
        emitter.lqc2(20, 0, SP) # vf20 = {dt_sq, gx, gy, gz}
        emitter.sw(T1, 16, SP); emitter.sw(ZERO, 20, SP); emitter.sw(ZERO, 24, SP); emitter.sw(ZERO, 28, SP)
        emitter.lqc2(21, 16, SP) # vf21.x = damping

        emitter.lw(T8, 0, A0) # count
        emitter.blez(T8, "v3i_done")
        emitter.nop
        emitter.addiu(T8, T8, 3)
        emitter.srl(T8, T8, 2) # quad count

        emitter.lw(S0, 4, A0)                           # x
        emitter.lw(S1, 8, A0)                           # y
        emitter.lw(S2, 12, A0)                          # z
        emitter.lw(S3, 16, A0)                          # old_x
        emitter.lw(S4, 20, A0)                          # old_y
        emitter.lw(S5, 24, A0)                          # old_z
        emitter.lw(S6, 40, A0)                          # pinned
        emitter.lw(T2, 28, A0); emitter.sw(T2, 112, SP) # ax
        emitter.lw(T2, 32, A0); emitter.sw(T2, 116, SP) # ay
        emitter.lw(T2, 36, A0); emitter.sw(T2, 120, SP) # az

        emitter.label("v3i_loop")
        emitter.lw(T0, 0, S6)
        emitter.lw(T1, 4, S6)
        emitter.lw(T2, 8, S6)
        emitter.lw(T3, 12, S6)

        # If all 4 pinned (T0 & T1 & T2 & T3 != 0), skip entire quad!
        emitter.sltu(T4, ZERO, T0); emitter.sltu(T5, ZERO, T1); emitter.and_(T4, T4, T5)
        emitter.sltu(T5, ZERO, T2); emitter.sltu(T6, ZERO, T3); emitter.and_(T5, T5, T6)
        emitter.and_(T4, T4, T5)
        emitter.bnez(T4, "v3i_next")
        emitter.nop

        # Load ax, ay, az pointers into T7, T9, S7
        emitter.lw(T7, 112, SP)
        emitter.lw(T9, 116, SP)
        emitter.lw(S7, 120, SP)

        # Load 4x Float32 X, Y, Z, old_X, old_Y, old_Z, ax, ay, az into VU0
        emitter.lqc2(1, 0, S0); emitter.lqc2(4, 0, S3); emitter.lqc2(7, 0, T7) # x, old_x, ax
        emitter.lqc2(2, 0, S1); emitter.lqc2(5, 0, S4); emitter.lqc2(8, 0, T9) # y, old_y, ay
        emitter.lqc2(3, 0, S2); emitter.lqc2(6, 0, S5); emitter.lqc2(9, 0, S7) # z, old_z, az

        # 4-wide damped Verlet velocity: v = (pos - old) * damping
        emitter.vsub(10, 1, 4); emitter.vsub(11, 2, 5); emitter.vsub(12, 3, 6)
        emitter.vmul_bc(10, 10, 21, 0) # vx * damping
        emitter.vmul_bc(11, 11, 21, 0) # vy * damping
        emitter.vmul_bc(12, 12, 21, 0) # vz * damping

        # 4-wide acceleration step: (a + g) * dt_sq
        emitter.vadd_bc(7, 7, 20, 1) # ax + gx
        emitter.vadd_bc(8, 8, 20, 2) # ay + gy
        emitter.vadd_bc(9, 9, 20, 3) # az + gz
        emitter.vmul_bc(7, 7, 20, 0) # * dt_sq
        emitter.vmul_bc(8, 8, 20, 0)
        emitter.vmul_bc(9, 9, 20, 0)

        # new_pos = pos + v + (a + g) * dt_sq
        emitter.vadd(10, 1, 10); emitter.vadd(11, 2, 11); emitter.vadd(12, 3, 12)
        emitter.vadd(10, 10, 7); emitter.vadd(11, 11, 8); emitter.vadd(12, 12, 9)

        # Fast path: if all 4 nodes are free (T0 | T1 | T2 | T3 == 0), commit all 9 arrays in 9 quadword stores!
        emitter.or_(T4, T0, T1); emitter.or_(T5, T2, T3); emitter.or_(T4, T4, T5)
        emitter.bnez(T4, "v3i_partial")
        emitter.nop
        emitter.sqc2(1, 0, S3); emitter.sqc2(2, 0, S4); emitter.sqc2(3, 0, S5)    # old = pos
        emitter.sqc2(10, 0, S0); emitter.sqc2(11, 0, S1); emitter.sqc2(12, 0, S2) # pos = new
        emitter.sq(ZERO, 0, T7); emitter.sq(ZERO, 0, T9); emitter.sq(ZERO, 0, S7) # acc = 0
        emitter.j("v3i_next")
        emitter.nop

        # Partial quad (1..3 nodes pinned): commit only unpinned lanes
        emitter.label("v3i_partial")
        emitter.sqc2(10, 32, SP)
        emitter.sqc2(11, 48, SP)
        emitter.sqc2(12, 64, SP)
        [T0, T1, T2, T3].each_with_index do |preg, lane|
          off = lane * 4
          lbl_sk = "v3i_psk_#{lane}"
          emitter.bnez(preg, lbl_sk)
          emitter.nop
          emitter.lw(T4, off, S0); emitter.sw(T4, off, S3)
          emitter.lw(T4, off, S1); emitter.sw(T4, off, S4)
          emitter.lw(T4, off, S2); emitter.sw(T4, off, S5)
          emitter.lw(T4, 32 + off, SP); emitter.sw(T4, off, S0)
          emitter.lw(T4, 48 + off, SP); emitter.sw(T4, off, S1)
          emitter.lw(T4, 64 + off, SP); emitter.sw(T4, off, S2)
          emitter.sw(ZERO, off, T7); emitter.sw(ZERO, off, T9); emitter.sw(ZERO, off, S7)
          emitter.label(lbl_sk)
        end

        emitter.label("v3i_next")
        emitter.addiu(S0, S0, 16); emitter.addiu(S1, S1, 16); emitter.addiu(S2, S2, 16)
        emitter.addiu(S3, S3, 16); emitter.addiu(S4, S4, 16); emitter.addiu(S5, S5, 16)
        emitter.addiu(S6, S6, 16)
        emitter.lw(T4, 112, SP); emitter.addiu(T4, T4, 16); emitter.sw(T4, 112, SP)
        emitter.lw(T4, 116, SP); emitter.addiu(T4, T4, 16); emitter.sw(T4, 116, SP)
        emitter.lw(T4, 120, SP); emitter.addiu(T4, T4, 16); emitter.sw(T4, 120, SP)
        emitter.addiu(T8, T8, -1)
        emitter.bnez(T8, "v3i_loop")
        emitter.nop

        emitter.label("v3i_done")
        emitter.lw(S7, 108, SP); emitter.lw(S6, 104, SP); emitter.lw(S5, 100, SP); emitter.lw(S4, 96, SP)
        emitter.lw(S3, 92, SP); emitter.lw(S2, 88, SP); emitter.lw(S1, 84, SP); emitter.lw(S0, 80, SP)
        emitter.addiu(SP, SP, 144)
        emitter.ori(V0, ZERO, 1)
        emitter.jr(RA)
        emitter.nop

        emitter.label("v3i_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end

      # Citrine_Verlet3DSolveConstraints(A0=pool_desc, A1=cons_desc, A2=iterations) -> V0=1
      # cons_desc: +0:count, +4:idx_a (Int32*), +8:idx_b (Int32*), +12:rest_len (Float32*)
      private def self.emit_verlet_3d_solve_constraints(emitter : MipsEmitter)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0); emitter.bnez(T1, "v3c_ret_zero"); emitter.nop
        emitter.sltu(T1, A1, T0); emitter.bnez(T1, "v3c_ret_zero"); emitter.nop
        emitter.blez(A2, "v3c_ret_zero"); emitter.nop

        emitter.addiu(SP, SP, -64)
        emitter.sw(S0, 32, SP); emitter.sw(S1, 36, SP); emitter.sw(S2, 40, SP); emitter.sw(S3, 44, SP)
        emitter.sw(S4, 48, SP); emitter.sw(S5, 52, SP); emitter.sw(S6, 56, SP); emitter.sw(S7, 60, SP)

        emitter.lw(T8, 0, A1) # cons_count
        emitter.blez(T8, "v3c_done")
        emitter.nop
        emitter.sw(T8, 0, SP) # cons_count
        emitter.sw(A2, 4, SP) # remaining iterations

        emitter.lw(S0, 4, A0)  # x
        emitter.lw(S1, 8, A0)  # y
        emitter.lw(S2, 12, A0) # z
        emitter.lw(S3, 40, A0) # pinned
        emitter.lw(S4, 4, A1)  # idx_a base
        emitter.lw(S5, 8, A1)  # idx_b base
        emitter.lw(S6, 12, A1) # rest_len base

        emitter.lui(T0, 0x3F00); emitter.mtc1(T0, F20)                              # 0.5f
        emitter.lui(T0, 0x38D1); emitter.ori(T0, T0, 0xB717); emitter.mtc1(T0, F21) # 0.0001f

        emitter.label("v3c_iter_loop")
        emitter.move(T0, S4)  # cur_a
        emitter.move(T1, S5)  # cur_b
        emitter.move(T2, S6)  # cur_rest
        emitter.lw(S7, 0, SP) # remaining constraints

        emitter.label("v3c_loop")
        emitter.lw(T3, 0, T0) # ia
        emitter.lw(T4, 0, T1) # ib
        emitter.sll(T3, T3, 2)
        emitter.sll(T4, T4, 2)

        emitter.addu(T5, S3, T3); emitter.lw(T6, 0, T5) # pin_a
        emitter.addu(T5, S3, T4); emitter.lw(T7, 0, T5) # pin_b
        emitter.and_(T5, T6, T7)
        emitter.bnez(T5, "v3c_next") # both pinned?
        emitter.nop

        emitter.addu(A0, S0, T3); emitter.lwc1(F0, 0, A0) # xa
        emitter.addu(A1, S1, T3); emitter.lwc1(F1, 0, A1) # ya
        emitter.addu(A2, S2, T3); emitter.lwc1(F2, 0, A2) # za
        emitter.addu(A3, S0, T4); emitter.lwc1(F3, 0, A3) # xb
        emitter.addu(T8, S1, T4); emitter.lwc1(F4, 0, T8) # yb
        emitter.addu(T9, S2, T4); emitter.lwc1(F5, 0, T9) # zb

        emitter.sub_s(F6, F3, F0) # dx = xb - xa
        emitter.sub_s(F7, F4, F1) # dy = yb - ya
        emitter.sub_s(F8, F5, F2) # dz = zb - za
        emitter.mul_s(F9, F6, F6)
        emitter.mul_s(F10, F7, F7); emitter.add_s(F9, F9, F10)
        emitter.mul_s(F10, F8, F8); emitter.add_s(F9, F9, F10) # dist_sq

        emitter.c_lt_s(F21, F9) # dist_sq > 0.0001f?
        emitter.bc1f("v3c_next")
        emitter.nop

        emitter.sqrt_s(F9, F9)          # dist
        emitter.lwc1(F10, 0, T2)        # rest_len
        emitter.sub_s(F10, F9, F10)     # dist - rest_len
        emitter.div_s_fpu(F10, F10, F9) # ratio = (dist - rest) / dist

        emitter.bnez(T6, "v3c_a_pinned")
        emitter.nop
        emitter.bnez(T7, "v3c_b_pinned")
        emitter.nop

        # Both free: move each 0.5 * ratio
        emitter.mul_s(F10, F10, F20)
        emitter.mul_s(F6, F6, F10); emitter.mul_s(F7, F7, F10); emitter.mul_s(F8, F8, F10)
        emitter.add_s(F0, F0, F6); emitter.add_s(F1, F1, F7); emitter.add_s(F2, F2, F8)
        emitter.sub_s(F3, F3, F6); emitter.sub_s(F4, F4, F7); emitter.sub_s(F5, F5, F8)
        emitter.swc1(F0, 0, A0); emitter.swc1(F1, 0, A1); emitter.swc1(F2, 0, A2)
        emitter.swc1(F3, 0, A3); emitter.swc1(F4, 0, T8); emitter.swc1(F5, 0, T9)
        emitter.j("v3c_next")
        emitter.nop

        emitter.label("v3c_a_pinned")
        # Only b moves full correction: b -= d * ratio
        emitter.mul_s(F6, F6, F10); emitter.mul_s(F7, F7, F10); emitter.mul_s(F8, F8, F10)
        emitter.sub_s(F3, F3, F6); emitter.sub_s(F4, F4, F7); emitter.sub_s(F5, F5, F8)
        emitter.swc1(F3, 0, A3); emitter.swc1(F4, 0, T8); emitter.swc1(F5, 0, T9)
        emitter.j("v3c_next")
        emitter.nop

        emitter.label("v3c_b_pinned")
        # Only a moves full correction: a += d * ratio
        emitter.mul_s(F6, F6, F10); emitter.mul_s(F7, F7, F10); emitter.mul_s(F8, F8, F10)
        emitter.add_s(F0, F0, F6); emitter.add_s(F1, F1, F7); emitter.add_s(F2, F2, F8)
        emitter.swc1(F0, 0, A0); emitter.swc1(F1, 0, A1); emitter.swc1(F2, 0, A2)

        emitter.label("v3c_next")
        emitter.addiu(T0, T0, 4); emitter.addiu(T1, T1, 4); emitter.addiu(T2, T2, 4)
        emitter.addiu(S7, S7, -1)
        emitter.bnez(S7, "v3c_loop")
        emitter.nop

        emitter.lw(T5, 4, SP)
        emitter.addiu(T5, T5, -1)
        emitter.sw(T5, 4, SP)
        emitter.bnez(T5, "v3c_iter_loop")
        emitter.nop

        emitter.label("v3c_done")
        emitter.lw(S7, 60, SP); emitter.lw(S6, 56, SP); emitter.lw(S5, 52, SP); emitter.lw(S4, 48, SP)
        emitter.lw(S3, 44, SP); emitter.lw(S2, 40, SP); emitter.lw(S1, 36, SP); emitter.lw(S0, 32, SP)
        emitter.addiu(SP, SP, 64)
        emitter.ori(V0, ZERO, 1)
        emitter.jr(RA)
        emitter.nop

        emitter.label("v3c_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end

      # Citrine_VU0ParticleStep3D(A0=desc, A1=mode, A2=dt_f32, A3=pulse_f32) -> V0=1
      # 4-wide COP2/VU0 Macro Mode 3D particle force-field integrator with auto-respawn.
      # desc (12 x 4B = 48B):
      #   +0:count, +4:x, +8:y, +12:z, +16:vx, +20:vy, +24:vz, +28:life, +32:max_life, +36:seed,
      #   +40:attr_x (f32), +44:attr_z (f32)
      # Modes: 0=Volcanic Fountain, 1=Twin Attractors, 2=Cyber Vortex, 3=Supernova Shockwave
      private def self.emit_vu0_particle_step_3d(emitter : MipsEmitter)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0); emitter.bnez(T1, "vps_ret_zero"); emitter.nop

        # Frame (128 bytes):
        #   0..15(SP)  : vf20 = {dt, gravity_dt, drag, bounce}
        #   16..31(SP) : vf21 = {attr_x, attr_y, attr_z, pull_k}
        #   32..47(SP) : vf22 = {0, 0, 0, 0} / scratch
        #   48..63(SP) : scratch y[0..3] / vy[0..3]
        #   64..79(SP) : scratch life[0..3]
        #   80..111(SP): saved S0..S7
        #   112(SP): mode, 116(SP): max_life_ptr, 120(SP): seed_ptr, 124(SP): pulse_f32
        emitter.addiu(SP, SP, -128)
        emitter.sw(S0, 80, SP); emitter.sw(S1, 84, SP); emitter.sw(S2, 88, SP); emitter.sw(S3, 92, SP)
        emitter.sw(S4, 96, SP); emitter.sw(S5, 100, SP); emitter.sw(S6, 104, SP); emitter.sw(S7, 108, SP)

        emitter.sw(A1, 112, SP)                         # mode
        emitter.sw(A3, 124, SP)                         # pulse_f32
        emitter.lw(T0, 32, A0); emitter.sw(T0, 116, SP) # max_life_ptr
        emitter.lw(T0, 36, A0); emitter.sw(T0, 120, SP) # seed_ptr

        # Prepare vf20 = {dt, -10.5*dt, drag, -0.58f}
        emitter.mtc1(A2, F0)                                 # dt
        emitter.lui(T0, 0xC128); emitter.mtc1(T0, F1)        # -10.5f gravity
        emitter.mul_s(F1, F0, F1)                            # grav_dt
        emitter.lui(T0, 0x3F7C); emitter.ori(T0, T0, 0x28F6) # drag = 0.985f
        emitter.bnez(A1, "vps_drag_ok"); emitter.nop
        emitter.lui(T0, 0x3F7F); emitter.ori(T0, T0, 0x1AA0) # fountain drag = 0.9965f
        emitter.label("vps_drag_ok")
        emitter.sw(A2, 0, SP)
        emitter.swc1(F1, 4, SP)
        emitter.sw(T0, 8, SP)
        emitter.lui(T1, 0xBF14); emitter.ori(T1, T1, 0x7AE1) # -0.58f bounce
        emitter.sw(T1, 12, SP)
        emitter.lqc2(20, 0, SP)

        # Prepare vf21 = {attr_x, 2.8f, attr_z, pull_k}
        emitter.lw(T0, 40, A0); emitter.sw(T0, 16, SP)                               # attr_x
        emitter.lui(T0, 0x4033); emitter.ori(T0, T0, 0x3333); emitter.sw(T0, 20, SP) # 2.8f
        emitter.lw(T0, 44, A0); emitter.sw(T0, 24, SP)                               # attr_z
        emitter.lui(T0, 0x3E2E); emitter.ori(T0, T0, 0x147B); emitter.sw(T0, 28, SP) # 0.17f pull/swirl
        emitter.lqc2(21, 16, SP)

        # vf22 = {0, 0, 0, 0}, vf23 = {0.06f, 0.22f, -0.14f, 0.0} (vortex/shock constants)
        emitter.vsub(22, 0, 0)
        emitter.lui(T0, 0x3D75); emitter.ori(T0, T0, 0xC28F); emitter.sw(T0, 32, SP) # 0.06f lift
        emitter.lui(T0, 0x3E61); emitter.ori(T0, T0, 0x47AE); emitter.sw(T0, 36, SP) # 0.22f swirl
        emitter.lui(T0, 0xBE0F); emitter.ori(T0, T0, 0x5C29); emitter.sw(T0, 40, SP) # -0.14f centripetal
        emitter.sw(A3, 44, SP)                                                       # pulse_f32 in vf23.w
        emitter.lqc2(23, 32, SP)

        # Constants for fast PRNG respawn on COP1: F24 = 1/32768.0f, F25 = 1.0f, F26 = -0.58f
        emitter.lui(T0, 0x3800); emitter.mtc1(T0, F24)                              # 1.0/32768.0
        emitter.lui(T0, 0x3F80); emitter.mtc1(T0, F25)                              # 1.0f
        emitter.lui(T0, 0xBF14); emitter.ori(T0, T0, 0x7AE1); emitter.mtc1(T0, F26) # -0.58f

        emitter.lw(T8, 0, A0) # count
        emitter.blez(T8, "vps_done")
        emitter.nop
        emitter.addiu(T8, T8, 3)
        emitter.srl(T8, T8, 2) # quad count

        emitter.lw(S0, 4, A0)   # x
        emitter.lw(S1, 8, A0)   # y
        emitter.lw(S2, 12, A0)  # z
        emitter.lw(S3, 16, A0)  # vx
        emitter.lw(S4, 20, A0)  # vy
        emitter.lw(S5, 24, A0)  # vz
        emitter.lw(S6, 28, A0)  # life
        emitter.lw(S7, 112, SP) # mode (0..3)

        emitter.label("vps_loop")
        # Load 4 particles into VU0 (7 x 128-bit LQC2)
        emitter.lqc2(1, 0, S0); emitter.lqc2(2, 0, S1); emitter.lqc2(3, 0, S2) # x, y, z
        emitter.lqc2(4, 0, S3); emitter.lqc2(5, 0, S4); emitter.lqc2(6, 0, S5) # vx, vy, vz
        emitter.lqc2(7, 0, S6)                                                 # life

        # Dispatch 4-wide VU0 force field by mode
        emitter.beqz(S7, "vps_mode0")
        emitter.ori(T0, ZERO, 1); emitter.beq(S7, T0, "vps_mode1")
        emitter.ori(T0, ZERO, 2); emitter.beq(S7, T0, "vps_mode2")
        emitter.nop

        # Mode 3: Supernova Shockwave (radial breathing pulse + gentle drag)
        emitter.vmul_bc(8, 1, 23, 3)  # x * pulse
        emitter.vmul_bc(9, 2, 23, 3)  # y * pulse
        emitter.vmul_bc(10, 3, 23, 3) # z * pulse
        emitter.vadd(4, 4, 8); emitter.vadd(5, 5, 9); emitter.vadd(6, 6, 10)
        emitter.j("vps_integrate")
        emitter.nop

        # Mode 0: Volcanic Fountain (gravity on Y)
        emitter.label("vps_mode0")
        emitter.vadd_bc(5, 5, 20, 1) # vy += grav_dt
        emitter.j("vps_integrate")
        emitter.nop

        # Mode 1: Twin Strange Attractors (pull toward orbiting (attr_x, 2.8, attr_z) + subtle swirl)
        emitter.label("vps_mode1")
        emitter.vsub_bc(8, 1, 21, 0)  # x - attr_x
        emitter.vsub_bc(9, 2, 21, 1)  # y - 2.8
        emitter.vsub_bc(10, 3, 21, 2) # z - attr_z
        emitter.vmul_bc(8, 8, 21, 3)  # * pull_k
        emitter.vmul_bc(9, 9, 21, 3)
        emitter.vmul_bc(10, 10, 21, 3)
        emitter.vsub(4, 4, 8); emitter.vsub(5, 5, 9); emitter.vsub(6, 6, 10)
        # Subtle tangential cross swirl so ribbons never collapse to a single dot
        emitter.vmul_bc(11, 3, 23, 0) # z * 0.06
        emitter.vmul_bc(12, 1, 23, 0) # x * 0.06
        emitter.vsub(4, 4, 11); emitter.vadd(6, 6, 12)
        emitter.j("vps_integrate")
        emitter.nop

        # Mode 2: Cyber Vortex (centripetal pull + helical swirl + upward lift)
        emitter.label("vps_mode2")
        emitter.vmul_bc(8, 1, 23, 2)  # -0.14 * x
        emitter.vmul_bc(9, 3, 23, 2)  # -0.14 * z
        emitter.vmul_bc(10, 3, 23, 1) # +0.22 * z (tangent X)
        emitter.vmul_bc(11, 1, 23, 1) # +0.22 * x (tangent Z)
        emitter.vadd(8, 8, 10)        # ax = -0.14*x + 0.22*z
        emitter.vsub(9, 9, 11)        # az = -0.14*z - 0.22*x
        emitter.vadd(4, 4, 8); emitter.vadd(6, 6, 9)
        emitter.vadd_bc(5, 5, 23, 0) # vy += 0.06 lift

        emitter.label("vps_integrate")
        # 4-wide drag + Euler position update: vel *= drag; pos += vel * dt
        emitter.vmul_bc(4, 4, 20, 2); emitter.vmul_bc(5, 5, 20, 2); emitter.vmul_bc(6, 6, 20, 2)
        emitter.vmul_bc(8, 4, 20, 0); emitter.vmul_bc(9, 5, 20, 0); emitter.vmul_bc(10, 6, 20, 0)
        emitter.vadd(1, 1, 8); emitter.vadd(2, 2, 9); emitter.vadd(3, 3, 10)

        # Floor bounce test in Mode 0 (y < 0.0 => sign bit of y in MACflag!)
        emitter.bnez(S7, "vps_no_floor")
        emitter.nop
        emitter.vadd(13, 2, 22) # vf13 = y + 0 -> sets MAC sign flags [7:4]
        4.times { emitter.vnop }
        emitter.cfc2(T0, 17)
        emitter.andi(T0, T0, 0xF0)
        emitter.beqz(T0, "vps_no_floor")
        emitter.nop
        emitter.sqc2(2, 48, SP)
        emitter.sqc2(5, 64, SP)
        4.times do |lane|
          off = lane * 4
          lbl_fl = "vps_fl_ok_#{lane}"
          emitter.lw(T1, 48 + off, SP)
          emitter.bgez(T1, lbl_fl) # IEEE-754 sign bit 0 => y >= 0
          emitter.nop
          emitter.sw(ZERO, 48 + off, SP) # y = 0.0f
          emitter.lw(T1, 64 + off, SP)
          emitter.bgez(T1, lbl_fl) # only invert if vy < 0
          emitter.nop
          emitter.lwc1(F0, 64 + off, SP)
          emitter.mul_s(F0, F0, F26) # vy = -vy * 0.58f
          emitter.swc1(F0, 64 + off, SP)
          emitter.label(lbl_fl)
        end
        emitter.lqc2(2, 48, SP)
        emitter.lqc2(5, 64, SP)

        emitter.label("vps_no_floor")
        # 4-wide lifetime decrement: life -= dt; commit all 7 arrays via 128-bit SQC2
        emitter.vsub_bc(7, 7, 20, 0)
        emitter.sqc2(1, 0, S0); emitter.sqc2(2, 0, S1); emitter.sqc2(3, 0, S2)
        emitter.sqc2(4, 0, S3); emitter.sqc2(5, 0, S4); emitter.sqc2(6, 0, S5)
        emitter.sqc2(7, 0, S6)

        # Check VU0 MAC sign/zero flags for expired lanes (life <= 0)
        4.times { emitter.vnop }
        emitter.cfc2(T0, 17)
        emitter.andi(T0, T0, 0xFF) # any lane sign or zero?
        emitter.beqz(T0, "vps_next")
        emitter.nop

        # Respawn expired lane(s) in place using fast LCG from per-particle seed
        emitter.lw(T6, 116, SP) # max_life_ptr
        emitter.lw(T7, 120, SP) # seed_ptr
        4.times do |lane|
          off = lane * 4
          lbl_alive = "vps_alive_#{lane}"
          emitter.lw(T1, off, S6)
          emitter.bgtz(T1, lbl_alive) # positive IEEE-754 float => life > 0
          emitter.nop

          # Advance LCG seed: s = s * 1664525 + 1013904223
          emitter.lw(T2, off, T7)
          emitter.li(T9, 1664525_u32)
          emitter.li(T3, 1013904223_u32)
          emitter.multu(T2, T9); emitter.mflo(T2); emitter.addu(T2, T2, T3)
          # r1 in [-1..+1]: ((s >> 16) & 0x7FFF) / 16384 - 1
          emitter.srl(T4, T2, 16); emitter.andi(T4, T4, 0x7FFF)
          emitter.mtc1(T4, F0); emitter.cvt_s_w(F0, F0); emitter.mul_s(F0, F0, F24)
          emitter.add_s(F0, F0, F0); emitter.sub_s(F0, F0, F25) # F0 in [-1, 1]

          emitter.multu(T2, T9); emitter.mflo(T2); emitter.addu(T2, T2, T3)
          emitter.srl(T4, T2, 16); emitter.andi(T4, T4, 0x7FFF)
          emitter.mtc1(T4, F1); emitter.cvt_s_w(F1, F1); emitter.mul_s(F1, F1, F24)
          emitter.add_s(F1, F1, F1); emitter.sub_s(F1, F1, F25) # F1 in [-1, 1]

          emitter.multu(T2, T9); emitter.mflo(T2); emitter.addu(T2, T2, T3)
          emitter.srl(T4, T2, 16); emitter.andi(T4, T4, 0x7FFF)
          emitter.mtc1(T4, F2); emitter.cvt_s_w(F2, F2); emitter.mul_s(F2, F2, F24) # F2 in [0, 1]
          emitter.sw(T2, off, T7)

          # Reset life = max_life[lane]
          emitter.lw(T4, off, T6)
          emitter.sw(T4, off, S6)

          # Set spawn position & velocity based on mode
          emitter.beqz(S7, "vps_sp_m0_#{lane}")
          emitter.ori(T5, ZERO, 2); emitter.beq(S7, T5, "vps_sp_m2_#{lane}")
          emitter.nop

          # Modes 1 & 3 (Attractors / Supernova): spawn in central 3D sphere burst
          emitter.lui(T5, 0x40A0); emitter.mtc1(T5, F3) # 5.0f speed
          emitter.mul_s(F4, F0, F3); emitter.mul_s(F5, F1, F3)
          emitter.add_s(F6, F2, F2); emitter.sub_s(F6, F6, F25); emitter.mul_s(F6, F6, F3)
          emitter.lui(T5, 0x4020); emitter.mtc1(T5, F7) # y = 2.5f center
          emitter.swc1(F0, off, S0); emitter.swc1(F7, off, S1); emitter.swc1(F1, off, S2)
          emitter.swc1(F4, off, S3); emitter.swc1(F6, off, S4); emitter.swc1(F5, off, S5)
          emitter.j(lbl_alive)
          emitter.nop

          # Mode 0 (Volcanic Fountain): spawn at (0, 0.2, 0) shooting upward
          emitter.label("vps_sp_m0_#{lane}")
          emitter.lui(T5, 0x3E4C); emitter.mtc1(T5, F7) # 0.2f
          emitter.lui(T5, 0x4040); emitter.mtc1(T5, F3) # 3.0f spread
          emitter.mul_s(F4, F0, F3); emitter.mul_s(F5, F1, F3)
          emitter.lui(T5, 0x40A0); emitter.mtc1(T5, F6)        # 5.0f base + 5.0f * r
          emitter.mul_s(F2, F2, F6); emitter.add_s(F2, F2, F6) # vy in [5..10]
          emitter.sw(ZERO, off, S0); emitter.swc1(F7, off, S1); emitter.sw(ZERO, off, S2)
          emitter.swc1(F4, off, S3); emitter.swc1(F2, off, S4); emitter.swc1(F5, off, S5)
          emitter.j(lbl_alive)
          emitter.nop

          # Mode 2 (Cyber Vortex): spawn in base ring radius ~4.5
          emitter.label("vps_sp_m2_#{lane}")
          emitter.lui(T5, 0x4090); emitter.mtc1(T5, F3) # 4.5f
          emitter.mul_s(F4, F0, F3); emitter.mul_s(F5, F1, F3)
          emitter.lui(T5, 0x3F00); emitter.mtc1(T5, F7) # y = 0.5f
          emitter.swc1(F4, off, S0); emitter.swc1(F7, off, S1); emitter.swc1(F5, off, S2)
          emitter.swc1(F1, off, S3); emitter.swc1(F2, off, S4); emitter.neg_s(F0, F0); emitter.swc1(F0, off, S5)

          emitter.label(lbl_alive)
        end

        emitter.label("vps_next")
        emitter.addiu(S0, S0, 16); emitter.addiu(S1, S1, 16); emitter.addiu(S2, S2, 16)
        emitter.addiu(S3, S3, 16); emitter.addiu(S4, S4, 16); emitter.addiu(S5, S5, 16)
        emitter.addiu(S6, S6, 16)
        emitter.lw(T4, 116, SP); emitter.addiu(T4, T4, 16); emitter.sw(T4, 116, SP)
        emitter.lw(T4, 120, SP); emitter.addiu(T4, T4, 16); emitter.sw(T4, 120, SP)
        emitter.addiu(T8, T8, -1)
        emitter.bnez(T8, "vps_loop")
        emitter.nop

        emitter.label("vps_done")
        emitter.lw(S7, 108, SP); emitter.lw(S6, 104, SP); emitter.lw(S5, 100, SP); emitter.lw(S4, 96, SP)
        emitter.lw(S3, 92, SP); emitter.lw(S2, 88, SP); emitter.lw(S1, 84, SP); emitter.lw(S0, 80, SP)
        emitter.addiu(SP, SP, 128)
        emitter.ori(V0, ZERO, 1)
        emitter.jr(RA)
        emitter.nop

        emitter.label("vps_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end

      # Citrine_GSFlushParticles3D(A0=desc, A1=size_scale_f32, A2=palette_mode) -> V0=drawn_count
      # Projects all particles against the active BeginMode3D camera in SPRAM and emits
      # additive-blended (ALPHA_1=0x48, PRIM=0x46) depth-scaled glowing sprites directly
      # into the UCAB GIF DMA ring (3 QWs per visible particle!).
      private def self.emit_gs_flush_particles_3d(emitter : MipsEmitter)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0); emitter.bnez(T1, "gfp_ret_zero"); emitter.nop

        emitter.addiu(SP, SP, -64)
        emitter.sw(S0, 32, SP); emitter.sw(S1, 36, SP); emitter.sw(S2, 40, SP); emitter.sw(S3, 44, SP)
        emitter.sw(S4, 48, SP); emitter.sw(S5, 52, SP); emitter.sw(S6, 56, SP); emitter.sw(S7, 60, SP)

        emitter.lw(S0, 0, A0) # count
        emitter.blez(S0, "gfp_done_zero")
        emitter.nop

        emitter.lui(T0, 0x7000)
        emitter.lw(S5, 0x90, T0) # gif_cursor
        emitter.beqz(S5, "gfp_done_zero")
        emitter.nop
        emitter.lui(A3, 0x309F) # UCAB safe limit
        emitter.sltu(T1, S5, A3); emitter.beqz(T1, "gfp_done_zero"); emitter.nop

        # Cache BeginMode3D camera basis in F16..F28
        emitter.lwc1(F16, 0x104, T0); emitter.lwc1(F17, 0x108, T0); emitter.lwc1(F18, 0x10C, T0) # cam
        emitter.lwc1(F19, 0x110, T0); emitter.lwc1(F20, 0x114, T0); emitter.lwc1(F21, 0x118, T0) # right
        emitter.lwc1(F22, 0x11C, T0); emitter.lwc1(F23, 0x120, T0); emitter.lwc1(F24, 0x124, T0) # up
        emitter.lwc1(F25, 0x128, T0); emitter.lwc1(F26, 0x12C, T0); emitter.lwc1(F27, 0x130, T0) # fwd
        emitter.lwc1(F28, 0x134, T0)                                                             # focal
        emitter.lui(T1, 0x3F00); emitter.mtc1(T1, F29)                                           # near = 0.5f
        emitter.mtc1(A1, F30)                                                                    # size_scale
        emitter.lui(T1, 0x437F); emitter.mtc1(T1, F31)                                           # 255.0f

        # Emit GS state once: ALPHA_1 = 0x48 (Additive: Cs * As + Cd), PRIM = 0x46 (Sprite | ABE)
        emitter.ori(T2, ZERO, 0x48); emitter.ori(T3, ZERO, 0x80); emitter.ori(T4, ZERO, 0x42)
        emitter.sw(T2, 0, S5); emitter.sw(T3, 4, S5); emitter.sw(T4, 8, S5); emitter.sw(ZERO, 12, S5)
        emitter.ori(T2, ZERO, 0x46)
        emitter.sw(T2, 16, S5); emitter.sw(ZERO, 20, S5); emitter.sw(ZERO, 24, S5); emitter.sw(ZERO, 28, S5)
        emitter.addiu(S5, S5, 32)
        emitter.ori(S6, ZERO, 2) # qwc_added

        emitter.lw(S1, 4, A0)   # x
        emitter.lw(S2, 8, A0)   # y
        emitter.lw(S3, 12, A0)  # z
        emitter.lw(S4, 28, A0)  # life
        emitter.lw(T8, 32, A0)  # max_life
        emitter.sw(A2, 0, SP)   # palette_mode (0=Fire/Plasma, 1=Cyber/Cyan, 2=Nebula/Violet, 3=Solar/Gold)
        emitter.move(S7, ZERO)  # drawn_count
        emitter.lui(A2, 0x3F80) # Q = 1.0f

        emitter.label("gfp_loop")
        emitter.sltu(T1, S5, A3)
        emitter.beqz(T1, "gfp_commit")
        emitter.nop

        emitter.lwc1(F0, 0, S4) # life
        emitter.mfc1(T1, F0)
        emitter.blez(T1, "gfp_next") # skip expired
        emitter.nop

        emitter.lwc1(F1, 0, S1); emitter.sub_s(F1, F1, F16)
        emitter.lwc1(F2, 0, S2); emitter.sub_s(F2, F2, F17)
        emitter.lwc1(F3, 0, S3); emitter.sub_s(F3, F3, F18)

        # z_cam
        emitter.mul_s(F4, F1, F25)
        emitter.mul_s(F5, F2, F26); emitter.add_s(F4, F4, F5)
        emitter.mul_s(F5, F3, F27); emitter.add_s(F4, F4, F5)
        emitter.c_lt_s(F29, F4) # 0.5f < z_cam?
        emitter.bc1f("gfp_next")
        emitter.nop

        emitter.div_s_fpu(F5, F28, F4) # inv_z = focal / z_cam

        # sx
        emitter.mul_s(F6, F1, F19)
        emitter.mul_s(F7, F2, F20); emitter.add_s(F6, F6, F7)
        emitter.mul_s(F7, F3, F21); emitter.add_s(F6, F6, F7)
        emitter.mul_s(F6, F6, F5); emitter.cvt_w_s(F6, F6); emitter.mfc1(T2, F6)
        emitter.ori(T4, ZERO, 320)
        emitter.ori(T5, ZERO, 224)
        emitter.lw(T6, MM::SPRAM_VP_ACTIVE, T0)
        emitter.beqz(T6, "gfp_vpc_ok")
        emitter.nop
        emitter.lw(T4, MM::SPRAM_VP_CX, T0)
        emitter.lw(T5, MM::SPRAM_VP_CY, T0)
        emitter.label("gfp_vpc_ok")
        emitter.addu(T2, T2, T4)
        emitter.sltiu(T1, T2, 632); emitter.beqz(T1, "gfp_next"); emitter.nop
        emitter.sltiu(T1, T2, 8); emitter.bnez(T1, "gfp_next"); emitter.nop

        # sy
        emitter.mul_s(F6, F1, F22)
        emitter.mul_s(F7, F2, F23); emitter.add_s(F6, F6, F7)
        emitter.mul_s(F7, F3, F24); emitter.add_s(F6, F6, F7)
        emitter.mul_s(F6, F6, F5); emitter.cvt_w_s(F6, F6); emitter.mfc1(T3, F6)
        emitter.subu(T3, T5, T3)
        emitter.sltiu(T1, T3, 440); emitter.beqz(T1, "gfp_next"); emitter.nop
        emitter.sltiu(T1, T3, 8); emitter.bnez(T1, "gfp_next"); emitter.nop

        # Depth-scaled sprite half-size: sz = clamp(size_scale / z_cam, 1..6)
        emitter.div_s_fpu(F6, F30, F4); emitter.cvt_w_s(F6, F6); emitter.mfc1(T4, F6)
        emitter.bgtz(T4, "gfp_sz_lo"); emitter.nop; emitter.ori(T4, ZERO, 1); emitter.label("gfp_sz_lo")
        emitter.ori(T5, ZERO, 6); emitter.slt(T1, T5, T4); emitter.beqz(T1, "gfp_sz_hi"); emitter.nop; emitter.move(T4, T5); emitter.label("gfp_sz_hi")

        # Normalized life t255 = clamp(life / max_life * 255, 0..255)
        emitter.lwc1(F7, 0, T8)
        emitter.div_s_fpu(F6, F0, F7)
        emitter.mul_s(F6, F6, F31)
        emitter.cvt_w_s(F6, F6); emitter.mfc1(T5, F6)
        emitter.bgez(T5, "gfp_t_lo"); emitter.nop; emitter.move(T5, ZERO); emitter.label("gfp_t_lo")
        emitter.ori(T1, ZERO, 255); emitter.slt(T6, T1, T5); emitter.beqz(T6, "gfp_t_hi"); emitter.nop; emitter.move(T5, T1); emitter.label("gfp_t_hi")

        # Compute additive RGBA color from t255 (T5) & palette_mode (0(SP)):
        # Alpha = (t255 >> 2) + 12 (range 12..75 -> smooth additive bloom without whiteout)
        emitter.srl(T9, T5, 2)
        emitter.addiu(T9, T9, 12)
        emitter.lw(T1, 0, SP)
        emitter.andi(T1, T1, 3)
        emitter.beqz(T1, "gfp_pal0")
        emitter.ori(T6, ZERO, 1); emitter.beq(T1, T6, "gfp_pal1")
        emitter.ori(T6, ZERO, 2); emitter.beq(T1, T6, "gfp_pal2")
        emitter.nop

        # Palette 3 (Supernova Gold -> Magenta -> Cyan): R=255, G=t, B=255-t/2
        emitter.ori(T6, ZERO, 255)
        emitter.move(T7, T5)
        emitter.srl(A0, T5, 1); emitter.ori(A1, ZERO, 255); emitter.subu(A0, A1, A0)
        emitter.j("gfp_pack_col")
        emitter.nop

        # Palette 0 (Volcanic Fire: White -> Gold -> Orange -> Deep Red): R=min(255, t+120), G=t, B=t>>2
        emitter.label("gfp_pal0")
        emitter.addiu(T6, T5, 120)
        emitter.ori(A1, ZERO, 255); emitter.slt(V0, A1, T6); emitter.beqz(V0, "gfp_p0r"); emitter.nop; emitter.move(T6, A1); emitter.label("gfp_p0r")
        emitter.move(T7, T5)
        emitter.srl(A0, T5, 2)
        emitter.j("gfp_pack_col")
        emitter.nop

        # Palette 1 (Twin Attractor Plasma: White -> Cyan -> Electric Magenta): R=255-(t>>1), G=t, B=255
        emitter.label("gfp_pal1")
        emitter.srl(T6, T5, 1); emitter.ori(A1, ZERO, 255); emitter.subu(T6, A1, T6)
        emitter.move(T7, T5)
        emitter.ori(A0, ZERO, 255)
        emitter.j("gfp_pack_col")
        emitter.nop

        # Palette 2 (Cyber Vortex: White -> Emerald -> Deep Teal): R=t>>1, G=min(255, t+90), B=255
        emitter.label("gfp_pal2")
        emitter.srl(T6, T5, 1)
        emitter.addiu(T7, T5, 90)
        emitter.ori(A1, ZERO, 255); emitter.slt(V0, A1, T7); emitter.beqz(V0, "gfp_p2g"); emitter.nop; emitter.move(T7, A1); emitter.label("gfp_p2g")
        emitter.ori(A0, ZERO, 255)

        emitter.label("gfp_pack_col")
        # RGBA = R | (G << 8) | (B << 16) | (A << 24)
        emitter.sll(T7, T7, 8); emitter.or_(T6, T6, T7)
        emitter.sll(A0, A0, 16); emitter.or_(T6, T6, A0)
        emitter.sll(T9, T9, 24); emitter.or_(T6, T6, T9)

        # Emit 3 QWs directly into UCAB GIF DMA: RGBAQ, XYZ3(x-sz, y-sz), XYZ2(x+sz, y+sz)
        emitter.ori(V0, ZERO, 0x01)
        emitter.sw(T6, 0, S5); emitter.sw(A2, 4, S5); emitter.sw(V0, 8, S5); emitter.sw(ZERO, 12, S5)

        emitter.subu(T6, T2, T4); emitter.sll(T6, T6, 4); emitter.andi(T6, T6, 0xFFFF)
        emitter.subu(T7, T3, T4); emitter.sll(T7, T7, 20); emitter.or_(T6, T6, T7)
        emitter.ori(V0, ZERO, 0x0D)
        emitter.sw(T6, 16, S5); emitter.sw(ZERO, 20, S5); emitter.sw(V0, 24, S5); emitter.sw(ZERO, 28, S5)

        emitter.addu(T6, T2, T4); emitter.sll(T6, T6, 4); emitter.andi(T6, T6, 0xFFFF)
        emitter.addu(T7, T3, T4); emitter.sll(T7, T7, 20); emitter.or_(T6, T6, T7)
        emitter.ori(V0, ZERO, 0x05)
        emitter.sw(T6, 32, S5); emitter.sw(ZERO, 36, S5); emitter.sw(V0, 40, S5); emitter.sw(ZERO, 44, S5)

        emitter.addiu(S5, S5, 48)
        emitter.addiu(S6, S6, 3)
        emitter.addiu(S7, S7, 1)

        emitter.label("gfp_next")
        emitter.addiu(S1, S1, 4); emitter.addiu(S2, S2, 4); emitter.addiu(S3, S3, 4)
        emitter.addiu(S4, S4, 4); emitter.addiu(T8, T8, 4)
        emitter.addiu(S0, S0, -1)
        emitter.bnez(S0, "gfp_loop")
        emitter.nop

        emitter.label("gfp_commit")
        emitter.lui(T0, 0x7000)
        emitter.sw(S5, 0x90, T0)
        emitter.lw(T1, 0x94, T0)
        emitter.addu(T1, T1, S6)
        emitter.sw(T1, 0x94, T0)
        emitter.move(V0, S7)
        emitter.j("gfp_epilogue")
        emitter.nop

        emitter.label("gfp_done_zero")
        emitter.move(V0, ZERO)

        emitter.label("gfp_epilogue")
        emitter.lw(S7, 60, SP); emitter.lw(S6, 56, SP); emitter.lw(S5, 52, SP); emitter.lw(S4, 48, SP)
        emitter.lw(S3, 44, SP); emitter.lw(S2, 40, SP); emitter.lw(S1, 36, SP); emitter.lw(S0, 32, SP)
        emitter.addiu(SP, SP, 64)
        emitter.jr(RA)
        emitter.nop

        emitter.label("gfp_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end
    end
  end
end
