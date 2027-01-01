module Citrine
  module ISO
    class RuntimeSubroutines
      # PlayStation 2 Emotion Engine R5900 + COP1 FPU Multi-Light 3D Shading & Culling Kernel
      # (`NativeId::ShadeMeshLights = 88` -> `Citrine_ShadeMeshLights(A0 = rig_desc_ptr, A1 = target_desc_ptr)`).
      #
      # Features:
      #   - Up to 64 simultaneous custom colored lights (`Directional`, `Point`, `Spot`) + `Hemisphere` sky/ground ambient
      #   - Per-submesh World-AABB vs Light-Sphere coarse culling into a 256B stack pointer list (returns active light count)
      #   - 5 Shading Modes:
      #       0 = Realtime (All active lights + view-dependent Blinn-Phong x^16 specular)
      #       1 = Hybrid (Starts from pre-baked `baked_rgb` static lightmap/cast-shadows + dynamic-only lights)
      #       2 = CelToon (3-band quantized cel diffuse + sharp toon specular highlight across all active lights)
      #       3 = Heatmap (False-color overlapping light-volume density diagnostic)
      #       4 = BakedCopy (Fast R5900 copy from linear `baked_rgb` float buffer into `Mesh#colors`)
      #   - Authentic PS2 GS `MODULATE` 1.65x overbright highlight headroom (`0..420` for textured meshes, `0..255` untextured)
      def self.emit_lighting_kernel_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_ShadeMeshLights"
          emit_shade_mesh_lights(emitter)
          true
        else
          false
        end
      end

      private def self.emit_shade_mesh_lights(emitter : MipsEmitter)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0); emitter.bnez(T1, "ltk_ret_zero"); emitter.nop
        emitter.sltu(T1, A1, T0); emitter.bnez(T1, "ltk_ret_zero"); emitter.nop
        emitter.j("ltk_entry")
        emitter.nop

        emitter.label("ltk_ret_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        # Stack Frame (464 bytes, 16B-aligned):
        #   0..255(SP)   : culled light pointers (64 x 4B)
        #   256..299(SP) : per-vertex/cached scratch:
        #     256(SP) = active_count, 260(SP) = mode, 264(SP) = rig_floats_ptr, 268(SP) = target_floats_ptr
        #     272(SP) = vtx_count, 276(SP) = verts_ptr, 280(SP) = norms_ptr, 284(SP) = colors_ptr
        #     288(SP) = baked_ptr, 292(SP) = max_color_int, 296(SP) = wnx, 300(SP) = wny, 304(SP) = wnz
        #     308(SP) = vx_view, 312(SP) = vy_view, 316(SP) = vz_view, 320(SP) = wx, 324(SP) = wy, 328(SP) = wz
        #   336..383(SP) : saved F20..F31 (12 x 4B)
        #   384..415(SP) : saved S0..S7 (8 x 4B)
        #   416(SP)      : saved RA
        emitter.label("ltk_entry")
        emitter.addiu(SP, SP, -464)
        emitter.sw(RA, 416, SP)
        emitter.sw(S0, 384, SP); emitter.sw(S1, 388, SP); emitter.sw(S2, 392, SP); emitter.sw(S3, 396, SP)
        emitter.sw(S4, 400, SP); emitter.sw(S5, 404, SP); emitter.sw(S6, 408, SP); emitter.sw(S7, 412, SP)
        emitter.swc1(F20, 336, SP); emitter.swc1(F21, 340, SP); emitter.swc1(F22, 344, SP); emitter.swc1(F23, 348, SP)
        emitter.swc1(F24, 352, SP); emitter.swc1(F25, 356, SP); emitter.swc1(F26, 360, SP); emitter.swc1(F27, 364, SP)
        emitter.swc1(F28, 368, SP); emitter.swc1(F29, 372, SP); emitter.swc1(F30, 376, SP); emitter.swc1(F31, 380, SP)

        emitter.move(S0, A0)   # rig_desc_ptr
        emitter.move(S1, A1)   # target_desc_ptr
        emitter.move(S7, ZERO) # active_count = 0

        emitter.lw(T0, 0, S1); emitter.sw(T0, 272, SP) # vtx_count
        emitter.blez(T0, "ltk_done"); emitter.nop
        emitter.lw(T1, 4, S1); emitter.sw(T1, 276, SP)  # verts_ptr
        emitter.lw(T2, 8, S1); emitter.sw(T2, 280, SP)  # norms_ptr
        emitter.lw(T3, 12, S1); emitter.sw(T3, 284, SP) # colors_ptr
        emitter.lw(T4, 16, S1); emitter.sw(T4, 288, SP) # baked_ptr
        emitter.lw(T5, 20, S1)                          # is_textured
        emitter.lw(T6, 24, S1); emitter.sw(T6, 268, SP) # target_floats_ptr

        emitter.lw(S2, 8, S0); emitter.sw(S2, 260, SP)  # mode (0..5)
        emitter.lw(S3, 12, S0); emitter.sw(S3, 264, SP) # rig_floats_ptr
        emitter.lw(T8, 16, S0); emitter.sw(T8, 420, SP) # occluder_count (for mode 5 NativeBakeShadows)
        emitter.lw(T9, 20, S0); emitter.sw(T9, 424, SP) # occluders_ptr

        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, T1, T8); emitter.bnez(T9, "ltk_done"); emitter.nop
        emitter.sltu(T9, T3, T8); emitter.bnez(T9, "ltk_done"); emitter.nop
        emitter.sltu(T9, T6, T8); emitter.bnez(T9, "ltk_done"); emitter.nop
        emitter.sltu(T9, S3, T8); emitter.bnez(T9, "ltk_done"); emitter.nop

        # Determine max integer channel value (255 for untextured or Heatmap; overbright_limit * 255 up to 420 for textured)
        emitter.ori(T7, ZERO, 255)
        emitter.beqz(T5, "ltk_maxc_set")
        emitter.nop
        emitter.ori(T8, ZERO, 3)
        emitter.beq(S2, T8, "ltk_maxc_set")
        emitter.nop
        emitter.lwc1(F1, 40, S3) # overbright_limit (e.g. 1.65f)
        emitter.li(T8, 0x437F0000_u32); emitter.mtc1(T8, F2)
        emitter.mul_s(F1, F1, F2)
        emitter.cvt_w_s(F1, F1)
        emitter.mfc1(T7, F1)
        emitter.slti(T8, T7, 255); emitter.beqz(T8, "ltk_maxc_hi"); emitter.nop; emitter.ori(T7, ZERO, 255); emitter.label("ltk_maxc_hi")
        emitter.slti(T8, T7, 441); emitter.bnez(T8, "ltk_maxc_set"); emitter.nop; emitter.ori(T7, ZERO, 440)
        emitter.label("ltk_maxc_set")
        emitter.sw(T7, 292, SP) # max_color_int

        # =====================================================================
        # Fast Path: Mode 4 (BakedCopy -> copy linear baked_rgb * 255 into Mesh#colors)
        # =====================================================================
        emitter.ori(T8, ZERO, 4)
        emitter.bne(S2, T8, "ltk_cull_lights")
        emitter.nop
        emitter.lw(T4, 288, SP) # baked_ptr
        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, T4, T8); emitter.bnez(T9, "ltk_done"); emitter.nop
        emitter.lw(T0, 272, SP)                              # vtx_count
        emitter.lw(T3, 284, SP)                              # colors_ptr
        emitter.lw(T7, 292, SP)                              # max_color_int
        emitter.li(T8, 0x437F0000_u32); emitter.mtc1(T8, F4) # 255.0f
        emitter.ori(T6, ZERO, 255)

        emitter.label("ltk_bcopy_loop")
        3.times do |ch|
          emitter.lwc1(F1, ch * 4, T4)
          emitter.mul_s(F1, F1, F4)
          emitter.cvt_w_s(F1, F1)
          emitter.mfc1(T5, F1)
          emitter.bgez(T5, "ltk_bcp_lo_#{ch}"); emitter.nop; emitter.move(T5, ZERO); emitter.label("ltk_bcp_lo_#{ch}")
          emitter.slt(T9, T7, T5); emitter.beqz(T9, "ltk_bcp_hi_#{ch}"); emitter.nop; emitter.move(T5, T7); emitter.label("ltk_bcp_hi_#{ch}")
          emitter.sw(T5, ch * 4, T3)
        end
        emitter.sw(T6, 12, T3)
        emitter.addiu(T4, T4, 12)
        emitter.addiu(T3, T3, 16)
        emitter.addiu(T0, T0, -1)
        emitter.bgtz(T0, "ltk_bcopy_loop")
        emitter.nop
        emitter.j("ltk_done")
        emitter.nop

        # =====================================================================
        # Phase A: Per-Submesh World-AABB vs Light-Sphere Coarse Culling
        # =====================================================================
        emitter.label("ltk_cull_lights")
        emitter.lw(T0, 0, S0) # light_count
        emitter.blez(T0, "ltk_cull_done")
        emitter.nop
        emitter.slti(T1, T0, 65)
        emitter.bnez(T1, "ltk_lcnt_ok")
        emitter.nop
        emitter.ori(T0, ZERO, 64)
        emitter.label("ltk_lcnt_ok")

        emitter.lw(T1, 4, S0) # lights_ptr
        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, T1, T8); emitter.bnez(T9, "ltk_cull_done"); emitter.nop

        emitter.lw(T6, 268, SP)  # target_floats_ptr
        emitter.lwc1(F1, 24, T6) # aabb_min_x
        emitter.lwc1(F2, 28, T6) # aabb_min_y
        emitter.lwc1(F3, 32, T6) # aabb_min_z
        emitter.lwc1(F4, 36, T6) # aabb_max_x
        emitter.lwc1(F5, 40, T6) # aabb_max_y
        emitter.lwc1(F6, 44, T6) # aabb_max_z
        emitter.mtc1(ZERO, F0)

        emitter.label("ltk_cull_loop")
        emitter.lwc1(F7, 0, T1) # kind_f32
        emitter.cvt_w_s(F7, F7)
        emitter.mfc1(T2, F7)
        emitter.blez(T2, "ltk_cull_next") # disabled
        emitter.nop

        # In Hybrid mode (S2 == 1), skip static lights; in NativeBakeShadows (S2 == 5), keep ONLY static lights!
        emitter.ori(T3, ZERO, 1)
        emitter.bne(S2, T3, "ltk_cull_chk_bake")
        emitter.nop
        emitter.lwc1(F8, 4, T1) # is_static_f32
        emitter.cvt_w_s(F8, F8)
        emitter.mfc1(T4, F8)
        emitter.bnez(T4, "ltk_cull_next")
        emitter.nop
        emitter.j("ltk_cull_chk_kind")
        emitter.nop

        emitter.label("ltk_cull_chk_bake")
        emitter.ori(T3, ZERO, 5)
        emitter.bne(S2, T3, "ltk_cull_chk_kind")
        emitter.nop
        emitter.lwc1(F8, 4, T1) # is_static_f32
        emitter.cvt_w_s(F8, F8)
        emitter.mfc1(T4, F8)
        emitter.beqz(T4, "ltk_cull_next")
        emitter.nop

        emitter.label("ltk_cull_chk_kind")
        emitter.ori(T3, ZERO, 1)
        emitter.beq(T2, T3, "ltk_cull_keep") # Directional lights always pass AABB cull
        emitter.nop

        # Point (2) or Spot (3): squared distance from (px, py, pz) at 16..24(T1) to [aabb_min, aabb_max]
        emitter.mtc1(ZERO, F10) # dist_sq = 0
        [{16, F1, F4, "x"}, {20, F2, F5, "y"}, {24, F3, F6, "z"}].each do |(poff, fmin, fmax, ax)|
          emitter.lwc1(F8, poff, T1)
          emitter.c_lt_s(F8, fmin)
          emitter.bc1f("ltk_ca_hi_#{ax}")
          emitter.nop
          emitter.sub_s(F9, fmin, F8)
          emitter.mul_s(F9, F9, F9)
          emitter.add_s(F10, F10, F9)
          emitter.j("ltk_ca_dn_#{ax}")
          emitter.nop
          emitter.label("ltk_ca_hi_#{ax}")
          emitter.c_lt_s(fmax, F8)
          emitter.bc1f("ltk_ca_dn_#{ax}")
          emitter.nop
          emitter.sub_s(F9, F8, fmax)
          emitter.mul_s(F9, F9, F9)
          emitter.add_s(F10, F10, F9)
          emitter.label("ltk_ca_dn_#{ax}")
        end

        emitter.lwc1(F11, 8, T1) # radius
        emitter.mul_s(F11, F11, F11)
        emitter.c_lt_s(F11, F10) # r_sq < dist_sq ?
        emitter.bc1t("ltk_cull_next")
        emitter.nop

        emitter.label("ltk_cull_keep")
        emitter.sll(T5, S7, 2)
        emitter.addu(T5, SP, T5)
        emitter.sw(T1, 0, T5)
        emitter.addiu(S7, S7, 1)

        emitter.label("ltk_cull_next")
        emitter.addiu(T1, T1, 64)
        emitter.addiu(T0, T0, -1)
        emitter.bgtz(T0, "ltk_cull_loop")
        emitter.nop

        emitter.label("ltk_cull_done")
        emitter.sw(S7, 256, SP)

        # =====================================================================
        # Phase B: Per-Vertex COP1 Multi-Light Accumulation
        # =====================================================================
        emitter.lw(T6, 268, SP)   # target_floats_ptr
        emitter.lwc1(F20, 0, T6)  # tx
        emitter.lwc1(F21, 4, T6)  # ty
        emitter.lwc1(F22, 8, T6)  # tz
        emitter.lwc1(F23, 12, T6) # cos_yaw
        emitter.lwc1(F24, 16, T6) # sin_yaw
        emitter.lwc1(F25, 20, T6) # scale

        # Compute View vector V = normalize(cam_pos - submesh_aabb_center) ONCE per submesh at 308..316(SP)!
        emitter.li(T8, 0x3F000000_u32); emitter.mtc1(T8, F12) # 0.5f
        emitter.lwc1(F1, 24, T6); emitter.lwc1(F4, 36, T6); emitter.add_s(F4, F1, F4); emitter.mul_s(F4, F4, F12)
        emitter.lwc1(F2, 28, T6); emitter.lwc1(F5, 40, T6); emitter.add_s(F5, F2, F5); emitter.mul_s(F5, F5, F12)
        emitter.lwc1(F3, 32, T6); emitter.lwc1(F6, 44, T6); emitter.add_s(F6, F3, F6); emitter.mul_s(F6, F6, F12)
        emitter.lwc1(F7, 24, S3); emitter.sub_s(F7, F7, F4)
        emitter.lwc1(F8, 28, S3); emitter.sub_s(F8, F8, F5)
        emitter.lwc1(F9, 32, S3); emitter.sub_s(F9, F9, F6)
        emitter.mul_s(F10, F7, F7)
        emitter.mul_s(F11, F8, F8); emitter.add_s(F10, F10, F11)
        emitter.mul_s(F11, F9, F9); emitter.add_s(F10, F10, F11)
        emitter.li(T8, 0x38D1B717_u32); emitter.mtc1(T8, F11) # 1e-4f
        emitter.add_s(F10, F10, F11)
        emitter.sqrt_s(F10, F10)
        emitter.lui(T8, 0x3F80); emitter.mtc1(T8, F12)
        emitter.div_s_fpu(F10, F12, F10)
        emitter.mul_s(F7, F7, F10); emitter.swc1(F7, 308, SP)
        emitter.mul_s(F8, F8, F10); emitter.swc1(F8, 312, SP)
        emitter.mul_s(F9, F9, F10); emitter.swc1(F9, 316, SP)

        emitter.lw(S4, 276, SP) # verts_ptr
        emitter.lw(S5, 280, SP) # norms_ptr
        emitter.lw(S6, 284, SP) # colors_ptr
        emitter.lw(S0, 288, SP) # baked_ptr
        emitter.lw(S1, 272, SP) # remaining vtx_count

        emitter.label("ltk_vtx_loop")
        # Transform local vertex (vx, vy, vz) -> world (wx, wy, wz)
        emitter.lwc1(F1, 0, S4) # vx
        emitter.lwc1(F2, 4, S4) # vy
        emitter.lwc1(F3, 8, S4) # vz

        emitter.mul_s(F4, F23, F1); emitter.mul_s(F5, F24, F3); emitter.add_s(F4, F4, F5)
        emitter.mul_s(F4, F4, F25); emitter.add_s(F4, F4, F20); emitter.swc1(F4, 320, SP) # wx

        emitter.mul_s(F5, F2, F25); emitter.add_s(F5, F5, F21); emitter.swc1(F5, 324, SP) # wy

        emitter.mul_s(F6, F23, F3); emitter.mul_s(F7, F24, F1); emitter.sub_s(F6, F6, F7)
        emitter.mul_s(F6, F6, F25); emitter.add_s(F6, F6, F22); emitter.swc1(F6, F6, 328) if false
        emitter.swc1(F6, 328, SP) # wz

        # Transform local normal -> world normal (wnx, wny, wnz)
        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, S5, T8)
        emitter.beqz(T9, "ltk_load_nrm")
        emitter.nop
        emitter.sw(ZERO, 296, SP)
        emitter.lui(T8, 0x3F80); emitter.sw(T8, 300, SP)
        emitter.sw(ZERO, 304, SP)
        emitter.j("ltk_nrm_ready")
        emitter.nop

        emitter.label("ltk_load_nrm")
        emitter.lwc1(F1, 0, S5)
        emitter.lwc1(F2, 4, S5)
        emitter.lwc1(F3, 8, S5)
        emitter.mul_s(F7, F23, F1); emitter.mul_s(F8, F24, F3); emitter.add_s(F7, F7, F8); emitter.swc1(F7, 296, SP) # wnx
        emitter.swc1(F2, 300, SP)                                                                                    # wny
        emitter.mul_s(F7, F23, F3); emitter.mul_s(F8, F24, F1); emitter.sub_s(F7, F7, F8); emitter.swc1(F7, 304, SP) # wnz

        emitter.label("ltk_nrm_ready")

        # Initialize vertex irradiance accumulator (F26, F27, F28) & heat_sum (F29)
        emitter.mtc1(ZERO, F29)
        emitter.ori(T0, ZERO, 3)
        emitter.bne(S2, T0, "ltk_init_chk_hyb")
        emitter.nop
        emitter.mtc1(ZERO, F26); emitter.mtc1(ZERO, F27); emitter.mtc1(ZERO, F28)
        emitter.j("ltk_lights_eval")
        emitter.nop

        emitter.label("ltk_init_chk_hyb")
        emitter.ori(T0, ZERO, 1)
        emitter.bne(S2, T0, "ltk_init_hemi")
        emitter.nop
        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, S0, T8)
        emitter.bnez(T9, "ltk_init_hemi")
        emitter.nop
        emitter.lwc1(F26, 0, S0)
        emitter.lwc1(F27, 4, S0)
        emitter.lwc1(F28, 8, S0)
        emitter.j("ltk_lights_eval")
        emitter.nop

        emitter.label("ltk_init_hemi")
        # Hemisphere sky/ground ambient: t = 0.5 + 0.5 * wny
        emitter.lwc1(F1, 300, SP)                            # wny
        emitter.li(T8, 0x3F000000_u32); emitter.mtc1(T8, F2) # 0.5f
        emitter.mul_s(F1, F1, F2); emitter.add_s(F1, F1, F2)
        emitter.lwc1(F26, 12, S3); emitter.lwc1(F3, 0, S3); emitter.sub_s(F3, F3, F26); emitter.mul_s(F3, F3, F1); emitter.add_s(F26, F26, F3)
        emitter.lwc1(F27, 16, S3); emitter.lwc1(F3, 4, S3); emitter.sub_s(F3, F3, F27); emitter.mul_s(F3, F3, F1); emitter.add_s(F27, F27, F3)
        emitter.lwc1(F28, 20, S3); emitter.lwc1(F3, 8, S3); emitter.sub_s(F3, F3, F28); emitter.mul_s(F3, F3, F1); emitter.add_s(F28, F28, F3)

        # ---------------------------------------------------------------------
        # Inner Culled Lights Loop (0..S7-1)
        # ---------------------------------------------------------------------
        emitter.label("ltk_lights_eval")
        emitter.blez(S7, "ltk_vtx_store")
        emitter.nop
        emitter.move(T0, ZERO) # li = 0
        emitter.mtc1(ZERO, F0)
        emitter.lui(T8, 0x3F80); emitter.mtc1(T8, F30) # 1.0f constant in F30

        emitter.label("ltk_vlight_loop")
        emitter.sll(T1, T0, 2)
        emitter.addu(T1, SP, T1)
        emitter.lw(T2, 0, T1) # light_ptr

        emitter.lwc1(F1, 0, T2)
        emitter.cvt_w_s(F1, F1)
        emitter.mfc1(T3, F1) # kind (1=Dir, 2=Point, 3=Spot)
        emitter.ori(T4, ZERO, 1)
        emitter.bne(T3, T4, "ltk_vl_pos")
        emitter.nop

        # Directional light: L = (dx, dy, dz) at 28..36(T2), atten = 1.0f, max_shad_t = 40.0f
        emitter.lwc1(F1, 28, T2)
        emitter.lwc1(F2, 32, T2)
        emitter.lwc1(F3, 36, T2)
        emitter.mov_s(F4, F30) # atten = 1.0f
        emitter.li(T8, 0x42200000_u32); emitter.sw(T8, 428, SP)
        emitter.j("ltk_vl_ndotl")
        emitter.nop

        # Point (2) or Spot (3) light
        emitter.label("ltk_vl_pos")
        emitter.lwc1(F1, 16, T2); emitter.lwc1(F5, 320, SP); emitter.sub_s(F1, F1, F5)
        emitter.lwc1(F2, 20, T2); emitter.lwc1(F5, 324, SP); emitter.sub_s(F2, F2, F5)
        emitter.lwc1(F3, 24, T2); emitter.lwc1(F5, 328, SP); emitter.sub_s(F3, F3, F5)
        emitter.mul_s(F5, F1, F1)
        emitter.mul_s(F6, F2, F2); emitter.add_s(F5, F5, F6)
        emitter.mul_s(F6, F3, F3); emitter.add_s(F5, F5, F6) # dist_sq
        emitter.lwc1(F6, 12, T2)                             # inv_radius_sq
        emitter.mul_s(F6, F5, F6)
        emitter.sub_s(F4, F30, F6) # 1 - (d/r)^2
        emitter.c_le_s(F4, F0)
        emitter.bc1t("ltk_vl_next")
        emitter.nop
        emitter.mul_s(F4, F4, F4) # atten = (1 - (d/r)^2)^2

        # Fast-path for Point lights (kind == 2):
        #   - In Heatmap mode (S2 == 3), accumulate atten directly without sqrt.s or div.s!
        #   - Otherwise test raw unnormalized dot(L_raw, N) <= 0 BEFORE sqrt.s + div.s!
        emitter.ori(T4, ZERO, 3)
        emitter.beq(T3, T4, "ltk_vl_norm_dist")
        emitter.nop
        emitter.beq(S2, T4, "ltk_vl_hm_pt")
        emitter.nop
        emitter.lwc1(F6, 296, SP); emitter.mul_s(F7, F1, F6)
        emitter.lwc1(F6, 300, SP); emitter.mul_s(F8, F2, F6); emitter.add_s(F7, F7, F8)
        emitter.lwc1(F6, 304, SP); emitter.mul_s(F8, F3, F6); emitter.add_s(F7, F7, F8) # raw_ndotl
        emitter.c_le_s(F7, F0)
        emitter.bc1t("ltk_vl_next")
        emitter.nop

        emitter.li(T8, 0x3727C5AC_u32); emitter.mtc1(T8, F6) # 1e-5f
        emitter.add_s(F5, F5, F6)
        emitter.sqrt_s(F5, F5)
        emitter.li(T8, 0x3D23D70A_u32); emitter.mtc1(T8, F6) # 0.04f
        emitter.sub_s(F6, F5, F6); emitter.swc1(F6, 428, SP) # max_shad_t = dist - 0.04f
        emitter.div_s_fpu(F5, F30, F5)
        emitter.mul_s(F1, F1, F5)
        emitter.mul_s(F2, F2, F5)
        emitter.mul_s(F3, F3, F5)
        emitter.mul_s(F7, F7, F5) # normalized ndotl = raw_ndotl * inv_dist (> 0!)
        emitter.j("ltk_vl_chk_front")
        emitter.nop

        emitter.label("ltk_vl_hm_pt")
        emitter.add_s(F29, F29, F4)
        emitter.j("ltk_vl_next")
        emitter.nop

        emitter.label("ltk_vl_norm_dist")
        emitter.li(T8, 0x3727C5AC_u32); emitter.mtc1(T8, F7) # 1e-5f
        emitter.add_s(F5, F5, F7)
        emitter.sqrt_s(F5, F5)
        emitter.li(T8, 0x3D23D70A_u32); emitter.mtc1(T8, F7) # 0.04f
        emitter.sub_s(F7, F5, F7); emitter.swc1(F7, 428, SP) # max_shad_t = dist - 0.04f
        emitter.div_s_fpu(F5, F30, F5)
        emitter.mul_s(F1, F1, F5)
        emitter.mul_s(F2, F2, F5)
        emitter.mul_s(F3, F3, F5)

        # Spot cone attenuation when kind == 3
        emitter.ori(T4, ZERO, 3)
        emitter.bne(T3, T4, "ltk_vl_ndotl")
        emitter.nop
        emitter.lwc1(F6, 28, T2); emitter.mul_s(F6, F6, F1)
        emitter.lwc1(F7, 32, T2); emitter.mul_s(F7, F7, F2); emitter.add_s(F6, F6, F7)
        emitter.lwc1(F7, 36, T2); emitter.mul_s(F7, F7, F3); emitter.add_s(F6, F6, F7)
        emitter.neg_s(F6, F6)    # spot_cos = -dot(L, spot_dir)
        emitter.lwc1(F7, 52, T2) # outer_cos
        emitter.sub_s(F6, F6, F7)
        emitter.c_le_s(F6, F0)
        emitter.bc1t("ltk_vl_next")
        emitter.nop
        emitter.lwc1(F8, 56, T2) # inv_cone_span
        emitter.mul_s(F6, F6, F8)
        emitter.c_lt_s(F30, F6); emitter.bc1f("ltk_spot_c1"); emitter.nop; emitter.mov_s(F6, F30); emitter.label("ltk_spot_c1")
        # Smoothstep cone: u*u*(3 - 2*u)
        emitter.add_s(F7, F6, F6)
        emitter.li(T8, 0x40400000_u32); emitter.mtc1(T8, F8) # 3.0f
        emitter.sub_s(F8, F8, F7)
        emitter.mul_s(F6, F6, F6)
        emitter.mul_s(F6, F6, F8)
        emitter.mul_s(F4, F4, F6)

        emitter.label("ltk_vl_ndotl")
        emitter.lwc1(F6, 296, SP); emitter.mul_s(F7, F1, F6)
        emitter.lwc1(F6, 300, SP); emitter.mul_s(F8, F2, F6); emitter.add_s(F7, F7, F8)
        emitter.lwc1(F6, 304, SP); emitter.mul_s(F8, F3, F6); emitter.add_s(F7, F7, F8) # F7 = ndotl

        # Mode 3: Heatmap accumulates overlapping light influence
        emitter.ori(T4, ZERO, 3)
        emitter.bne(S2, T4, "ltk_vl_chk_front")
        emitter.nop
        emitter.add_s(F29, F29, F4)
        emitter.j("ltk_vl_next")
        emitter.nop

        emitter.label("ltk_vl_chk_front")
        emitter.c_le_s(F7, F0)
        emitter.bc1t("ltk_vl_next")
        emitter.nop

        # Mode 5: NativeBakeShadows — Raycast shadow test against registered AABB & Sphere occluders!
        emitter.ori(T4, ZERO, 5)
        emitter.bne(S2, T4, "ltk_vl_chk_toon")
        emitter.nop
        emitter.mtc1(ZERO, F12) # baked lightmap is view-independent diffuse + cast shadows (spec = 0)
        emitter.lw(T5, 420, SP) # occluder_count
        emitter.blez(T5, "ltk_vl_accum")
        emitter.nop
        emitter.lw(T6, 424, SP) # occluders_ptr
        emitter.lui(T8, 0x0010)
        emitter.sltu(T9, T6, T8)
        emitter.bnez(T9, "ltk_vl_accum")
        emitter.nop
        emitter.lwc1(F18, 428, SP)                            # max_shad_t
        emitter.li(T8, 0x3CA3D70A_u32); emitter.mtc1(T8, F19) # 0.02f min t_entry
        emitter.c_le_s(F18, F19)
        emitter.bc1t("ltk_vl_accum")
        emitter.nop

        # Shadow origin (F15, F16, F17) = w_pos + 0.04f * w_nrm
        emitter.li(T8, 0x3D23D70A_u32); emitter.mtc1(T8, F8)
        emitter.lwc1(F15, 320, SP); emitter.lwc1(F9, 296, SP); emitter.mul_s(F9, F9, F8); emitter.add_s(F15, F15, F9)
        emitter.lwc1(F16, 324, SP); emitter.lwc1(F9, 300, SP); emitter.mul_s(F9, F9, F8); emitter.add_s(F16, F16, F9)
        emitter.lwc1(F17, 328, SP); emitter.lwc1(F9, 304, SP); emitter.mul_s(F9, F9, F8); emitter.add_s(F17, F17, F9)

        emitter.label("ltk_bake_occ_loop")
        emitter.lwc1(F8, 24, T6) # r_sq (> 0 = Sphere, <= 0 = AABB Box)
        emitter.c_le_s(F8, F0)
        emitter.bc1t("ltk_bake_occ_box")
        emitter.nop

        # Sphere occluder test (skips self when so is inside sphere since t = bp - sqrt(disc) <= 0!)
        emitter.lwc1(F9, 0, T6); emitter.sub_s(F9, F9, F15)
        emitter.lwc1(F10, 4, T6); emitter.sub_s(F10, F10, F16)
        emitter.lwc1(F11, 8, T6); emitter.sub_s(F11, F11, F17)
        emitter.mul_s(F13, F9, F1)
        emitter.mul_s(F14, F10, F2); emitter.add_s(F13, F13, F14)
        emitter.mul_s(F14, F11, F3); emitter.add_s(F13, F13, F14) # bp
        emitter.c_le_s(F13, F0); emitter.bc1t("ltk_bake_occ_nx"); emitter.nop
        emitter.mul_s(F9, F9, F9); emitter.mul_s(F10, F10, F10); emitter.add_s(F9, F9, F10); emitter.mul_s(F11, F11, F11); emitter.add_s(F9, F9, F11)
        emitter.mul_s(F14, F13, F13); emitter.sub_s(F14, F14, F9); emitter.add_s(F14, F14, F8)
        emitter.c_le_s(F14, F0); emitter.bc1t("ltk_bake_occ_nx"); emitter.nop
        emitter.sqrt_s(F14, F14)
        emitter.sub_s(F13, F13, F14)
        emitter.c_lt_s(F19, F13); emitter.bc1f("ltk_bake_occ_nx"); emitter.nop
        emitter.c_lt_s(F13, F18); emitter.bc1f("ltk_bake_occ_nx"); emitter.nop
        emitter.j("ltk_vl_next") # Shadowed!
        emitter.nop

        # AABB Box occluder test (t_entry initialized to -1e20f so origins inside own AABB have t_entry <= 0 and never self-shadow!)
        emitter.label("ltk_bake_occ_box")
        emitter.li(T8, 0xE0AD78EC_u32); emitter.mtc1(T8, F10) # t_entry = -1.0e20f
        emitter.mov_s(F11, F18)                               # t_exit = max_shad_t
        emitter.li(T8, 0x3727C5AC_u32); emitter.mtc1(T8, F14) # 1.0e-5f

        3.times do |axis|
          fo = F15 + axis
          fd = F1 + axis
          emitter.lwc1(F8, axis * 4, T6)
          emitter.lwc1(F9, 12 + axis * 4, T6)
          emitter.abs_s(F13, fd)
          emitter.c_lt_s(F13, F14)
          emitter.bc1f("ltk_bob_d_#{axis}")
          emitter.nop
          emitter.c_lt_s(fo, F8); emitter.bc1t("ltk_bake_occ_nx"); emitter.nop
          emitter.c_lt_s(F9, fo); emitter.bc1t("ltk_bake_occ_nx"); emitter.nop
          emitter.j("ltk_bob_ok_#{axis}")
          emitter.nop
          emitter.label("ltk_bob_d_#{axis}")
          emitter.div_s_fpu(F13, F30, fd)
          emitter.sub_s(F8, F8, fo); emitter.mul_s(F8, F8, F13)
          emitter.sub_s(F9, F9, fo); emitter.mul_s(F9, F9, F13)
          emitter.c_lt_s(F13, F0)
          emitter.bc1f("ltk_bob_ns_#{axis}")
          emitter.nop
          emitter.mov_s(F13, F8); emitter.mov_s(F8, F9); emitter.mov_s(F9, F13)
          emitter.label("ltk_bob_ns_#{axis}")
          emitter.c_lt_s(F10, F8); emitter.bc1f("ltk_bob_tm_#{axis}"); emitter.nop; emitter.mov_s(F10, F8); emitter.label("ltk_bob_tm_#{axis}")
          emitter.c_lt_s(F9, F11); emitter.bc1f("ltk_bob_tx_#{axis}"); emitter.nop; emitter.mov_s(F11, F9); emitter.label("ltk_bob_tx_#{axis}")
          emitter.c_lt_s(F11, F10); emitter.bc1t("ltk_bake_occ_nx"); emitter.nop
          emitter.label("ltk_bob_ok_#{axis}")
        end
        emitter.c_lt_s(F19, F10); emitter.bc1f("ltk_bake_occ_nx"); emitter.nop
        emitter.c_lt_s(F10, F18); emitter.bc1f("ltk_bake_occ_nx"); emitter.nop
        emitter.j("ltk_vl_next") # Shadowed by external AABB!
        emitter.nop

        emitter.label("ltk_bake_occ_nx")
        emitter.addiu(T6, T6, 32)
        emitter.addiu(T5, T5, -1)
        emitter.bgtz(T5, "ltk_bake_occ_loop")
        emitter.nop
        emitter.j("ltk_vl_accum")
        emitter.nop

        # Mode 2: CelToon 3-band diffuse quantization
        emitter.label("ltk_vl_chk_toon")
        emitter.ori(T4, ZERO, 2)
        emitter.bne(S2, T4, "ltk_vl_spec")
        emitter.nop
        emitter.li(T8, 0x3F3851EC_u32); emitter.mtc1(T8, F8) # 0.72f
        emitter.c_lt_s(F8, F7)
        emitter.bc1f("ltk_toon_mid")
        emitter.nop
        emitter.li(T8, 0x3F866666_u32); emitter.mtc1(T8, F7) # 1.05f high band
        emitter.j("ltk_vl_spec")
        emitter.nop
        emitter.label("ltk_toon_mid")
        emitter.li(T8, 0x3EA3D70A_u32); emitter.mtc1(T8, F8) # 0.32f
        emitter.c_lt_s(F8, F7)
        emitter.bc1f("ltk_toon_lo")
        emitter.nop
        emitter.li(T8, 0x3F1EB852_u32); emitter.mtc1(T8, F7) # 0.62f mid band
        emitter.j("ltk_vl_spec")
        emitter.nop
        emitter.label("ltk_toon_lo")
        emitter.li(T8, 0x3E75C28F_u32); emitter.mtc1(T8, F7) # 0.24f low band

        # Blinn-Phong x^16 Specular: H = normalize(L + V)
        emitter.label("ltk_vl_spec")
        emitter.mtc1(ZERO, F12)  # spec = 0
        emitter.lwc1(F8, 36, S3) # global_spec_strength
        emitter.lwc1(F9, 60, T2) # per-light spec_weight
        emitter.mul_s(F8, F8, F9)
        emitter.mul_s(F9, F8, F4)                             # effective max spec = spec_strength * atten
        emitter.li(T8, 0x3CF5C28F_u32); emitter.mtc1(T8, F10) # 0.03f (< 1 LSB at 8-bit)
        emitter.c_le_s(F9, F10)
        emitter.bc1t("ltk_vl_accum")
        emitter.nop

        emitter.lwc1(F9, 308, SP); emitter.add_s(F9, F9, F1)
        emitter.lwc1(F10, 312, SP); emitter.add_s(F10, F10, F2)
        emitter.lwc1(F11, 316, SP); emitter.add_s(F11, F11, F3)
        emitter.mul_s(F13, F9, F9)
        emitter.mul_s(F14, F10, F10); emitter.add_s(F13, F13, F14)
        emitter.mul_s(F14, F11, F11); emitter.add_s(F13, F13, F14)
        emitter.li(T8, 0x3727C5AC_u32); emitter.mtc1(T8, F14)
        emitter.add_s(F13, F13, F14)
        emitter.sqrt_s(F13, F13)
        emitter.div_s_fpu(F13, F30, F13)
        emitter.mul_s(F9, F9, F13); emitter.mul_s(F10, F10, F13); emitter.mul_s(F11, F11, F13)

        emitter.lwc1(F13, 296, SP); emitter.mul_s(F9, F9, F13)
        emitter.lwc1(F13, 300, SP); emitter.mul_s(F10, F10, F13); emitter.add_s(F9, F9, F10)
        emitter.lwc1(F13, 304, SP); emitter.mul_s(F11, F11, F13); emitter.add_s(F9, F9, F11) # ndoth
        emitter.c_le_s(F9, F0)
        emitter.bc1t("ltk_vl_accum")
        emitter.nop

        emitter.ori(T4, ZERO, 2)
        emitter.bne(S2, T4, "ltk_spec_smooth")
        emitter.nop
        # Crisp Cel-Toon Specular Step
        emitter.li(T8, 0x3F6B851F_u32); emitter.mtc1(T8, F10) # 0.92f
        emitter.c_lt_s(F10, F9)
        emitter.bc1f("ltk_vl_accum")
        emitter.nop
        emitter.mov_s(F12, F8)
        emitter.j("ltk_vl_accum")
        emitter.nop

        emitter.label("ltk_spec_smooth")
        4.times { emitter.mul_s(F9, F9, F9) } # ndoth^16
        emitter.mul_s(F12, F9, F8)

        emitter.label("ltk_vl_accum")
        emitter.add_s(F7, F7, F12) # ndotl + spec
        emitter.mul_s(F7, F7, F4)  # * atten
        emitter.lwc1(F8, 40, T2); emitter.mul_s(F8, F8, F7); emitter.add_s(F26, F26, F8)
        emitter.lwc1(F8, 44, T2); emitter.mul_s(F8, F8, F7); emitter.add_s(F27, F27, F8)
        emitter.lwc1(F8, 48, T2); emitter.mul_s(F8, F8, F7); emitter.add_s(F28, F28, F8)

        emitter.label("ltk_vl_next")
        emitter.addiu(T0, T0, 1)
        emitter.slt(T4, T0, S7)
        emitter.bnez(T4, "ltk_vlight_loop")
        emitter.nop

        # ---------------------------------------------------------------------
        # Store Saturated Vertex RGBA into Mesh#colors (4 x 32-bit words)
        # ---------------------------------------------------------------------
        emitter.label("ltk_vtx_store")
        # In NativeBakeShadows (S2 == 5), write linear baked irradiance (F26, F27, F28) into baked_rgb buffer!
        emitter.ori(T4, ZERO, 5)
        emitter.bne(S2, T4, "ltk_chk_heatmap_store")
        emitter.nop
        emitter.beqz(S0, "ltk_quant_rgb")
        emitter.nop
        emitter.swc1(F26, 0, S0)
        emitter.swc1(F27, 4, S0)
        emitter.swc1(F28, 8, S0)
        emitter.j("ltk_quant_rgb")
        emitter.nop

        emitter.label("ltk_chk_heatmap_store")
        emitter.ori(T4, ZERO, 3)
        emitter.bne(S2, T4, "ltk_quant_rgb")
        emitter.nop

        # Mode 3: False-Color Light Density Heatmap Ramp from F29 (0 -> Navy, 1 -> Cyan, 2.5 -> Green/Gold, 5+ -> Crimson/White)
        emitter.li(T8, 0x3E800000_u32); emitter.mtc1(T8, F4) # 0.25f scale -> t = heat * 0.25
        emitter.mul_s(F1, F29, F4)
        # R = clamp(heat * 0.35 - 0.15, 0.08, 1.35)
        emitter.li(T8, 0x3EB33333_u32); emitter.mtc1(T8, F2); emitter.mul_s(F26, F29, F2)
        emitter.li(T8, 0x3E19999A_u32); emitter.mtc1(T8, F3); emitter.sub_s(F26, F26, F3)
        # G = clamp(1.0 - |heat * 0.32 - 0.85|, 0.10, 1.15)
        emitter.li(T8, 0x3EA3D70A_u32); emitter.mtc1(T8, F2); emitter.mul_s(F27, F29, F2)
        emitter.li(T8, 0x3F59999A_u32); emitter.mtc1(T8, F3); emitter.sub_s(F27, F27, F3); emitter.abs_s(F27, F27)
        emitter.lui(T8, 0x3F80); emitter.mtc1(T8, F3); emitter.sub_s(F27, F3, F27)
        # B = clamp(0.28 + 0.85 * max(1.0 - heat * 0.45, 0) + max(heat * 0.20 - 1.0, 0), 0.16, 1.2)
        emitter.li(T8, 0x3EE66666_u32); emitter.mtc1(T8, F2); emitter.mul_s(F2, F29, F2); emitter.sub_s(F28, F3, F2)
        emitter.mtc1(ZERO, F0)
        emitter.c_lt_s(F28, F0); emitter.bc1f("ltk_hm_bpos"); emitter.nop; emitter.mov_s(F28, F0); emitter.label("ltk_hm_bpos")
        emitter.li(T8, 0x3E8F5C29_u32); emitter.mtc1(T8, F2); emitter.add_s(F28, F28, F2)

        emitter.label("ltk_quant_rgb")
        emitter.li(T8, 0x437F0000_u32); emitter.mtc1(T8, F4) # 255.0f
        emitter.lw(T7, 292, SP)                              # max_color_int
        [{F26, 0, "r"}, {F27, 4, "g"}, {F28, 8, "b"}].each do |(fch, off, tag)|
          emitter.mul_s(F5, fch, F4)
          emitter.cvt_w_s(F5, F5)
          emitter.mfc1(T5, F5)
          emitter.bgez(T5, "ltk_qlo_#{tag}"); emitter.nop; emitter.move(T5, ZERO); emitter.label("ltk_qlo_#{tag}")
          emitter.slt(T9, T7, T5); emitter.beqz(T9, "ltk_qhi_#{tag}"); emitter.nop; emitter.move(T5, T7); emitter.label("ltk_qhi_#{tag}")
          emitter.sw(T5, off, S6)
        end
        emitter.ori(T5, ZERO, 255)
        emitter.sw(T5, 12, S6)

        emitter.addiu(S4, S4, 12)
        emitter.beqz(S5, "ltk_adv_bak")
        emitter.nop
        emitter.addiu(S5, S5, 12)
        emitter.label("ltk_adv_bak")
        emitter.beqz(S0, "ltk_adv_col")
        emitter.nop
        emitter.addiu(S0, S0, 12)
        emitter.label("ltk_adv_col")
        emitter.addiu(S6, S6, 16)
        emitter.addiu(S1, S1, -1)
        emitter.bgtz(S1, "ltk_vtx_loop")
        emitter.nop

        emitter.label("ltk_done")
        emitter.move(V0, S7)
        emitter.lwc1(F20, 336, SP); emitter.lwc1(F21, 340, SP); emitter.lwc1(F22, 344, SP); emitter.lwc1(F23, 348, SP)
        emitter.lwc1(F24, 352, SP); emitter.lwc1(F25, 356, SP); emitter.lwc1(F26, 360, SP); emitter.lwc1(F27, 364, SP)
        emitter.lwc1(F28, 368, SP); emitter.lwc1(F29, 372, SP); emitter.lwc1(F30, 376, SP); emitter.lwc1(F31, 380, SP)
        emitter.lw(S0, 384, SP); emitter.lw(S1, 388, SP); emitter.lw(S2, 392, SP); emitter.lw(S3, 396, SP)
        emitter.lw(S4, 400, SP); emitter.lw(S5, 404, SP); emitter.lw(S6, 408, SP); emitter.lw(S7, 412, SP)
        emitter.lw(RA, 416, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 464)
      end
    end
  end
end
