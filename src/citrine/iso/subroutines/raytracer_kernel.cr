module Citrine
  module ISO
    class RuntimeSubroutines
      # Bare-Metal PlayStation 2 Emotion Engine R5900 + COP1 FPU Real-Time Raytracing Kernel
      # (`NativeId::RaytraceScene = 89` -> `Citrine_RaytraceScene(A0 = desc_ptr)`).
      #
      # Features:
      #   - Multi-bounce mirror/metallic reflections (0..3 bounces)
      #   - Snell's Law + Schlick Fresnel dielectric crystal glass refraction (with automatic exit bounce)
      #   - Analytic spheres (up to 16), Kay-Kajiya 3-slab AABB columns/walls (up to 8), and infinite procedural floors
      #     (Glossy Marble Checkerboard, Neon Synthwave Grid, Polished Obsidian Mirror)
      #   - Up to 4 colored Point & Directional lights with Any-Hit hard shadows, 2-ray soft penumbra shadows,
      #     translucent glass caustic shadow transmission, and fast Blinn-Phong x^32 specular highlights
      #   - PS2 hardware performance modes:
      #       0 = Full-Frame (`128x96`, `160x112`)
      #       1 = 2x Temporal Checkerboard Interleaved (`224x160` at 60 FPS)
      #       2 = 4-Way Progressive Sub-Pixel Anti-Aliased RGSS Accumulation (`320x224`)
      #   - Direct 16B-aligned `PSMCT32` (`0x80BBGGRR`) output for zero-copy DMA2 upload via `Citrine_UpdateTextureRaw`
      def self.emit_raytracer_kernel_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_RaytraceScene"
          emit_raytrace_scene(emitter)
          true
        else
          false
        end
      end

      private def self.emit_raytrace_scene(emitter : MipsEmitter)
        # Validate desc_ptr >= 0x00100000
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0)
        emitter.beqz(T1, "rtk_entry_ok")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        emitter.label("rtk_entry_ok")
        emitter.addiu(SP, SP, -288)
        emitter.sw(RA, 208, SP)
        emitter.sw(S0, 176, SP); emitter.sw(S1, 180, SP); emitter.sw(S2, 184, SP); emitter.sw(S3, 188, SP)
        emitter.sw(S4, 192, SP); emitter.sw(S5, 196, SP); emitter.sw(S6, 200, SP); emitter.sw(S7, 204, SP)
        emitter.swc1(F20, 128, SP); emitter.swc1(F21, 132, SP); emitter.swc1(F22, 136, SP); emitter.swc1(F23, 140, SP)
        emitter.swc1(F24, 144, SP); emitter.swc1(F25, 148, SP); emitter.swc1(F26, 152, SP); emitter.swc1(F27, 156, SP)
        emitter.swc1(F28, 160, SP); emitter.swc1(F29, 164, SP); emitter.swc1(F30, 168, SP); emitter.swc1(F31, 172, SP)

        # Cache descriptor words (0..48(A0)) into stack slots 212..260(SP)
        emitter.sw(A0, 212, SP)
        emitter.lw(T0, 0, A0); emitter.sw(T0, 216, SP)  # fb_ptr
        emitter.lw(S1, 4, A0); emitter.sw(S1, 220, SP)  # width
        emitter.lw(S2, 8, A0); emitter.sw(S2, 224, SP)  # height
        emitter.lw(S3, 12, A0); emitter.sw(S3, 228, SP) # mode_flags
        emitter.lw(T1, 16, A0); emitter.sw(T1, 232, SP) # frame_idx
        emitter.lw(T2, 20, A0); emitter.sw(T2, 236, SP) # sphere_count
        emitter.lw(T3, 24, A0); emitter.sw(T3, 240, SP) # spheres_ptr
        emitter.lw(T4, 28, A0); emitter.sw(T4, 244, SP) # box_count
        emitter.lw(T5, 32, A0); emitter.sw(T5, 248, SP) # boxes_ptr
        emitter.lw(T6, 36, A0); emitter.sw(T6, 252, SP) # light_count
        emitter.lw(T7, 40, A0); emitter.sw(T7, 256, SP) # lights_ptr
        emitter.lw(S0, 44, A0); emitter.sw(S0, 260, SP) # cam_floats_ptr

        emitter.move(S7, ZERO) # rays_traced = 0

        # Guard pointers and dimensions
        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, T0, T8); emitter.bnez(T9, "rtk_done"); emitter.nop
        emitter.sltu(T9, S0, T8); emitter.bnez(T9, "rtk_done"); emitter.nop
        emitter.blez(S1, "rtk_done"); emitter.nop
        emitter.blez(S2, "rtk_done"); emitter.nop

        # Compute subpixel RGSS jitter (108(SP), 112(SP)) when progressive_aa (bit 9 = 0x200) is active
        emitter.sw(ZERO, 108, SP)
        emitter.sw(ZERO, 112, SP)
        emitter.andi(T2, S3, 0x200)
        emitter.beqz(T2, "rtk_jitter_done")
        emitter.nop
        emitter.lw(T1, 232, SP)
        emitter.srl(T1, T1, 2) # advance RGSS subpixel phase every 4-frame full pass
        emitter.andi(T1, T1, 3)
        emitter.beqz(T1, "rtk_jit_0")
        emitter.nop
        emitter.ori(T2, ZERO, 1); emitter.beq(T1, T2, "rtk_jit_1"); emitter.nop
        emitter.ori(T2, ZERO, 2); emitter.beq(T1, T2, "rtk_jit_2"); emitter.nop
        # phase 3: (-0.125, +0.375)
        emitter.li(T3, 0xBE000000_u32); emitter.li(T4, 0x3EC00000_u32); emitter.j("rtk_jit_store"); emitter.nop
        emitter.label("rtk_jit_0") # (-0.375, -0.125)
        emitter.li(T3, 0xBEC00000_u32); emitter.li(T4, 0xBE000000_u32); emitter.j("rtk_jit_store"); emitter.nop
        emitter.label("rtk_jit_1") # (+0.125, -0.375)
        emitter.li(T3, 0x3E000000_u32); emitter.li(T4, 0xBEC00000_u32); emitter.j("rtk_jit_store"); emitter.nop
        emitter.label("rtk_jit_2") # (+0.375, +0.125)
        emitter.li(T3, 0x3EC00000_u32); emitter.li(T4, 0x3E000000_u32)
        emitter.label("rtk_jit_store")
        emitter.sw(T3, 108, SP)
        emitter.sw(T4, 112, SP)
        emitter.label("rtk_jitter_done")

        emitter.lw(S4, 216, SP) # fb_row_ptr = fb_ptr
        emitter.move(S6, ZERO)  # y = 0

        # =====================================================================
        # Outer Scanline Y Loop
        # =====================================================================
        emitter.label("rtk_y_loop")
        emitter.slt(T0, S6, S2)
        emitter.beqz(T0, "rtk_done")
        emitter.nop

        # row_base = ray_top_left + (y + sub_jy) * ray_step_y
        emitter.mtc1(S6, F1)
        emitter.cvt_s_w(F1, F1)
        emitter.lwc1(F2, 112, SP)
        emitter.add_s(F1, F1, F2) # fy = y + sub_jy
        emitter.lwc1(F3, 12, S0); emitter.lwc1(F4, 36, S0); emitter.mul_s(F4, F4, F1); emitter.add_s(F3, F3, F4); emitter.swc1(F3, 32, SP)
        emitter.lwc1(F3, 16, S0); emitter.lwc1(F4, 40, S0); emitter.mul_s(F4, F4, F1); emitter.add_s(F3, F3, F4); emitter.swc1(F3, 36, SP)
        emitter.lwc1(F3, 20, S0); emitter.lwc1(F4, 44, S0); emitter.mul_s(F4, F4, F1); emitter.add_s(F3, F3, F4); emitter.swc1(F3, 40, SP)

        emitter.move(S5, ZERO) # x = 0

        # =====================================================================
        # Inner Pixel X Loop
        # =====================================================================
        emitter.label("rtk_x_loop")
        emitter.slt(T0, S5, S1)
        emitter.beqz(T0, "rtk_y_next")
        emitter.nop

        # Check reconstruction skip pattern (recon_mode = S3 & 3)
        emitter.andi(T0, S3, 3)
        emitter.beqz(T0, "rtk_trace_pixel")
        emitter.nop
        emitter.lw(T1, 232, SP) # frame_idx
        emitter.ori(T2, ZERO, 1)
        emitter.bne(T0, T2, "rtk_chk_prog4")
        emitter.nop

        # recon_mode == 1: 2x Temporal Checkerboard -> trace when ((x + y + frame_idx) & 1) == 0
        emitter.addu(T3, S5, S6)
        emitter.addu(T3, T3, T1)
        emitter.andi(T3, T3, 1)
        emitter.bnez(T3, "rtk_x_next")
        emitter.nop
        emitter.j("rtk_trace_pixel")
        emitter.nop

        # recon_mode == 2: 4-Way Progressive Quad -> trace when (((x & 1) | ((y & 1) << 1)) == (frame_idx & 3))
        emitter.label("rtk_chk_prog4")
        emitter.andi(T3, S5, 1)
        emitter.andi(T4, S6, 1)
        emitter.sll(T4, T4, 1)
        emitter.or_(T3, T3, T4)
        emitter.andi(T1, T1, 3)
        emitter.bne(T3, T1, "rtk_x_next")
        emitter.nop

        # =====================================================================
        # Primary Ray Setup for Pixel (S5, S6)
        # =====================================================================
        emitter.label("rtk_trace_pixel")
        emitter.lwc1(F20, 0, S0) # ox = cam_pos.x
        emitter.lwc1(F21, 4, S0) # oy = cam_pos.y
        emitter.lwc1(F22, 8, S0) # oz = cam_pos.z

        emitter.mtc1(S5, F1)
        emitter.cvt_s_w(F1, F1)
        emitter.lwc1(F2, 108, SP)
        emitter.add_s(F1, F1, F2) # fx = x + sub_jx

        emitter.lwc1(F23, 32, SP); emitter.lwc1(F4, 24, S0); emitter.mul_s(F4, F4, F1); emitter.add_s(F23, F23, F4)
        emitter.lwc1(F24, 36, SP); emitter.lwc1(F4, 28, S0); emitter.mul_s(F4, F4, F1); emitter.add_s(F24, F24, F4)
        emitter.lwc1(F25, 40, SP); emitter.lwc1(F4, 32, S0); emitter.mul_s(F4, F4, F1); emitter.add_s(F25, F25, F4)

        # Normalize primary ray direction (F23, F24, F25)
        emitter.mul_s(F2, F23, F23)
        emitter.mul_s(F3, F24, F24); emitter.add_s(F2, F2, F3)
        emitter.mul_s(F3, F25, F25); emitter.add_s(F2, F2, F3)
        emitter.sqrt_s(F2, F2)
        emitter.lui(T0, 0x3F80); emitter.mtc1(T0, F3) # 1.0f
        emitter.div_s_fpu(F2, F3, F2)
        emitter.mul_s(F23, F23, F2)
        emitter.mul_s(F24, F24, F2)
        emitter.mul_s(F25, F25, F2)

        # Initialize throughput = (1, 1, 1), accumulated color = (0, 0, 0)
        emitter.mov_s(F26, F3)
        emitter.mov_s(F27, F3)
        emitter.mov_s(F28, F3)
        emitter.mtc1(ZERO, F29)
        emitter.mtc1(ZERO, F30)
        emitter.mtc1(ZERO, F31)

        emitter.sw(ZERO, 12, SP)  # bounce = 0
        emitter.sw(ZERO, 116, SP) # glass_extra_used = 0
        emitter.srl(T0, S3, 2)
        emitter.andi(T0, T0, 3)
        emitter.sw(T0, 16, SP) # eff_max_bounces = (mode_flags >> 2) & 3

        # =====================================================================
        # Ray Bounce Loop
        # =====================================================================
        emitter.label("rtk_bounce_loop")
        emitter.addiu(S7, S7, 1) # rays_traced += 1

        emitter.li(T0, 0x60AD78EC_u32) # 1.0e20f
        emitter.sw(T0, 44, SP)         # best_t
        emitter.sw(ZERO, 20, SP)       # hit_kind = 0 (Sky)

        # ---------------------------------------------------------------------
        # 1. Procedural Ground Plane Intersection (floor_style = (S3 >> 6) & 3)
        # ---------------------------------------------------------------------
        emitter.srl(T0, S3, 6)
        emitter.andi(T0, T0, 3)
        emitter.beqz(T0, "rtk_spheres_start")
        emitter.nop

        emitter.abs_s(F1, F24)                               # |dy|
        emitter.li(T1, 0x38D1B717_u32); emitter.mtc1(T1, F2) # 1.0e-4f
        emitter.c_lt_s(F1, F2)
        emitter.bc1t("rtk_spheres_start")
        emitter.nop

        emitter.lwc1(F3, 72, S0) # floor_y
        emitter.sub_s(F3, F3, F21)
        emitter.div_s_fpu(F3, F3, F24)                       # t_floor = (floor_y - oy) / dy
        emitter.li(T1, 0x3B03126F_u32); emitter.mtc1(T1, F4) # 0.002f
        emitter.c_lt_s(F3, F4)
        emitter.bc1t("rtk_spheres_start")
        emitter.nop
        emitter.li(T1, 0x42B40000_u32); emitter.mtc1(T1, F4) # 90.0f max floor draw distance
        emitter.c_lt_s(F4, F3)
        emitter.bc1t("rtk_spheres_start")
        emitter.nop
        emitter.swc1(F3, 44, SP)
        emitter.ori(T1, ZERO, 1)
        emitter.sw(T1, 20, SP) # hit_kind = 1 (Floor)

        # ---------------------------------------------------------------------
        # 2. Analytic Spheres Intersection (up to 16 spheres, stride 48B)
        # ---------------------------------------------------------------------
        emitter.label("rtk_spheres_start")
        emitter.lw(T1, 236, SP) # sphere_count
        emitter.blez(T1, "rtk_boxes_start")
        emitter.nop
        emitter.lw(T0, 240, SP)                              # spheres_ptr
        emitter.li(T8, 0x3B03126F_u32); emitter.mtc1(T8, F8) # 0.002f eps
        emitter.mtc1(ZERO, F0)

        emitter.label("rtk_sphere_loop")
        emitter.lwc1(F1, 0, T0); emitter.sub_s(F1, F1, F20) # ocx = cx - ox
        emitter.lwc1(F2, 4, T0); emitter.sub_s(F2, F2, F21) # ocy = cy - oy
        emitter.lwc1(F3, 8, T0); emitter.sub_s(F3, F3, F22) # ocz = cz - oz

        emitter.mul_s(F4, F1, F23)
        emitter.mul_s(F5, F2, F24); emitter.add_s(F4, F4, F5)
        emitter.mul_s(F5, F3, F25); emitter.add_s(F4, F4, F5) # b_proj = dot(oc, d)

        # Fast behind-origin reject: if b_proj < -radius, sphere cannot intersect forward ray
        emitter.lwc1(F7, 12, T0)
        emitter.neg_s(F7, F7)
        emitter.c_lt_s(F4, F7)
        emitter.bc1t("rtk_sphere_next")
        emitter.nop

        emitter.mul_s(F5, F1, F1)
        emitter.mul_s(F6, F2, F2); emitter.add_s(F5, F5, F6)
        emitter.mul_s(F6, F3, F3); emitter.add_s(F5, F5, F6) # oc_sq

        emitter.lwc1(F7, 44, T0) # r_sq
        emitter.mul_s(F6, F4, F4)
        emitter.sub_s(F6, F6, F5)
        emitter.add_s(F6, F6, F7) # disc = b_proj^2 - oc_sq + r_sq
        emitter.c_le_s(F6, F0)
        emitter.bc1t("rtk_sphere_next")
        emitter.nop

        emitter.sqrt_s(F6, F6)    # s = sqrt(disc)
        emitter.sub_s(F7, F4, F6) # t = b_proj - s
        emitter.c_lt_s(F8, F7)    # 0.002f < t ?
        emitter.bc1t("rtk_sphere_chk_best")
        emitter.nop
        emitter.add_s(F7, F4, F6) # inside sphere (glass exit): t = b_proj + s
        emitter.c_lt_s(F8, F7)
        emitter.bc1f("rtk_sphere_next")
        emitter.nop

        emitter.label("rtk_sphere_chk_best")
        emitter.lwc1(F9, 44, SP) # best_t
        emitter.c_lt_s(F7, F9)
        emitter.bc1f("rtk_sphere_next")
        emitter.nop
        emitter.swc1(F7, 44, SP)
        emitter.ori(T2, ZERO, 2)
        emitter.sw(T2, 20, SP) # hit_kind = 2 (Sphere)
        emitter.sw(T0, 24, SP) # hit_ptr

        emitter.label("rtk_sphere_next")
        emitter.addiu(T0, T0, 48)
        emitter.addiu(T1, T1, -1)
        emitter.bgtz(T1, "rtk_sphere_loop")
        emitter.nop

        # ---------------------------------------------------------------------
        # 3. Kay-Kajiya 3-Slab AABB Boxes Intersection (up to 8 boxes, stride 48B)
        # ---------------------------------------------------------------------
        emitter.label("rtk_boxes_start")
        emitter.lw(T1, 244, SP) # box_count
        emitter.blez(T1, "rtk_shade_hit")
        emitter.nop
        emitter.lw(T0, 248, SP)                               # boxes_ptr
        emitter.li(T8, 0x358637BD_u32); emitter.mtc1(T8, F12) # 1.0e-6f
        emitter.lui(T8, 0x3F80); emitter.mtc1(T8, F13)        # 1.0f
        emitter.mtc1(ZERO, F0)

        emitter.label("rtk_box_loop")
        emitter.li(T8, 0x3B03126F_u32); emitter.mtc1(T8, F10) # tmin = 0.002f
        emitter.lwc1(F11, 44, SP)                             # tmax = best_t
        emitter.move(T4, ZERO)                                # cand_face

        3.times do |axis|
          fo = F20 + axis
          fd = F23 + axis
          emitter.lwc1(F1, axis * 4, T0)      # bmin
          emitter.lwc1(F2, 12 + axis * 4, T0) # bmax
          emitter.abs_s(F3, fd)
          emitter.c_lt_s(F3, F12)
          emitter.bc1f("rtk_box_div_#{axis}")
          emitter.nop
          emitter.c_lt_s(fo, F1); emitter.bc1t("rtk_box_next"); emitter.nop
          emitter.c_lt_s(F2, fo); emitter.bc1t("rtk_box_next"); emitter.nop
          emitter.j("rtk_box_ax_ok_#{axis}")
          emitter.nop

          emitter.label("rtk_box_div_#{axis}")
          emitter.div_s_fpu(F4, F13, fd)
          emitter.sub_s(F5, F1, fo); emitter.mul_s(F5, F5, F4)
          emitter.sub_s(F6, F2, fo); emitter.mul_s(F6, F6, F4)
          emitter.ori(T5, ZERO, axis * 2)
          emitter.c_lt_s(F4, F0)
          emitter.bc1f("rtk_box_nswp_#{axis}")
          emitter.nop
          emitter.mov_s(F7, F5); emitter.mov_s(F5, F6); emitter.mov_s(F6, F7)
          emitter.ori(T5, ZERO, axis * 2 + 1)
          emitter.label("rtk_box_nswp_#{axis}")
          emitter.c_lt_s(F10, F5)
          emitter.bc1f("rtk_box_tmn_#{axis}")
          emitter.nop
          emitter.mov_s(F10, F5)
          emitter.move(T4, T5)
          emitter.label("rtk_box_tmn_#{axis}")
          emitter.c_lt_s(F6, F11)
          emitter.bc1f("rtk_box_tmx_#{axis}")
          emitter.nop
          emitter.mov_s(F11, F6)
          emitter.label("rtk_box_tmx_#{axis}")
          emitter.c_lt_s(F11, F10)
          emitter.bc1t("rtk_box_next")
          emitter.nop
          emitter.label("rtk_box_ax_ok_#{axis}")
        end

        emitter.lwc1(F1, 44, SP)
        emitter.c_lt_s(F10, F1)
        emitter.bc1f("rtk_box_next")
        emitter.nop
        emitter.swc1(F10, 44, SP)
        emitter.ori(T6, ZERO, 3)
        emitter.sw(T6, 20, SP) # hit_kind = 3 (Box)
        emitter.sw(T0, 24, SP) # hit_ptr
        emitter.sw(T4, 28, SP) # hit_box_face

        emitter.label("rtk_box_next")
        emitter.addiu(T0, T0, 48)
        emitter.addiu(T1, T1, -1)
        emitter.bgtz(T1, "rtk_box_loop")
        emitter.nop

        # =====================================================================
        # 4. Evaluate Hit / Miss Shading
        # =====================================================================
        emitter.label("rtk_shade_hit")
        emitter.lw(T0, 20, SP) # hit_kind
        emitter.bnez(T0, "rtk_hit_surface")
        emitter.nop

        # ---------------------------------------------------------------------
        # Sky Gradient + Solar Disc Miss
        # ---------------------------------------------------------------------
        emitter.mtc1(ZERO, F0)
        emitter.lui(T1, 0x3F80); emitter.mtc1(T1, F4) # 1.0f
        emitter.mov_s(F1, F24)                        # dy
        emitter.c_lt_s(F1, F0); emitter.bc1f("rtk_sky_pos"); emitter.nop; emitter.mov_s(F1, F0); emitter.label("rtk_sky_pos")
        emitter.c_lt_s(F4, F1); emitter.bc1f("rtk_sky_clmp"); emitter.nop; emitter.mov_s(F1, F4); emitter.label("rtk_sky_clmp")
        # sky_rgb = sky_horizon + t * (sky_zenith - sky_horizon)
        emitter.lwc1(F5, 60, S0); emitter.lwc1(F2, 48, S0); emitter.sub_s(F2, F2, F5); emitter.mul_s(F2, F2, F1); emitter.add_s(F5, F5, F2)
        emitter.lwc1(F6, 64, S0); emitter.lwc1(F2, 52, S0); emitter.sub_s(F2, F2, F6); emitter.mul_s(F2, F2, F1); emitter.add_s(F6, F6, F2)
        emitter.lwc1(F7, 68, S0); emitter.lwc1(F2, 56, S0); emitter.sub_s(F2, F2, F7); emitter.mul_s(F2, F2, F1); emitter.add_s(F7, F7, F2)

        # Optional Solar Disc from Light 0 when Light 0 is directional (is_dir_or_radius <= 0)
        emitter.lw(T2, 252, SP)
        emitter.blez(T2, "rtk_sky_accum")
        emitter.nop
        emitter.lw(T3, 256, SP)
        emitter.lwc1(F8, 12, T3)
        emitter.c_le_s(F8, F0)
        emitter.bc1f("rtk_sky_accum")
        emitter.nop
        emitter.lwc1(F8, 0, T3); emitter.mul_s(F8, F8, F23)
        emitter.lwc1(F9, 4, T3); emitter.mul_s(F9, F9, F24); emitter.add_s(F8, F8, F9)
        emitter.lwc1(F9, 8, T3); emitter.mul_s(F9, F9, F25); emitter.add_s(F8, F8, F9)
        emitter.c_le_s(F8, F0)
        emitter.bc1t("rtk_sky_accum")
        emitter.nop
        # sun = (dot^32) * light0_rgb
        5.times { emitter.mul_s(F8, F8, F8) }
        emitter.lwc1(F9, 16, T3); emitter.mul_s(F9, F9, F8); emitter.add_s(F5, F5, F9)
        emitter.lwc1(F9, 20, T3); emitter.mul_s(F9, F9, F8); emitter.add_s(F6, F6, F9)
        emitter.lwc1(F9, 24, T3); emitter.mul_s(F9, F9, F8); emitter.add_s(F7, F7, F9)

        emitter.label("rtk_sky_accum")
        emitter.mul_s(F5, F5, F26); emitter.add_s(F29, F29, F5)
        emitter.mul_s(F6, F6, F27); emitter.add_s(F30, F30, F6)
        emitter.mul_s(F7, F7, F28); emitter.add_s(F31, F31, F7)
        emitter.j("rtk_pack_pixel")
        emitter.nop

        # ---------------------------------------------------------------------
        # Surface Hit Position & Normal Extraction
        # ---------------------------------------------------------------------
        emitter.label("rtk_hit_surface")
        emitter.lwc1(F1, 44, SP)                                                         # best_t
        emitter.mul_s(F2, F1, F23); emitter.add_s(F2, F20, F2); emitter.swc1(F2, 48, SP) # hx
        emitter.mul_s(F3, F1, F24); emitter.add_s(F3, F21, F3); emitter.swc1(F3, 52, SP) # hy
        emitter.mul_s(F4, F1, F25); emitter.add_s(F4, F22, F4); emitter.swc1(F4, 56, SP) # hz

        emitter.ori(T1, ZERO, 1)
        emitter.beq(T0, T1, "rtk_mat_floor")
        emitter.nop
        emitter.ori(T1, ZERO, 2)
        emitter.beq(T0, T1, "rtk_mat_sphere")
        emitter.nop

        # hit_kind == 3: AABB Box
        emitter.lw(T2, 24, SP) # hit_ptr
        emitter.lw(T3, 28, SP) # hit_box_face (0..5)
        emitter.sw(ZERO, 60, SP); emitter.sw(ZERO, 64, SP); emitter.sw(ZERO, 68, SP)
        emitter.srl(T4, T3, 1) # axis 0..2
        emitter.andi(T5, T3, 1)
        emitter.li(T6, 0xBF800000_u32) # -1.0f
        emitter.beqz(T5, "rtk_box_nstore")
        emitter.nop
        emitter.lui(T6, 0x3F80) # +1.0f
        emitter.label("rtk_box_nstore")
        emitter.sll(T4, T4, 2)
        emitter.addiu(T7, SP, 60)
        emitter.addu(T7, T7, T4)
        emitter.sw(T6, 0, T7)

        emitter.lw(T6, 24, T2); emitter.sw(T6, 72, SP)  # alb_r
        emitter.lw(T6, 28, T2); emitter.sw(T6, 76, SP)  # alb_g
        emitter.lw(T6, 32, T2); emitter.sw(T6, 80, SP)  # alb_b
        emitter.lw(T6, 36, T2); emitter.sw(T6, 84, SP)  # refl
        emitter.lui(T6, 0x3F80); emitter.sw(T6, 88, SP) # emit = 1.0f
        emitter.lwc1(F5, 40, T2); emitter.cvt_w_s(F5, F5); emitter.mfc1(T6, F5); emitter.sw(T6, 92, SP)
        emitter.j("rtk_eval_material")
        emitter.nop

        # hit_kind == 2: Sphere
        emitter.label("rtk_mat_sphere")
        emitter.lw(T2, 24, SP) # hit_ptr
        emitter.lui(T6, 0x3F80); emitter.mtc1(T6, F5)
        emitter.lwc1(F6, 12, T2)                                                                                # radius
        emitter.div_s_fpu(F5, F5, F6)                                                                           # inv_r
        emitter.lwc1(F6, 0, T2); emitter.sub_s(F6, F2, F6); emitter.mul_s(F6, F6, F5); emitter.swc1(F6, 60, SP) # nx
        emitter.lwc1(F6, 4, T2); emitter.sub_s(F6, F3, F6); emitter.mul_s(F6, F6, F5); emitter.swc1(F6, 64, SP) # ny
        emitter.lwc1(F6, 8, T2); emitter.sub_s(F6, F4, F6); emitter.mul_s(F6, F6, F5); emitter.swc1(F6, 68, SP) # nz
        emitter.lw(T6, 16, T2); emitter.sw(T6, 72, SP)                                                          # alb_r
        emitter.lw(T6, 20, T2); emitter.sw(T6, 76, SP)                                                          # alb_g
        emitter.lw(T6, 24, T2); emitter.sw(T6, 80, SP)                                                          # alb_b
        emitter.lw(T6, 28, T2); emitter.sw(T6, 84, SP)                                                          # refl
        emitter.lw(T6, 32, T2); emitter.sw(T6, 88, SP)                                                          # ior_or_emit
        emitter.lwc1(F7, 40, T2); emitter.cvt_w_s(F7, F7); emitter.mfc1(T6, F7); emitter.sw(T6, 92, SP)
        emitter.j("rtk_eval_material")
        emitter.nop

        # hit_kind == 1: Procedural Floor
        emitter.label("rtk_mat_floor")
        emitter.sw(ZERO, 60, SP)
        emitter.lui(T6, 0x3F80); emitter.sw(T6, 64, SP) # ny = +1.0f
        emitter.sw(ZERO, 68, SP)
        emitter.lw(T6, 76, S0); emitter.sw(T6, 84, SP) # floor_reflectivity
        emitter.sw(ZERO, 92, SP)                       # mat_kind = 0

        emitter.srl(T3, S3, 6)
        emitter.andi(T3, T3, 3)
        emitter.ori(T4, ZERO, 2)
        emitter.beq(T3, T4, "rtk_floor_synth")
        emitter.nop
        emitter.ori(T4, ZERO, 3)
        emitter.beq(T3, T4, "rtk_floor_obsidian")
        emitter.nop

        # floor_style == 1: Glossy Marble Checkerboard
        emitter.li(T5, 0x3F59999A_u32); emitter.mtc1(T5, F5) # 0.85f tile scale
        emitter.li(T5, 0x44800000_u32); emitter.mtc1(T5, F6) # +1024.0f positive bias
        emitter.mul_s(F7, F2, F5); emitter.add_s(F7, F7, F6); emitter.cvt_w_s(F7, F7); emitter.mfc1(T5, F7)
        emitter.mul_s(F8, F4, F5); emitter.add_s(F8, F8, F6); emitter.cvt_w_s(F8, F8); emitter.mfc1(T6, F8)
        emitter.xor_(T5, T5, T6)
        emitter.andi(T5, T5, 1)
        emitter.bnez(T5, "rtk_floor_dark_tile")
        emitter.nop
        emitter.lw(T6, 80, S0); emitter.sw(T6, 72, SP)
        emitter.lw(T6, 84, S0); emitter.sw(T6, 76, SP)
        emitter.lw(T6, 88, S0); emitter.sw(T6, 80, SP)
        emitter.j("rtk_eval_material")
        emitter.nop
        emitter.label("rtk_floor_dark_tile")
        emitter.li(T6, 0x3E0F5C29_u32); emitter.sw(T6, 72, SP) # 0.14f
        emitter.li(T6, 0x3E2E147B_u32); emitter.sw(T6, 76, SP) # 0.17f
        emitter.li(T6, 0x3E6B851F_u32); emitter.sw(T6, 80, SP) # 0.23f
        emitter.j("rtk_eval_material")
        emitter.nop

        # floor_style == 2: Synthwave Neon Laser Grid
        emitter.label("rtk_floor_synth")
        emitter.li(T5, 0x3F400000_u32); emitter.mtc1(T5, F5) # 0.75f grid scale
        emitter.li(T5, 0x44800000_u32); emitter.mtc1(T5, F6) # 1024.0f
        emitter.li(T5, 0x3D8F5C29_u32); emitter.mtc1(T5, F9) # 0.07f line thickness
        emitter.mul_s(F7, F2, F5); emitter.add_s(F7, F7, F6)
        emitter.cvt_w_s(F8, F7); emitter.cvt_s_w(F8, F8); emitter.sub_s(F7, F7, F8)
        emitter.c_lt_s(F7, F9); emitter.bc1t("rtk_floor_neon_line"); emitter.nop
        emitter.mul_s(F7, F4, F5); emitter.add_s(F7, F7, F6)
        emitter.cvt_w_s(F8, F7); emitter.cvt_s_w(F8, F8); emitter.sub_s(F7, F7, F8)
        emitter.c_lt_s(F7, F9); emitter.bc1t("rtk_floor_neon_line"); emitter.nop
        emitter.li(T6, 0x3D4CCCCD_u32); emitter.sw(T6, 72, SP) # 0.05f
        emitter.li(T6, 0x3CF5C28F_u32); emitter.sw(T6, 76, SP) # 0.03f
        emitter.li(T6, 0x3DF5C28F_u32); emitter.sw(T6, 80, SP) # 0.12f
        emitter.j("rtk_eval_material")
        emitter.nop
        emitter.label("rtk_floor_neon_line")
        # Neon cyan/magenta emissive grid line!
        emitter.lw(T6, 80, S0); emitter.sw(T6, 72, SP)
        emitter.lw(T6, 84, S0); emitter.sw(T6, 76, SP)
        emitter.lw(T6, 88, S0); emitter.sw(T6, 80, SP)
        emitter.lui(T6, 0x3FC0); emitter.sw(T6, 88, SP) # 1.5f glow
        emitter.ori(T6, ZERO, 3); emitter.sw(T6, 92, SP)
        emitter.j("rtk_eval_material")
        emitter.nop

        # floor_style == 3: Polished Obsidian Mirror
        emitter.label("rtk_floor_obsidian")
        emitter.li(T6, 0x3DA3D70A_u32); emitter.sw(T6, 72, SP) # 0.08f
        emitter.li(T6, 0x3DCCCCCD_u32); emitter.sw(T6, 76, SP) # 0.10f
        emitter.li(T6, 0x3E0F5C29_u32); emitter.sw(T6, 80, SP) # 0.14f

        # =====================================================================
        # 5. Material Dispatch (Emissive / Fresnel Dielectric Glass / Lit Surface)
        # =====================================================================
        emitter.label("rtk_eval_material")
        emitter.lw(T0, 92, SP) # mat_kind_int
        emitter.ori(T1, ZERO, 3)
        emitter.bne(T0, T1, "rtk_chk_glass")
        emitter.nop

        # mat_kind == 3: Emissive Light Surface
        emitter.lwc1(F1, 88, SP) # emission_mul
        emitter.lwc1(F2, 72, SP); emitter.mul_s(F2, F2, F1); emitter.mul_s(F2, F2, F26); emitter.add_s(F29, F29, F2)
        emitter.lwc1(F2, 76, SP); emitter.mul_s(F2, F2, F1); emitter.mul_s(F2, F2, F27); emitter.add_s(F30, F30, F2)
        emitter.lwc1(F2, 80, SP); emitter.mul_s(F2, F2, F1); emitter.mul_s(F2, F2, F28); emitter.add_s(F31, F31, F2)
        emitter.j("rtk_pack_pixel")
        emitter.nop

        # ---------------------------------------------------------------------
        # mat_kind == 2: Snell's Law + Schlick Fresnel Dielectric Crystal Glass
        # ---------------------------------------------------------------------
        emitter.label("rtk_chk_glass")
        emitter.ori(T1, ZERO, 2)
        emitter.bne(T0, T1, "rtk_direct_light")
        emitter.nop

        # Grant 1 automatic extra transmission bounce so air->glass->air completes even at max_bounces=1
        emitter.lw(T2, 116, SP)
        emitter.bnez(T2, "rtk_glass_calc")
        emitter.nop
        emitter.ori(T2, ZERO, 1)
        emitter.sw(T2, 116, SP)
        emitter.lw(T3, 16, SP)
        emitter.addiu(T3, T3, 1)
        emitter.sw(T3, 16, SP)

        emitter.label("rtk_glass_calc")
        emitter.lwc1(F1, 60, SP)                       # nx
        emitter.lwc1(F2, 64, SP)                       # ny
        emitter.lwc1(F3, 68, SP)                       # nz
        emitter.lwc1(F4, 88, SP)                       # eta = 1.0 / ior (e.g. 0.658f)
        emitter.lui(T4, 0x3F80); emitter.mtc1(T4, F10) # 1.0f
        emitter.mtc1(ZERO, F0)

        # cos_i = -(d . n)
        emitter.mul_s(F5, F23, F1)
        emitter.mul_s(F6, F24, F2); emitter.add_s(F5, F5, F6)
        emitter.mul_s(F6, F25, F3); emitter.add_s(F5, F5, F6)
        emitter.neg_s(F5, F5)

        emitter.c_lt_s(F5, F0)
        emitter.bc1f("rtk_glass_entering")
        emitter.nop
        # Exiting glass -> air: flip normal, cos_i = -cos_i, eta = 1.0 / eta, tint throughput by glass color
        emitter.neg_s(F1, F1); emitter.neg_s(F2, F2); emitter.neg_s(F3, F3)
        emitter.neg_s(F5, F5)
        emitter.div_s_fpu(F4, F10, F4)
        emitter.lwc1(F6, 72, SP); emitter.mul_s(F26, F26, F6)
        emitter.lwc1(F6, 76, SP); emitter.mul_s(F27, F27, F6)
        emitter.lwc1(F6, 80, SP); emitter.mul_s(F28, F28, F6)
        emitter.j("rtk_glass_fresnel")
        emitter.nop

        emitter.label("rtk_glass_entering")
        # Add crisp outer specular glint from Light 0 on entering glass surface
        emitter.lw(T5, 252, SP)
        emitter.blez(T5, "rtk_glass_fresnel")
        emitter.nop
        emitter.lw(T6, 256, SP)
        emitter.lwc1(F6, 0, T6); emitter.lwc1(F7, 4, T6); emitter.lwc1(F8, 8, T6)
        emitter.lwc1(F9, 12, T6)
        emitter.c_le_s(F9, F0)
        emitter.bc1t("rtk_glass_l0_dir")
        emitter.nop
        emitter.lwc1(F11, 48, SP); emitter.sub_s(F6, F6, F11)
        emitter.lwc1(F11, 52, SP); emitter.sub_s(F7, F7, F11)
        emitter.lwc1(F11, 56, SP); emitter.sub_s(F8, F8, F11)
        emitter.mul_s(F11, F6, F6); emitter.mul_s(F12, F7, F7); emitter.add_s(F11, F11, F12); emitter.mul_s(F12, F8, F8); emitter.add_s(F11, F11, F12)
        emitter.sqrt_s(F11, F11); emitter.div_s_fpu(F11, F10, F11)
        emitter.mul_s(F6, F6, F11); emitter.mul_s(F7, F7, F11); emitter.mul_s(F8, F8, F11)
        emitter.label("rtk_glass_l0_dir")
        # H = normalize(L - d)
        emitter.sub_s(F6, F6, F23); emitter.sub_s(F7, F7, F24); emitter.sub_s(F8, F8, F25)
        emitter.mul_s(F11, F6, F6); emitter.mul_s(F12, F7, F7); emitter.add_s(F11, F11, F12); emitter.mul_s(F12, F8, F8); emitter.add_s(F11, F11, F12)
        emitter.sqrt_s(F11, F11); emitter.div_s_fpu(F11, F10, F11)
        emitter.mul_s(F6, F6, F11); emitter.mul_s(F7, F7, F11); emitter.mul_s(F8, F8, F11)
        emitter.mul_s(F6, F6, F1); emitter.mul_s(F7, F7, F2); emitter.add_s(F6, F6, F7); emitter.mul_s(F8, F8, F3); emitter.add_s(F6, F6, F8)
        emitter.c_le_s(F6, F0)
        emitter.bc1t("rtk_glass_fresnel")
        emitter.nop
        6.times { emitter.mul_s(F6, F6, F6) } # ndoth^64 razor glint!
        emitter.mul_s(F7, F6, F26); emitter.add_s(F29, F29, F7)
        emitter.mul_s(F7, F6, F27); emitter.add_s(F30, F30, F7)
        emitter.mul_s(F7, F6, F28); emitter.add_s(F31, F31, F7)

        emitter.label("rtk_glass_fresnel")
        # Schlick Fresnel: F = 0.045 + 0.955 * (1 - cos_i)^5
        emitter.sub_s(F6, F10, F5)
        emitter.c_lt_s(F6, F0); emitter.bc1f("rtk_gf_omc"); emitter.nop; emitter.mov_s(F6, F0); emitter.label("rtk_gf_omc")
        emitter.mul_s(F7, F6, F6)
        emitter.mul_s(F7, F7, F7)
        emitter.mul_s(F7, F7, F6)                            # omc^5
        emitter.li(T5, 0x3F747AE1_u32); emitter.mtc1(T5, F8) # 0.955f
        emitter.li(T5, 0x3D3851EC_u32); emitter.mtc1(T5, F9) # 0.045f
        emitter.mul_s(F7, F7, F8)
        emitter.add_s(F7, F7, F9) # F7 = fresnel

        # k = 1 - eta^2 * (1 - cos_i^2)
        emitter.mul_s(F8, F5, F5)
        emitter.sub_s(F8, F10, F8)
        emitter.mul_s(F9, F4, F4)
        emitter.mul_s(F8, F8, F9)
        emitter.sub_s(F8, F10, F8) # F8 = k
        emitter.c_lt_s(F8, F0)
        emitter.bc1t("rtk_glass_tir")
        emitter.nop

        # Subtle Fresnel sky rim reflection added right away
        emitter.lwc1(F11, 60, S0); emitter.mul_s(F11, F11, F7); emitter.mul_s(F11, F11, F26); emitter.add_s(F29, F29, F11)
        emitter.lwc1(F11, 64, S0); emitter.mul_s(F11, F11, F7); emitter.mul_s(F11, F11, F27); emitter.add_s(F30, F30, F11)
        emitter.lwc1(F11, 68, S0); emitter.mul_s(F11, F11, F7); emitter.mul_s(F11, F11, F28); emitter.add_s(F31, F31, F11)

        # Refracted direction: d_new = normalize(eta * d + (eta * cos_i - sqrt(k)) * n)
        emitter.sqrt_s(F8, F8)
        emitter.mul_s(F9, F4, F5)
        emitter.sub_s(F9, F9, F8) # scale_n = eta * cos_i - sqrt(k)
        emitter.mul_s(F23, F23, F4); emitter.mul_s(F11, F1, F9); emitter.add_s(F23, F23, F11)
        emitter.mul_s(F24, F24, F4); emitter.mul_s(F11, F2, F9); emitter.add_s(F24, F24, F11)
        emitter.mul_s(F25, F25, F4); emitter.mul_s(F11, F3, F9); emitter.add_s(F25, F25, F11)

        emitter.mul_s(F11, F23, F23); emitter.mul_s(F12, F24, F24); emitter.add_s(F11, F11, F12); emitter.mul_s(F12, F25, F25); emitter.add_s(F11, F11, F12)
        emitter.sqrt_s(F11, F11); emitter.div_s_fpu(F11, F10, F11)
        emitter.mul_s(F23, F23, F11); emitter.mul_s(F24, F24, F11); emitter.mul_s(F25, F25, F11)

        # Offset origin slightly INSIDE surface: o = h - 0.005f * n
        emitter.li(T5, 0x3BA3D70A_u32); emitter.mtc1(T5, F11) # 0.005f
        emitter.lwc1(F20, 48, SP); emitter.mul_s(F12, F1, F11); emitter.sub_s(F20, F20, F12)
        emitter.lwc1(F21, 52, SP); emitter.mul_s(F12, F2, F11); emitter.sub_s(F21, F21, F12)
        emitter.lwc1(F22, 56, SP); emitter.mul_s(F12, F3, F11); emitter.sub_s(F22, F22, F12)

        # Attenuate throughput by (1 - 0.5 * fresnel)
        emitter.li(T5, 0x3F000000_u32); emitter.mtc1(T5, F11)
        emitter.mul_s(F11, F11, F7); emitter.sub_s(F11, F10, F11)
        emitter.mul_s(F26, F26, F11); emitter.mul_s(F27, F27, F11); emitter.mul_s(F28, F28, F11)
        emitter.j("rtk_next_bounce_check")
        emitter.nop

        emitter.label("rtk_glass_tir")
        # Total Internal Reflection: d = d + 2 * cos_i * n, o = h + 0.005f * n
        emitter.add_s(F9, F5, F5)
        emitter.mul_s(F11, F1, F9); emitter.add_s(F23, F23, F11)
        emitter.mul_s(F11, F2, F9); emitter.add_s(F24, F24, F11)
        emitter.mul_s(F11, F3, F9); emitter.add_s(F25, F25, F11)
        emitter.li(T5, 0x3BA3D70A_u32); emitter.mtc1(T5, F11)
        emitter.lwc1(F20, 48, SP); emitter.mul_s(F12, F1, F11); emitter.add_s(F20, F20, F12)
        emitter.lwc1(F21, 52, SP); emitter.mul_s(F12, F2, F11); emitter.add_s(F21, F21, F12)
        emitter.lwc1(F22, 56, SP); emitter.mul_s(F12, F3, F11); emitter.add_s(F22, F22, F12)
        emitter.j("rtk_next_bounce_check")
        emitter.nop

        # =====================================================================
        # 6. Direct Illumination + Raytraced Shadows (Diffuse & Metallic)
        # =====================================================================
        emitter.label("rtk_direct_light")
        # Hemisphere ambient: amb = ambient_level * (0.65 + 0.35 * ny)
        emitter.lwc1(F1, 92, S0)                             # ambient_level
        emitter.lwc1(F2, 64, SP)                             # ny
        emitter.li(T0, 0x3EB33333_u32); emitter.mtc1(T0, F3) # 0.35f
        emitter.li(T0, 0x3F266666_u32); emitter.mtc1(T0, F4) # 0.65f
        emitter.mul_s(F2, F2, F3); emitter.add_s(F2, F2, F4); emitter.mul_s(F1, F1, F2)
        emitter.lwc1(F2, 72, SP); emitter.mul_s(F2, F2, F1); emitter.swc1(F2, 96, SP)  # loc_r
        emitter.lwc1(F2, 76, SP); emitter.mul_s(F2, F2, F1); emitter.swc1(F2, 100, SP) # loc_g
        emitter.lwc1(F2, 80, SP); emitter.mul_s(F2, F2, F1); emitter.swc1(F2, 104, SP) # loc_b

        emitter.lw(T0, 252, SP) # light_count
        emitter.blez(T0, "rtk_surface_reflect")
        emitter.nop
        emitter.sw(ZERO, 120, SP) # light_idx = 0

        emitter.label("rtk_light_loop")
        emitter.lw(T0, 120, SP)
        emitter.lw(T1, 252, SP)
        emitter.slt(T2, T0, T1)
        emitter.beqz(T2, "rtk_surface_reflect")
        emitter.nop

        emitter.lw(T3, 256, SP)
        emitter.sll(T4, T0, 5)   # 32B per light
        emitter.addu(T3, T3, T4) # T3 = light_ptr

        emitter.mtc1(ZERO, F0)
        emitter.lui(T4, 0x3F80); emitter.mtc1(T4, F10) # 1.0f
        emitter.lwc1(F4, 12, T3)                       # is_dir_or_radius
        emitter.c_le_s(F4, F0)
        emitter.bc1f("rtk_light_point")
        emitter.nop

        # Directional light: L = (lx, ly, lz), atten = 1.0f, max_shad_t = 60.0f
        emitter.lwc1(F1, 0, T3)
        emitter.lwc1(F2, 4, T3)
        emitter.lwc1(F3, 8, T3)
        emitter.mov_s(F5, F10)                                  # atten = 1.0f
        emitter.li(T4, 0x42700000_u32); emitter.sw(T4, 124, SP) # 60.0f
        emitter.j("rtk_light_ndotl")
        emitter.nop

        # Point light: to_l = L_pos - hit_pos
        emitter.label("rtk_light_point")
        emitter.lwc1(F1, 0, T3); emitter.lwc1(F6, 48, SP); emitter.sub_s(F1, F1, F6)
        emitter.lwc1(F2, 4, T3); emitter.lwc1(F6, 52, SP); emitter.sub_s(F2, F2, F6)
        emitter.lwc1(F3, 8, T3); emitter.lwc1(F6, 56, SP); emitter.sub_s(F3, F3, F6)
        emitter.mul_s(F6, F1, F1)
        emitter.mul_s(F7, F2, F2); emitter.add_s(F6, F6, F7)
        emitter.mul_s(F7, F3, F3); emitter.add_s(F6, F6, F7) # dist_sq
        emitter.lwc1(F7, 28, T3)                             # inv_radius_sq
        emitter.mul_s(F7, F6, F7)
        emitter.sub_s(F5, F10, F7) # 1.0 - (d/r)^2
        emitter.c_le_s(F5, F0)
        emitter.bc1t("rtk_light_next")
        emitter.nop
        emitter.mul_s(F5, F5, F5) # smooth quadratic window atten = (1 - (d/r)^2)^2
        emitter.sqrt_s(F6, F6)    # dist
        emitter.div_s_fpu(F7, F10, F6)
        emitter.mul_s(F1, F1, F7)
        emitter.mul_s(F2, F2, F7)
        emitter.mul_s(F3, F3, F7)
        emitter.li(T4, 0x3CA3D70A_u32); emitter.mtc1(T4, F7) # 0.02f
        emitter.sub_s(F6, F6, F7)
        emitter.swc1(F6, 124, SP) # max_shad_t

        emitter.label("rtk_light_ndotl")
        emitter.lwc1(F6, 60, SP); emitter.mul_s(F7, F1, F6)
        emitter.lwc1(F6, 64, SP); emitter.mul_s(F8, F2, F6); emitter.add_s(F7, F7, F8)
        emitter.lwc1(F6, 68, SP); emitter.mul_s(F8, F3, F6); emitter.add_s(F7, F7, F8) # F7 = ndotl
        emitter.c_le_s(F7, F0)
        emitter.bc1t("rtk_light_next")
        emitter.nop

        # F14 = vis = 1.0f, preserve L=(F15,F16,F17), atten=F18, ndotl=F19 across shadow test
        emitter.mov_s(F14, F10)
        emitter.mov_s(F15, F1); emitter.mov_s(F16, F2); emitter.mov_s(F17, F3)
        emitter.mov_s(F18, F5); emitter.mov_s(F19, F7)

        emitter.srl(T4, S3, 4)
        emitter.andi(T4, T4, 3) # shadow_mode (0=Off, 1=KeyLight Primary, 2=AllLights)
        emitter.beqz(T4, "rtk_shade_apply")
        emitter.nop
        # Skip secondary-bounce shadow rays (bounce > 0) for massive PS2 speedup with crisp primary shadows
        emitter.lw(T5, 12, SP)
        emitter.bnez(T5, "rtk_shade_apply")
        emitter.nop
        emitter.ori(T5, ZERO, 2)
        emitter.beq(T4, T5, "rtk_cast_shadow")
        emitter.nop
        emitter.bnez(T0, "rtk_shade_apply") # shadow_mode == 1 casts shadows for primary key light (idx 0)
        emitter.nop
        emitter.label("rtk_cast_shadow")

        # Shadow Ray Origin in F1, F2, F3 = h + 0.006f * n
        emitter.addiu(S7, S7, 1)                             # rays_traced += 1
        emitter.li(T5, 0x3BC49BA6_u32); emitter.mtc1(T5, F4) # 0.006f
        emitter.lwc1(F1, 48, SP); emitter.lwc1(F6, 60, SP); emitter.mul_s(F6, F6, F4); emitter.add_s(F1, F1, F6)
        emitter.lwc1(F2, 52, SP); emitter.lwc1(F6, 64, SP); emitter.mul_s(F6, F6, F4); emitter.add_s(F2, F2, F6)
        emitter.lwc1(F3, 56, SP); emitter.lwc1(F6, 68, SP); emitter.mul_s(F6, F6, F4); emitter.add_s(F3, F3, F6)
        emitter.lwc1(F9, 124, SP)                            # max_shad_t
        emitter.li(T5, 0x3B03126F_u32); emitter.mtc1(T5, F8) # 0.002f

        # Shadow Any-Hit vs Spheres
        emitter.lw(T5, 236, SP)
        emitter.blez(T5, "rtk_shad_boxes")
        emitter.nop
        emitter.lw(T6, 240, SP)
        emitter.label("rtk_shad_sph_loop")
        emitter.lwc1(F4, 40, T6); emitter.cvt_w_s(F4, F4); emitter.mfc1(T7, F4)
        emitter.ori(T8, ZERO, 3)
        emitter.beq(T7, T8, "rtk_shad_sph_nx") # emissive spheres don't cast shadows
        emitter.nop
        emitter.lwc1(F4, 0, T6); emitter.sub_s(F4, F4, F1)
        emitter.lwc1(F5, 4, T6); emitter.sub_s(F5, F5, F2)
        emitter.lwc1(F6, 8, T6); emitter.sub_s(F6, F6, F3)
        emitter.mul_s(F7, F4, F15)
        emitter.mul_s(F11, F5, F16); emitter.add_s(F7, F7, F11)
        emitter.mul_s(F11, F6, F17); emitter.add_s(F7, F7, F11) # b_proj
        emitter.c_le_s(F7, F0)
        emitter.bc1t("rtk_shad_sph_nx")
        emitter.nop
        emitter.mul_s(F4, F4, F4); emitter.mul_s(F5, F5, F5); emitter.add_s(F4, F4, F5); emitter.mul_s(F6, F6, F6); emitter.add_s(F4, F4, F6)
        emitter.lwc1(F5, 44, T6) # r_sq
        emitter.mul_s(F6, F7, F7); emitter.sub_s(F6, F6, F4); emitter.add_s(F6, F6, F5)
        emitter.c_le_s(F6, F0)
        emitter.bc1t("rtk_shad_sph_nx")
        emitter.nop
        emitter.sqrt_s(F6, F6)
        emitter.sub_s(F7, F7, F6)
        emitter.c_lt_s(F8, F7); emitter.bc1f("rtk_shad_sph_nx"); emitter.nop
        emitter.c_lt_s(F7, F9); emitter.bc1f("rtk_shad_sph_nx"); emitter.nop

        # Hit sphere occluder! Glass (T7 == 2) transmits 0.52f caustic light; opaque blocks completely!
        emitter.ori(T8, ZERO, 2)
        emitter.beq(T7, T8, "rtk_shad_glass")
        emitter.nop
        emitter.j("rtk_light_next") # vis = 0 -> completely shadowed, skip remaining math!
        emitter.nop
        emitter.label("rtk_shad_glass")
        emitter.li(T8, 0x3F051EB8_u32); emitter.mtc1(T8, F11) # 0.52f translucent caustic shadow!
        emitter.mul_s(F14, F14, F11)

        emitter.label("rtk_shad_sph_nx")
        emitter.addiu(T6, T6, 48)
        emitter.addiu(T5, T5, -1)
        emitter.bgtz(T5, "rtk_shad_sph_loop")
        emitter.nop

        # Shadow Any-Hit vs AABB Boxes
        emitter.label("rtk_shad_boxes")
        emitter.lw(T5, 244, SP)
        emitter.blez(T5, "rtk_shade_apply")
        emitter.nop
        emitter.lw(T6, 248, SP)
        emitter.li(T8, 0x358637BD_u32); emitter.mtc1(T8, F12) # 1.0e-6f

        emitter.label("rtk_shad_box_loop")
        emitter.lwc1(F4, 40, T6); emitter.cvt_w_s(F4, F4); emitter.mfc1(T7, F4)
        emitter.ori(T8, ZERO, 3)
        emitter.beq(T7, T8, "rtk_shad_box_nx")
        emitter.nop
        emitter.mov_s(F10, F8) # tmin = 0.002f
        emitter.mov_s(F11, F9) # tmax = max_shad_t

        3.times do |axis|
          fo = F1 + axis
          fd = F15 + axis
          emitter.lwc1(F4, axis * 4, T6)
          emitter.lwc1(F5, 12 + axis * 4, T6)
          emitter.abs_s(F6, fd)
          emitter.c_lt_s(F6, F12)
          emitter.bc1f("rtk_sbd_#{axis}")
          emitter.nop
          emitter.c_lt_s(fo, F4); emitter.bc1t("rtk_shad_box_nx"); emitter.nop
          emitter.c_lt_s(F5, fo); emitter.bc1t("rtk_shad_box_nx"); emitter.nop
          emitter.j("rtk_sbok_#{axis}")
          emitter.nop
          emitter.label("rtk_sbd_#{axis}")
          emitter.lui(T8, 0x3F80); emitter.mtc1(T8, F7)
          emitter.div_s_fpu(F7, F7, fd)
          emitter.sub_s(F4, F4, fo); emitter.mul_s(F4, F4, F7)
          emitter.sub_s(F5, F5, fo); emitter.mul_s(F5, F5, F7)
          emitter.c_lt_s(F7, F0)
          emitter.bc1f("rtk_sbns_#{axis}")
          emitter.nop
          emitter.mov_s(F6, F4); emitter.mov_s(F4, F5); emitter.mov_s(F5, F6)
          emitter.label("rtk_sbns_#{axis}")
          emitter.c_lt_s(F10, F4); emitter.bc1f("rtk_sbtm_#{axis}"); emitter.nop; emitter.mov_s(F10, F4); emitter.label("rtk_sbtm_#{axis}")
          emitter.c_lt_s(F5, F11); emitter.bc1f("rtk_sbtx_#{axis}"); emitter.nop; emitter.mov_s(F11, F5); emitter.label("rtk_sbtx_#{axis}")
          emitter.c_lt_s(F11, F10); emitter.bc1t("rtk_shad_box_nx"); emitter.nop
          emitter.label("rtk_sbok_#{axis}")
        end
        # Occluded by box!
        emitter.j("rtk_light_next")
        emitter.nop

        emitter.label("rtk_shad_box_nx")
        emitter.addiu(T6, T6, 48)
        emitter.addiu(T5, T5, -1)
        emitter.bgtz(T5, "rtk_shad_box_loop")
        emitter.nop

        # Apply Diffuse + Blinn-Phong x^32 Specular for Light T3
        emitter.label("rtk_shade_apply")
        emitter.lw(T0, 120, SP)
        emitter.lw(T3, 256, SP)
        emitter.sll(T4, T0, 5)
        emitter.addu(T3, T3, T4)

        emitter.mul_s(F4, F18, F14) # eff_atten = atten * vis
        emitter.mul_s(F5, F4, F19)  # diff_k = eff_atten * ndotl

        # H = normalize(L - d)
        emitter.sub_s(F6, F15, F23)
        emitter.sub_s(F7, F16, F24)
        emitter.sub_s(F8, F17, F25)
        emitter.mul_s(F9, F6, F6)
        emitter.mul_s(F11, F7, F7); emitter.add_s(F9, F9, F11)
        emitter.mul_s(F11, F8, F8); emitter.add_s(F9, F9, F11)
        emitter.sqrt_s(F9, F9)
        emitter.lui(T4, 0x3F80); emitter.mtc1(T4, F10)
        emitter.div_s_fpu(F9, F10, F9)
        emitter.mul_s(F6, F6, F9); emitter.mul_s(F7, F7, F9); emitter.mul_s(F8, F8, F9)
        emitter.lwc1(F11, 60, SP); emitter.mul_s(F6, F6, F11)
        emitter.lwc1(F11, 64, SP); emitter.mul_s(F7, F7, F11); emitter.add_s(F6, F6, F7)
        emitter.lwc1(F11, 68, SP); emitter.mul_s(F8, F8, F11); emitter.add_s(F6, F6, F8) # ndoth
        emitter.mtc1(ZERO, F0)
        emitter.c_le_s(F6, F0)
        emitter.bc1f("rtk_spec_pow")
        emitter.nop
        emitter.mov_s(F6, F0)
        emitter.j("rtk_spec_ready")
        emitter.nop
        emitter.label("rtk_spec_pow")
        5.times { emitter.mul_s(F6, F6, F6) } # ndoth^32
        emitter.mul_s(F6, F6, F4)
        emitter.li(T4, 0x3F266666_u32); emitter.mtc1(T4, F7) # 0.65f spec intensity
        emitter.mul_s(F6, F6, F7)
        emitter.label("rtk_spec_ready")

        # loc_rgb += (alb_rgb * diff_k + spec) * light_rgb
        emitter.lwc1(F1, 16, T3) # lr
        emitter.lwc1(F2, 72, SP); emitter.mul_s(F2, F2, F5); emitter.add_s(F2, F2, F6); emitter.mul_s(F2, F2, F1)
        emitter.lwc1(F3, 96, SP); emitter.add_s(F3, F3, F2); emitter.swc1(F3, 96, SP)

        emitter.lwc1(F1, 20, T3) # lg
        emitter.lwc1(F2, 76, SP); emitter.mul_s(F2, F2, F5); emitter.add_s(F2, F2, F6); emitter.mul_s(F2, F2, F1)
        emitter.lwc1(F3, 100, SP); emitter.add_s(F3, F3, F2); emitter.swc1(F3, 100, SP)

        emitter.lwc1(F1, 24, T3) # lb
        emitter.lwc1(F2, 80, SP); emitter.mul_s(F2, F2, F5); emitter.add_s(F2, F2, F6); emitter.mul_s(F2, F2, F1)
        emitter.lwc1(F3, 104, SP); emitter.add_s(F3, F3, F2); emitter.swc1(F3, 104, SP)

        emitter.label("rtk_light_next")
        emitter.lw(T0, 120, SP)
        emitter.addiu(T0, T0, 1)
        emitter.sw(T0, 120, SP)
        emitter.j("rtk_light_loop")
        emitter.nop

        # =====================================================================
        # 7. Distance Haze Blend & Mirror / Metallic Reflection Bounce
        # =====================================================================
        emitter.label("rtk_surface_reflect")
        # Distance atmospheric blend on distant floor hits so horizon melts seamlessly into sky
        emitter.lw(T0, 20, SP)
        emitter.ori(T1, ZERO, 1)
        emitter.bne(T0, T1, "rtk_chk_refl_bounce")
        emitter.nop
        emitter.lwc1(F1, 44, SP)                             # best_t
        emitter.li(T2, 0x3C8F5C29_u32); emitter.mtc1(T2, F2) # 0.0175f
        emitter.mul_s(F1, F1, F2)
        emitter.lui(T2, 0x3F80); emitter.mtc1(T2, F3)
        emitter.c_lt_s(F3, F1); emitter.bc1f("rtk_fhaze_ok"); emitter.nop; emitter.mov_s(F1, F3); emitter.label("rtk_fhaze_ok")
        emitter.lwc1(F4, 96, SP); emitter.lwc1(F5, 60, S0); emitter.sub_s(F5, F5, F4); emitter.mul_s(F5, F5, F1); emitter.add_s(F4, F4, F5); emitter.swc1(F4, 96, SP)
        emitter.lwc1(F4, 100, SP); emitter.lwc1(F5, 64, S0); emitter.sub_s(F5, F5, F4); emitter.mul_s(F5, F5, F1); emitter.add_s(F4, F4, F5); emitter.swc1(F4, 100, SP)
        emitter.lwc1(F4, 104, SP); emitter.lwc1(F5, 68, S0); emitter.sub_s(F5, F5, F4); emitter.mul_s(F5, F5, F1); emitter.add_s(F4, F4, F5); emitter.swc1(F4, 104, SP)

        emitter.label("rtk_chk_refl_bounce")
        emitter.lwc1(F1, 84, SP) # refl
        emitter.lw(T0, 12, SP)   # bounce
        emitter.lw(T1, 16, SP)   # eff_max_bounces
        emitter.slt(T2, T0, T1)
        emitter.beqz(T2, "rtk_terminal_lit")
        emitter.nop
        emitter.li(T3, 0x3CA3D70A_u32); emitter.mtc1(T3, F2) # 0.02f
        emitter.c_lt_s(F2, F1)
        emitter.bc1f("rtk_terminal_lit")
        emitter.nop

        # Non-reflected portion: acc += throughput * (1 - refl) * loc_rgb
        emitter.lui(T3, 0x3F80); emitter.mtc1(T3, F3)
        emitter.sub_s(F4, F3, F1) # 1 - refl
        emitter.lwc1(F5, 96, SP); emitter.mul_s(F5, F5, F4); emitter.mul_s(F5, F5, F26); emitter.add_s(F29, F29, F5)
        emitter.lwc1(F5, 100, SP); emitter.mul_s(F5, F5, F4); emitter.mul_s(F5, F5, F27); emitter.add_s(F30, F30, F5)
        emitter.lwc1(F5, 104, SP); emitter.mul_s(F5, F5, F4); emitter.mul_s(F5, F5, F28); emitter.add_s(F31, F31, F5)

        # Update throughput *= refl (and colored metal tint when mat_kind == 1)
        emitter.mul_s(F26, F26, F1)
        emitter.mul_s(F27, F27, F1)
        emitter.mul_s(F28, F28, F1)
        emitter.lw(T4, 92, SP)
        emitter.ori(T5, ZERO, 1)
        emitter.bne(T4, T5, "rtk_refl_ray")
        emitter.nop
        emitter.li(T5, 0x3EB33333_u32); emitter.mtc1(T5, F4) # 0.35f
        emitter.li(T5, 0x3F266666_u32); emitter.mtc1(T5, F5) # 0.65f
        emitter.lwc1(F6, 72, SP); emitter.mul_s(F6, F6, F5); emitter.add_s(F6, F6, F4); emitter.mul_s(F26, F26, F6)
        emitter.lwc1(F6, 76, SP); emitter.mul_s(F6, F6, F5); emitter.add_s(F6, F6, F4); emitter.mul_s(F27, F27, F6)
        emitter.lwc1(F6, 80, SP); emitter.mul_s(F6, F6, F5); emitter.add_s(F6, F6, F4); emitter.mul_s(F28, F28, F6)

        emitter.label("rtk_refl_ray")
        # d = d - 2 * (d . n) * n, o = h + 0.005f * n
        emitter.lwc1(F4, 60, SP); emitter.lwc1(F5, 64, SP); emitter.lwc1(F6, 68, SP)
        emitter.mul_s(F7, F23, F4)
        emitter.mul_s(F8, F24, F5); emitter.add_s(F7, F7, F8)
        emitter.mul_s(F8, F25, F6); emitter.add_s(F7, F7, F8)
        emitter.add_s(F7, F7, F7) # 2 * (d . n)
        emitter.mul_s(F8, F4, F7); emitter.sub_s(F23, F23, F8)
        emitter.mul_s(F8, F5, F7); emitter.sub_s(F24, F24, F8)
        emitter.mul_s(F8, F6, F7); emitter.sub_s(F25, F25, F8)

        emitter.li(T5, 0x3BA3D70A_u32); emitter.mtc1(T5, F7) # 0.005f
        emitter.lwc1(F20, 48, SP); emitter.mul_s(F8, F4, F7); emitter.add_s(F20, F20, F8)
        emitter.lwc1(F21, 52, SP); emitter.mul_s(F8, F5, F7); emitter.add_s(F21, F21, F8)
        emitter.lwc1(F22, 56, SP); emitter.mul_s(F8, F6, F7); emitter.add_s(F22, F22, F8)

        emitter.label("rtk_next_bounce_check")
        emitter.lw(T0, 12, SP)
        emitter.addiu(T0, T0, 1)
        emitter.sw(T0, 12, SP)
        emitter.lw(T1, 16, SP)
        emitter.slt(T2, T1, T0) # eff_max_bounces < next_bounce ?
        emitter.beqz(T2, "rtk_bounce_loop")
        emitter.nop
        emitter.j("rtk_pack_pixel")
        emitter.nop

        emitter.label("rtk_terminal_lit")
        emitter.lwc1(F5, 96, SP); emitter.mul_s(F5, F5, F26); emitter.add_s(F29, F29, F5)
        emitter.lwc1(F5, 100, SP); emitter.mul_s(F5, F5, F27); emitter.add_s(F30, F30, F5)
        emitter.lwc1(F5, 104, SP); emitter.mul_s(F5, F5, F28); emitter.add_s(F31, F31, F5)

        # =====================================================================
        # 8. Soft Highlight Shoulder + PSMCT32 Pack (`0x80BBGGRR`) & Reconstruction
        # =====================================================================
        emitter.label("rtk_pack_pixel")
        emitter.mtc1(ZERO, F0)
        emitter.li(T0, 0x3E4CCCCD_u32); emitter.mtc1(T0, F4) # 0.20f shoulder
        emitter.lui(T0, 0x3F80); emitter.mtc1(T0, F5)        # 1.0f
        emitter.li(T0, 0x437F0000_u32); emitter.mtc1(T0, F6) # 255.0f

        # Tone-map channel helper: ch_u8 = clamp(int(255.0 * (c * (1 + 0.12*c) / (1 + 0.20*c))), 0, 255)
        [{F29, T1, "r"}, {F30, T2, "g"}, {F31, T3, "b"}].each do |(fch, greg, tag)|
          emitter.c_lt_s(fch, F0)
          emitter.bc1f("rtk_pos_#{tag}")
          emitter.nop
          emitter.move(greg, ZERO)
          emitter.j("rtk_clmp_#{tag}")
          emitter.nop
          emitter.label("rtk_pos_#{tag}")
          emitter.mul_s(F7, fch, F4)
          emitter.add_s(F7, F7, F5)
          emitter.div_s_fpu(F7, fch, F7)
          emitter.sqrt_s(F8, F7) # blend 50% linear + 50% gamma-2.0 sqrt for rich PS2 CRT contrast!
          emitter.add_s(F7, F7, F8)
          emitter.li(T8, 0x42FF0000_u32); emitter.mtc1(T8, F9) # 127.5f
          emitter.mul_s(F7, F7, F9)
          emitter.cvt_w_s(F7, F7)
          emitter.mfc1(greg, F7)
          emitter.slti(T9, greg, 256)
          emitter.bnez(T9, "rtk_clmp_#{tag}")
          emitter.nop
          emitter.ori(greg, ZERO, 255)
          emitter.label("rtk_clmp_#{tag}")
        end

        emitter.sll(T4, S5, 2)
        emitter.addu(T5, S4, T4) # dst_ptr = fb_row_ptr + x * 4

        # Check progressive_aa 50/50 temporal supersample blend (bit 9 = 0x200 when bit 8 first_frame_fill == 0)
        emitter.andi(T6, S3, 0x300)
        emitter.ori(T7, ZERO, 0x200)
        emitter.bne(T6, T7, "rtk_pack_word")
        emitter.nop
        emitter.lw(T8, 0, T5)
        emitter.andi(T9, T8, 0xFF); emitter.addu(T1, T1, T9); emitter.srl(T1, T1, 1)
        emitter.srl(T9, T8, 8); emitter.andi(T9, T9, 0xFF); emitter.addu(T2, T2, T9); emitter.srl(T2, T2, 1)
        emitter.srl(T9, T8, 16); emitter.andi(T9, T9, 0xFF); emitter.addu(T3, T3, T9); emitter.srl(T3, T3, 1)

        emitter.label("rtk_pack_word")
        emitter.sll(T2, T2, 8)
        emitter.sll(T3, T3, 16)
        emitter.lui(T8, 0x8000) # PS2 GS 100% opaque alpha = 0x80
        emitter.or_(T8, T8, T1)
        emitter.or_(T8, T8, T2)
        emitter.or_(T8, T8, T3)
        emitter.sw(T8, 0, T5)

        # First-frame / fast-motion neighbor fill (bit 8 = 0x100) so checkerboard/quad modes never show stale holes
        emitter.andi(T6, S3, 0x100)
        emitter.beqz(T6, "rtk_x_next")
        emitter.nop
        emitter.andi(T6, S3, 3)
        emitter.beqz(T6, "rtk_x_next")
        emitter.nop

        # Horizontal partner x ^ 1
        emitter.xori(T7, S5, 1)
        emitter.slt(T9, T7, S1)
        emitter.beqz(T9, "rtk_fill_quad_y")
        emitter.nop
        emitter.sll(T7, T7, 2)
        emitter.addu(T7, S4, T7)
        emitter.sw(T8, 0, T7)

        emitter.label("rtk_fill_quad_y")
        emitter.ori(T9, ZERO, 2)
        emitter.bne(T6, T9, "rtk_x_next")
        emitter.nop
        # Vertical partner y ^ 1 for 4-way progressive quad
        emitter.xori(T7, S6, 1)
        emitter.slt(T9, T7, S2)
        emitter.beqz(T9, "rtk_x_next")
        emitter.nop
        emitter.multu(T7, S1)
        emitter.mflo(T7)
        emitter.sll(T7, T7, 2)
        emitter.lw(T9, 216, SP)
        emitter.addu(T7, T9, T7)
        emitter.addu(T9, T7, T4)
        emitter.sw(T8, 0, T9)
        emitter.xori(T6, S5, 1)
        emitter.slt(T9, T6, S1)
        emitter.beqz(T9, "rtk_x_next")
        emitter.nop
        emitter.sll(T6, T6, 2)
        emitter.addu(T7, T7, T6)
        emitter.sw(T8, 0, T7)

        emitter.label("rtk_x_next")
        emitter.addiu(S5, S5, 1)
        emitter.j("rtk_x_loop")
        emitter.nop

        emitter.label("rtk_y_next")
        emitter.sll(T0, S1, 2)
        emitter.addu(S4, S4, T0) # fb_row_ptr += width * 4
        emitter.addiu(S6, S6, 1)
        emitter.j("rtk_y_loop")
        emitter.nop

        emitter.label("rtk_done")
        emitter.lw(T0, 212, SP)
        emitter.sw(S7, 48, T0) # desc[12] = out_rays_traced
        emitter.move(V0, S7)

        emitter.lwc1(F20, 128, SP); emitter.lwc1(F21, 132, SP); emitter.lwc1(F22, 136, SP); emitter.lwc1(F23, 140, SP)
        emitter.lwc1(F24, 144, SP); emitter.lwc1(F25, 148, SP); emitter.lwc1(F26, 152, SP); emitter.lwc1(F27, 156, SP)
        emitter.lwc1(F28, 160, SP); emitter.lwc1(F29, 164, SP); emitter.lwc1(F30, 168, SP); emitter.lwc1(F31, 172, SP)
        emitter.lw(S0, 176, SP); emitter.lw(S1, 180, SP); emitter.lw(S2, 184, SP); emitter.lw(S3, 188, SP)
        emitter.lw(S4, 192, SP); emitter.lw(S5, 196, SP); emitter.lw(S6, 200, SP); emitter.lw(S7, 204, SP)
        emitter.lw(RA, 208, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 288)
      end
    end
  end
end
