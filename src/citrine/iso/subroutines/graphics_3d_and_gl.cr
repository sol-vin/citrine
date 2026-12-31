module Citrine
  module ISO
    class RuntimeSubroutines
      def self.emit_graphics_3d_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_BeginMode3D" # A0 = Camera3D struct ptr (0:pos_vec3, 4:target_vec3, 8:up_vec3, 12:fovy)
          emitter.lui(T0, 0x7000)
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x100, T0) # mode3d_active = 1
          emitter.move(T9, A0)
          emitter.lui(T1, 0x4387) # default base focal_len = 270.0f (at fovy = 45 deg)
          emitter.mtc1(T1, F1)

          # Scale base focal_len dynamically by cam.fovy (12(T9)) when valid: focal = 12150.0f / clamp(fovy, 12..135)
          emitter.lui(T2, 0x0010)
          emitter.sltu(T3, T9, T2)
          emitter.bnez(T3, "bm3d_foc_vp")
          emitter.nop
          emitter.lwc1(F3, 12, T9)
          emitter.lui(T4, 0x4140) # min fovy = 12.0f
          emitter.mtc1(T4, F4)
          emitter.c_lt_s(F3, F4)
          emitter.bc1t("bm3d_foc_vp")
          emitter.nop
          emitter.lui(T4, 0x4307) # max fovy = 135.0f
          emitter.mtc1(T4, F4)
          emitter.c_lt_s(F4, F3)
          emitter.bc1t("bm3d_foc_vp")
          emitter.nop
          emitter.li(T4, 0x463DD800_u32) # 270.0f * 45.0f = 12150.0f
          emitter.mtc1(T4, F4)
          emitter.div_s_fpu(F1, F4, F3)

          emitter.label("bm3d_foc_vp")
          emitter.lw(T2, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T2, "bm3d_foc_st")
          emitter.nop
          emitter.lwc1(F2, MM::SPRAM_VP_FOCAL_SCALE, T0)
          emitter.mul_s(F1, F1, F2)
          emitter.label("bm3d_foc_st")
          emitter.swc1(F1, 0x134, T0)

          # Default camera up = (0, 1, 0) in F8, F9, F10
          emitter.mtc1(ZERO, F8)
          emitter.lui(T1, 0x3F80)
          emitter.mtc1(T1, F9)
          emitter.mtc1(ZERO, F10)

          # Default camera if A0 < 0x00100000: pos=(0, 5, 10), target=(0, 0, 0)
          emitter.lui(T2, 0x0010)
          emitter.sltu(T3, T9, T2)
          emitter.beqz(T3, "bm3d_load_cam")
          emitter.nop
          emitter.sw(ZERO, 0x104, T0)
          emitter.lui(T1, 0x40A0) # 5.0f
          emitter.sw(T1, 0x108, T0)
          emitter.lui(T1, 0x4120) # 10.0f
          emitter.sw(T1, 0x10C, T0)
          emitter.move(T4, ZERO)
          emitter.move(T5, ZERO)
          emitter.move(T6, ZERO)
          emitter.jump("bm3d_compute_basis")

          emitter.label("bm3d_load_cam")
          # Load optional camera.up Vector3 at 8(T9) -> F8, F9, F10
          emitter.lw(T3, 8, T9)
          emitter.sltu(T7, T3, T2)
          emitter.bnez(T7, "bm3d_up_ready")
          emitter.nop
          emitter.lwc1(F4, 0, T3)
          emitter.lwc1(F5, 4, T3)
          emitter.lwc1(F6, 8, T3)
          emitter.mul_s(F7, F4, F4)
          emitter.mul_s(F1, F5, F5)
          emitter.add_s(F7, F7, F1)
          emitter.mul_s(F1, F6, F6)
          emitter.add_s(F7, F7, F1)
          emitter.mfc1(T7, F7)
          emitter.lui(T8, 0x38D1) # > 0.0001f?
          emitter.sltu(T8, T8, T7)
          emitter.beqz(T8, "bm3d_up_ready")
          emitter.nop
          emitter.mov_s(F8, F4)
          emitter.mov_s(F9, F5)
          emitter.mov_s(F10, F6)

          emitter.label("bm3d_up_ready")
          emitter.lw(T2, 0, T9) # pos Vector3
          emitter.beqz(T2, "bm3d_ret")
          emitter.nop
          emitter.lw(T4, 0, T2)
          emitter.lw(T5, 4, T2)
          emitter.lw(T6, 8, T2)
          emitter.sw(T4, 0x104, T0) # cx
          emitter.sw(T5, 0x108, T0) # cy
          emitter.sw(T6, 0x10C, T0) # cz
          emitter.lw(T3, 4, T9)     # target Vector3
          emitter.move(T4, ZERO)
          emitter.move(T5, ZERO)
          emitter.move(T6, ZERO)
          emitter.beqz(T3, "bm3d_compute_basis")
          emitter.nop
          emitter.lw(T4, 0, T3) # tx
          emitter.lw(T5, 4, T3) # ty
          emitter.lw(T6, 8, T3) # tz

          emitter.label("bm3d_compute_basis")
          # fwd = normalize(target - pos) -> F1, F2, F3
          emitter.mtc1(T4, F1)
          emitter.mtc1(T5, F2)
          emitter.mtc1(T6, F3)
          emitter.lwc1(F4, 0x104, T0)
          emitter.lwc1(F5, 0x108, T0)
          emitter.lwc1(F6, 0x10C, T0)
          emitter.sub_s(F1, F1, F4)
          emitter.sub_s(F2, F2, F5)
          emitter.sub_s(F3, F3, F6)
          emitter.mul_s(F4, F1, F1)
          emitter.mul_s(F5, F2, F2)
          emitter.add_s(F4, F4, F5)
          emitter.mul_s(F5, F3, F3)
          emitter.add_s(F4, F4, F5)
          emitter.sqrt_s(F4, F4)
          emitter.mfc1(T7, F4)
          emitter.lui(T8, 0x38D1) # > 0.0001f?
          emitter.sltu(T8, T8, T7)
          emitter.bnez(T8, "bm3d_fwd_div")
          emitter.nop
          emitter.lui(T7, 0xBF80) # fallback fwd = (0, 0, -1)
          emitter.sw(ZERO, 0x128, T0)
          emitter.sw(ZERO, 0x12C, T0)
          emitter.sw(T7, 0x130, T0)
          emitter.lui(T7, 0x3F80)
          emitter.sw(T7, 0x110, T0) # right = (1, 0, 0)
          emitter.sw(ZERO, 0x114, T0)
          emitter.sw(ZERO, 0x118, T0)
          emitter.sw(ZERO, 0x11C, T0) # up = (0, 1, 0)
          emitter.sw(T7, 0x120, T0)
          emitter.sw(ZERO, 0x124, T0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("bm3d_fwd_div")
          emitter.div_s_fpu(F1, F1, F4)
          emitter.div_s_fpu(F2, F2, F4)
          emitter.div_s_fpu(F3, F3, F4)
          emitter.swc1(F1, 0x128, T0) # fx
          emitter.swc1(F2, 0x12C, T0) # fy
          emitter.swc1(F3, 0x130, T0) # fz

          # right = normalize(cross(fwd, cam_up)) where fwd=(F1,F2,F3), cam_up=(F8,F9,F10)
          # rx = fy*up_z - fz*up_y; ry = fz*up_x - fx*up_z; rz = fx*up_y - fy*up_x
          emitter.mul_s(F4, F2, F10)
          emitter.mul_s(F7, F3, F9)
          emitter.sub_s(F4, F4, F7) # rx_raw
          emitter.mul_s(F5, F3, F8)
          emitter.mul_s(F7, F1, F10)
          emitter.sub_s(F5, F5, F7) # ry_raw
          emitter.mul_s(F6, F1, F9)
          emitter.mul_s(F7, F2, F8)
          emitter.sub_s(F6, F6, F7) # rz_raw

          emitter.mul_s(F7, F4, F4)
          emitter.mul_s(F11, F5, F5)
          emitter.add_s(F7, F7, F11)
          emitter.mul_s(F11, F6, F6)
          emitter.add_s(F7, F7, F11)
          emitter.sqrt_s(F7, F7)
          emitter.mfc1(T7, F7)
          emitter.lui(T8, 0x38D1)
          emitter.sltu(T8, T8, T7)
          emitter.bnez(T8, "bm3d_right_div")
          emitter.nop
          emitter.lui(T7, 0x3F80)
          emitter.mtc1(T7, F4)
          emitter.mtc1(ZERO, F5)
          emitter.mtc1(ZERO, F6)
          emitter.mtc1(T7, F7)
          emitter.label("bm3d_right_div")
          emitter.div_s_fpu(F4, F4, F7) # rx
          emitter.div_s_fpu(F5, F5, F7) # ry
          emitter.div_s_fpu(F6, F6, F7) # rz
          emitter.swc1(F4, 0x110, T0)
          emitter.swc1(F5, 0x114, T0)
          emitter.swc1(F6, 0x118, T0)

          # up = cross(right, fwd): right=(F4,F5,F6), fwd=(F1,F2,F3)
          # ux = ry*fz - rz*fy; uy = rz*fx - rx*fz; uz = rx*fy - ry*fx
          emitter.mul_s(F8, F5, F3)
          emitter.mul_s(F7, F6, F2)
          emitter.sub_s(F8, F8, F7)
          emitter.swc1(F8, 0x11C, T0) # ux
          emitter.mul_s(F9, F6, F1)
          emitter.mul_s(F7, F4, F3)
          emitter.sub_s(F9, F9, F7)
          emitter.swc1(F9, 0x120, T0) # uy
          emitter.mul_s(F10, F4, F2)
          emitter.mul_s(F7, F5, F1)
          emitter.sub_s(F10, F10, F7)
          emitter.swc1(F10, 0x124, T0) # uz

          emitter.label("bm3d_ret")
          # Automatically clear 640x448 ZBUF_1 (ZBP=140, PSMZ32) to Z=0 and enable GEQUAL Z-test
          # at the start of every 3D pass so stale depth from previous frames/rooms never occludes geometry!
          emitter.li(T5, MM::GL_STATE_BSS_BASE)
          emitter.sw(ZERO, 0x30, T5) # zmsk = 0 (depth write enabled)
          emitter.ori(T6, ZERO, 2)
          emitter.sw(T6, 0x34, T5)   # ztst = GEQUAL (2)
          emitter.sw(ZERO, 0x4C, T5) # alpha_test_bits = 0

          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "bm3d_done_z")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "bm3d_done_z")
          emitter.nop
          # 1. FRAME_1 (0x4C): mask color writes (FBMSK = 0xFFFFFFFF), FBP=0, FBW=10
          emitter.lui(T2, 0x000A)
          emitter.addiu(T3, ZERO, -1)
          emitter.sw(T2, 0, T1); emitter.sw(T3, 4, T1); emitter.ori(T4, ZERO, 0x4C); emitter.sw(T4, 8, T1); emitter.sw(ZERO, 12, T1)
          # 2. ZBUF_1 (0x4E): ZBP=140, PSMZ32, ZMSK=0
          emitter.ori(T2, ZERO, 140)
          emitter.sw(T2, 16, T1); emitter.sw(ZERO, 20, T1); emitter.ori(T4, ZERO, 0x4E); emitter.sw(T4, 24, T1); emitter.sw(ZERO, 28, T1)
          # 3. TEST_1 (0x47): ZTE=1, ZTST=1 (ALWAYS -> 0x00030000)
          emitter.lui(T2, 0x0003)
          emitter.sw(T2, 32, T1); emitter.sw(ZERO, 36, T1); emitter.ori(T4, ZERO, 0x47); emitter.sw(T4, 40, T1); emitter.sw(ZERO, 44, T1)
          # 4. Active viewport (or fullscreen) sprite clearing Z=0 (PRIM=6, RGBAQ=0, XYZ3=(x0,y0,0), XYZ2=(x1,y1,0))
          emitter.ori(T2, ZERO, 6)
          emitter.sw(T2, 48, T1); emitter.sw(ZERO, 52, T1); emitter.sw(ZERO, 56, T1); emitter.sw(ZERO, 60, T1)
          emitter.sw(ZERO, 64, T1); emitter.lui(T2, 0x3F80); emitter.sw(T2, 68, T1); emitter.ori(T4, ZERO, 0x01); emitter.sw(T4, 72, T1); emitter.sw(ZERO, 76, T1)
          emitter.lw(T5, MM::SPRAM_VP_ACTIVE, T0)
          emitter.move(T6, ZERO)
          emitter.lui(T7, 0x1C00); emitter.ori(T7, T7, 0x2800)
          emitter.beqz(T5, "bm3d_zrect_rdy")
          emitter.nop
          emitter.lw(T2, MM::SPRAM_VP_X, T0)
          emitter.lw(T3, MM::SPRAM_VP_Y, T0)
          emitter.lw(T8, MM::SPRAM_VP_W, T0)
          emitter.lw(T9, MM::SPRAM_VP_H, T0)
          emitter.addu(T8, T2, T8)
          emitter.addu(T9, T3, T9)
          emitter.sll(T2, T2, 4); emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, T3, 20); emitter.or_(T6, T2, T3)
          emitter.sll(T8, T8, 4); emitter.andi(T8, T8, 0xFFFF)
          emitter.sll(T9, T9, 20); emitter.or_(T7, T8, T9)
          emitter.label("bm3d_zrect_rdy")
          emitter.sw(T6, 80, T1); emitter.sw(ZERO, 84, T1); emitter.ori(T4, ZERO, 0x0D); emitter.sw(T4, 88, T1); emitter.sw(ZERO, 92, T1)
          emitter.sw(T7, 96, T1); emitter.sw(ZERO, 100, T1); emitter.ori(T4, ZERO, 0x05); emitter.sw(T4, 104, T1); emitter.sw(ZERO, 108, T1)
          # 5. Restore FRAME_1 (FBMSK=0) & reversed-Z TEST_1 (ZTE=1, ZTST=2 GEQUAL -> 0x00050000)
          emitter.lui(T2, 0x000A)
          emitter.sw(T2, 112, T1); emitter.sw(ZERO, 116, T1); emitter.ori(T4, ZERO, 0x4C); emitter.sw(T4, 120, T1); emitter.sw(ZERO, 124, T1)
          emitter.lui(T2, 0x0005)
          emitter.sw(T2, 128, T1); emitter.sw(ZERO, 132, T1); emitter.ori(T4, ZERO, 0x47); emitter.sw(T4, 136, T1); emitter.sw(ZERO, 140, T1)
          emitter.addiu(T1, T1, 144)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T4, 0x94, T0)
          emitter.addiu(T4, T4, 9)
          emitter.sw(T4, 0x94, T0)

          emitter.label("bm3d_done_z")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          # --- Internal helper: Citrine_Project3D(F1=wx, F2=wy, F3=wz) -> V0=sx, V1=sy, T7=visible ---
          emitter.label("Citrine_Project3D")
          emitter.lui(T0, 0x7000)
          emitter.lwc1(F4, 0x104, T0)
          emitter.sub_s(F1, F1, F4) # dx
          emitter.lwc1(F4, 0x108, T0)
          emitter.sub_s(F2, F2, F4) # dy
          emitter.lwc1(F4, 0x10C, T0)
          emitter.sub_s(F3, F3, F4) # dz

          # z_cam = dx*fx + dy*fy + dz*fz
          emitter.lwc1(F4, 0x128, T0)
          emitter.mul_s(F5, F1, F4)
          emitter.lwc1(F4, 0x12C, T0)
          emitter.mul_s(F6, F2, F4)
          emitter.add_s(F5, F5, F6)
          emitter.lwc1(F4, 0x130, T0)
          emitter.mul_s(F6, F3, F4)
          emitter.add_s(F5, F5, F6) # F5 = z_cam

          # Load active viewport projection center (T1=vp_cx, T2=vp_cy; defaults to 320, 224)
          emitter.ori(T1, ZERO, 320)
          emitter.ori(T2, ZERO, 224)
          emitter.lw(T3, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T3, "proj3d_c_rdy")
          emitter.nop
          emitter.lw(T1, MM::SPRAM_VP_CX, T0)
          emitter.lw(T2, MM::SPRAM_VP_CY, T0)
          emitter.label("proj3d_c_rdy")

          emitter.lui(T8, 0x3E80) # near plane = 0.25f
          emitter.mtc1(T8, F6)
          emitter.c_lt_s(F6, F5) # z_cam > 0.25f?
          emitter.bc1t("proj3d_vis")
          emitter.nop
          emitter.move(T7, ZERO)
          emitter.move(V0, T1)
          emitter.move(V1, T2)
          emitter.jr(RA)
          emitter.nop

          emitter.label("proj3d_vis")
          emitter.lwc1(F6, 0x134, T0)   # focal_len
          emitter.div_s_fpu(F7, F6, F5) # inv_z = focal / z_cam

          # x_cam = dx*rx + dy*ry + dz*rz
          emitter.lwc1(F4, 0x110, T0)
          emitter.mul_s(F5, F1, F4)
          emitter.lwc1(F4, 0x114, T0)
          emitter.mul_s(F6, F2, F4)
          emitter.add_s(F5, F5, F6)
          emitter.lwc1(F4, 0x118, T0)
          emitter.mul_s(F6, F3, F4)
          emitter.add_s(F5, F5, F6)
          emitter.mul_s(F5, F5, F7)
          emitter.cvt_w_s(F5, F5)
          emitter.mfc1(V0, F5)
          emitter.addu(V0, V0, T1)
          # Clamp sx to [-512..1152]
          emitter.li(T8, -512)
          emitter.slt(T9, V0, T8)
          emitter.beqz(T9, "proj3d_sx_hi")
          emitter.nop
          emitter.move(V0, T8)
          emitter.label("proj3d_sx_hi")
          emitter.li(T8, 1152)
          emitter.slt(T9, T8, V0)
          emitter.beqz(T9, "proj3d_do_y")
          emitter.nop
          emitter.move(V0, T8)

          emitter.label("proj3d_do_y")
          # y_cam = dx*ux + dy*uy + dz*uz
          emitter.lwc1(F4, 0x11C, T0)
          emitter.mul_s(F5, F1, F4)
          emitter.lwc1(F4, 0x120, T0)
          emitter.mul_s(F6, F2, F4)
          emitter.add_s(F5, F5, F6)
          emitter.lwc1(F4, 0x124, T0)
          emitter.mul_s(F6, F3, F4)
          emitter.add_s(F5, F5, F6)
          emitter.mul_s(F5, F5, F7)
          emitter.cvt_w_s(F5, F5)
          emitter.mfc1(T8, F5)
          emitter.subu(V1, T2, T8)
          # Clamp sy to [-512..960]
          emitter.li(T8, -512)
          emitter.slt(T9, V1, T8)
          emitter.beqz(T9, "proj3d_sy_hi")
          emitter.nop
          emitter.move(V1, T8)
          emitter.label("proj3d_sy_hi")
          emitter.li(T8, 960)
          emitter.slt(T9, T8, V1)
          emitter.beqz(T9, "proj3d_done")
          emitter.nop
          emitter.move(V1, T8)

          emitter.label("proj3d_done")
          emitter.ori(T7, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_EndMode3D"
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x100, T0)
          # Reset transient 3D GL state (zmsk=0, colclamp=1, bound_tex=0, cull=0, blend=0) so 2D HUD draws cleanly
          emitter.li(T5, MM::GL_STATE_BSS_BASE)
          emitter.sw(ZERO, 0x10, T5) # gl_in_3d = 0
          emitter.sw(ZERO, 0x24, T5) # blend_active = 0
          emitter.sw(ZERO, 0x30, T5) # zmsk = 0
          emitter.ori(T6, ZERO, 2)
          emitter.sw(T6, 0x34, T5) # ztst = GEQUAL (2)
          emitter.ori(T6, ZERO, 1)
          emitter.sw(T6, 0x38, T5)   # colclamp = 1
          emitter.sw(ZERO, 0x3C, T5) # bound_tex_slot = 0
          emitter.sw(ZERO, 0x44, T5) # cull_mode = 0
          emitter.sw(ZERO, 0x58, T5) # fog_enabled = 0
          # Restore 2D GS state (ZBUF_1 ZMSK=1, TEST_1 ZTST=ALWAYS, COLCLAMP=1, XYOFFSET_1=0, ALPHA_1=0x44)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "em3d_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "em3d_ret")
          emitter.nop
          emitter.ori(T2, ZERO, 140)
          emitter.ori(T3, ZERO, 1) # ZMSK = 1
          emitter.sw(T2, 0, T1); emitter.sw(T3, 4, T1); emitter.ori(T4, ZERO, 0x4E); emitter.sw(T4, 8, T1); emitter.sw(ZERO, 12, T1)
          emitter.lui(T2, 0x0003) # ZTE=1, ZTST=1 (ALWAYS)
          emitter.sw(T2, 16, T1); emitter.sw(ZERO, 20, T1); emitter.ori(T4, ZERO, 0x47); emitter.sw(T4, 24, T1); emitter.sw(ZERO, 28, T1)
          emitter.ori(T2, ZERO, 1) # COLCLAMP = 1
          emitter.sw(T2, 32, T1); emitter.sw(ZERO, 36, T1); emitter.ori(T4, ZERO, 0x46); emitter.sw(T4, 40, T1); emitter.sw(ZERO, 44, T1)
          emitter.sw(ZERO, 48, T1); emitter.sw(ZERO, 52, T1); emitter.ori(T4, ZERO, 0x18); emitter.sw(T4, 56, T1); emitter.sw(ZERO, 60, T1)
          emitter.ori(T2, ZERO, 0x44); emitter.ori(T3, ZERO, 0x80)
          emitter.sw(T2, 64, T1); emitter.sw(T3, 68, T1); emitter.ori(T4, ZERO, 0x42); emitter.sw(T4, 72, T1); emitter.sw(ZERO, 76, T1)
          emitter.addiu(T1, T1, 80)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T4, 0x94, T0)
          emitter.addiu(T4, T4, 5)
          emitter.sw(T4, 0x94, T0)
          emitter.label("em3d_ret")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawGrid" # A0 = slices (Int32), A1 = spacing (Float32)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # i
          emitter.sw(S1, 36, SP) # half
          emitter.sw(S2, 32, SP) # spacing_f32
          emitter.sw(S3, 28, SP) # extent_f32
          emitter.sw(S4, 24, SP) # neg_extent_f32
          emitter.sw(S5, 20, SP) # coord_f32

          emitter.sra(S1, A0, 1) # half = slices / 2
          emitter.bgtz(S1, "dg_half_ok")
          emitter.nop
          emitter.ori(S1, ZERO, 5)
          emitter.label("dg_half_ok")
          emitter.move(S2, A1)
          emitter.bnez(S2, "dg_sp_ok")
          emitter.nop
          emitter.lui(S2, 0x3F80) # 1.0f
          emitter.label("dg_sp_ok")
          emitter.mtc1(S1, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.mtc1(S2, F2)
          emitter.mul_s(F3, F1, F2)
          emitter.mfc1(S3, F3) # +extent
          emitter.neg_s(F4, F3)
          emitter.mfc1(S4, F4) # -extent

          # Hardware Z-buffered, near-plane-clipped 3D grid lines via Citrine::GL
          emitter.ori(A0, ZERO, 4); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 8); emitter.move(A1, ZERO); emitter.ori(A2, ZERO, 0x80); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 1); emitter.ori(A1, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 9); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 1) # GL::LINES
          emitter.call("Citrine_GLBegin")
          emitter.li(A0, 0xFF554538_u32)
          emitter.call("Citrine_GLColor")

          emitter.subu(S0, ZERO, S1) # i = -half
          emitter.label("dg_loop")
          emitter.slt(T0, S1, S0) # i > half?
          emitter.bnez(T0, "dg_done")
          emitter.nop
          emitter.mtc1(S0, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.mtc1(S2, F2)
          emitter.mul_s(F0, F1, F2)
          emitter.mfc1(S5, F0) # coord = i * spacing

          # Line 1: (-extent, 0, coord) -> (+extent, 0, coord)
          emitter.move(A0, S4); emitter.move(A1, ZERO); emitter.move(A2, S5); emitter.call("Citrine_GLVertex")
          emitter.move(A0, S3); emitter.move(A1, ZERO); emitter.move(A2, S5); emitter.call("Citrine_GLVertex")

          # Line 2: (coord, 0, -extent) -> (coord, 0, +extent)
          emitter.move(A0, S5); emitter.move(A1, ZERO); emitter.move(A2, S4); emitter.call("Citrine_GLVertex")
          emitter.move(A0, S5); emitter.move(A1, ZERO); emitter.move(A2, S3); emitter.call("Citrine_GLVertex")

          emitter.addiu(S0, S0, 1)
          emitter.jump("dg_loop")

          emitter.label("dg_done")
          emitter.call("Citrine_GLEnd")
          emitter.move(V0, ZERO)
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_DrawCube", "Citrine_DrawCubeWires" # A0 = arg_ptr
          is_wires = (sname == "Citrine_DrawCubeWires")
          lbl_p = is_wires ? "dcw" : "dcs"
          emitter.addiu(SP, SP, -80)
          emitter.sw(RA, 76, SP)
          emitter.sw(S0, 72, SP) # base color
          emitter.sw(S1, 68, SP) # alpha mask

          # Check if 0(A0) is a Vector3 struct pointer (5-arg overload) vs 7-arg scalar overload
          emitter.lw(T0, 0, A0)
          emitter.andi(T1, T0, 0xF)
          emitter.bnez(T1, "#{lbl_p}_7arg")
          emitter.lui(T1, 0x0040)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "#{lbl_p}_7arg")
          emitter.lui(T1, 0x01C0)
          emitter.sltu(T2, T0, T1)
          emitter.beqz(T2, "#{lbl_p}_7arg")
          emitter.nop
          emitter.lw(T2, -16, T0)
          emitter.li(T3, 0xC172A11E_u32)
          emitter.bne(T2, T3, "#{lbl_p}_7arg")
          emitter.nop
          emitter.lwc1(F1, 0, T0)  # cx
          emitter.lwc1(F2, 4, T0)  # cy
          emitter.lwc1(F3, 8, T0)  # cz
          emitter.lwc1(F4, 4, A0)  # w
          emitter.lwc1(F5, 8, A0)  # h
          emitter.lwc1(F6, 12, A0) # l
          emitter.lw(S0, 16, A0)   # color
          emitter.jump("#{lbl_p}_bounds")

          emitter.label("#{lbl_p}_7arg")
          emitter.lwc1(F1, 0, A0)
          emitter.lwc1(F2, 4, A0)
          emitter.lwc1(F3, 8, A0)
          emitter.lwc1(F4, 12, A0)
          emitter.lwc1(F5, 16, A0)
          emitter.lwc1(F6, 20, A0)
          emitter.lw(S0, 24, A0)

          emitter.label("#{lbl_p}_bounds")
          emitter.lui(T0, 0x3F00) # 0.5f
          emitter.mtc1(T0, F7)
          emitter.mul_s(F4, F4, F7) # hw
          emitter.mul_s(F5, F5, F7) # hh
          emitter.mul_s(F6, F6, F7) # hl
          # Store x0..z1 at 24..44(SP)
          emitter.sub_s(F0, F1, F4); emitter.swc1(F0, 24, SP) # x0
          emitter.add_s(F0, F1, F4); emitter.swc1(F0, 28, SP) # x1
          emitter.sub_s(F0, F2, F5); emitter.swc1(F0, 32, SP) # y0
          emitter.add_s(F0, F2, F5); emitter.swc1(F0, 36, SP) # y1
          emitter.sub_s(F0, F3, F6); emitter.swc1(F0, 40, SP) # z0
          emitter.add_s(F0, F3, F6); emitter.swc1(F0, 44, SP) # z1

          # Program clean untextured Z-buffered 3D GL state (with 5-plane Sutherland-Hodgman near-plane clipping!)
          emitter.ori(A0, ZERO, 4); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 6); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 8); emitter.move(A1, ZERO); emitter.ori(A2, ZERO, 0x80); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 1); emitter.ori(A1, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 9); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")

          if is_wires
            emitter.ori(A0, ZERO, 1) # GL::LINES
            emitter.call("Citrine_GLBegin")
            emitter.move(A0, S0)
            emitter.call("Citrine_GLColor")
            edges = [
              {0, 1}, {1, 3}, {3, 2}, {2, 0},
              {4, 5}, {5, 7}, {7, 6}, {6, 4},
              {0, 4}, {1, 5}, {2, 6}, {3, 7},
            ]
            edges.each do |e0, e1|
              [e0, e1].each do |ci|
                xo = (ci & 1) != 0 ? 28 : 24
                yo = (ci & 2) != 0 ? 36 : 32
                zo = (ci & 4) != 0 ? 44 : 40
                emitter.lw(A0, xo, SP)
                emitter.lw(A1, yo, SP)
                emitter.lw(A2, zo, SP)
                emitter.call("Citrine_GLVertex")
              end
            end
            emitter.call("Citrine_GLEnd")
          else
            emitter.ori(A0, ZERO, 7) # GL::QUADS
            emitter.call("Citrine_GLBegin")
            emitter.li(T0, 0xFF000000_u32)
            emitter.and_(S1, S0, T0) # preserve alpha byte

            # 6 faces with subtle directional shading (8.8 fixed-point factor) for crisp 3D depth readability
            shaded_faces = [
              {2, 3, 7, 6, 256}, # Top (+Y):    100%
              {4, 5, 7, 6, 234}, # Front (+Z):   91%
              {5, 1, 3, 7, 214}, # Right (+X):   84%
              {0, 4, 6, 2, 198}, # Left (-X):    77%
              {1, 0, 2, 3, 182}, # Back (-Z):    71%
              {0, 1, 5, 4, 156}, # Bottom (-Y):  61%
            ]
            shaded_faces.each do |c0, c1, c2, c3, shade_256|
              if shade_256 == 256
                emitter.move(A0, S0)
              else
                emitter.ori(T3, ZERO, shade_256)
                emitter.andi(T0, S0, 0xFF); emitter.multu(T0, T3); emitter.mflo(T0); emitter.srl(T0, T0, 8); emitter.andi(T0, T0, 0xFF)
                emitter.srl(T1, S0, 8); emitter.andi(T1, T1, 0xFF); emitter.multu(T1, T3); emitter.mflo(T1); emitter.srl(T1, T1, 8); emitter.andi(T1, T1, 0xFF); emitter.sll(T1, T1, 8); emitter.or_(T0, T0, T1)
                emitter.srl(T2, S0, 16); emitter.andi(T2, T2, 0xFF); emitter.multu(T2, T3); emitter.mflo(T2); emitter.srl(T2, T2, 8); emitter.andi(T2, T2, 0xFF); emitter.sll(T2, T2, 16); emitter.or_(T0, T0, T2)
                emitter.or_(A0, T0, S1)
              end
              emitter.call("Citrine_GLColor")
              [c0, c1, c2, c3].each do |ci|
                xo = (ci & 1) != 0 ? 28 : 24
                yo = (ci & 2) != 0 ? 36 : 32
                zo = (ci & 4) != 0 ? 44 : 40
                emitter.lw(A0, xo, SP)
                emitter.lw(A1, yo, SP)
                emitter.lw(A2, zo, SP)
                emitter.call("Citrine_GLVertex")
              end
            end
            emitter.call("Citrine_GLEnd")
          end

          emitter.move(V0, ZERO)
          emitter.lw(S1, 68, SP)
          emitter.lw(S0, 72, SP)
          emitter.lw(RA, 76, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 80)
        when "Citrine_DrawTriangle3D" # A0 = arg_ptr (either 4 args [v1,v2,v3,col] or 10 args [x1..z3,col])
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # arg_ptr
          emitter.sw(S1, 52, SP) # color
          emitter.move(S0, A0)

          emitter.lw(T0, 0, S0)
          emitter.andi(T1, T0, 0xF)
          emitter.bnez(T1, "dt3d_10arg")
          emitter.lui(T1, 0x0040)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "dt3d_10arg")
          emitter.lui(T1, 0x01C0)
          emitter.sltu(T2, T0, T1)
          emitter.beqz(T2, "dt3d_10arg")
          emitter.nop
          emitter.lw(T2, -16, T0)
          emitter.li(T3, 0xC172A11E_u32)
          emitter.bne(T2, T3, "dt3d_10arg")
          emitter.nop
          # 4-arg overload: v1=0(S0), v2=4(S0), v3=8(S0), color=12(S0) -> unpack x1..z3 into 16..51(SP)
          emitter.lw(S1, 12, S0)
          emitter.lw(T1, 4, S0); emitter.beqz(T1, "dt3d_done"); emitter.nop
          emitter.lw(T2, 8, S0); emitter.beqz(T2, "dt3d_done"); emitter.nop
          emitter.lw(T3, 0, T0); emitter.sw(T3, 16, SP)
          emitter.lw(T3, 4, T0); emitter.sw(T3, 20, SP)
          emitter.lw(T3, 8, T0); emitter.sw(T3, 24, SP)
          emitter.lw(T3, 0, T1); emitter.sw(T3, 28, SP)
          emitter.lw(T3, 4, T1); emitter.sw(T3, 32, SP)
          emitter.lw(T3, 8, T1); emitter.sw(T3, 36, SP)
          emitter.lw(T3, 0, T2); emitter.sw(T3, 40, SP)
          emitter.lw(T3, 4, T2); emitter.sw(T3, 44, SP)
          emitter.lw(T3, 8, T2); emitter.sw(T3, 48, SP)
          emitter.jump("dt3d_emit")

          emitter.label("dt3d_10arg")
          emitter.lw(S1, 36, S0)
          9.times do |fi|
            emitter.lw(T3, fi * 4, S0)
            emitter.sw(T3, 16 + fi * 4, SP)
          end

          emitter.label("dt3d_emit")
          emitter.ori(A0, ZERO, 4); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 6); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 8); emitter.move(A1, ZERO); emitter.ori(A2, ZERO, 0x80); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 1); emitter.ori(A1, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 9); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 4) # GL::TRIANGLES
          emitter.call("Citrine_GLBegin")
          emitter.move(A0, S1)
          emitter.call("Citrine_GLColor")
          3.times do |vi|
            emitter.lw(A0, 16 + vi * 12, SP)
            emitter.lw(A1, 20 + vi * 12, SP)
            emitter.lw(A2, 24 + vi * 12, SP)
            emitter.call("Citrine_GLVertex")
          end
          emitter.call("Citrine_GLEnd")

          emitter.label("dt3d_done")
          emitter.move(V0, ZERO)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_DrawModel", "Citrine_DrawModelEx" # A0 = arg_ptr
          is_ex = (sname == "Citrine_DrawModelEx")
          lbl_m = is_ex ? "dmex" : "dmod"
          emitter.addiu(SP, SP, -160)
          emitter.sw(RA, 156, SP)
          emitter.sw(S0, 152, SP) # meshes_arr
          emitter.sw(S1, 148, SP) # verts_data_ptr
          emitter.sw(S2, 144, SP) # indices_data_ptr
          emitter.sw(S3, 140, SP) # idx_i
          emitter.sw(S4, 136, SP) # idx_limit
          emitter.sw(S5, 132, SP) # active_color
          emitter.sw(S6, 128, SP) # tex_handle (1..64 or 0)
          emitter.sw(S7, 124, SP) # sin_a

          emitter.lw(T0, 0, A0) # model
          emitter.lui(T1, 0x0004)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "#{lbl_m}_done_early")
          emitter.nop

          # Extract position Vector3 at 4(A0) (defaulting to origin (0,0,0) if null) -> save px, py, pz at 64..72(SP)
          emitter.move(T2, ZERO)
          emitter.move(T3, ZERO)
          emitter.move(T4, ZERO)
          emitter.lw(T1, 4, A0)
          emitter.beqz(T1, "#{lbl_m}_pos_def")
          emitter.nop
          emitter.lw(T2, 0, T1)
          emitter.lw(T3, 4, T1)
          emitter.lw(T4, 8, T1)
          emitter.label("#{lbl_m}_pos_def")
          emitter.sw(T2, 64, SP) # px
          emitter.sw(T3, 68, SP) # py
          emitter.sw(T4, 72, SP) # pz

          if is_ex
            # DrawModelEx: 0:model, 4:pos, 8:axis, 12:angle_rad_f32, 16:scale_vec3, 20:tint
            emitter.lw(T5, 20, A0)
            emitter.sw(T5, 96, SP) # base_tint
            emitter.lw(T2, 12, A0) # angle_rad
            emitter.sw(T2, 116, SP)
            emitter.lw(T3, 8, A0) # axis_vec3 (default +Y (0, 1, 0) if null)
            emitter.move(T4, ZERO)
            emitter.lui(T6, 0x3F80)
            emitter.move(T7, ZERO)
            emitter.beqz(T3, "#{lbl_m}_ax_def")
            emitter.nop
            emitter.lw(T4, 0, T3)
            emitter.lw(T6, 4, T3)
            emitter.lw(T7, 8, T3)
            emitter.label("#{lbl_m}_ax_def")
            emitter.sw(T4, 40, SP) # ax
            emitter.sw(T6, 44, SP) # ay
            emitter.sw(T7, 48, SP) # az
            emitter.lw(T3, 16, A0) # scale_vec3
            emitter.lui(T4, 0x3F80)
            emitter.move(T6, T4)
            emitter.move(T7, T4)
            emitter.beqz(T3, "#{lbl_m}_sc_def")
            emitter.nop
            emitter.lw(T4, 0, T3)
            emitter.lw(T6, 4, T3)
            emitter.lw(T7, 8, T3)
            emitter.label("#{lbl_m}_sc_def")
            emitter.sw(T4, 76, SP) # scale_x
            emitter.sw(T6, 84, SP) # scale_y
            emitter.sw(T7, 88, SP) # scale_z
          else
            # DrawModel: 0:model, 4:pos, 8:scale_f32, 12:tint
            emitter.lw(T2, 8, A0)
            emitter.sw(T2, 76, SP) # scale_x
            emitter.sw(T2, 84, SP) # scale_y
            emitter.sw(T2, 88, SP) # scale_z
            emitter.lw(T5, 12, A0)
            emitter.sw(T5, 96, SP) # base_tint
          end

          # model.meshes = 4(model), model.materials = 8(model)
          emitter.lw(S0, 4, T0)
          emitter.beqz(S0, "#{lbl_m}_done_early")
          emitter.nop
          emitter.lw(T1, 0, S0) # meshes.size
          emitter.blez(T1, "#{lbl_m}_done_early")
          emitter.nop
          emitter.sw(T1, 104, SP)
          emitter.lw(T2, 8, T0)
          emitter.sw(T2, 108, SP)   # mats_arr
          emitter.sw(ZERO, 100, SP) # mesh_idx = 0

          # Compose model transform onto active GL 4x4 ModelView matrix stack (supports outer GL.matrix Euler transforms!)
          emitter.call("Citrine_GLPushMatrix")
          emitter.lw(A0, 64, SP)
          emitter.lw(A1, 68, SP)
          emitter.lw(A2, 72, SP)
          emitter.call("Citrine_GLTranslate")
          if is_ex
            emitter.lwc1(F1, 116, SP)
            emitter.li(T4, 0x42652EE1_u32) # 180.0f / PI = 57.29578f
            emitter.mtc1(T4, F2)
            emitter.mul_s(F1, F1, F2)
            emitter.mfc1(A0, F1)
            emitter.lw(A1, 40, SP)
            emitter.lw(A2, 44, SP)
            emitter.lw(A3, 48, SP)
            emitter.call("Citrine_GLRotate")
          end
          emitter.lw(A0, 76, SP)
          emitter.lw(A1, 84, SP)
          emitter.lw(A2, 88, SP)
          emitter.call("Citrine_GLScale")

          # Pre-compose 3x4 CameraBasis * ModelView matrix into F20..F31 (saving caller F20..F31 at S7+0x900)
          emitter.li(S7, Citrine::Runtime::MemoryMap::GL_STATE_BSS_BASE)
          f_saved = [F20, F21, F22, F23, F24, F25, F26, F27, F28, F29, F30, F31]
          f_saved.each_with_index { |freg, ki| emitter.swc1(freg, 0x900 + ki * 4, S7) }

          emitter.lw(T0, 0x04, S7)
          emitter.sll(T0, T0, 6)
          emitter.addiu(T1, S7, 0x200)
          emitter.addu(T1, T1, T0) # T1 = active 4x4 ModelView matrix M
          emitter.lui(T0, 0x7000)

          emitter.lwc1(F1, 0x110, T0); emitter.lwc1(F2, 0x114, T0); emitter.lwc1(F3, 0x118, T0) # R
          emitter.lwc1(F4, 0x11C, T0); emitter.lwc1(F5, 0x120, T0); emitter.lwc1(F6, 0x124, T0) # U
          emitter.lwc1(F7, 0x128, T0); emitter.lwc1(F8, 0x12C, T0); emitter.lwc1(F9, 0x130, T0) # Fwd

          [{0, F20, F24, F28}, {16, F21, F25, F29}, {32, F22, F26, F30}].each do |(coff, frx, fux, ffx)|
            emitter.lwc1(F10, coff + 0, T1)
            emitter.lwc1(F11, coff + 4, T1)
            emitter.lwc1(F12, coff + 8, T1)
            emitter.mul_s(frx, F10, F1); emitter.mul_s(F13, F11, F2); emitter.add_s(frx, frx, F13); emitter.mul_s(F13, F12, F3); emitter.add_s(frx, frx, F13)
            emitter.mul_s(fux, F10, F4); emitter.mul_s(F13, F11, F5); emitter.add_s(fux, fux, F13); emitter.mul_s(F13, F12, F6); emitter.add_s(fux, fux, F13)
            emitter.mul_s(ffx, F10, F7); emitter.mul_s(F13, F11, F8); emitter.add_s(ffx, ffx, F13); emitter.mul_s(F13, F12, F9); emitter.add_s(ffx, ffx, F13)
          end

          emitter.lwc1(F10, 48, T1); emitter.lwc1(F13, 0x104, T0); emitter.sub_s(F10, F10, F13)
          emitter.lwc1(F11, 52, T1); emitter.lwc1(F13, 0x108, T0); emitter.sub_s(F11, F11, F13)
          emitter.lwc1(F12, 56, T1); emitter.lwc1(F13, 0x10C, T0); emitter.sub_s(F12, F12, F13)
          emitter.mul_s(F23, F10, F1); emitter.mul_s(F13, F11, F2); emitter.add_s(F23, F23, F13); emitter.mul_s(F13, F12, F3); emitter.add_s(F23, F23, F13)
          emitter.mul_s(F27, F10, F4); emitter.mul_s(F13, F11, F5); emitter.add_s(F27, F27, F13); emitter.mul_s(F13, F12, F6); emitter.add_s(F27, F27, F13)
          emitter.mul_s(F31, F10, F7); emitter.mul_s(F13, F11, F8); emitter.add_s(F31, F31, F13); emitter.mul_s(F13, F12, F9); emitter.add_s(F31, F31, F13)

          # Pre-compute exact 4-plane camera-space frustum slopes gx = (vp_w*0.5 + 32) / focal, gy = (vp_h*0.5 + 32) / focal
          emitter.lwc1(F1, 0x134, T0)                   # focal_len
          emitter.lui(T4, 0x43B0); emitter.mtc1(T4, F2) # default 352.0f
          emitter.lui(T4, 0x4380); emitter.mtc1(T4, F3) # default 256.0f
          emitter.lw(T5, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T5, "#{lbl_m}_fr_slopes")
          emitter.nop
          emitter.lw(T5, MM::SPRAM_VP_W, T0); emitter.srl(T5, T5, 1); emitter.addiu(T5, T5, 32)
          emitter.mtc1(T5, F2); emitter.cvt_s_w(F2, F2)
          emitter.lw(T5, MM::SPRAM_VP_H, T0); emitter.srl(T5, T5, 1); emitter.addiu(T5, T5, 32)
          emitter.mtc1(T5, F3); emitter.cvt_s_w(F3, F3)
          emitter.label("#{lbl_m}_fr_slopes")
          emitter.div_s_fpu(F2, F2, F1)
          emitter.swc1(F2, 0x834, S7)
          emitter.div_s_fpu(F3, F3, F1)
          emitter.swc1(F3, 0x838, S7)

          # Pre-compute inverse-transpose model-local studio key light direction (Lx, Ly, Lz) at 0x8B0..0x8B8(S7)
          # Camera-space studio key light L_cam = (0.38f, 0.62f, -0.686f) (upper-right-front toward model)
          emitter.li(T4, 0x3EC28F5C_u32); emitter.mtc1(T4, F1) # 0.38f
          emitter.li(T4, 0x3F1EB852_u32); emitter.mtc1(T4, F2) # 0.62f
          emitter.li(T4, 0xBF2F9DB2_u32); emitter.mtc1(T4, F3) # -0.686f
          emitter.lui(T4, 0x3F80); emitter.mtc1(T4, F4)        # 1.0f
          emitter.li(T4, 0x322BCC77_u32); emitter.mtc1(T4, F5) # 1e-8f

          [{F20, F24, F28, 0x8B0}, {F21, F25, F29, 0x8B4}, {F22, F26, F30, 0x8B8}].each do |(cx_r, cy_r, cz_r, dst_off)|
            emitter.mul_s(F6, cx_r, cx_r)
            emitter.mul_s(F7, cy_r, cy_r); emitter.add_s(F6, F6, F7)
            emitter.mul_s(F7, cz_r, cz_r); emitter.add_s(F6, F6, F7)
            emitter.c_lt_s(F6, F5)
            emitter.bc1f("#{lbl_m}_lcol_#{dst_off}")
            emitter.nop
            emitter.mov_s(F6, F4)
            emitter.label("#{lbl_m}_lcol_#{dst_off}")
            emitter.div_s_fpu(F6, F4, F6) # inv_len_sq = 1.0f / |col|^2
            emitter.mul_s(F7, cx_r, F1)
            emitter.mul_s(F8, cy_r, F2); emitter.add_s(F7, F7, F8)
            emitter.mul_s(F8, cz_r, F3); emitter.add_s(F7, F7, F8)
            emitter.mul_s(F7, F7, F6)
            emitter.swc1(F7, dst_off, S7)
          end

          # Normalize (Lx, Ly, Lz) once per DrawModel call -> zero sqrt.s per vertex!
          emitter.lwc1(F6, 0x8B0, S7)
          emitter.lwc1(F7, 0x8B4, S7)
          emitter.lwc1(F8, 0x8B8, S7)
          emitter.mul_s(F9, F6, F6)
          emitter.mul_s(F10, F7, F7); emitter.add_s(F9, F9, F10)
          emitter.mul_s(F10, F8, F8); emitter.add_s(F9, F9, F10)
          emitter.sqrt_s(F9, F9)
          emitter.c_lt_s(F9, F5)
          emitter.bc1t("#{lbl_m}_ldef")
          emitter.nop
          emitter.div_s_fpu(F6, F6, F9)
          emitter.div_s_fpu(F7, F7, F9)
          emitter.div_s_fpu(F8, F8, F9)
          emitter.j("#{lbl_m}_lst")
          emitter.nop
          emitter.label("#{lbl_m}_ldef")
          emitter.mtc1(ZERO, F6)
          emitter.mov_s(F7, F4)
          emitter.mtc1(ZERO, F8)
          emitter.label("#{lbl_m}_lst")
          emitter.swc1(F6, 0x8B0, S7)
          emitter.swc1(F7, 0x8B4, S7)
          emitter.swc1(F8, 0x8B8, S7)

          emitter.label("#{lbl_m}_mesh_loop")
          emitter.lw(T0, 100, SP)
          emitter.lw(T1, 104, SP)
          emitter.sltu(T2, T0, T1)
          emitter.beqz(T2, "#{lbl_m}_done")
          emitter.nop

          emitter.move(A0, S0)
          emitter.move(A1, T0)
          emitter.call("Citrine_ArrayGet")
          emitter.beqz(V0, "#{lbl_m}_next_mesh")
          emitter.nop
          emitter.sw(V0, 112, SP) # cur_mesh

          # Fast per-submesh AABB camera-space frustum rejection using Mesh#bounds at 24(V0)
          emitter.lw(T3, 24, V0)
          emitter.lui(T4, 0x0004)
          emitter.sltu(T4, T3, T4)
          emitter.bnez(T4, "#{lbl_m}_aabb_in")
          emitter.nop
          emitter.lwc1(F1, 0, T3)  # min_x
          emitter.lwc1(F2, 4, T3)  # min_y
          emitter.lwc1(F3, 8, T3)  # min_z
          emitter.lwc1(F4, 12, T3) # max_x
          emitter.lwc1(F5, 16, T3) # max_y
          emitter.lwc1(F6, 20, T3) # max_z
          emitter.c_lt_s(F4, F1)
          emitter.bc1t("#{lbl_m}_aabb_in")
          emitter.nop
          emitter.lui(T4, 0x3F00); emitter.mtc1(T4, F15)           # 0.5f
          emitter.add_s(F7, F1, F4); emitter.mul_s(F7, F7, F15)    # cx
          emitter.sub_s(F10, F4, F1); emitter.mul_s(F10, F10, F15) # ex
          emitter.add_s(F8, F2, F5); emitter.mul_s(F8, F8, F15)    # cy
          emitter.sub_s(F11, F5, F2); emitter.mul_s(F11, F11, F15) # ey
          emitter.add_s(F9, F3, F6); emitter.mul_s(F9, F9, F15)    # cz
          emitter.sub_s(F12, F6, F3); emitter.mul_s(F12, F12, F15) # ez

          # 1. Near plane: max_zc = zc_c + (|F28|*ex + |F29|*ey + |F30|*ez) < near (0.234375f) -> cull
          emitter.mul_s(F1, F28, F7); emitter.add_s(F1, F1, F31)
          emitter.mul_s(F2, F29, F8); emitter.add_s(F1, F1, F2)
          emitter.mul_s(F2, F30, F9); emitter.add_s(F1, F1, F2)
          emitter.abs_s(F3, F28); emitter.mul_s(F3, F3, F10)
          emitter.abs_s(F4, F29); emitter.mul_s(F4, F4, F11); emitter.add_s(F3, F3, F4)
          emitter.abs_s(F4, F30); emitter.mul_s(F4, F4, F12); emitter.add_s(F3, F3, F4)
          emitter.add_s(F13, F1, F3) # F13 = max_zc
          emitter.lui(T4, 0x3E70); emitter.mtc1(T4, F14)
          emitter.c_lt_s(F13, F14)
          emitter.bc1t("#{lbl_m}_next_mesh")
          emitter.nop

          # 2. Left/Right planes: gx * max_zc < |xc_c| - (|F20|*ex + |F21|*ey + |F22|*ez) -> cull
          emitter.mul_s(F1, F20, F7); emitter.add_s(F1, F1, F23)
          emitter.mul_s(F2, F21, F8); emitter.add_s(F1, F1, F2)
          emitter.mul_s(F2, F22, F9); emitter.add_s(F1, F1, F2)
          emitter.abs_s(F1, F1)
          emitter.abs_s(F3, F20); emitter.mul_s(F3, F3, F10)
          emitter.abs_s(F4, F21); emitter.mul_s(F4, F4, F11); emitter.add_s(F3, F3, F4)
          emitter.abs_s(F4, F22); emitter.mul_s(F4, F4, F12); emitter.add_s(F3, F3, F4)
          emitter.sub_s(F1, F1, F3)
          emitter.lwc1(F2, 0x834, S7); emitter.mul_s(F2, F2, F13)
          emitter.c_lt_s(F2, F1)
          emitter.bc1t("#{lbl_m}_next_mesh")
          emitter.nop

          # 3. Top/Bottom planes: gy * max_zc < |yc_c| - (|F24|*ex + |F25|*ey + |F26|*ez) -> cull
          emitter.mul_s(F1, F24, F7); emitter.add_s(F1, F1, F27)
          emitter.mul_s(F2, F25, F8); emitter.add_s(F1, F1, F2)
          emitter.mul_s(F2, F26, F9); emitter.add_s(F1, F1, F2)
          emitter.abs_s(F1, F1)
          emitter.abs_s(F3, F24); emitter.mul_s(F3, F3, F10)
          emitter.abs_s(F4, F25); emitter.mul_s(F4, F4, F11); emitter.add_s(F3, F3, F4)
          emitter.abs_s(F4, F26); emitter.mul_s(F4, F4, F12); emitter.add_s(F3, F3, F4)
          emitter.sub_s(F1, F1, F3)
          emitter.lwc1(F2, 0x838, S7); emitter.mul_s(F2, F2, F13)
          emitter.c_lt_s(F2, F1)
          emitter.bc1t("#{lbl_m}_next_mesh")
          emitter.nop

          emitter.label("#{lbl_m}_aabb_in")

          # Resolve material defaults: color = base_tint, tex_handle = 0, cull = 0, blend = 0, wireframe = 0, nearest = 0, clamp = 0, cutoff = 16, unlit = 0
          emitter.lw(S5, 96, SP)
          emitter.bnez(S5, "#{lbl_m}_tint_nz")
          emitter.nop
          emitter.li(S5, 0xFFFFFFFF_u32)
          emitter.label("#{lbl_m}_tint_nz")
          emitter.move(S6, ZERO)      # tex_handle = 0
          emitter.sw(ZERO, 56, SP)    # mat_cull = 0
          emitter.sw(ZERO, 60, SP)    # mat_blend = 0
          emitter.sw(ZERO, 0x8C4, S7) # mat_wireframe = 0
          emitter.sw(ZERO, 0x8C8, S7) # mat_nearest = 0
          emitter.sw(ZERO, 0x8CC, S7) # mat_clamp_uv = 0
          emitter.ori(T4, ZERO, 16)
          emitter.sw(T4, 0x8D0, S7)   # mat_alpha_cutoff = 16
          emitter.sw(ZERO, 0x8D4, S7) # mat_unlit = 0

          emitter.lw(T3, 108, SP) # mats_arr
          emitter.beqz(T3, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.lw(A1, 28, V0) # material_index
          emitter.bltz(A1, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.lw(T4, 0, T3) # mats.size
          emitter.sltu(T5, A1, T4)
          emitter.beqz(T5, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.move(A0, T3)
          emitter.call("Citrine_ArrayGet")
          emitter.beqz(V0, "#{lbl_m}_prep_geom")
          emitter.nop

          # Extract Material#cull_mode (20), blend_mode (24), wireframe (28), nearest_filter (32), clamp_uv (36), alpha_cutoff (40), unlit (44)
          emitter.lw(T4, 20, V0); emitter.andi(T4, T4, 3); emitter.sw(T4, 56, SP)
          emitter.lw(T4, 24, V0); emitter.andi(T4, T4, 7); emitter.sw(T4, 60, SP)
          emitter.lw(T4, 28, V0); emitter.sltu(T4, ZERO, T4); emitter.sw(T4, 0x8C4, S7)
          emitter.lw(T4, 32, V0); emitter.sltu(T4, ZERO, T4); emitter.sw(T4, 0x8C8, S7)
          emitter.lw(T4, 36, V0); emitter.andi(T4, T4, 3); emitter.sw(T4, 0x8CC, S7)
          emitter.lw(T4, 40, V0)
          emitter.blez(T4, "#{lbl_m}_ac_def")
          emitter.nop
          emitter.sltiu(T5, T4, 256)
          emitter.beqz(T5, "#{lbl_m}_ac_def")
          emitter.nop
          emitter.sw(T4, 0x8D0, S7)
          emitter.label("#{lbl_m}_ac_def")
          emitter.lw(T4, 44, V0); emitter.sltu(T4, ZERO, T4); emitter.sw(T4, 0x8D4, S7)

          # Multiply Material#color (4(V0)) with base_tint (S5) per RGBA channel: (mc * tc + 255) >> 8
          emitter.lw(T6, 4, V0)
          emitter.beqz(T6, "#{lbl_m}_chk_mtex")
          emitter.nop
          emitter.move(T7, ZERO)
          [0, 8, 16, 24].each do |sh|
            if sh == 0
              emitter.andi(T4, T6, 0xFF)
              emitter.andi(T5, S5, 0xFF)
            else
              emitter.srl(T4, T6, sh); emitter.andi(T4, T4, 0xFF)
              emitter.srl(T5, S5, sh); emitter.andi(T5, T5, 0xFF)
            end
            emitter.multu(T4, T5)
            emitter.mflo(T4)
            emitter.addiu(T4, T4, 255)
            emitter.srl(T4, T4, 8)
            emitter.andi(T4, T4, 0xFF)
            emitter.sll(T4, T4, sh) if sh > 0
            emitter.or_(T7, T7, T4)
          end
          emitter.move(S5, T7)

          emitter.label("#{lbl_m}_chk_mtex")
          emitter.lw(T7, 0, V0) # Material#texture (Texture struct ptr or 0)
          emitter.lui(T8, 0x0004)
          emitter.sltu(T8, T7, T8)
          emitter.bnez(T8, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.lw(T7, 0, T7) # Texture#handle (1..64)
          emitter.addiu(T8, T7, -1)
          emitter.sltiu(T9, T8, 64)
          emitter.beqz(T9, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.sll(T8, T8, 5)
          emitter.lui(T9, PERIPH_UPPER)
          emitter.li(T4, 0xC000)
          emitter.addu(T9, T9, T4)
          emitter.addu(T8, T9, T8)
          emitter.lw(T9, 0, T8) # in_use
          emitter.beqz(T9, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.move(S6, T7) # valid GS texture handle 1..64!

          emitter.label("#{lbl_m}_prep_geom")
          emitter.lw(V0, 112, SP) # cur_mesh
          emitter.lw(S1, 4, V0)   # mesh.vertices
          emitter.lw(S2, 20, V0)  # mesh.indices
          emitter.beqz(S1, "#{lbl_m}_next_mesh")
          emitter.nop
          emitter.beqz(S2, "#{lbl_m}_next_mesh")
          emitter.nop

          emitter.sw(ZERO, 92, SP) # uvs_data_ptr = 0
          emitter.beqz(S6, "#{lbl_m}_no_uvs")
          emitter.nop
          emitter.lw(T3, 12, V0) # mesh.texcoords
          emitter.beqz(T3, "#{lbl_m}_clear_tex")
          emitter.nop
          emitter.lw(T4, 0, T3) # texcoords.size
          emitter.blez(T4, "#{lbl_m}_clear_tex")
          emitter.nop
          emitter.lw(T4, 8, T3)
          emitter.sw(T4, 92, SP)
          emitter.j("#{lbl_m}_no_uvs")
          emitter.nop

          emitter.label("#{lbl_m}_clear_tex")
          emitter.move(S6, ZERO)

          emitter.label("#{lbl_m}_no_uvs")
          # Optional Mesh#normals (8(V0)) when !force_unlit (+0x74) && !mat_unlit (0x8D4) && !mat_wireframe (0x8C4)
          emitter.sw(ZERO, 0x8BC, S7)
          emitter.lw(T3, 0x74, S7) # force_unlit via GL.lighting(false)
          emitter.bnez(T3, "#{lbl_m}_chk_vcols")
          emitter.nop
          emitter.lw(T3, 0x8D4, S7) # mat_unlit
          emitter.bnez(T3, "#{lbl_m}_chk_vcols")
          emitter.nop
          emitter.lw(T3, 0x8C4, S7) # mat_wireframe
          emitter.bnez(T3, "#{lbl_m}_chk_vcols")
          emitter.nop
          emitter.lw(T3, 8, V0) # mesh.normals
          emitter.beqz(T3, "#{lbl_m}_chk_vcols")
          emitter.nop
          emitter.lw(T4, 0, T3)
          emitter.slti(T5, T4, 3)
          emitter.bnez(T5, "#{lbl_m}_chk_vcols")
          emitter.nop
          emitter.lw(T4, 8, T3)
          emitter.sw(T4, 0x8BC, S7)

          # Optional Mesh#colors (16(V0)) per-vertex RGBA
          emitter.label("#{lbl_m}_chk_vcols")
          emitter.sw(ZERO, 0x8C0, S7)
          emitter.lw(T3, 16, V0)
          emitter.beqz(T3, "#{lbl_m}_chk_idxs")
          emitter.nop
          emitter.lw(T4, 0, T3)
          emitter.slti(T5, T4, 4)
          emitter.bnez(T5, "#{lbl_m}_chk_idxs")
          emitter.nop
          emitter.lw(T4, 8, T3)
          emitter.sw(T4, 0x8C0, S7)

          emitter.label("#{lbl_m}_chk_idxs")
          emitter.lw(S4, 0, S2) # indices.size
          emitter.li(T0, 65535) # up to 21,845 triangles per sub-mesh
          emitter.slt(T1, T0, S4)
          emitter.beqz(T1, "#{lbl_m}_cap_ok")
          emitter.nop
          emitter.move(S4, T0)
          emitter.label("#{lbl_m}_cap_ok")
          emitter.lw(S1, 8, S1) # verts_data_ptr
          emitter.lw(S2, 8, S2) # indices_data_ptr
          emitter.beqz(S1, "#{lbl_m}_next_mesh")
          emitter.nop
          emitter.beqz(S2, "#{lbl_m}_next_mesh")
          emitter.nop

          # Program 3D GL state for this sub-mesh: texture, filter, wrap, smooth Gouraud, cull, blend, depth_mask, alpha_test
          emitter.lw(T0, 0x8C4, S7) # wireframe disables texture binding so wire lines render crisp solid tint
          emitter.move(A1, S6)
          emitter.beqz(T0, "#{lbl_m}_bind_t")
          emitter.nop
          emitter.move(A1, ZERO)
          emitter.label("#{lbl_m}_bind_t")
          emitter.ori(A0, ZERO, 4); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.lw(T0, 0x8C8, S7); emitter.sltiu(A1, T0, 1) # bilinear = !mat_nearest
          emitter.ori(A0, ZERO, 10); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 11); emitter.lw(A1, 0x8CC, S7); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 5); emitter.ori(A1, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 6); emitter.lw(A1, 56, SP); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 8); emitter.lw(A1, 60, SP); emitter.ori(A2, ZERO, 0x80); emitter.call("Citrine_GLStateControl")
          # Z-write enabled when blend == 0, read-only when translucent (blend != 0)
          emitter.lw(T0, 60, SP)
          emitter.sltiu(A1, T0, 1)
          emitter.ori(A0, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          # Enable cutout alpha test (AREF = mat.alpha_cutoff) when textured & opaque so PSMT8 cutouts write accurate Z!
          emitter.move(A1, ZERO)
          emitter.beqz(S6, "#{lbl_m}_set_at")
          emitter.nop
          emitter.lw(T0, 60, SP)
          emitter.bnez(T0, "#{lbl_m}_set_at")
          emitter.nop
          emitter.ori(A1, ZERO, 1)
          emitter.label("#{lbl_m}_set_at")
          emitter.ori(A0, ZERO, 9); emitter.lw(A2, 0x8D0, S7); emitter.call("Citrine_GLStateControl")

          emitter.lw(T0, 0x8C4, S7)
          emitter.ori(A0, ZERO, 4) # GL::TRIANGLES
          emitter.beqz(T0, "#{lbl_m}_gl_beg")
          emitter.nop
          emitter.ori(A0, ZERO, 1) # GL::LINES (hardware 3D triangle wireframe)
          emitter.label("#{lbl_m}_gl_beg")
          emitter.call("Citrine_GLBegin")
          emitter.move(A0, S5)
          emitter.call("Citrine_GLColor")

          # Pre-compute constant calibrated sub-mesh vertex color (scaling RGB >> 1 when textured & non-wireframe for PS2 0x80 MODULATE)
          emitter.lw(T6, 0x18, S7)
          emitter.lw(T0, 0x8C4, S7)
          emitter.bnez(T0, "#{lbl_m}_col_ready")
          emitter.nop
          emitter.beqz(S6, "#{lbl_m}_col_ready")
          emitter.nop
          emitter.li(T4, 0xFF000000_u32)
          emitter.and_(T4, T6, T4)
          emitter.andi(T5, T6, 0xFF); emitter.addiu(T5, T5, 1); emitter.srl(T5, T5, 1); emitter.or_(T4, T4, T5)
          emitter.srl(T5, T6, 8); emitter.andi(T5, T5, 0xFF); emitter.addiu(T5, T5, 1); emitter.srl(T5, T5, 1); emitter.sll(T5, T5, 8); emitter.or_(T4, T4, T5)
          emitter.srl(T5, T6, 16); emitter.andi(T5, T5, 0xFF); emitter.addiu(T5, T5, 1); emitter.srl(T5, T5, 1); emitter.sll(T5, T5, 16); emitter.or_(T6, T4, T5)
          emitter.label("#{lbl_m}_col_ready")
          emitter.sw(T6, 0x830, S7)
          # Unpack calibrated channels for fast per-vertex Gouraud + COLOR_0 modulation
          emitter.andi(T4, T6, 0xFF); emitter.sw(T4, 0x8D8, S7)
          emitter.srl(T4, T6, 8); emitter.andi(T4, T4, 0xFF); emitter.sw(T4, 0x8DC, S7)
          emitter.srl(T4, T6, 16); emitter.andi(T4, T4, 0xFF); emitter.sw(T4, 0x8E0, S7)
          emitter.li(T4, 0xFF000000_u32); emitter.and_(T4, T6, T4); emitter.sw(T4, 0x8E4, S7)

          emitter.move(S3, ZERO) # idx = 0
          emitter.label("#{lbl_m}_tri_loop")
          emitter.addiu(T0, S3, 2)
          emitter.slt(T1, T0, S4)
          emitter.beqz(T1, "#{lbl_m}_end_mesh")
          emitter.nop

          emitter.sll(T0, S3, 2)
          emitter.addu(T0, S2, T0)
          emitter.lw(A1, 0, T0) # i0
          emitter.lw(A2, 4, T0) # i1
          emitter.lw(A3, 8, T0) # i2

          emitter.lui(T9, 0x3E70)
          emitter.mtc1(T9, F14) # near = 0.234375f
          emitter.move(T8, ZERO)

          [{A1, T0, 0}, {A2, T1, 1}, {A3, T2, 2}].each do |(ireg, vpreg, vi)|
            doff = 0x840 + vi * 24
            emitter.sll(T4, ireg, 3)
            emitter.sll(T5, ireg, 2)
            emitter.addu(T4, T4, T5)
            emitter.addu(vpreg, S1, T4)
            emitter.lwc1(F1, 0, vpreg)
            emitter.lwc1(F2, 4, vpreg)
            emitter.lwc1(F3, 8, vpreg)
            emitter.mul_s(F4, F28, F1)
            emitter.add_s(F4, F4, F31)
            emitter.mul_s(F5, F29, F2)
            emitter.add_s(F4, F4, F5)
            emitter.mul_s(F5, F30, F3)
            emitter.add_s(F4, F4, F5)
            emitter.swc1(F4, doff + 8, S7)
            emitter.c_lt_s(F4, F14)
            emitter.bc1t("#{lbl_m}_zb_#{vi}")
            emitter.nop
            emitter.ori(T8, T8, (1 << vi))
            emitter.label("#{lbl_m}_zb_#{vi}")
          end

          # Fast behind-camera cull: if all 3 vertices have zc < near, skip immediately!
          emitter.beqz(T8, "#{lbl_m}_tri_next")
          emitter.nop

          emitter.lw(T9, 0x830, S7)
          emitter.lw(T8, 92, SP)
          emitter.lwc1(F10, 0x834, S7) # gx
          emitter.lwc1(F11, 0x838, S7) # gy
          emitter.move(A0, ZERO)       # 4-bit inside-plane mask across 3 vertices

          [{A1, T0, 0}, {A2, T1, 1}, {A3, T2, 2}].each do |(ireg, vpreg, vi)|
            doff = 0x840 + vi * 24
            emitter.lwc1(F1, 0, vpreg)
            emitter.lwc1(F2, 4, vpreg)
            emitter.lwc1(F3, 8, vpreg)
            emitter.lwc1(F6, doff + 8, S7) # zc

            emitter.mul_s(F4, F20, F1); emitter.add_s(F4, F4, F23)
            emitter.mul_s(F5, F21, F2); emitter.add_s(F4, F4, F5)
            emitter.mul_s(F5, F22, F3); emitter.add_s(F4, F4, F5)
            emitter.swc1(F4, doff + 0, S7) # xc

            emitter.mul_s(F7, F10, F6) # gx * zc
            emitter.c_le_s(F4, F7)     # xc <= gx * zc?
            emitter.bc1f("#{lbl_m}_fr_r_#{vi}")
            emitter.nop
            emitter.ori(A0, A0, 1)
            emitter.label("#{lbl_m}_fr_r_#{vi}")
            emitter.neg_s(F8, F7)  # -gx * zc
            emitter.c_le_s(F8, F4) # -gx * zc <= xc?
            emitter.bc1f("#{lbl_m}_fr_l_#{vi}")
            emitter.nop
            emitter.ori(A0, A0, 2)
            emitter.label("#{lbl_m}_fr_l_#{vi}")

            emitter.mul_s(F4, F24, F1); emitter.add_s(F4, F4, F27)
            emitter.mul_s(F5, F25, F2); emitter.add_s(F4, F4, F5)
            emitter.mul_s(F5, F26, F3); emitter.add_s(F4, F4, F5)
            emitter.swc1(F4, doff + 4, S7) # yc

            emitter.mul_s(F7, F11, F6) # gy * zc
            emitter.c_le_s(F4, F7)     # yc <= gy * zc?
            emitter.bc1f("#{lbl_m}_fr_t_#{vi}")
            emitter.nop
            emitter.ori(A0, A0, 4)
            emitter.label("#{lbl_m}_fr_t_#{vi}")
            emitter.neg_s(F8, F7)  # -gy * zc
            emitter.c_le_s(F8, F4) # -gy * zc <= yc?
            emitter.bc1f("#{lbl_m}_fr_b_#{vi}")
            emitter.nop
            emitter.ori(A0, A0, 8)
            emitter.label("#{lbl_m}_fr_b_#{vi}")

            emitter.sw(T9, doff + 20, S7)

            # Optional per-vertex Gouraud normal shading (0x8BC) & COLOR_0 modulation (0x8C0)
            emitter.lw(T4, 0x8BC, S7)
            emitter.lw(T5, 0x8C0, S7)
            emitter.or_(T6, T4, T5)
            emitter.beqz(T6, "#{lbl_m}_vcol_done_#{vi}")
            emitter.nop

            emitter.ori(T7, ZERO, 256) # mul_256 = 256 (1.0 in 8.8 fixed point)
            emitter.beqz(T4, "#{lbl_m}_nrm_done_#{vi}")
            emitter.nop
            emitter.sll(T6, ireg, 3); emitter.sll(T7, ireg, 2); emitter.addu(T6, T6, T7); emitter.addu(T4, T4, T6)
            emitter.lwc1(F1, 0, T4); emitter.lwc1(F2, 0x8B0, S7); emitter.mul_s(F4, F1, F2)
            emitter.lwc1(F1, 4, T4); emitter.lwc1(F2, 0x8B4, S7); emitter.mul_s(F5, F1, F2); emitter.add_s(F4, F4, F5)
            emitter.lwc1(F1, 8, T4); emitter.lwc1(F2, 0x8B8, S7); emitter.mul_s(F5, F1, F2); emitter.add_s(F4, F4, F5)
            # mul_256 = clamp(int(164.0f + 92.0f * ndotl), 72, 256)
            emitter.lui(T6, 0x42B8); emitter.mtc1(T6, F5) # 92.0f
            emitter.mul_s(F4, F4, F5)
            emitter.lui(T6, 0x4324); emitter.mtc1(T6, F5) # 164.0f
            emitter.add_s(F4, F4, F5)
            emitter.cvt_w_s(F4, F4); emitter.mfc1(T7, F4)
            emitter.slti(T6, T7, 72); emitter.beqz(T6, "#{lbl_m}_mlo_#{vi}"); emitter.nop; emitter.ori(T7, ZERO, 72); emitter.label("#{lbl_m}_mlo_#{vi}")
            emitter.slti(T6, T7, 257); emitter.bnez(T6, "#{lbl_m}_nrm_done_#{vi}"); emitter.nop; emitter.ori(T7, ZERO, 256)
            emitter.label("#{lbl_m}_nrm_done_#{vi}")

            # Load calibrated sub-mesh RGB & optionally multiply by COLOR_0[ireg * 4]
            emitter.lw(T4, 0x8D8, S7) # R
            emitter.lw(T5, 0x8DC, S7) # G
            emitter.lw(T6, 0x8E0, S7) # B
            emitter.sw(A0, 52, SP)    # preserve 4-plane frustum mask A0
            emitter.lw(A0, 0x8C0, S7) # colors_data_ptr
            emitter.beqz(A0, "#{lbl_m}_apply_lit_#{vi}")
            emitter.nop
            emitter.sll(T9, ireg, 4); emitter.addu(A0, A0, T9)
            emitter.lw(T9, 0, A0); emitter.multu(T4, T9); emitter.mflo(T4); emitter.addiu(T4, T4, 128); emitter.srl(T4, T4, 8)
            emitter.lw(T9, 4, A0); emitter.multu(T5, T9); emitter.mflo(T5); emitter.addiu(T5, T5, 128); emitter.srl(T5, T5, 8)
            emitter.lw(T9, 8, A0); emitter.multu(T6, T9); emitter.mflo(T6); emitter.addiu(T6, T6, 128); emitter.srl(T6, T6, 8)

            emitter.label("#{lbl_m}_apply_lit_#{vi}")
            emitter.multu(T4, T7); emitter.mflo(T4); emitter.srl(T4, T4, 8); emitter.andi(T4, T4, 0xFF)
            emitter.multu(T5, T7); emitter.mflo(T5); emitter.srl(T5, T5, 8); emitter.andi(T5, T5, 0xFF); emitter.sll(T5, T5, 8); emitter.or_(T4, T4, T5)
            emitter.multu(T6, T7); emitter.mflo(T6); emitter.srl(T6, T6, 8); emitter.andi(T6, T6, 0xFF); emitter.sll(T6, T6, 16); emitter.or_(T4, T4, T6)
            emitter.lw(T9, 0x8E4, S7); emitter.or_(T4, T4, T9)
            emitter.sw(T4, doff + 20, S7)
            emitter.lw(A0, 52, SP)
            emitter.lw(T9, 0x830, S7)

            emitter.label("#{lbl_m}_vcol_done_#{vi}")

            emitter.beqz(T8, "#{lbl_m}_zuv_#{vi}")
            emitter.nop
            emitter.sll(T4, ireg, 3)
            emitter.addu(T4, T8, T4)
            emitter.lw(T5, 0, T4)
            emitter.lw(T6, 4, T4)
            emitter.sw(T5, doff + 12, S7)
            emitter.sw(T6, doff + 16, S7)
            emitter.j("#{lbl_m}_uvd_#{vi}")
            emitter.nop
            emitter.label("#{lbl_m}_zuv_#{vi}")
            emitter.sw(ZERO, doff + 12, S7)
            emitter.sw(ZERO, doff + 16, S7)
            emitter.label("#{lbl_m}_uvd_#{vi}")
          end

          # Exact 4-plane side/top/bottom frustum cull: if all 3 vertices fail any single plane, skip!
          emitter.ori(T4, ZERO, 15)
          emitter.bne(A0, T4, "#{lbl_m}_tri_next")
          emitter.nop

          emitter.lw(T4, 0x8C4, S7)
          emitter.bnez(T4, "#{lbl_m}_emit_wires")
          emitter.nop
          emitter.addiu(A0, S7, 0x840)
          emitter.addiu(A1, S7, 0x858)
          emitter.addiu(A2, S7, 0x870)
          emitter.call("gl3d_emit_tri3d")
          emitter.j("#{lbl_m}_tri_next")
          emitter.nop

          emitter.label("#{lbl_m}_emit_wires")
          emitter.addiu(A0, S7, 0x840); emitter.addiu(A1, S7, 0x858); emitter.call("gl3d_emit_line3d")
          emitter.addiu(A0, S7, 0x858); emitter.addiu(A1, S7, 0x870); emitter.call("gl3d_emit_line3d")
          emitter.addiu(A0, S7, 0x870); emitter.addiu(A1, S7, 0x840); emitter.call("gl3d_emit_line3d")

          emitter.label("#{lbl_m}_tri_next")
          emitter.addiu(S3, S3, 3)
          emitter.jump("#{lbl_m}_tri_loop")

          emitter.label("#{lbl_m}_end_mesh")
          emitter.call("Citrine_GLEnd")

          emitter.label("#{lbl_m}_next_mesh")
          emitter.lw(T0, 100, SP)
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 100, SP)
          emitter.j("#{lbl_m}_mesh_loop")
          emitter.nop

          emitter.label("#{lbl_m}_done")
          [F20, F21, F22, F23, F24, F25, F26, F27, F28, F29, F30, F31].each_with_index do |freg, ki|
            emitter.lwc1(freg, 0x900 + ki * 4, S7)
          end
          # Restore clean GL defaults & pop matrix
          emitter.ori(A0, ZERO, 4); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 10); emitter.ori(A1, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 11); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 6); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 8); emitter.move(A1, ZERO); emitter.ori(A2, ZERO, 0x80); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 1); emitter.ori(A1, ZERO, 1); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.ori(A0, ZERO, 9); emitter.move(A1, ZERO); emitter.move(A2, ZERO); emitter.call("Citrine_GLStateControl")
          emitter.call("Citrine_GLPopMatrix")

          emitter.label("#{lbl_m}_done_early")
          emitter.move(V0, ZERO)
          emitter.lw(S7, 124, SP)
          emitter.lw(S6, 128, SP)
          emitter.lw(S5, 132, SP)
          emitter.lw(S4, 136, SP)
          emitter.lw(S3, 140, SP)
          emitter.lw(S2, 144, SP)
          emitter.lw(S1, 148, SP)
          emitter.lw(S0, 152, SP)
          emitter.lw(RA, 156, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 160)

          # --- Citrine::GL 2D/3D Immediate Mode & GS Hardware Blending Pipeline ---
        when "Citrine_GLStateControl", "Citrine_GLBegin", "Citrine_GLEnd",
             "Citrine_GLVertex", "Citrine_GLColor", "Citrine_GLTexCoord",
             "Citrine_GLPushMatrix", "Citrine_GLPopMatrix",
             "Citrine_GLTranslate", "Citrine_GLRotate", "Citrine_GLScale",
             "Citrine_GLLoadIdentity"
          return emit_gl_3d_stub(sname, emitter, profile)
        when "Citrine_GSDrawBatch3D" # A0 = batch_desc (0:v_cnt, 4:t_cnt, 8:vx, 12:vy, 16:vz, 20:col, 24:idx, 28:flags)
          # High-throughput hardware Z-buffered Gouraud-shaded (or wireframe) 3D triangle batch drawer.
          # Projects all `vert_count` vertices once into Tier-1 Scratch (`0x00400000+`), then emits
          # backface-culled `PRIM=0x0B` (Gouraud Triangle) packets directly into UCAB GIF DMA (`0x30800000`).
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "gsb3d_ret_zero")
          emitter.nop

          emitter.addiu(SP, SP, -96)
          emitter.sw(S0, 48, SP)
          emitter.sw(S1, 52, SP)
          emitter.sw(S2, 56, SP)
          emitter.sw(S3, 60, SP)
          emitter.sw(S4, 64, SP)
          emitter.sw(S5, 68, SP)
          emitter.sw(S6, 72, SP)
          emitter.sw(S7, 76, SP)

          emitter.lw(S0, 0, A0) # vert_count
          emitter.lw(S1, 4, A0) # tri_count
          emitter.blez(S0, "gsb3d_done")
          emitter.nop
          emitter.blez(S1, "gsb3d_done")
          emitter.nop

          # Acquire transient Tier-1 Scratch projection buffer (vert_count * 8 bytes, 16B aligned)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0) # active GIF cursor
          emitter.beqz(T1, "gsb3d_done")
          emitter.nop
          emitter.lw(S7, 0xA0, T0) # scratch base ptr
          emitter.addiu(S7, S7, 15)
          emitter.addiu(T2, ZERO, -16)
          emitter.and_(S7, S7, T2)
          emitter.sll(T3, S0, 3) # vert_count * 8
          emitter.addu(T4, S7, T3)
          emitter.li(T5, 0x0047FFF0_u32)
          emitter.sltu(T5, T4, T5)
          emitter.beqz(T5, "gsb3d_done")
          emitter.nop

          # Save descriptor fields to stack slots
          emitter.lw(T2, 20, A0); emitter.sw(T2, 0, SP) # col_ptr
          emitter.lw(T2, 24, A0); emitter.sw(T2, 4, SP) # idx_ptr
          emitter.lw(T2, 28, A0); emitter.sw(T2, 8, SP) # flags
          emitter.sw(S1, 12, SP)                        # tri_count

          # Load SoA vertex pointers
          emitter.lw(S2, 8, A0)  # vx_ptr
          emitter.lw(S3, 12, A0) # vy_ptr
          emitter.lw(S4, 16, A0) # vz_ptr

          # Cache active BeginMode3D camera basis from SPRAM (0x70000104..0x70000134) in COP1 F16..F28
          emitter.lwc1(F16, 0x104, T0)                         # cam_x
          emitter.lwc1(F17, 0x108, T0)                         # cam_y
          emitter.lwc1(F18, 0x10C, T0)                         # cam_z
          emitter.lwc1(F19, 0x110, T0)                         # rx
          emitter.lwc1(F20, 0x114, T0)                         # ry
          emitter.lwc1(F21, 0x118, T0)                         # rz
          emitter.lwc1(F22, 0x11C, T0)                         # ux
          emitter.lwc1(F23, 0x120, T0)                         # uy
          emitter.lwc1(F24, 0x124, T0)                         # uz
          emitter.lwc1(F25, 0x128, T0)                         # fx
          emitter.lwc1(F26, 0x12C, T0)                         # fy
          emitter.lwc1(F27, 0x130, T0)                         # fz
          emitter.lwc1(F28, 0x134, T0)                         # focal_len (270.0f)
          emitter.lui(T2, 0x3EB3); emitter.ori(T2, T2, 0x3333) # near = 0.35f
          emitter.mtc1(T2, F29)
          emitter.lui(T2, 0x4A80) # z_scale = 4,194,304.0f (reversed-Z depth into 24-bit ZBUF)
          emitter.mtc1(T2, F30)

          # -----------------------------------------------------------------
          # Pass 1: Project all `vert_count` vertices ONCE -> S7[i*8] = {packed_xy, z24}
          #   If behind near plane or wildly offscreen, z24 = 0 marks vertex invisible.
          # -----------------------------------------------------------------
          emitter.move(S5, ZERO) # i = 0
          emitter.move(S6, S7)   # out_ptr = S7
          emitter.label("gsb3d_proj_loop")
          emitter.lwc1(F1, 0, S2); emitter.sub_s(F1, F1, F16) # dx
          emitter.lwc1(F2, 0, S3); emitter.sub_s(F2, F2, F17) # dy
          emitter.lwc1(F3, 0, S4); emitter.sub_s(F3, F3, F18) # dz

          # z_cam = dx*fx + dy*fy + dz*fz
          emitter.mul_s(F4, F1, F25)
          emitter.mul_s(F5, F2, F26)
          emitter.add_s(F4, F4, F5)
          emitter.mul_s(F5, F3, F27)
          emitter.add_s(F4, F4, F5) # F4 = z_cam

          emitter.c_lt_s(F29, F4) # 0.35f < z_cam?
          emitter.bc1f("gsb3d_proj_clip")
          emitter.nop

          emitter.div_s_fpu(F5, F28, F4) # inv_z = focal / z_cam
          # sx = vp_cx + (dx*rx + dy*ry + dz*rz) * inv_z
          emitter.mul_s(F6, F1, F19)
          emitter.mul_s(F7, F2, F20)
          emitter.add_s(F6, F6, F7)
          emitter.mul_s(F7, F3, F21)
          emitter.add_s(F6, F6, F7)
          emitter.mul_s(F6, F6, F5)
          emitter.cvt_w_s(F6, F6)
          emitter.mfc1(T2, F6)
          emitter.ori(T4, ZERO, 320)
          emitter.ori(T5, ZERO, 224)
          emitter.lw(T6, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T6, "gsb3d_vpc_ok")
          emitter.nop
          emitter.lw(T4, MM::SPRAM_VP_CX, T0)
          emitter.lw(T5, MM::SPRAM_VP_CY, T0)
          emitter.label("gsb3d_vpc_ok")
          emitter.addu(T2, T2, T4)

          # sy = vp_cy - (dx*ux + dy*uy + dz*uz) * inv_z
          emitter.mul_s(F6, F1, F22)
          emitter.mul_s(F7, F2, F23)
          emitter.add_s(F6, F6, F7)
          emitter.mul_s(F7, F3, F24)
          emitter.add_s(F6, F6, F7)
          emitter.mul_s(F6, F6, F5)
          emitter.cvt_w_s(F6, F6)
          emitter.mfc1(T3, F6)
          emitter.subu(T3, T5, T3)

          # Guard against GS 12.4 unsigned wraparound (XYOFFSET=0): reject extreme offscreen, clamp margin
          emitter.li(T4, -320)
          emitter.slt(T5, T2, T4); emitter.bnez(T5, "gsb3d_proj_clip"); emitter.nop
          emitter.li(T4, 960)
          emitter.slt(T5, T4, T2); emitter.bnez(T5, "gsb3d_proj_clip"); emitter.nop
          emitter.li(T4, -240)
          emitter.slt(T5, T3, T4); emitter.bnez(T5, "gsb3d_proj_clip"); emitter.nop
          emitter.li(T4, 688)
          emitter.slt(T5, T4, T3); emitter.bnez(T5, "gsb3d_proj_clip"); emitter.nop

          # Clamp to [0..639] x [0..447]
          emitter.bgez(T2, "gsb3d_cx_lo"); emitter.nop; emitter.move(T2, ZERO); emitter.label("gsb3d_cx_lo")
          emitter.ori(T4, ZERO, 639); emitter.slt(T5, T4, T2); emitter.beqz(T5, "gsb3d_cx_hi"); emitter.nop; emitter.move(T2, T4); emitter.label("gsb3d_cx_hi")
          emitter.bgez(T3, "gsb3d_cy_lo"); emitter.nop; emitter.move(T3, ZERO); emitter.label("gsb3d_cy_lo")
          emitter.ori(T4, ZERO, 447); emitter.slt(T5, T4, T3); emitter.beqz(T5, "gsb3d_cy_hi"); emitter.nop; emitter.move(T3, T4); emitter.label("gsb3d_cy_hi")

          # Pack (sx << 4) | ((sy << 4) << 16)
          emitter.sll(T2, T2, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, T3, 20)
          emitter.or_(T2, T2, T3)

          # Reversed-Z 24-bit integer depth = clamp(z_scale / z_cam, 1..0x00FFFFFF)
          emitter.div_s_fpu(F6, F30, F4)
          emitter.cvt_w_s(F6, F6)
          emitter.mfc1(T4, F6)
          emitter.bgtz(T4, "gsb3d_z_lo"); emitter.nop; emitter.ori(T4, ZERO, 1); emitter.label("gsb3d_z_lo")
          emitter.li(T5, 0x00FFFFFF_u32)
          emitter.sltu(T6, T5, T4); emitter.beqz(T6, "gsb3d_z_hi"); emitter.nop; emitter.move(T4, T5); emitter.label("gsb3d_z_hi")

          emitter.sw(T2, 0, S6)
          emitter.sw(T4, 4, S6)
          emitter.j("gsb3d_proj_next")
          emitter.nop

          emitter.label("gsb3d_proj_clip")
          emitter.sw(ZERO, 0, S6)
          emitter.sw(ZERO, 4, S6) # z24 == 0 => clipped sentinel

          emitter.label("gsb3d_proj_next")
          emitter.addiu(S2, S2, 4)
          emitter.addiu(S3, S3, 4)
          emitter.addiu(S4, S4, 4)
          emitter.addiu(S6, S6, 8)
          emitter.addiu(S5, S5, 1)
          emitter.bne(S5, S0, "gsb3d_proj_loop")
          emitter.nop

          # -----------------------------------------------------------------
          # Pass 2: Emit batched Gouraud Z-buffered triangles (or wireframe lines)
          #   S1 = tri_count, S2 = idx_ptr, S3 = col_ptr, S4 = flags, S5 = gif_cursor, S6 = qwc_added
          # -----------------------------------------------------------------
          emitter.lw(S3, 0, SP)  # col_ptr
          emitter.lw(S2, 4, SP)  # idx_ptr
          emitter.lw(S4, 8, SP)  # flags
          emitter.lw(S1, 12, SP) # tri_count
          emitter.lui(T0, 0x7000)
          emitter.lw(S5, 0x90, T0) # gif_cursor
          emitter.move(S6, ZERO)   # qwc_added
          emitter.lui(A3, 0x309F)  # UCAB safe limit
          emitter.lui(A2, 0x3F80)  # Q = 1.0f

          # Emit PRIM once before loop: Wireframe (flags&2) -> Line(1)|IIP(8)=9; Solid -> Tri(3)|IIP(8 if flags&4)|ABE(0x40 if flags&8)
          emitter.sltu(T1, S5, A3)
          emitter.beqz(T1, "gsb3d_done")
          emitter.nop
          emitter.andi(T2, S4, 2)
          emitter.bnez(T2, "gsb3d_prim_wire")
          emitter.nop
          emitter.ori(T3, ZERO, 3) # Triangle
          emitter.andi(T2, S4, 4)
          emitter.beqz(T2, "gsb3d_no_iip")
          emitter.nop
          emitter.ori(T3, T3, 8) # IIP Gouraud shading
          emitter.label("gsb3d_no_iip")
          emitter.andi(T2, S4, 8)
          emitter.beqz(T2, "gsb3d_emit_prim")
          emitter.nop
          emitter.ori(T3, T3, 0x40) # ABE alpha blend
          emitter.j("gsb3d_emit_prim")
          emitter.nop

          emitter.label("gsb3d_prim_wire")
          emitter.ori(T3, ZERO, 9) # Line + IIP

          emitter.label("gsb3d_emit_prim")
          emitter.sw(T3, 0, S5); emitter.sw(ZERO, 4, S5); emitter.sw(ZERO, 8, S5); emitter.sw(ZERO, 12, S5)
          emitter.addiu(S5, S5, 16)
          emitter.addiu(S6, S6, 1)

          emitter.label("gsb3d_tri_loop")
          emitter.sltu(T1, S5, A3)
          emitter.beqz(T1, "gsb3d_commit_gif")
          emitter.nop

          emitter.lw(T0, 0, S2) # i0
          emitter.lw(T1, 4, S2) # i1
          emitter.lw(T2, 8, S2) # i2

          # Load projected {xy, z} for 3 vertices
          emitter.sll(T3, T0, 3); emitter.addu(T3, S7, T3)
          emitter.lw(T6, 4, T3); emitter.beqz(T6, "gsb3d_tri_next") # z0 == 0?
          emitter.lw(T3, 0, T3)                                     # xy0

          emitter.sll(T4, T1, 3); emitter.addu(T4, S7, T4)
          emitter.lw(T7, 4, T4); emitter.beqz(T7, "gsb3d_tri_next") # z1 == 0?
          emitter.lw(T4, 0, T4)                                     # xy1

          emitter.sll(T5, T2, 3); emitter.addu(T5, S7, T5)
          emitter.lw(T8, 4, T5); emitter.beqz(T8, "gsb3d_tri_next") # z2 == 0?
          emitter.lw(T5, 0, T5)                                     # xy2

          # Optional backface cull (flags & 1): reject triangles with screen cross >= 0 (keep front CCW in Y-down)
          emitter.andi(T9, S4, 1)
          emitter.beqz(T9, "gsb3d_no_cull")
          emitter.nop
          emitter.andi(A0, T3, 0xFFFF); emitter.srl(A1, T3, 16)  # x0, y0 (12.4)
          emitter.andi(V0, T4, 0xFFFF); emitter.srl(V1, T4, 16)  # x1, y1
          emitter.subu(V0, V0, A0); emitter.subu(V1, V1, A1)     # dx1, dy1
          emitter.andi(T9, T5, 0xFFFF); emitter.subu(T9, T9, A0) # dx2
          emitter.srl(A0, T5, 16); emitter.subu(A0, A0, A1)      # dy2
          emitter.mult(V0, A0); emitter.mflo(V0)                 # dx1 * dy2
          emitter.mult(V1, T9); emitter.mflo(V1)                 # dy1 * dx2
          emitter.subu(V0, V0, V1)
          emitter.bgez(V0, "gsb3d_tri_next") # cull if cross >= 0
          emitter.nop

          emitter.label("gsb3d_no_cull")
          # Load 3 vertex colors
          emitter.sll(T0, T0, 2); emitter.addu(T0, S3, T0); emitter.lw(T0, 0, T0) # col0
          emitter.sll(T1, T1, 2); emitter.addu(T1, S3, T1); emitter.lw(T1, 0, T1) # col1
          emitter.sll(T2, T2, 2); emitter.addu(T2, S3, T2); emitter.lw(T2, 0, T2) # col2

          emitter.andi(T9, S4, 2)
          emitter.bnez(T9, "gsb3d_emit_wire")
          emitter.nop

          # Solid / Gouraud Triangle: 6 QWs (RGBAQ0, XYZ3_0, RGBAQ1, XYZ3_1, RGBAQ2, XYZ2_2)
          emitter.ori(V0, ZERO, 0x01)
          emitter.ori(V1, ZERO, 0x0D)
          emitter.ori(T9, ZERO, 0x05)
          # v0
          emitter.sw(T0, 0, S5); emitter.sw(A2, 4, S5); emitter.sw(V0, 8, S5); emitter.sw(ZERO, 12, S5)
          emitter.sw(T3, 16, S5); emitter.sw(T6, 20, S5); emitter.sw(V1, 24, S5); emitter.sw(ZERO, 28, S5)
          # v1
          emitter.sw(T1, 32, S5); emitter.sw(A2, 36, S5); emitter.sw(V0, 40, S5); emitter.sw(ZERO, 44, S5)
          emitter.sw(T4, 48, S5); emitter.sw(T7, 52, S5); emitter.sw(V1, 56, S5); emitter.sw(ZERO, 60, S5)
          # v2 (kick!)
          emitter.sw(T2, 64, S5); emitter.sw(A2, 68, S5); emitter.sw(V0, 72, S5); emitter.sw(ZERO, 76, S5)
          emitter.sw(T5, 80, S5); emitter.sw(T8, 84, S5); emitter.sw(T9, 88, S5); emitter.sw(ZERO, 92, S5)
          emitter.addiu(S5, S5, 96)
          emitter.addiu(S6, S6, 6)
          emitter.j("gsb3d_tri_next")
          emitter.nop

          # Wireframe Triangle: 3 lines = 12 QWs (v0->v1, v1->v2, v2->v0)
          emitter.label("gsb3d_emit_wire")
          emitter.ori(V0, ZERO, 0x01)
          emitter.ori(V1, ZERO, 0x0D)
          emitter.ori(T9, ZERO, 0x05)
          # edge 0->1
          emitter.sw(T0, 0, S5); emitter.sw(A2, 4, S5); emitter.sw(V0, 8, S5); emitter.sw(ZERO, 12, S5)
          emitter.sw(T3, 16, S5); emitter.sw(T6, 20, S5); emitter.sw(V1, 24, S5); emitter.sw(ZERO, 28, S5)
          emitter.sw(T1, 32, S5); emitter.sw(A2, 36, S5); emitter.sw(V0, 40, S5); emitter.sw(ZERO, 44, S5)
          emitter.sw(T4, 48, S5); emitter.sw(T7, 52, S5); emitter.sw(T9, 56, S5); emitter.sw(ZERO, 60, S5)
          # edge 1->2
          emitter.sw(T1, 64, S5); emitter.sw(A2, 68, S5); emitter.sw(V0, 72, S5); emitter.sw(ZERO, 76, S5)
          emitter.sw(T4, 80, S5); emitter.sw(T7, 84, S5); emitter.sw(V1, 88, S5); emitter.sw(ZERO, 92, S5)
          emitter.sw(T2, 96, S5); emitter.sw(A2, 100, S5); emitter.sw(V0, 104, S5); emitter.sw(ZERO, 108, S5)
          emitter.sw(T5, 112, S5); emitter.sw(T8, 116, S5); emitter.sw(T9, 120, S5); emitter.sw(ZERO, 124, S5)
          # edge 2->0
          emitter.sw(T2, 128, S5); emitter.sw(A2, 132, S5); emitter.sw(V0, 136, S5); emitter.sw(ZERO, 140, S5)
          emitter.sw(T5, 144, S5); emitter.sw(T8, 148, S5); emitter.sw(V1, 152, S5); emitter.sw(ZERO, 156, S5)
          emitter.sw(T0, 160, S5); emitter.sw(A2, 164, S5); emitter.sw(V0, 168, S5); emitter.sw(ZERO, 172, S5)
          emitter.sw(T3, 176, S5); emitter.sw(T6, 180, S5); emitter.sw(T9, 184, S5); emitter.sw(ZERO, 188, S5)
          emitter.addiu(S5, S5, 192)
          emitter.addiu(S6, S6, 12)

          emitter.label("gsb3d_tri_next")
          emitter.addiu(S2, S2, 12)
          emitter.addiu(S1, S1, -1)
          emitter.bnez(S1, "gsb3d_tri_loop")
          emitter.nop

          emitter.label("gsb3d_commit_gif")
          emitter.lui(T0, 0x7000)
          emitter.sw(S5, 0x90, T0)
          emitter.lw(T1, 0x94, T0)
          emitter.addu(T1, T1, S6)
          emitter.sw(T1, 0x94, T0)

          emitter.label("gsb3d_done")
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

          emitter.label("gsb3d_ret_zero")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GSDrawTexBatch3D"
          # A0 = tex_handle_or_struct, A1 = batch_desc_ptr -> V0 = drawn_tris
          # Perspective-correct PS2 GS STQ (S = u/z, T = v/z, Q = 1/z, FST=0) 32-bit Z-buffered
          # Gouraud-modulated 3D triangle batch drawer with Sutherland-Hodgman near-plane clipping
          # and centered 4096x4096 XYOFFSET_1 guard band (zero affine warping, zero close-wall popping).
          #
          # batch_desc (10 x 4B = 40B):
          #   +0:vert_count, +4:tri_count, +8:vx, +12:vy, +16:vz, +20:vu, +24:vv, +28:vcol, +32:vidx, +36:flags
          # flags:
          #   bit0(1)=backface_cull, bit1(2)=bilinear, bit2(4)=gouraud(IIP), bit3(8)=alpha_blend(ABE),
          #   bit4(16)=alpha_cutout(ATE=1,AREF=4), bit5(32)=uv_clamp(CLAMP_1=0x05), bit6(64)=zbuf_readonly(ZMSK=1)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "gstb_ret_zero")
          emitter.nop

          # Unwrap A0 Texture struct or raw handle (1..64) -> T2 = slot_ptr
          emitter.move(T2, A0)
          emitter.lui(T3, 0x0004)
          emitter.sltu(T3, T2, T3)
          emitter.bnez(T3, "gstb_hid_ok")
          emitter.nop
          emitter.lw(T2, 0, T2)
          emitter.label("gstb_hid_ok")
          emitter.addiu(T2, T2, -1)
          emitter.sltiu(T3, T2, 64)
          emitter.beqz(T3, "gstb_ret_zero")
          emitter.nop
          emitter.sll(T2, T2, 5)
          emitter.lui(T3, PERIPH_UPPER)
          emitter.li(T4, 0xC000)
          emitter.addu(T3, T3, T4)
          emitter.addu(T2, T3, T2) # T2 = GS texture descriptor slot
          emitter.lw(T3, 0, T2)
          emitter.beqz(T3, "gstb_ret_zero")
          emitter.nop

          emitter.addiu(SP, SP, -352)
          emitter.sw(S0, 296, SP)
          emitter.sw(S1, 300, SP)
          emitter.sw(S2, 304, SP)
          emitter.sw(S3, 308, SP)
          emitter.sw(S4, 312, SP)
          emitter.sw(S5, 316, SP)
          emitter.sw(S6, 320, SP)
          emitter.sw(S7, 324, SP)
          emitter.sw(RA, 328, SP)
          emitter.sw(T2, 28, SP)   # slot_ptr
          emitter.sw(ZERO, 24, SP) # drawn_tris = 0

          emitter.lw(S0, 0, A1) # vert_count
          emitter.lw(S1, 4, A1) # tri_count
          emitter.blez(S0, "gstb_exit")
          emitter.nop
          emitter.blez(S1, "gstb_exit")
          emitter.nop

          # Acquire transient Tier-1 Scratch camera-space buffer (vert_count * 16B: xc, yc, zc, pad)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0) # active GIF cursor
          emitter.beqz(T1, "gstb_exit")
          emitter.nop
          emitter.lw(S7, 0xA0, T0)
          emitter.addiu(S7, S7, 15)
          emitter.addiu(T3, ZERO, -16)
          emitter.and_(S7, S7, T3)
          emitter.sll(T4, S0, 4) # vert_count * 16
          emitter.addu(T4, S7, T4)
          emitter.li(T5, 0x0047FFF0_u32)
          emitter.sltu(T5, T4, T5)
          emitter.beqz(T5, "gstb_exit")
          emitter.nop

          # Save descriptor fields on stack
          emitter.lw(T3, 20, A1); emitter.sw(T3, 0, SP)  # vu_ptr
          emitter.lw(T3, 24, A1); emitter.sw(T3, 4, SP)  # vv_ptr
          emitter.lw(T3, 28, A1); emitter.sw(T3, 8, SP)  # vcol_ptr
          emitter.lw(T3, 32, A1); emitter.sw(T3, 12, SP) # vidx_ptr
          emitter.lw(T3, 36, A1); emitter.sw(T3, 16, SP) # flags
          emitter.sw(S1, 20, SP)                         # rem_tris

          emitter.lw(S2, 8, A1)  # vx_ptr
          emitter.lw(S3, 12, A1) # vy_ptr
          emitter.lw(S4, 16, A1) # vz_ptr

          # Cache active BeginMode3D camera basis in COP1 F16..F30
          emitter.lwc1(F16, 0x104, T0) # cam_x
          emitter.lwc1(F17, 0x108, T0) # cam_y
          emitter.lwc1(F18, 0x10C, T0) # cam_z
          emitter.lwc1(F19, 0x110, T0) # rx
          emitter.lwc1(F20, 0x114, T0) # ry
          emitter.lwc1(F21, 0x118, T0) # rz
          emitter.lwc1(F22, 0x11C, T0) # ux
          emitter.lwc1(F23, 0x120, T0) # uy
          emitter.lwc1(F24, 0x124, T0) # uz
          emitter.lwc1(F25, 0x128, T0) # fx
          emitter.lwc1(F26, 0x12C, T0) # fy
          emitter.lwc1(F27, 0x130, T0) # fz
          emitter.lwc1(F28, 0x134, T0) # focal_len (270.0f)
          emitter.lui(T3, 0x3E70)      # near = 0.234375f (0x3E700000)
          emitter.mtc1(T3, F29)
          emitter.lui(T3, 0x4A80) # z_scale = 4,194,304.0f
          emitter.mtc1(T3, F30)

          # -----------------------------------------------------------------
          # Pass 1: Transform all `vert_count` vertices to camera space (xc, yc, zc)
          # -----------------------------------------------------------------
          emitter.move(S5, ZERO) # i = 0
          emitter.move(S6, S7)   # out_ptr = S7
          emitter.label("gstb_xf_loop")
          emitter.lwc1(F1, 0, S2); emitter.sub_s(F1, F1, F16) # dx
          emitter.lwc1(F2, 0, S3); emitter.sub_s(F2, F2, F17) # dy
          emitter.lwc1(F3, 0, S4); emitter.sub_s(F3, F3, F18) # dz

          # xc = dx*rx + dy*ry + dz*rz
          emitter.mul_s(F4, F1, F19)
          emitter.mul_s(F5, F2, F20); emitter.add_s(F4, F4, F5)
          emitter.mul_s(F5, F3, F21); emitter.add_s(F4, F4, F5)
          emitter.swc1(F4, 0, S6)

          # yc = dx*ux + dy*uy + dz*uz
          emitter.mul_s(F4, F1, F22)
          emitter.mul_s(F5, F2, F23); emitter.add_s(F4, F4, F5)
          emitter.mul_s(F5, F3, F24); emitter.add_s(F4, F4, F5)
          emitter.swc1(F4, 4, S6)

          # zc = dx*fx + dy*fy + dz*fz
          emitter.mul_s(F4, F1, F25)
          emitter.mul_s(F5, F2, F26); emitter.add_s(F4, F4, F5)
          emitter.mul_s(F5, F3, F27); emitter.add_s(F4, F4, F5)
          emitter.swc1(F4, 8, S6)

          emitter.addiu(S2, S2, 4)
          emitter.addiu(S3, S3, 4)
          emitter.addiu(S4, S4, 4)
          emitter.addiu(S6, S6, 16)
          emitter.addiu(S5, S5, 1)
          emitter.bne(S5, S0, "gstb_xf_loop")
          emitter.nop

          # -----------------------------------------------------------------
          # Emit 7-QW GS State Setup Header (TEX0_1, TEX1_1, CLAMP_1, XYOFFSET_1, ZBUF_1, TEST_1, PRIM)
          # -----------------------------------------------------------------
          emitter.lw(A0, 28, SP) # slot_ptr
          emitter.call("gs_tex_build_tex0")
          emitter.lui(T0, 0x7000)
          emitter.lw(S5, 0x90, T0) # gif_cursor
          emitter.move(S6, ZERO)   # qwc_added
          emitter.lui(T1, 0x309F)
          emitter.sltu(T1, S5, T1)
          emitter.beqz(T1, "gstb_exit")
          emitter.nop
          emitter.lw(S4, 16, SP) # flags

          # QW0: TEX0_1 (0x06)
          emitter.sw(V0, 0, S5); emitter.sw(V1, 4, S5); emitter.ori(T2, ZERO, 0x06); emitter.sw(T2, 8, S5); emitter.sw(ZERO, 12, S5)
          # QW1: TEX1_1 (0x14) -> 0x00 if force_nearest; else 0x60 bilinear if (flags & 2) or slot bilinear, else 0x00 nearest
          emitter.move(T3, ZERO)
          emitter.li(T4, Citrine::Runtime::MemoryMap::GL_STATE_BSS_BASE)
          emitter.lw(T4, 0x6C, T4)
          emitter.bnez(T4, "gstb_tex1_st")
          emitter.nop
          emitter.andi(T4, S4, 2)
          emitter.bnez(T4, "gstb_tex1_lin")
          emitter.nop
          emitter.lw(T4, 28, SP); emitter.lw(T4, 0, T4); emitter.andi(T4, T4, 4)
          emitter.beqz(T4, "gstb_tex1_st")
          emitter.nop
          emitter.label("gstb_tex1_lin")
          emitter.ori(T3, ZERO, 0x60)
          emitter.label("gstb_tex1_st")
          emitter.sw(T3, 16, S5); emitter.sw(ZERO, 20, S5); emitter.ori(T2, ZERO, 0x14); emitter.sw(T2, 24, S5); emitter.sw(ZERO, 28, S5)
          # QW2: CLAMP_1 (0x08) -> 0x05 CLAMP if (flags & 32), else 0x00 REPEAT
          emitter.move(T3, ZERO)
          emitter.andi(T4, S4, 32)
          emitter.beqz(T4, "gstb_clamp_st")
          emitter.nop
          emitter.ori(T3, ZERO, 0x05)
          emitter.label("gstb_clamp_st")
          emitter.sw(T3, 32, S5); emitter.sw(ZERO, 36, S5); emitter.ori(T2, ZERO, 0x08); emitter.sw(T2, 40, S5); emitter.sw(ZERO, 44, S5)
          # QW3: XYOFFSET_1 (0x18) -> OFX = (2048 - vp_cx)<<4, OFY = (2048 - vp_cy)<<4 centering active viewport inside 4096x4096!
          emitter.ori(T3, ZERO, 0x6C00)
          emitter.ori(T4, ZERO, 0x7200)
          emitter.lw(T5, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T5, "gstb_xyo_st")
          emitter.nop
          emitter.ori(T6, ZERO, 2048)
          emitter.lw(T3, MM::SPRAM_VP_CX, T0); emitter.subu(T3, T6, T3); emitter.sll(T3, T3, 4)
          emitter.lw(T4, MM::SPRAM_VP_CY, T0); emitter.subu(T4, T6, T4); emitter.sll(T4, T4, 4)
          emitter.label("gstb_xyo_st")
          emitter.sw(T3, 48, S5); emitter.sw(T4, 52, S5); emitter.ori(T2, ZERO, 0x18); emitter.sw(T2, 56, S5); emitter.sw(ZERO, 60, S5)
          # QW4: ZBUF_1 (0x4E) -> ZBP = 140, PSM = 0 (PSMZ32), ZMSK = 1 if (flags & 64) else 0
          emitter.ori(T3, ZERO, 140)
          emitter.andi(T4, S4, 64)
          emitter.sltu(T4, ZERO, T4)
          emitter.sw(T3, 64, S5); emitter.sw(T4, 68, S5); emitter.ori(T2, ZERO, 0x4E); emitter.sw(T2, 72, S5); emitter.sw(ZERO, 76, S5)
          # QW5: TEST_1 (0x47) -> 0x0005004B (ATE=1,ATST=GREATER,AREF=4,ZTE=1,ZTST=GEQUAL) if (flags & 16), else 0x00050000
          emitter.lui(T3, 0x0005)
          emitter.andi(T4, S4, 16)
          emitter.beqz(T4, "gstb_test_st")
          emitter.nop
          emitter.ori(T3, T3, 0x004B)
          emitter.label("gstb_test_st")
          emitter.sw(T3, 80, S5); emitter.sw(ZERO, 84, S5); emitter.ori(T2, ZERO, 0x47); emitter.sw(T2, 88, S5); emitter.sw(ZERO, 92, S5)
          # QW6: PRIM (0x00) -> Triangle(3) | TME(0x10) [FST=0 -> True Hardware STQ!] | IIP(8 if flags&4) | ABE(0x40 if flags&8)
          emitter.ori(T3, ZERO, 0x13)
          emitter.andi(T4, S4, 4); emitter.beqz(T4, "gstb_pr_noiip"); emitter.nop; emitter.ori(T3, T3, 0x08); emitter.label("gstb_pr_noiip")
          emitter.andi(T4, S4, 8); emitter.beqz(T4, "gstb_pr_noabe"); emitter.nop; emitter.ori(T3, T3, 0x40); emitter.label("gstb_pr_noabe")
          emitter.sw(T3, 96, S5); emitter.sw(ZERO, 100, S5); emitter.sw(ZERO, 104, S5); emitter.sw(ZERO, 108, S5)
          emitter.addiu(S5, S5, 112)
          emitter.addiu(S6, S6, 7)

          # -----------------------------------------------------------------
          # Pass 2: Triangle Near-Plane Clipping (z_cam >= F29) + STQ Emission
          #   S2 = vidx_ptr, S4 = flags, S5 = gif_cursor, S6 = qwc_added, S7 = cam_verts_base
          # -----------------------------------------------------------------
          emitter.lw(S2, 12, SP) # vidx_ptr
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F15) # 1.0f constant in F15

          emitter.label("gstb_tri_loop")
          emitter.lui(T0, 0x309E) # leave comfortable margin before 0x309F0000 for state restore QWs
          emitter.sltu(T0, S5, T0)
          emitter.beqz(T0, "gstb_restore_state")
          emitter.nop

          # Gather 3 vertices into poly_in[0..2] (32..103(SP), stride 24B) and build 3-bit front mask in T8
          emitter.move(T8, ZERO)
          emitter.lw(T5, 0, SP) # vu_ptr
          emitter.lw(T6, 4, SP) # vv_ptr
          emitter.lw(T7, 8, SP) # vcol_ptr

          3.times do |vi|
            p_off = 32 + vi * 24
            emitter.lw(T0, vi * 4, S2)                               # idx
            emitter.sll(T1, T0, 4); emitter.addu(T1, S7, T1)         # cam_v_ptr
            emitter.lwc1(F1, 0, T1); emitter.swc1(F1, p_off + 0, SP) # xc
            emitter.lwc1(F2, 4, T1); emitter.swc1(F2, p_off + 4, SP) # yc
            emitter.lwc1(F3, 8, T1); emitter.swc1(F3, p_off + 8, SP) # zc
            emitter.c_lt_s(F3, F29)                                  # zc < near?
            emitter.bc1t("gstb_vin_behind_#{vi}")
            emitter.nop
            emitter.ori(T8, T8, (1 << vi))
            emitter.label("gstb_vin_behind_#{vi}")
            emitter.sll(T2, T0, 2)
            emitter.addu(T3, T5, T2); emitter.lw(T4, 0, T3); emitter.sw(T4, p_off + 12, SP) # u
            emitter.addu(T3, T6, T2); emitter.lw(T4, 0, T3); emitter.sw(T4, p_off + 16, SP) # v
            emitter.addu(T3, T7, T2); emitter.lw(T4, 0, T3); emitter.sw(T4, p_off + 20, SP) # col
          end

          # Fast reject if all 3 vertices are behind near plane (mask == 0)
          emitter.beqz(T8, "gstb_tri_next")
          emitter.nop

          # Fast unclipped path if all 3 vertices are in front of near plane (mask == 7)
          emitter.ori(T0, ZERO, 7)
          emitter.bne(T8, T0, "gstb_do_clip")
          emitter.nop
          emitter.addiu(T0, SP, 32)
          emitter.sw(T0, 340, SP) # poly_base = poly_in
          emitter.ori(T0, ZERO, 3)
          emitter.sw(T0, 336, SP) # out_cnt = 3
          emitter.j("gstb_fan_start")
          emitter.nop

          # Sutherland-Hodgman Near-Plane Clipper (poly_in[0..2] -> poly_out[0..3] at 128(SP))
          emitter.label("gstb_do_clip")
          emitter.addiu(S0, SP, 128) # S0 = out_write_ptr
          emitter.move(S1, ZERO)     # S1 = out_cnt
          emitter.ori(T9, ZERO, 2)   # prev_idx = 2 (starts with edge 2 -> 0)
          emitter.move(S3, ZERO)     # curr_idx = 0

          emitter.label("gstb_clip_edge")
          # Compute prev_ptr (T0 = SP + 32 + prev_idx * 24) and curr_ptr (T1 = SP + 32 + curr_idx * 24)
          emitter.sll(T0, T9, 4); emitter.sll(T2, T9, 3); emitter.addu(T0, T0, T2); emitter.addiu(T0, T0, 32); emitter.addu(T0, SP, T0)
          emitter.sll(T1, S3, 4); emitter.sll(T2, S3, 3); emitter.addu(T1, T1, T2); emitter.addiu(T1, T1, 32); emitter.addu(T1, SP, T1)

          emitter.lwc1(F3, 8, T0) # z_prev
          emitter.lwc1(F6, 8, T1) # z_curr
          emitter.c_lt_s(F3, F29) # prev < near?
          emitter.bc1t("gstb_prev_out")
          emitter.nop
          emitter.ori(T3, ZERO, 1) # prev_in = 1
          emitter.j("gstb_chk_curr")
          emitter.nop
          emitter.label("gstb_prev_out")
          emitter.move(T3, ZERO) # prev_in = 0

          emitter.label("gstb_chk_curr")
          emitter.c_lt_s(F6, F29) # curr < near?
          emitter.bc1t("gstb_curr_out")
          emitter.nop
          emitter.ori(T4, ZERO, 1) # curr_in = 1
          emitter.j("gstb_edge_case")
          emitter.nop
          emitter.label("gstb_curr_out")
          emitter.move(T4, ZERO) # curr_in = 0

          emitter.label("gstb_edge_case")
          # If prev_in != curr_in, emit intersection point I = prev + t * (curr - prev) where t = (near - z_prev) / (z_curr - z_prev)
          emitter.beq(T3, T4, "gstb_no_isect")
          emitter.nop
          emitter.sub_s(F7, F6, F3)     # dz = z_curr - z_prev
          emitter.sub_s(F8, F29, F3)    # near - z_prev
          emitter.div_s_fpu(F8, F8, F7) # t in [0..1]

          emitter.lwc1(F1, 0, T0); emitter.lwc1(F4, 0, T1); emitter.sub_s(F4, F4, F1); emitter.mul_s(F4, F4, F8); emitter.add_s(F1, F1, F4); emitter.swc1(F1, 0, S0)    # xc
          emitter.lwc1(F2, 4, T0); emitter.lwc1(F5, 4, T1); emitter.sub_s(F5, F5, F2); emitter.mul_s(F5, F5, F8); emitter.add_s(F2, F2, F5); emitter.swc1(F2, 4, S0)    # yc
          emitter.swc1(F29, 8, S0)                                                                                                                                      # zc = near
          emitter.lwc1(F1, 12, T0); emitter.lwc1(F4, 12, T1); emitter.sub_s(F4, F4, F1); emitter.mul_s(F4, F4, F8); emitter.add_s(F1, F1, F4); emitter.swc1(F1, 12, S0) # u
          emitter.lwc1(F2, 16, T0); emitter.lwc1(F5, 16, T1); emitter.sub_s(F5, F5, F2); emitter.mul_s(F5, F5, F8); emitter.add_s(F2, F2, F5); emitter.swc1(F2, 16, S0) # v
          # Use in-front endpoint's color (or prev color) so vertex alpha/lighting stays crisp
          emitter.lw(T5, 20, T0)
          emitter.bnez(T3, "gstb_isect_col_ok")
          emitter.nop
          emitter.lw(T5, 20, T1)
          emitter.label("gstb_isect_col_ok")
          emitter.sw(T5, 20, S0)
          emitter.addiu(S0, S0, 24)
          emitter.addiu(S1, S1, 1)

          emitter.label("gstb_no_isect")
          # If curr_in == 1, emit curr vertex
          emitter.beqz(T4, "gstb_clip_next")
          emitter.nop
          emitter.lw(T5, 0, T1); emitter.sw(T5, 0, S0)
          emitter.lw(T5, 4, T1); emitter.sw(T5, 4, S0)
          emitter.lw(T5, 8, T1); emitter.sw(T5, 8, S0)
          emitter.lw(T5, 12, T1); emitter.sw(T5, 12, S0)
          emitter.lw(T5, 16, T1); emitter.sw(T5, 16, S0)
          emitter.lw(T5, 20, T1); emitter.sw(T5, 20, S0)
          emitter.addiu(S0, S0, 24)
          emitter.addiu(S1, S1, 1)

          emitter.label("gstb_clip_next")
          emitter.move(T9, S3)
          emitter.addiu(S3, S3, 1)
          emitter.sltiu(T5, S3, 3)
          emitter.bnez(T5, "gstb_clip_edge")
          emitter.nop

          emitter.sltiu(T5, S1, 3)
          emitter.bnez(T5, "gstb_tri_next")
          emitter.nop
          emitter.addiu(T0, SP, 128)
          emitter.sw(T0, 340, SP) # poly_base = poly_out
          emitter.sw(S1, 336, SP) # out_cnt (3 or 4)

          # -----------------------------------------------------------------
          # Fan Clipped/Unclipped Convex Polygon (0, fan_idx, fan_idx + 1) for fan_idx = 1 .. out_cnt - 2
          # -----------------------------------------------------------------
          emitter.label("gstb_fan_start")
          emitter.ori(T0, ZERO, 1)
          emitter.sw(T0, 332, SP) # fan_idx = 1

          emitter.label("gstb_fan_loop")
          emitter.lw(T0, 332, SP) # fan_idx
          emitter.lw(T1, 336, SP) # out_cnt
          emitter.addiu(T2, T0, 1)
          emitter.sltu(T3, T2, T1) # (fan_idx + 1) < out_cnt?
          emitter.beqz(T3, "gstb_tri_next")
          emitter.nop

          emitter.lw(S0, 340, SP) # poly_base
          # Project 3 fan vertices: v0 = poly_base + 0, v1 = poly_base + fan_idx*24, v2 = poly_base + (fan_idx+1)*24
          # Store projected {+0:xy, +4:z24, +8:q, +12:s, +16:t, +20:col} into 224..295(SP)
          3.times do |k|
            dst_off = 224 + k * 24
            if k == 0
              emitter.move(T4, S0)
            elsif k == 1
              emitter.lw(T3, 332, SP)
              emitter.sll(T4, T3, 4); emitter.sll(T5, T3, 3); emitter.addu(T4, T4, T5); emitter.addu(T4, S0, T4)
            else
              emitter.lw(T3, 332, SP); emitter.addiu(T3, T3, 1)
              emitter.sll(T4, T3, 4); emitter.sll(T5, T3, 3); emitter.addu(T4, T4, T5); emitter.addu(T4, S0, T4)
            end

            emitter.lwc1(F1, 0, T4)  # xc
            emitter.lwc1(F2, 4, T4)  # yc
            emitter.lwc1(F3, 8, T4)  # zc (>= near!)
            emitter.lwc1(F4, 12, T4) # u
            emitter.lwc1(F5, 16, T4) # v
            emitter.lw(T5, 20, T4)   # col
            emitter.sw(T5, dst_off + 20, SP)

            # Q = 1.0f / zc; S = u * Q; T = v * Q
            emitter.div_s_fpu(F6, F15, F3) # F6 = Q = 1/zc
            emitter.mul_s(F7, F4, F6)      # S = u * Q
            emitter.mul_s(F8, F5, F6)      # T = v * Q
            emitter.swc1(F6, dst_off + 8, SP)
            emitter.swc1(F7, dst_off + 12, SP)
            emitter.swc1(F8, dst_off + 16, SP)

            # focal_inv_z = focal * Q
            emitter.mul_s(F9, F28, F6)
            # x_prim = 2048 + int(xc * focal_inv_z) (since OFX = 1728 and 1728 + 320 = 2048!)
            emitter.mul_s(F10, F1, F9)
            emitter.cvt_w_s(F10, F10)
            emitter.mfc1(T6, F10)
            emitter.addiu(T6, T6, 2048)
            emitter.bgez(T6, "gstb_px_lo_#{k}"); emitter.nop; emitter.move(T6, ZERO); emitter.label("gstb_px_lo_#{k}")
            emitter.ori(T8, ZERO, 4095); emitter.slt(T9, T8, T6); emitter.beqz(T9, "gstb_px_hi_#{k}"); emitter.nop; emitter.move(T6, T8); emitter.label("gstb_px_hi_#{k}")

            # y_prim = 2048 - int(yc * focal_inv_z) (since OFY = 1824 and 1824 + 224 = 2048!)
            emitter.mul_s(F10, F2, F9)
            emitter.cvt_w_s(F10, F10)
            emitter.mfc1(T7, F10)
            emitter.ori(T8, ZERO, 2048)
            emitter.subu(T7, T8, T7)
            emitter.bgez(T7, "gstb_py_lo_#{k}"); emitter.nop; emitter.move(T7, ZERO); emitter.label("gstb_py_lo_#{k}")
            emitter.ori(T8, ZERO, 4095); emitter.slt(T9, T8, T7); emitter.beqz(T9, "gstb_py_hi_#{k}"); emitter.nop; emitter.move(T7, T8); emitter.label("gstb_py_hi_#{k}")

            emitter.sll(T6, T6, 4)
            emitter.andi(T6, T6, 0xFFFF)
            emitter.sll(T7, T7, 20)
            emitter.or_(T6, T6, T7)
            emitter.sw(T6, dst_off + 0, SP)

            # Z24 = clamp(int(z_scale * Q), 1 .. 0x00FFFFFF)
            emitter.mul_s(F10, F30, F6)
            emitter.cvt_w_s(F10, F10)
            emitter.mfc1(T6, F10)
            emitter.bgtz(T6, "gstb_pz_lo_#{k}"); emitter.nop; emitter.ori(T6, ZERO, 1); emitter.label("gstb_pz_lo_#{k}")
            emitter.li(T8, 0x00FFFFFF_u32); emitter.sltu(T9, T8, T6); emitter.beqz(T9, "gstb_pz_hi_#{k}"); emitter.nop; emitter.move(T6, T8); emitter.label("gstb_pz_hi_#{k}")
            emitter.sw(T6, dst_off + 4, SP)
          end

          # Optional backface cull (flags & 1) in 12.4 primitive coordinates
          emitter.lw(T3, 224, SP) # xy0
          emitter.lw(T4, 248, SP) # xy1
          emitter.lw(T5, 272, SP) # xy2
          emitter.andi(T9, S4, 1)
          emitter.beqz(T9, "gstb_emit_stq")
          emitter.nop
          emitter.andi(A0, T3, 0xFFFF); emitter.srl(A1, T3, 16)
          emitter.andi(V0, T4, 0xFFFF); emitter.srl(V1, T4, 16)
          emitter.subu(V0, V0, A0); emitter.subu(V1, V1, A1)
          emitter.andi(T9, T5, 0xFFFF); emitter.subu(T9, T9, A0)
          emitter.srl(A0, T5, 16); emitter.subu(A0, A0, A1)
          emitter.mult(V0, A0); emitter.mflo(V0)
          emitter.mult(V1, T9); emitter.mflo(V1)
          emitter.subu(V0, V0, V1)
          emitter.bgez(V0, "gstb_fan_next")
          emitter.nop

          # Emit 9 QWs for STQ Perspective Triangle: 3 x (ST [0x02], RGBAQ [0x01], XYZ3/XYZ2 [0x0D/0x05])
          # NOTE: On PS2 GS hardware, RGBAQ latches internal Q, and ST latches internal S,T; writing ST then RGBAQ
          # (or RGBAQ then ST) before XYZ kick latches (R,G,B,A,Q) and (S,T) for that vertex!
          emitter.label("gstb_emit_stq")
          emitter.lui(T0, 0x309E)
          emitter.sltu(T0, S5, T0)
          emitter.beqz(T0, "gstb_restore_state")
          emitter.nop

          3.times do |k|
            src_off = 224 + k * 24
            g_off = k * 48
            kick_reg = (k == 2) ? 0x05 : 0x0D
            # QW +0: ST (0x02) -> lo=S, hi=T
            emitter.lw(T0, src_off + 12, SP) # S
            emitter.lw(T1, src_off + 16, SP) # T
            emitter.ori(T2, ZERO, 0x02)
            emitter.sw(T0, g_off + 0, S5); emitter.sw(T1, g_off + 4, S5); emitter.sw(T2, g_off + 8, S5); emitter.sw(ZERO, g_off + 12, S5)
            # QW +16: RGBAQ (0x01) -> lo=col, hi=Q
            emitter.lw(T0, src_off + 20, SP) # col
            emitter.lw(T1, src_off + 8, SP)  # Q
            emitter.ori(T2, ZERO, 0x01)
            emitter.sw(T0, g_off + 16, S5); emitter.sw(T1, g_off + 20, S5); emitter.sw(T2, g_off + 24, S5); emitter.sw(ZERO, g_off + 28, S5)
            # QW +32: XYZ3 / XYZ2
            emitter.lw(T0, src_off + 0, SP) # xy
            emitter.lw(T1, src_off + 4, SP) # z24
            emitter.ori(T2, ZERO, kick_reg)
            emitter.sw(T0, g_off + 32, S5); emitter.sw(T1, g_off + 36, S5); emitter.sw(T2, g_off + 40, S5); emitter.sw(ZERO, g_off + 44, S5)
          end
          emitter.addiu(S5, S5, 144)
          emitter.addiu(S6, S6, 9)
          emitter.lw(T0, 24, SP); emitter.addiu(T0, T0, 1); emitter.sw(T0, 24, SP) # drawn_tris += 1

          emitter.label("gstb_fan_next")
          emitter.lw(T0, 332, SP)
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 332, SP)
          emitter.j("gstb_fan_loop")
          emitter.nop

          emitter.label("gstb_tri_next")
          emitter.addiu(S2, S2, 12)
          emitter.lw(T0, 20, SP)
          emitter.addiu(T0, T0, -1)
          emitter.sw(T0, 20, SP)
          emitter.bnez(T0, "gstb_tri_loop")
          emitter.nop

          # Restore GS XYOFFSET_1=(0,0), CLAMP_1=0, ZBUF_1(ZMSK=0), TEST_1=0x00050000 (4 QWs)
          emitter.label("gstb_restore_state")
          emitter.sw(ZERO, 0, S5); emitter.sw(ZERO, 4, S5); emitter.ori(T2, ZERO, 0x18); emitter.sw(T2, 8, S5); emitter.sw(ZERO, 12, S5)
          emitter.sw(ZERO, 16, S5); emitter.sw(ZERO, 20, S5); emitter.ori(T2, ZERO, 0x08); emitter.sw(T2, 24, S5); emitter.sw(ZERO, 28, S5)
          emitter.ori(T3, ZERO, 140)
          emitter.sw(T3, 32, S5); emitter.sw(ZERO, 36, S5); emitter.ori(T2, ZERO, 0x4E); emitter.sw(T2, 40, S5); emitter.sw(ZERO, 44, S5)
          emitter.lui(T3, 0x0005)
          emitter.sw(T3, 48, S5); emitter.sw(ZERO, 52, S5); emitter.ori(T2, ZERO, 0x47); emitter.sw(T2, 56, S5); emitter.sw(ZERO, 60, S5)
          emitter.addiu(S5, S5, 64)
          emitter.addiu(S6, S6, 4)

          emitter.lui(T0, 0x7000)
          emitter.sw(S5, 0x90, T0)
          emitter.lw(T1, 0x94, T0)
          emitter.addu(T1, T1, S6)
          emitter.sw(T1, 0x94, T0)

          emitter.label("gstb_exit")
          emitter.lw(V0, 24, SP)
          emitter.lw(S0, 296, SP)
          emitter.lw(S1, 300, SP)
          emitter.lw(S2, 304, SP)
          emitter.lw(S3, 308, SP)
          emitter.lw(S4, 312, SP)
          emitter.lw(S5, 316, SP)
          emitter.lw(S6, 320, SP)
          emitter.lw(S7, 324, SP)
          emitter.lw(RA, 328, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 352)

          emitter.label("gstb_ret_zero")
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
