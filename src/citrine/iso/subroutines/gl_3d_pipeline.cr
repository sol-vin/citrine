require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      # Full 2D/3D OpenGL-Style Immediate-Mode & PS2 GS Hardware Blending Pipeline (`Citrine::GL`).
      #
      # State block at `MM::GL_STATE_BSS_BASE` (`0x002BE000..0x002BEFFF`, zero-initialized at `_start`):
      #   +0x000 : mat_inited      (0 = uninitialized, 1 = active)
      #   +0x004 : mat_depth       (0..15, active 4x4 Float32 matrix at +0x200 + depth*64)
      #   +0x008 : gl_mode         (0=POINTS, 1=LINES, 2=LINE_STRIP, 3=LINE_LOOP, 4=TRIANGLES, 5=TRI_STRIP, 6=TRI_FAN, 7=QUADS)
      #   +0x00C : gl_vtx_count    (vertices submitted since GLBegin)
      #   +0x010 : gl_in_3d        (1 when BeginMode3D was active at GLBegin, 0 for 2D screen space)
      #   +0x014 : cur_rgba_255    (raw 0..255 RGBA)
      #   +0x018 : cur_rgba_ps2    (calibrated PS2 0x00..0x80 alpha RGBA)
      #   +0x01C : cur_u           (Float32 texture U)
      #   +0x020 : cur_v           (Float32 texture V)
      #   +0x024 : blend_active    (0 = ABE off, 1 = ABE on)
      #   +0x028 : alpha1_lo       (active GS ALPHA_1 low word: A|B<<2|C<<4|D<<6)
      #   +0x02C : alpha1_fix      (active GS ALPHA_1 FIX word: 0x00..0x80)
      #   +0x030 : zmsk            (0 = Z write enabled, 1 = read-only Z test)
      #   +0x034 : ztst            (1 = ALWAYS, 2 = GEQUAL, 3 = GREATER)
      #   +0x038 : colclamp        (1 = saturating 0..255 clamp, 0 = 8-bit modulo wrap)
      #   +0x03C : bound_tex_slot  (0 = untextured, else GS texture slot ptr in 0x002BC000+)
      #   +0x040 : shade_smooth    (1 = Gouraud IIP=1, 0 = Flat IIP=0)
      #   +0x044 : cull_mode       (0 = CULL_NONE, 1 = CULL_BACK, 2 = CULL_FRONT)
      #   +0x048 : point_size      (1..16 px, default 3)
      #   +0x058 : fog_enabled     (0 = off, 1 = on)
      #   +0x05C : fog_color       (0x00BBGGRR written to GS FOGCOL 0x3D)
      #   +0x060 : fog_start       (Float32 radial start_dist or world-space y_start)
      #   +0x064 : fog_inv_range   (Float32 255.0f / (fog_end - fog_start), signed in height mode)
      #   +0x068 : fog_end         (Float32 radial end_dist or world-space y_end)
      #   +0x06C : force_nearest   (0 = normal filter, 1 = global nearest TEX1_1 = 0x00)
      #   +0x070 : fog_mode        (0 = radial 3D dist, 1 = world-Y height, 2 = planar camera-Z, 3 = Exp, 4 = Exp2, 5 = Layered Z+Y)
      #   +0x074 : force_unlit     (0 = per-material Gouraud studio lighting [default], 1 = globally unlit 3D models)
      #   +0x078 : fog_density     (Float32 exponential fog density for fog_mode 3 [Exp] and 4 [Exp2])
      #   +0x080 : v_first (24B), +0x098 : v_slot0 (24B), +0x0B0 : v_slot1 (24B), +0x0C8 : v_slot2 (24B), +0x0E0 : v_cur (24B)
      #   +0x100 : clip_in (72B), +0x150 : clip_out (96B)
      #   +0x200 : 16 x 64B column-major 4x4 Float32 ModelView matrix stack
      #   +0x940 : fog_layer_y_start (Float32), +0x944 : fog_layer_y_inv_range (Float32), +0x948 : fog_layer_y_end (Float32)
      def self.emit_gl_3d_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_GLStateControl" # A0 = op (0..8), A1 = arg0, A2 = arg1
          emitter.j("glsc_entry")
          emitter.nop

          emit_gl_3d_internal_helpers(emitter)

          emitter.label("glsc_entry")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A0)             # op
          emitter.move(S1, A1)             # arg0
          emitter.move(S2, A2)             # arg1
          emitter.call("gl3d_ensure_init") # V1 = GL_STATE_BSS_BASE

          # op == 8: preset blend mode (S1 = mode 0..7, S2 = fix or -1)
          emitter.ori(T0, ZERO, 8)
          emitter.bne(S0, T0, "glsc_chk_op0")
          emitter.nop
          emitter.move(A0, S1)
          emitter.move(A1, S2)
          emitter.call("gl3d_set_preset_blend")
          emitter.j("glsc_ret")
          emitter.nop

          # op == 0: raw GS ALPHA_1 formula (S1 = abcd byte, S2 = fix 0..0x80)
          emitter.label("glsc_chk_op0")
          emitter.bnez(S0, "glsc_chk_op1")
          emitter.nop
          emitter.ori(T0, ZERO, 1)
          emitter.sw(T0, 0x24, V1) # blend_active = 1
          emitter.andi(T1, S1, 0xFF)
          emitter.andi(T2, S2, 0xFF)
          emitter.sw(T1, 0x28, V1)
          emitter.sw(T2, 0x2C, V1)
          emitter.lui(T0, 0x7000)
          emitter.lw(T3, 0x90, T0)
          emitter.beqz(T3, "glsc_ret")
          emitter.nop
          emitter.lui(T4, 0x309F)
          emitter.sltu(T4, T3, T4)
          emitter.beqz(T4, "glsc_ret")
          emitter.nop
          emitter.sw(T1, 0, T3); emitter.sw(T2, 4, T3); emitter.ori(T4, ZERO, 0x42); emitter.sw(T4, 8, T3); emitter.sw(ZERO, 12, T3)
          emitter.addiu(T3, T3, 16); emitter.sw(T3, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 1: depth_mask(writable: S1 != 0 -> ZMSK = 0, S1 == 0 -> ZMSK = 1)
          emitter.label("glsc_chk_op1")
          emitter.ori(T0, ZERO, 1)
          emitter.bne(S0, T0, "glsc_chk_op2")
          emitter.nop
          emitter.sltiu(T1, S1, 1) # T1 = (S1 == 0) ? 1 : 0
          emitter.sw(T1, 0x30, V1)
          emitter.lui(T0, 0x7000); emitter.lw(T3, 0x90, T0); emitter.beqz(T3, "glsc_ret"); emitter.nop
          emitter.lui(T4, 0x309F); emitter.sltu(T4, T3, T4); emitter.beqz(T4, "glsc_ret"); emitter.nop
          emitter.ori(T2, ZERO, 140)
          emitter.sw(T2, 0, T3); emitter.sw(T1, 4, T3); emitter.ori(T4, ZERO, 0x4E); emitter.sw(T4, 8, T3); emitter.sw(ZERO, 12, T3)
          emitter.addiu(T3, T3, 16); emitter.sw(T3, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 2: depth_test(enabled: S1, ztst: S2)
          emitter.label("glsc_chk_op2")
          emitter.ori(T0, ZERO, 2)
          emitter.bne(S0, T0, "glsc_chk_op3")
          emitter.nop
          emitter.ori(T1, ZERO, 1) # ALWAYS when disabled
          emitter.beqz(S1, "glsc_dt_set")
          emitter.nop
          emitter.andi(T1, S2, 3)
          emitter.bnez(T1, "glsc_dt_set")
          emitter.nop
          emitter.ori(T1, ZERO, 2) # default GEQUAL
          emitter.label("glsc_dt_set")
          emitter.sw(T1, 0x34, V1)
          emitter.lui(T0, 0x7000); emitter.lw(T3, 0x90, T0); emitter.beqz(T3, "glsc_ret"); emitter.nop
          emitter.lui(T4, 0x309F); emitter.sltu(T4, T3, T4); emitter.beqz(T4, "glsc_ret"); emitter.nop
          emitter.sll(T2, T1, 17)
          emitter.lui(T4, 0x0001)
          emitter.or_(T2, T2, T4) # ZTE=1 | (ztst << 17)
          emitter.lw(T4, 0x4C, V1)
          emitter.or_(T2, T2, T4) # merge active alpha_test_bits
          emitter.sw(T2, 0, T3); emitter.sw(ZERO, 4, T3); emitter.ori(T4, ZERO, 0x47); emitter.sw(T4, 8, T3); emitter.sw(ZERO, 12, T3)
          emitter.addiu(T3, T3, 16); emitter.sw(T3, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 3: color_clamp(enabled: S1 != 0 -> 1, else 0)
          emitter.label("glsc_chk_op3")
          emitter.ori(T0, ZERO, 3)
          emitter.bne(S0, T0, "glsc_chk_op4")
          emitter.nop
          emitter.sltu(T1, ZERO, S1)
          emitter.sw(T1, 0x38, V1)
          emitter.lui(T0, 0x7000); emitter.lw(T3, 0x90, T0); emitter.beqz(T3, "glsc_ret"); emitter.nop
          emitter.lui(T4, 0x309F); emitter.sltu(T4, T3, T4); emitter.beqz(T4, "glsc_ret"); emitter.nop
          emitter.sw(T1, 0, T3); emitter.sw(ZERO, 4, T3); emitter.ori(T4, ZERO, 0x46); emitter.sw(T4, 8, T3); emitter.sw(ZERO, 12, T3)
          emitter.addiu(T3, T3, 16); emitter.sw(T3, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 4: bind_texture(S1 = tex_handle_or_struct_or_0)
          emitter.label("glsc_chk_op4")
          emitter.ori(T0, ZERO, 4)
          emitter.bne(S0, T0, "glsc_chk_op5")
          emitter.nop
          emitter.beqz(S1, "glsc_unbind_tex")
          emitter.nop
          emitter.move(T2, S1)
          emitter.lui(T3, 0x0004)
          emitter.sltu(T3, T2, T3)
          emitter.bnez(T3, "glsc_tex_id_ok")
          emitter.nop
          emitter.lw(T2, 0, T2)
          emitter.label("glsc_tex_id_ok")
          emitter.addiu(T2, T2, -1)
          emitter.sltiu(T3, T2, 64)
          emitter.beqz(T3, "glsc_unbind_tex")
          emitter.nop
          emitter.sll(T2, T2, 5)
          emitter.li(T3, MM::GS_TEX_BSS_BASE)
          emitter.addu(T2, T3, T2)
          emitter.lw(T3, 0, T2)
          emitter.beqz(T3, "glsc_unbind_tex")
          emitter.nop
          emitter.sw(T2, 0x3C, V1)
          emitter.j("glsc_ret")
          emitter.nop
          emitter.label("glsc_unbind_tex")
          emitter.sw(ZERO, 0x3C, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 5: shade_model(smooth: S1 != 0)
          emitter.label("glsc_chk_op5")
          emitter.ori(T0, ZERO, 5)
          emitter.bne(S0, T0, "glsc_chk_op6")
          emitter.nop
          emitter.sltu(T1, ZERO, S1)
          emitter.sw(T1, 0x40, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 6: cull_face(mode: 0..2)
          emitter.label("glsc_chk_op6")
          emitter.ori(T0, ZERO, 6)
          emitter.bne(S0, T0, "glsc_chk_op7")
          emitter.nop
          emitter.andi(T1, S1, 3)
          emitter.sw(T1, 0x44, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 7: point_size(px: 1..16)
          emitter.label("glsc_chk_op7")
          emitter.ori(T0, ZERO, 7)
          emitter.bne(S0, T0, "glsc_chk_op9")
          emitter.nop
          emitter.move(T1, S1)
          emitter.bgtz(T1, "glsc_ps_lo")
          emitter.nop
          emitter.ori(T1, ZERO, 1)
          emitter.label("glsc_ps_lo")
          emitter.sltiu(T2, T1, 17)
          emitter.bnez(T2, "glsc_ps_hi")
          emitter.nop
          emitter.ori(T1, ZERO, 16)
          emitter.label("glsc_ps_hi")
          emitter.sw(T1, 0x48, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 9: alpha_test(enabled: S1 != 0, aref_255: S2 0..255)
          # Sets TEST_1 ATE=1, ATST=5 (GREATER), AREF=((aref+1)>>1), AFAIL=0 (KEEP: discards FB & ZBUF!)
          emitter.label("glsc_chk_op9")
          emitter.ori(T0, ZERO, 9)
          emitter.bne(S0, T0, "glsc_chk_op10")
          emitter.nop
          emitter.move(T1, ZERO)
          emitter.beqz(S1, "glsc_at_store")
          emitter.nop
          emitter.andi(T2, S2, 0xFF)
          emitter.beqz(T2, "glsc_at_zref")
          emitter.nop
          emitter.addiu(T2, T2, 1)
          emitter.srl(T2, T2, 1)
          emitter.label("glsc_at_zref")
          emitter.sll(T2, T2, 4)
          emitter.ori(T1, T2, 0x0B) # ATE(1) | ATST=GREATER(5<<1=10) => 0x0B | (aref_ps2 << 4)
          emitter.label("glsc_at_store")
          emitter.sw(T1, 0x4C, V1)
          emitter.lui(T0, 0x7000); emitter.lw(T3, 0x90, T0); emitter.beqz(T3, "glsc_ret"); emitter.nop
          emitter.lui(T4, 0x309F); emitter.sltu(T4, T3, T4); emitter.beqz(T4, "glsc_ret"); emitter.nop
          emitter.lw(T2, 0x34, V1)
          emitter.sll(T2, T2, 17)
          emitter.lui(T4, 0x0001)
          emitter.or_(T2, T2, T4)
          emitter.or_(T2, T2, T1)
          emitter.sw(T2, 0, T3); emitter.sw(ZERO, 4, T3); emitter.ori(T4, ZERO, 0x47); emitter.sw(T4, 8, T3); emitter.sw(ZERO, 12, T3)
          emitter.addiu(T3, T3, 16); emitter.sw(T3, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 10: tex_filter(bilinear: S1 != 0 -> 0x60, S1 == 0 -> 0x00 nearest-neighbor; overridden by force_nearest +0x6C)
          emitter.label("glsc_chk_op10")
          emitter.ori(T0, ZERO, 10)
          emitter.bne(S0, T0, "glsc_chk_op11")
          emitter.nop
          emitter.move(T1, ZERO)
          emitter.lw(T2, 0x6C, V1)
          emitter.bnez(T2, "glsc_tf_set")
          emitter.nop
          emitter.beqz(S1, "glsc_tf_set")
          emitter.nop
          emitter.ori(T1, ZERO, 0x60)
          emitter.label("glsc_tf_set")
          emitter.sw(T1, 0x50, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 11: tex_wrap(0 = repeat U&V [0x00], 1 = clamp U&V [0x05], 2 = clamp U only [0x01], 3 = clamp V only [0x04])
          emitter.label("glsc_chk_op11")
          emitter.ori(T0, ZERO, 11)
          emitter.bne(S0, T0, "glsc_chk_op12")
          emitter.nop
          emitter.move(T1, ZERO)
          emitter.beqz(S1, "glsc_tw_set")
          emitter.nop
          emitter.ori(T0, ZERO, 2)
          emitter.beq(S1, T0, "glsc_tw_cu")
          emitter.nop
          emitter.ori(T0, ZERO, 3)
          emitter.beq(S1, T0, "glsc_tw_cv")
          emitter.nop
          emitter.ori(T1, ZERO, 0x05)
          emitter.j("glsc_tw_set")
          emitter.nop
          emitter.label("glsc_tw_cu")
          emitter.ori(T1, ZERO, 0x01)
          emitter.j("glsc_tw_set")
          emitter.nop
          emitter.label("glsc_tw_cv")
          emitter.ori(T1, ZERO, 0x04)
          emitter.label("glsc_tw_set")
          emitter.sw(T1, 0x54, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 12: fog_color(enabled: S1 != 0, packed_rgba: S2 -> writes S2 & 0x00FFFFFF to FOGCOL 0x3D)
          emitter.label("glsc_chk_op12")
          emitter.ori(T0, ZERO, 12)
          emitter.bne(S0, T0, "glsc_chk_op13")
          emitter.nop
          emitter.sltu(T1, ZERO, S1)
          emitter.sw(T1, 0x58, V1) # fog_enabled
          emitter.li(T2, 0x00FFFFFF_u32)
          emitter.and_(T2, S2, T2)
          emitter.sw(T2, 0x5C, V1) # fog_color
          emitter.lui(T0, 0x7000); emitter.lw(T3, 0x90, T0); emitter.beqz(T3, "glsc_ret"); emitter.nop
          emitter.lui(T4, 0x309F); emitter.sltu(T4, T3, T4); emitter.beqz(T4, "glsc_ret"); emitter.nop
          emitter.sw(T2, 0, T3); emitter.sw(ZERO, 4, T3); emitter.ori(T4, ZERO, 0x3D); emitter.sw(T4, 8, T3); emitter.sw(ZERO, 12, T3)
          emitter.addiu(T3, T3, 16); emitter.sw(T3, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 13: fog_range(start_f32_bits: S1, end_f32_bits: S2)
          emitter.label("glsc_chk_op13")
          emitter.ori(T0, ZERO, 13)
          emitter.bne(S0, T0, "glsc_chk_op14")
          emitter.nop
          emitter.sw(ZERO, 0x70, V1) # fog_mode = 0 (radial 3D distance)
          emitter.sw(S1, 0x60, V1)   # fog_start
          emitter.sw(S2, 0x68, V1)   # fog_end
          emitter.mtc1(S1, F1)
          emitter.mtc1(S2, F2)
          emitter.sub_s(F3, F2, F1)
          emitter.li(T1, 0x3C23D70A_u32) # 0.01f min span
          emitter.mtc1(T1, F4)
          emitter.c_lt_s(F3, F4)
          emitter.bc1f("glsc_fr_ok")
          emitter.nop
          emitter.mov_s(F3, F4)
          emitter.label("glsc_fr_ok")
          emitter.li(T1, 0x437F0000_u32) # 255.0f
          emitter.mtc1(T1, F5)
          emitter.div_s_fpu(F5, F5, F3)
          emitter.swc1(F5, 0x64, V1) # fog_inv_range
          emitter.j("glsc_ret")
          emitter.nop

          # op == 14: force_nearest_filter(enabled: S1 != 0 -> global nearest TEX1_1 = 0x00 across 2D & 3D)
          emitter.label("glsc_chk_op14")
          emitter.ori(T0, ZERO, 14)
          emitter.bne(S0, T0, "glsc_chk_op15")
          emitter.nop
          emitter.sltu(T1, ZERO, S1)
          emitter.sw(T1, 0x6C, V1)
          emitter.move(T2, ZERO)
          emitter.bnez(T1, "glsc_fn_set")
          emitter.nop
          emitter.ori(T2, ZERO, 0x60)
          emitter.label("glsc_fn_set")
          emitter.sw(T2, 0x50, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 15: fog_enabled(enabled: S1 != 0 -> toggles fog_enabled without altering FOGCOL or fog_mode)
          emitter.label("glsc_chk_op15")
          emitter.ori(T0, ZERO, 15)
          emitter.bne(S0, T0, "glsc_chk_op16")
          emitter.nop
          emitter.sltu(T1, ZERO, S1)
          emitter.sw(T1, 0x58, V1)
          emitter.j("glsc_ret")
          emitter.nop

          # op == 16: height_fog_range(y_start_f32_bits: S1, y_end_f32_bits: S2)
          # Configures world-space Y height fog (fog_mode = 1); supports both ceiling fog (y_end > y_start) and ground fog (y_end < y_start).
          emitter.label("glsc_chk_op16")
          emitter.ori(T0, ZERO, 16)
          emitter.bne(S0, T0, "glsc_chk_op17")
          emitter.nop
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x70, V1) # fog_mode = 1 (world-space Y height)
          emitter.sw(S1, 0x60, V1) # fog_start = y_start
          emitter.sw(S2, 0x68, V1) # fog_end = y_end
          emitter.mtc1(S1, F1)
          emitter.mtc1(S2, F2)
          emitter.sub_s(F3, F2, F1) # signed span = y_end - y_start
          emitter.abs_s(F4, F3)
          emitter.li(T1, 0x3C23D70A_u32) # 0.01f min |span|
          emitter.mtc1(T1, F5)
          emitter.c_lt_s(F4, F5)
          emitter.bc1f("glsc_hfr_ok")
          emitter.nop
          emitter.mfc1(T2, F3)
          emitter.bltz(T2, "glsc_hfr_neg")
          emitter.nop
          emitter.mov_s(F3, F5)
          emitter.j("glsc_hfr_ok")
          emitter.nop
          emitter.label("glsc_hfr_neg")
          emitter.neg_s(F3, F5)
          emitter.label("glsc_hfr_ok")
          emitter.li(T1, 0x437F0000_u32) # 255.0f
          emitter.mtc1(T1, F5)
          emitter.div_s_fpu(F5, F5, F3)
          emitter.swc1(F5, 0x64, V1) # signed fog_inv_range
          emitter.j("glsc_ret")
          emitter.nop

          # op == 17: lighting(enabled: S1 != 0 -> force_unlit = 0, S1 == 0 -> force_unlit = 1)
          emitter.label("glsc_chk_op17")
          emitter.ori(T0, ZERO, 17)
          emitter.bne(S0, T0, "glsc_chk_op18")
          emitter.nop
          emitter.sltiu(T1, S1, 1)
          emitter.sw(T1, 0x74, V1) # force_unlit = (S1 == 0) ? 1 : 0
          emitter.j("glsc_ret")
          emitter.nop

          # op == 18: z_fog_range(z_start_f32_bits: S1, z_end_f32_bits: S2)
          # Configures planar camera-space Z depth fog (fog_mode = 2).
          emitter.label("glsc_chk_op18")
          emitter.ori(T0, ZERO, 18)
          emitter.bne(S0, T0, "glsc_chk_op19")
          emitter.nop
          emitter.ori(T1, ZERO, 2)
          emitter.sw(T1, 0x70, V1) # fog_mode = 2 (planar camera-Z)
          emitter.sw(S1, 0x60, V1) # fog_start = z_start
          emitter.sw(S2, 0x68, V1) # fog_end = z_end
          emitter.mtc1(S1, F1)
          emitter.mtc1(S2, F2)
          emitter.sub_s(F3, F2, F1)
          emitter.li(T1, 0x3C23D70A_u32) # 0.01f min span
          emitter.mtc1(T1, F4)
          emitter.c_lt_s(F3, F4)
          emitter.bc1f("glsc_zfr_ok")
          emitter.nop
          emitter.mov_s(F3, F4)
          emitter.label("glsc_zfr_ok")
          emitter.li(T1, 0x437F0000_u32) # 255.0f
          emitter.mtc1(T1, F5)
          emitter.div_s_fpu(F5, F5, F3)
          emitter.swc1(F5, 0x64, V1) # fog_inv_range
          emitter.j("glsc_ret")
          emitter.nop

          # op == 19: exp_fog_params(density_f32_bits: S1, is_exp2: S2 -> fog_mode = 3 [Exp] or 4 [Exp2])
          emitter.label("glsc_chk_op19")
          emitter.ori(T0, ZERO, 19)
          emitter.bne(S0, T0, "glsc_chk_op20")
          emitter.nop
          emitter.ori(T1, ZERO, 3)
          emitter.beqz(S2, "glsc_exp_mset")
          emitter.nop
          emitter.ori(T1, ZERO, 4)
          emitter.label("glsc_exp_mset")
          emitter.sw(T1, 0x70, V1) # fog_mode = 3 or 4
          emitter.sw(S1, 0x78, V1) # fog_density
          emitter.j("glsc_ret")
          emitter.nop

          # op == 20: layered_fog_y_range(y_start_f32_bits: S1, y_end_f32_bits: S2 -> fog_mode = 5)
          # Pairs with op 18 (distance range at +0x60..+0x68) to combine horizon Z-fog with world-Y ground/canopy mist.
          emitter.label("glsc_chk_op20")
          emitter.ori(T0, ZERO, 20)
          emitter.bne(S0, T0, "glsc_ret")
          emitter.nop
          emitter.ori(T1, ZERO, 5)
          emitter.sw(T1, 0x70, V1)  # fog_mode = 5 (layered Z + world-Y)
          emitter.sw(S1, 0x940, V1) # fog_layer_y_start
          emitter.sw(S2, 0x948, V1) # fog_layer_y_end
          emitter.mtc1(S1, F1)
          emitter.mtc1(S2, F2)
          emitter.sub_s(F3, F2, F1)
          emitter.abs_s(F4, F3)
          emitter.li(T1, 0x3C23D70A_u32) # 0.01f min |span|
          emitter.mtc1(T1, F5)
          emitter.c_lt_s(F4, F5)
          emitter.bc1f("glsc_lyf_ok")
          emitter.nop
          emitter.mfc1(T2, F3)
          emitter.bltz(T2, "glsc_lyf_neg")
          emitter.nop
          emitter.mov_s(F3, F5)
          emitter.j("glsc_lyf_ok")
          emitter.nop
          emitter.label("glsc_lyf_neg")
          emitter.neg_s(F3, F5)
          emitter.label("glsc_lyf_ok")
          emitter.li(T1, 0x437F0000_u32) # 255.0f
          emitter.mtc1(T1, F5)
          emitter.div_s_fpu(F5, F5, F3)
          emitter.swc1(F5, 0x944, V1) # signed fog_layer_y_inv_range

          emitter.label("glsc_ret")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_GLColor" # A0 = packed 0..255 RGBA
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.sw(A0, 0x14, V1) # raw 0..255 RGBA
          # Convert 0..255 alpha -> calibrated PS2 GS 0x00..0x80 alpha ((a == 0) ? 0 : (a + 1) >> 1)
          emitter.srl(T0, A0, 24)
          emitter.beqz(T0, "glcol_a_ready")
          emitter.nop
          emitter.addiu(T0, T0, 1)
          emitter.srl(T0, T0, 1)
          emitter.label("glcol_a_ready")
          emitter.sll(T0, T0, 24)
          emitter.li(T1, 0x00FFFFFF_u32)
          emitter.and_(T2, A0, T1)
          emitter.or_(T2, T2, T0)
          emitter.sw(T2, 0x18, V1) # cur_rgba_ps2
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLTexCoord" # A0 = u_f32, A1 = v_f32
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.sw(A0, 0x1C, V1)
          emitter.sw(A1, 0x20, V1)
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLLoadIdentity"
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.lw(T0, 0x04, V1)
          emitter.sll(T0, T0, 6)
          emitter.addiu(A0, V1, 0x200)
          emitter.addu(A0, A0, T0)
          emitter.call("gl3d_write_ident")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLPushMatrix"
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.lw(T0, 0x04, V1) # depth
          emitter.sltiu(T1, T0, 15)
          emitter.beqz(T1, "glpush_ret")
          emitter.nop
          emitter.sll(T2, T0, 6)
          emitter.addiu(T3, V1, 0x200)
          emitter.addu(T3, T3, T2)  # src M[depth]
          emitter.addiu(T4, T3, 64) # dst M[depth + 1]
          16.times do |wi|
            emitter.lw(T5, wi * 4, T3)
            emitter.sw(T5, wi * 4, T4)
          end
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 0x04, V1)
          emitter.label("glpush_ret")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLPopMatrix"
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.lw(T0, 0x04, V1)
          emitter.blez(T0, "glpop_ret")
          emitter.nop
          emitter.addiu(T0, T0, -1)
          emitter.sw(T0, 0x04, V1)
          emitter.label("glpop_ret")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLTranslate" # A0 = tx_f32, A1 = ty_f32, A2 = tz_f32
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.lw(T0, 0x04, V1)
          emitter.sll(T0, T0, 6)
          emitter.addiu(T1, V1, 0x200)
          emitter.addu(T1, T1, T0) # M
          emitter.mtc1(A0, F1)     # tx
          emitter.mtc1(A1, F2)     # ty
          emitter.mtc1(A2, F3)     # tz
          # Col3[r] += Col0[r]*tx + Col1[r]*ty + Col2[r]*tz for r = 0..2
          3.times do |r|
            off = r * 4
            emitter.lwc1(F4, off + 48, T1)
            emitter.lwc1(F5, off + 0, T1); emitter.mul_s(F5, F5, F1); emitter.add_s(F4, F4, F5)
            emitter.lwc1(F5, off + 16, T1); emitter.mul_s(F5, F5, F2); emitter.add_s(F4, F4, F5)
            emitter.lwc1(F5, off + 32, T1); emitter.mul_s(F5, F5, F3); emitter.add_s(F4, F4, F5)
            emitter.swc1(F4, off + 48, T1)
          end
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLScale" # A0 = sx_f32, A1 = sy_f32, A2 = sz_f32
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("gl3d_ensure_init")
          emitter.lw(T0, 0x04, V1)
          emitter.sll(T0, T0, 6)
          emitter.addiu(T1, V1, 0x200)
          emitter.addu(T1, T1, T0) # M
          emitter.mtc1(A0, F1)
          emitter.mtc1(A1, F2)
          emitter.mtc1(A2, F3)
          3.times do |r|
            off = r * 4
            emitter.lwc1(F4, off + 0, T1); emitter.mul_s(F4, F4, F1); emitter.swc1(F4, off + 0, T1)
            emitter.lwc1(F4, off + 16, T1); emitter.mul_s(F4, F4, F2); emitter.swc1(F4, off + 16, T1)
            emitter.lwc1(F4, off + 32, T1); emitter.mul_s(F4, F4, F3); emitter.swc1(F4, off + 32, T1)
          end
          emitter.move(V0, ZERO)
          emitter.lw(RA, 12, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 16)
        when "Citrine_GLRotate" # A0 = angle_deg_f32, A1 = ax_f32, A2 = ay_f32, A3 = az_f32
          emitter.addiu(SP, SP, -112)
          emitter.sw(RA, 108, SP)
          emitter.sw(S0, 104, SP)
          emitter.sw(S1, 100, SP)
          emitter.sw(A1, 0, SP) # ax
          emitter.sw(A2, 4, SP) # ay
          emitter.sw(A3, 8, SP) # az

          # rad = angle_deg * (PI / 180.0f) (0x3C8EFA35)
          emitter.mtc1(A0, F1)
          emitter.li(T0, 0x3C8EFA35_u32)
          emitter.mtc1(T0, F2)
          emitter.mul_s(F1, F1, F2)
          emitter.mfc1(S1, F1) # S1 = rad_bits

          emitter.call("gl3d_ensure_init")
          emitter.move(S0, V1)

          emitter.move(A0, S1)
          emitter.call("Citrine_MathSin")
          emitter.sw(V0, 12, SP) # sin

          emitter.move(A0, S1)
          emitter.call("Citrine_MathCos")
          emitter.sw(V0, 16, SP) # cos

          # Normalize axis (ax, ay, az)
          emitter.lwc1(F1, 0, SP)
          emitter.lwc1(F2, 4, SP)
          emitter.lwc1(F3, 8, SP)
          emitter.mul_s(F4, F1, F1)
          emitter.mul_s(F5, F2, F2); emitter.add_s(F4, F4, F5)
          emitter.mul_s(F5, F3, F3); emitter.add_s(F4, F4, F5)
          emitter.mfc1(T0, F4)
          emitter.lui(T1, 0x3400) # > ~1.2e-7f?
          emitter.sltu(T1, T1, T0)
          emitter.beqz(T1, "glrot_done")
          emitter.nop
          emitter.sqrt_s(F4, F4)
          emitter.div_s_fpu(F1, F1, F4) # nx
          emitter.div_s_fpu(F2, F2, F4) # ny
          emitter.div_s_fpu(F3, F3, F4) # nz

          emitter.lwc1(F4, 12, SP) # s
          emitter.lwc1(F5, 16, SP) # c
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F6)      # 1.0f
          emitter.sub_s(F6, F6, F5) # t = 1 - c

          # Build 3x3 Rodrigues rotation R at 20..52(SP) (column-major: R00,R10,R20, R01,R11,R21, R02,R12,R22)
          # Col 0: (nx*nx*t + c, ny*nx*t + nz*s, nz*nx*t - ny*s)
          emitter.mul_s(F7, F1, F6)                                                                                 # nx*t
          emitter.mul_s(F8, F1, F7); emitter.add_s(F8, F8, F5); emitter.swc1(F8, 20, SP)                            # R00
          emitter.mul_s(F8, F2, F7); emitter.mul_s(F9, F3, F4); emitter.add_s(F8, F8, F9); emitter.swc1(F8, 24, SP) # R10
          emitter.mul_s(F8, F3, F7); emitter.mul_s(F9, F2, F4); emitter.sub_s(F8, F8, F9); emitter.swc1(F8, 28, SP) # R20

          # Col 1: (nx*ny*t - nz*s, ny*ny*t + c, nz*ny*t + nx*s)
          emitter.mul_s(F7, F2, F6)                                                                                 # ny*t
          emitter.mul_s(F8, F1, F7); emitter.mul_s(F9, F3, F4); emitter.sub_s(F8, F8, F9); emitter.swc1(F8, 32, SP) # R01
          emitter.mul_s(F8, F2, F7); emitter.add_s(F8, F8, F5); emitter.swc1(F8, 36, SP)                            # R11
          emitter.mul_s(F8, F3, F7); emitter.mul_s(F9, F1, F4); emitter.add_s(F8, F8, F9); emitter.swc1(F8, 40, SP) # R21

          # Col 2: (nx*nz*t + ny*s, ny*nz*t - nx*s, nz*nz*t + c)
          emitter.mul_s(F7, F3, F6)                                                                                 # nz*t
          emitter.mul_s(F8, F1, F7); emitter.mul_s(F9, F2, F4); emitter.add_s(F8, F8, F9); emitter.swc1(F8, 44, SP) # R02
          emitter.mul_s(F8, F2, F7); emitter.mul_s(F9, F1, F4); emitter.sub_s(F8, F8, F9); emitter.swc1(F8, 48, SP) # R12
          emitter.mul_s(F8, F3, F7); emitter.add_s(F8, F8, F5); emitter.swc1(F8, 52, SP)                            # R22

          # Post-multiply M[:, 0..2] = M[:, 0..2] * R (row-by-row for r = 0..2 using 56..92(SP) temp)
          emitter.lw(T0, 0x04, S0)
          emitter.sll(T0, T0, 6)
          emitter.addiu(T1, S0, 0x200)
          emitter.addu(T1, T1, T0) # T1 = M

          3.times do |r|
            off = r * 4
            emitter.lwc1(F1, off + 0, T1)  # M[r,0]
            emitter.lwc1(F2, off + 16, T1) # M[r,1]
            emitter.lwc1(F3, off + 32, T1) # M[r,2]
            3.times do |c_idx|
              roff = 20 + c_idx * 12
              emitter.lwc1(F4, roff + 0, SP); emitter.mul_s(F5, F1, F4)
              emitter.lwc1(F4, roff + 4, SP); emitter.mul_s(F6, F2, F4); emitter.add_s(F5, F5, F6)
              emitter.lwc1(F4, roff + 8, SP); emitter.mul_s(F6, F3, F4); emitter.add_s(F5, F5, F6)
              emitter.swc1(F5, off + c_idx * 16, T1)
            end
          end

          emitter.label("glrot_done")
          emitter.move(V0, ZERO)
          emitter.lw(S1, 100, SP)
          emitter.lw(S0, 104, SP)
          emitter.lw(RA, 108, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 112)
        when "Citrine_GLBegin" # A0 = GLMode (0..7)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.andi(S0, A0, 7)
          emitter.call("gl3d_ensure_init")
          emitter.sw(S0, 0x08, V1)   # gl_mode
          emitter.sw(ZERO, 0x0C, V1) # vtx_count = 0

          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x100, T0) # mode3d_active
          emitter.sw(T1, 0x10, V1)  # gl_in_3d
          emitter.beqz(T1, "glb_ret")
          emitter.nop

          # 3D mode setup: emit centered guard-band XYOFFSET_1, optional TEX0_1/TEX1_1/CLAMP_1, and PRIM!
          emitter.lw(T2, 0x90, T0) # gif_cursor
          emitter.beqz(T2, "glb_ret")
          emitter.nop
          emitter.lui(T3, 0x309F)
          emitter.sltu(T3, T2, T3)
          emitter.beqz(T3, "glb_ret")
          emitter.nop

          # QW0: XYOFFSET_1 = ((2048 - vp_cx)<<4, (2048 - vp_cy)<<4) (defaults to 0x6C00, 0x7200)
          emitter.ori(T4, ZERO, 0x6C00)
          emitter.ori(T5, ZERO, 0x7200)
          emitter.lw(T6, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T6, "glb_xyo_st")
          emitter.nop
          emitter.ori(T6, ZERO, 2048)
          emitter.lw(T4, MM::SPRAM_VP_CX, T0); emitter.subu(T4, T6, T4); emitter.sll(T4, T4, 4)
          emitter.lw(T5, MM::SPRAM_VP_CY, T0); emitter.subu(T5, T6, T5); emitter.sll(T5, T5, 4)
          emitter.label("glb_xyo_st")
          emitter.sw(T4, 0, T2); emitter.sw(T5, 4, T2); emitter.ori(T6, ZERO, 0x18); emitter.sw(T6, 8, T2); emitter.sw(ZERO, 12, T2)
          # QW1: ZBUF_1 (0x4E) -> ZBP=140, PSMZ32, ZMSK=zmsk
          emitter.ori(T4, ZERO, 140)
          emitter.lw(T5, 0x30, V1)
          emitter.sw(T4, 16, T2); emitter.sw(T5, 20, T2); emitter.ori(T6, ZERO, 0x4E); emitter.sw(T6, 24, T2); emitter.sw(ZERO, 28, T2)
          # QW2: TEST_1 (0x47) -> ZTE=1, ZTST=ztst | alpha_test_bits
          emitter.lw(T5, 0x34, V1)
          emitter.sll(T4, T5, 17)
          emitter.lui(T5, 0x0001)
          emitter.or_(T4, T4, T5)
          emitter.lw(T5, 0x4C, V1)
          emitter.or_(T4, T4, T5)
          emitter.sw(T4, 32, T2); emitter.sw(ZERO, 36, T2); emitter.ori(T6, ZERO, 0x47); emitter.sw(T6, 40, T2); emitter.sw(ZERO, 44, T2)
          emitter.addiu(T2, T2, 48)
          emitter.ori(T7, ZERO, 3) # qwc_added = 3

          # Optional texture setup if bound_tex_slot != 0 and mode >= 4 (triangle topologies)
          emitter.lw(A0, 0x3C, V1)
          emitter.beqz(A0, "glb_emit_prim")
          emitter.nop
          emitter.sltiu(T4, S0, 4)
          emitter.bnez(T4, "glb_emit_prim")
          emitter.nop
          emitter.sw(V1, 20, SP)
          emitter.sw(T2, 16, SP)
          emitter.call("gl3d_build_tex0") # V0 = tex0_lo, V1 = tex0_hi
          emitter.lw(T2, 16, SP)
          emitter.lw(T8, 20, SP)
          emitter.sw(V0, 0, T2); emitter.sw(V1, 4, T2); emitter.ori(T6, ZERO, 0x06); emitter.sw(T6, 8, T2); emitter.sw(ZERO, 12, T2)
          emitter.lw(T4, 0x50, T8) # TEX1_1 (0x60 bilinear or 0x00 nearest)
          emitter.sw(T4, 16, T2); emitter.sw(ZERO, 20, T2); emitter.ori(T6, ZERO, 0x14); emitter.sw(T6, 24, T2); emitter.sw(ZERO, 28, T2)
          emitter.lw(T4, 0x54, T8) # CLAMP_1 (0x00 repeat or 0x05 clamp-to-edge)
          emitter.sw(T4, 32, T2); emitter.sw(ZERO, 36, T2); emitter.ori(T6, ZERO, 0x08); emitter.sw(T6, 40, T2); emitter.sw(ZERO, 44, T2)
          emitter.addiu(T2, T2, 48)
          emitter.ori(T7, ZERO, 6)
          emitter.move(V1, T8)

          emitter.label("glb_emit_prim")
          # Compute GS PRIM: POINTS(0)->Sprite(6), LINES..LOOP(1..3)->Line(1), TRIS..QUADS(4..7)->Tri(3)
          emitter.bnez(S0, "glb_not_pts")
          emitter.nop
          emitter.ori(T4, ZERO, 6) # Sprite for 3D point cloud
          emitter.j("glb_prim_flags")
          emitter.nop
          emitter.label("glb_not_pts")
          emitter.sltiu(T5, S0, 4)
          emitter.beqz(T5, "glb_is_tri")
          emitter.nop
          emitter.ori(T4, ZERO, 1) # Line
          emitter.j("glb_prim_iip")
          emitter.nop
          emitter.label("glb_is_tri")
          emitter.ori(T4, ZERO, 3) # Triangle
          emitter.lw(T5, 0x3C, V1)
          emitter.beqz(T5, "glb_prim_iip")
          emitter.nop
          emitter.ori(T4, T4, 0x10) # TME = 1, FST = 0 (Perspective-Correct Hardware STQ!)

          emitter.label("glb_prim_iip")
          emitter.lw(T5, 0x40, V1) # shade_smooth
          emitter.beqz(T5, "glb_prim_flags")
          emitter.nop
          emitter.ori(T4, T4, 0x08) # IIP = 1 (Gouraud per-vertex interpolation!)

          emitter.label("glb_prim_flags")
          emitter.lw(T5, 0x58, V1) # fog_enabled
          emitter.beqz(T5, "glb_prim_chk_abe")
          emitter.nop
          emitter.ori(T4, T4, 0x20) # FGE = 1 (Hardware GS Distance Fogging!)
          emitter.label("glb_prim_chk_abe")
          emitter.lw(T5, 0x24, V1) # blend_active
          emitter.beqz(T5, "glb_prim_write")
          emitter.nop
          emitter.ori(T4, T4, 0x40) # ABE = 1 (Hardware ALPHA_1 Blending!)

          emitter.label("glb_prim_write")
          emitter.sw(T4, 0, T2); emitter.sw(ZERO, 4, T2); emitter.sw(ZERO, 8, T2); emitter.sw(ZERO, 12, T2)
          emitter.addiu(T2, T2, 16)
          emitter.addiu(T7, T7, 1)
          emitter.lui(T0, 0x7000)
          emitter.sw(T2, 0x90, T0)
          emitter.lw(T5, 0x94, T0)
          emitter.addu(T5, T5, T7)
          emitter.sw(T5, 0x94, T0)

          emitter.label("glb_ret")
          emitter.move(V0, ZERO)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_GLEnd"
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.call("gl3d_ensure_init")
          emitter.move(S0, V1)

          # Close LINE_LOOP (mode == 3 && vtx_count >= 2)
          emitter.lw(T0, 0x08, S0)
          emitter.ori(T1, ZERO, 3)
          emitter.bne(T0, T1, "gle_restore")
          emitter.nop
          emitter.lw(T2, 0x0C, S0)
          emitter.sltiu(T3, T2, 2)
          emitter.bnez(T3, "gle_restore")
          emitter.nop
          emitter.addiu(A0, S0, 0x098) # v_slot0 (last)
          emitter.addiu(A1, S0, 0x080) # v_first (first)
          emitter.lw(T4, 0x10, S0)
          emitter.beqz(T4, "gle_loop_2d")
          emitter.nop
          emitter.call("gl3d_emit_line3d")
          emitter.j("gle_restore")
          emitter.nop
          emitter.label("gle_loop_2d")
          emitter.call("gl3d_emit_line2d")

          emitter.label("gle_restore")
          emitter.sw(ZERO, 0x0C, S0) # vtx_count = 0
          emitter.lw(T0, 0x10, S0)   # was 3D?
          emitter.beqz(T0, "gle_chk_flush")
          emitter.nop
          emitter.sw(ZERO, 0x10, S0)
          # Restore XYOFFSET_1 = (0, 0)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "gle_ret")
          emitter.nop
          emitter.lui(T2, 0x309F)
          emitter.sltu(T2, T1, T2)
          emitter.beqz(T2, "gle_chk_flush")
          emitter.nop
          emitter.sw(ZERO, 0, T1); emitter.sw(ZERO, 4, T1); emitter.ori(T3, ZERO, 0x18); emitter.sw(T3, 8, T1); emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)

          # Mid-frame GS GIF DMA emergency auto-flush when staging buffer exceeds 1.50 MB (>= 0x30980000),
          # leaving 512 KB of staging headroom while normal 3D frames defer GS writes until Citrine_EndDrawing!
          emitter.label("gle_chk_flush")
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.li(T2, 0x30980000_u32)
          emitter.sltu(T2, T1, T2)
          emitter.bnez(T2, "gle_ret")
          emitter.nop
          emitter.lw(S0, 0x94, T0)
          emitter.blez(S0, "gle_ret")
          emitter.nop
          emitter.lui(S1, 0x3080)
          emitter.label("gle_fl_loop")
          emitter.ori(T2, ZERO, 32760)
          emitter.sltu(T3, T2, S0)
          emitter.beqz(T3, "gle_fl_last")
          emitter.nop
          emitter.move(S2, T2)
          emitter.j("gle_fl_kick")
          emitter.nop
          emitter.label("gle_fl_last")
          emitter.move(S2, S0)
          emitter.label("gle_fl_kick")
          emitter.lui(T3, 0x1000); emitter.ori(T3, T3, 0xA000)
          emitter.label("gle_fl_pre")
          emitter.lw(T4, 0, T3); emitter.andi(T4, T4, 0x0100); emitter.bnez(T4, "gle_fl_pre"); emitter.nop
          emitter.ori(T4, S2, 0x8000); emitter.sw(T4, 0, S1)
          emitter.lui(T4, 0x1000); emitter.sw(T4, 4, S1)
          emitter.ori(T4, ZERO, 0x0E); emitter.sw(T4, 8, S1)
          emitter.sw(ZERO, 12, S1)
          emitter.emit(0x0000000F_u32) # sync.l
          emitter.lui(T5, 0x0FFF); emitter.ori(T5, T5, 0xFFFF); emitter.and_(T4, S1, T5)
          emitter.sw(T4, 0x10, T3) # D2_MADR
          emitter.addiu(T4, S2, 1)
          emitter.sw(T4, 0x20, T3) # D2_QWC
          emitter.ori(T4, ZERO, 0x0101)
          emitter.sw(T4, 0x00, T3) # D2_CHCR
          emitter.label("gle_fl_post")
          emitter.lw(T4, 0, T3); emitter.andi(T4, T4, 0x0100); emitter.bnez(T4, "gle_fl_post"); emitter.nop
          emitter.subu(S0, S0, S2)
          emitter.blez(S0, "gle_fl_done")
          emitter.nop
          emitter.sll(T5, S2, 4); emitter.addu(S1, S1, T5)
          emitter.j("gle_fl_loop")
          emitter.nop
          emitter.label("gle_fl_done")
          emitter.lui(T0, 0x7000)
          emitter.lui(T1, 0x3080); emitter.ori(T1, T1, 0x0010)
          emitter.sw(T1, 0x90, T0)
          emitter.sw(ZERO, 0x94, T0)

          emitter.label("gle_ret")
          emitter.move(V0, ZERO)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_GLVertex" # A0 = x_f32, A1 = y_f32, A2 = z_f32
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # GL_STATE_BSS_BASE
          emitter.sw(S1, 36, SP) # vtx_count before increment
          emitter.sw(S2, 32, SP) # gl_mode

          emitter.call("gl3d_ensure_init")
          emitter.move(S0, V1)

          # Transform (x, y, z, 1.0) through active 4x4 ModelView matrix M -> (F4=wx, F5=wy, F6=wz)
          emitter.lw(T0, 0x04, S0)
          emitter.sll(T0, T0, 6)
          emitter.addiu(T1, S0, 0x200)
          emitter.addu(T1, T1, T0) # T1 = M
          emitter.mtc1(A0, F1)
          emitter.mtc1(A1, F2)
          emitter.mtc1(A2, F3)

          emitter.lwc1(F4, 48, T1)
          emitter.lwc1(F7, 0, T1); emitter.mul_s(F7, F7, F1); emitter.add_s(F4, F4, F7)
          emitter.lwc1(F7, 16, T1); emitter.mul_s(F7, F7, F2); emitter.add_s(F4, F4, F7)
          emitter.lwc1(F7, 32, T1); emitter.mul_s(F7, F7, F3); emitter.add_s(F4, F4, F7) # F4 = wx

          emitter.lwc1(F5, 52, T1)
          emitter.lwc1(F7, 4, T1); emitter.mul_s(F7, F7, F1); emitter.add_s(F5, F5, F7)
          emitter.lwc1(F7, 20, T1); emitter.mul_s(F7, F7, F2); emitter.add_s(F5, F5, F7)
          emitter.lwc1(F7, 36, T1); emitter.mul_s(F7, F7, F3); emitter.add_s(F5, F5, F7) # F5 = wy

          emitter.lwc1(F6, 56, T1)
          emitter.lwc1(F7, 8, T1); emitter.mul_s(F7, F7, F1); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F7, 24, T1); emitter.mul_s(F7, F7, F2); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F7, 40, T1); emitter.mul_s(F7, F7, F3); emitter.add_s(F6, F6, F7) # F6 = wz

          emitter.lw(S1, 0x0C, S0) # vtx_count
          emitter.addiu(T2, S1, 1)
          emitter.sw(T2, 0x0C, S0)
          emitter.lw(S2, 0x08, S0) # gl_mode

          emitter.lw(T3, 0x10, S0) # gl_in_3d
          emitter.bnez(T3, "glv_3d_path")
          emitter.nop

          # -----------------------------------------------------------------
          # 2D Screen-Space Path (mode3d_active == 0): store {sx_i32, sy_i32, 0, u, v, col} in v_cur
          # -----------------------------------------------------------------
          emitter.cvt_w_s(F4, F4); emitter.mfc1(T4, F4) # sx
          emitter.cvt_w_s(F5, F5); emitter.mfc1(T5, F5) # sy
          emitter.sw(T4, 0x0E0, S0)
          emitter.sw(T5, 0x0E4, S0)
          emitter.sw(ZERO, 0x0E8, S0)
          emitter.lw(T6, 0x1C, S0); emitter.sw(T6, 0x0EC, S0)
          emitter.lw(T6, 0x20, S0); emitter.sw(T6, 0x0F0, S0)
          # Use calibrated PS2 alpha when blend_active != 0, else raw 255 RGBA
          emitter.lw(T6, 0x14, S0)
          emitter.lw(T7, 0x24, S0)
          emitter.beqz(T7, "glv_2d_col_ok")
          emitter.nop
          emitter.lw(T6, 0x18, S0)
          emitter.label("glv_2d_col_ok")
          emitter.sw(T6, 0x0F4, S0)
          emitter.j("glv_assemble")
          emitter.nop

          # -----------------------------------------------------------------
          # 3D Camera-Space Path (mode3d_active == 1): transform (wx, wy, wz) -> (xc, yc, zc)
          # -----------------------------------------------------------------
          emitter.label("glv_3d_path")
          emitter.lui(T0, 0x7000)
          emitter.lwc1(F1, 0x104, T0); emitter.sub_s(F4, F4, F1) # dx
          emitter.lwc1(F2, 0x108, T0); emitter.sub_s(F5, F5, F2) # dy
          emitter.lwc1(F3, 0x10C, T0); emitter.sub_s(F6, F6, F3) # dz

          # xc = dx*rx + dy*ry + dz*rz
          emitter.lwc1(F7, 0x110, T0); emitter.mul_s(F8, F4, F7)
          emitter.lwc1(F7, 0x114, T0); emitter.mul_s(F9, F5, F7); emitter.add_s(F8, F8, F9)
          emitter.lwc1(F7, 0x118, T0); emitter.mul_s(F9, F6, F7); emitter.add_s(F8, F8, F9)
          emitter.swc1(F8, 0x0E0, S0)

          # yc = dx*ux + dy*uy + dz*uz
          emitter.lwc1(F7, 0x11C, T0); emitter.mul_s(F8, F4, F7)
          emitter.lwc1(F7, 0x120, T0); emitter.mul_s(F9, F5, F7); emitter.add_s(F8, F8, F9)
          emitter.lwc1(F7, 0x124, T0); emitter.mul_s(F9, F6, F7); emitter.add_s(F8, F8, F9)
          emitter.swc1(F8, 0x0E4, S0)

          # zc = dx*fx + dy*fy + dz*fz
          emitter.lwc1(F7, 0x128, T0); emitter.mul_s(F8, F4, F7)
          emitter.lwc1(F7, 0x12C, T0); emitter.mul_s(F9, F5, F7); emitter.add_s(F8, F8, F9)
          emitter.lwc1(F7, 0x130, T0); emitter.mul_s(F9, F6, F7); emitter.add_s(F8, F8, F9)
          emitter.swc1(F8, 0x0E8, S0)

          emitter.lw(T4, 0x1C, S0); emitter.sw(T4, 0x0EC, S0) # u
          emitter.lw(T4, 0x20, S0); emitter.sw(T4, 0x0F0, S0) # v
          emitter.lw(T6, 0x18, S0)                            # cur_rgba_ps2

          # When texture is bound on triangle modes, scale RGB 0..255 -> 0..128 so White = 1.0x MODULATE!
          emitter.lw(T5, 0x3C, S0)
          emitter.beqz(T5, "glv_3d_col_st")
          emitter.nop
          emitter.sltiu(T5, S2, 4)
          emitter.bnez(T5, "glv_3d_col_st")
          emitter.nop
          emitter.li(T4, 0xFF000000_u32)
          emitter.and_(T4, T6, T4) # keep calibrated alpha
          emitter.andi(T5, T6, 0xFF); emitter.addiu(T5, T5, 1); emitter.srl(T5, T5, 1); emitter.or_(T4, T4, T5)
          emitter.srl(T5, T6, 8); emitter.andi(T5, T5, 0xFF); emitter.addiu(T5, T5, 1); emitter.srl(T5, T5, 1); emitter.sll(T5, T5, 8); emitter.or_(T4, T4, T5)
          emitter.srl(T5, T6, 16); emitter.andi(T5, T5, 0xFF); emitter.addiu(T5, T5, 1); emitter.srl(T5, T5, 1); emitter.sll(T5, T5, 16); emitter.or_(T6, T4, T5)

          emitter.label("glv_3d_col_st")
          emitter.sw(T6, 0x0F4, S0)

          # -----------------------------------------------------------------
          # Shared 2D / 3D Topology Assembler (POINTS..QUADS)
          # -----------------------------------------------------------------
          emitter.label("glv_assemble")
          emitter.beqz(S2, "glv_m_points")
          emitter.ori(T0, ZERO, 1); emitter.beq(S2, T0, "glv_m_lines")
          emitter.ori(T0, ZERO, 2); emitter.beq(S2, T0, "glv_m_lstrip")
          emitter.ori(T0, ZERO, 3); emitter.beq(S2, T0, "glv_m_lstrip")
          emitter.ori(T0, ZERO, 4); emitter.beq(S2, T0, "glv_m_tris")
          emitter.ori(T0, ZERO, 5); emitter.beq(S2, T0, "glv_m_tstrip")
          emitter.ori(T0, ZERO, 6); emitter.beq(S2, T0, "glv_m_tfan")
          emitter.ori(T0, ZERO, 7); emitter.beq(S2, T0, "glv_m_quads")
          emitter.nop
          emitter.j("glv_exit")
          emitter.nop

          # Mode 0: POINTS
          emitter.label("glv_m_points")
          emitter.lw(T0, 0x10, S0)
          emitter.beqz(T0, "glv_pts_2d")
          emitter.nop
          emitter.addiu(A0, S0, 0x0E0)
          emitter.call("gl3d_emit_point3d")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_pts_2d")
          emitter.lw(A0, 0x0E0, S0)
          emitter.lw(A1, 0x0E4, S0)
          emitter.lw(A2, 0x048, S0)
          emitter.move(A3, A2)
          emitter.lw(T1, 0x0F4, S0)
          emitter.sw(T1, 16, SP)
          emitter.call("Citrine_DrawRectangle")
          emitter.j("glv_exit")
          emitter.nop

          # Mode 1: LINES
          emitter.label("glv_m_lines")
          emitter.andi(T0, S1, 1)
          emitter.bnez(T0, "glv_lines_go")
          emitter.nop
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_lines_go")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0)
          emitter.call("gl3d_dispatch_line")
          emitter.j("glv_exit")
          emitter.nop

          # Mode 2 & 3: LINE_STRIP & LINE_LOOP
          emitter.label("glv_m_lstrip")
          emitter.bnez(S1, "glv_ls_go")
          emitter.nop
          emitter.addiu(A0, S0, 0x080); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_ls_go")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0)
          emitter.call("gl3d_dispatch_line")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop

          # Mode 4: TRIANGLES
          emitter.label("glv_m_tris")
          emitter.ori(T0, ZERO, 3)
          emitter.divu(S1, T0)
          emitter.mfhi(T0)
          emitter.bnez(T0, "glv_tri_12")
          emitter.nop
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_tri_12")
          emitter.ori(T1, ZERO, 1)
          emitter.bne(T0, T1, "glv_tri_go")
          emitter.nop
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_tri_go")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0B0); emitter.addiu(A2, S0, 0x0E0)
          emitter.call("gl3d_dispatch_tri")
          emitter.j("glv_exit")
          emitter.nop

          # Mode 5: TRIANGLE_STRIP (alternating parity preserves consistent CCW front-face winding!)
          emitter.label("glv_m_tstrip")
          emitter.bnez(S1, "glv_ts_1")
          emitter.nop
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_ts_1")
          emitter.ori(T0, ZERO, 1)
          emitter.bne(S1, T0, "glv_ts_go")
          emitter.nop
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_ts_go")
          emitter.andi(T0, S1, 1)
          emitter.bnez(T0, "glv_ts_odd")
          emitter.nop
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0B0); emitter.addiu(A2, S0, 0x0E0)
          emitter.call("gl3d_dispatch_tri")
          emitter.j("glv_ts_shift")
          emitter.nop
          emitter.label("glv_ts_odd")
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x098); emitter.addiu(A2, S0, 0x0E0)
          emitter.call("gl3d_dispatch_tri")
          emitter.label("glv_ts_shift")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0B0); emitter.call("gl3d_copy_vtx")
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop

          # Mode 6: TRIANGLE_FAN
          emitter.label("glv_m_tfan")
          emitter.bnez(S1, "glv_tf_1")
          emitter.nop
          emitter.addiu(A0, S0, 0x080); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_tf_1")
          emitter.ori(T0, ZERO, 1)
          emitter.bne(S1, T0, "glv_tf_go")
          emitter.nop
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_tf_go")
          emitter.addiu(A0, S0, 0x080); emitter.addiu(A1, S0, 0x0B0); emitter.addiu(A2, S0, 0x0E0)
          emitter.call("gl3d_dispatch_tri")
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop

          # Mode 7: QUADS -> (v_slot0, v_slot1, v_slot2) + (v_slot0, v_slot2, v_cur)
          emitter.label("glv_m_quads")
          emitter.andi(T0, S1, 3)
          emitter.bnez(T0, "glv_q_1")
          emitter.nop
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_q_1")
          emitter.ori(T1, ZERO, 1)
          emitter.bne(T0, T1, "glv_q_2")
          emitter.nop
          emitter.addiu(A0, S0, 0x0B0); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_q_2")
          emitter.ori(T1, ZERO, 2)
          emitter.bne(T0, T1, "glv_q_go")
          emitter.nop
          emitter.addiu(A0, S0, 0x0C8); emitter.addiu(A1, S0, 0x0E0); emitter.call("gl3d_copy_vtx")
          emitter.j("glv_exit")
          emitter.nop
          emitter.label("glv_q_go")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0B0); emitter.addiu(A2, S0, 0x0C8)
          emitter.call("gl3d_dispatch_tri")
          emitter.addiu(A0, S0, 0x098); emitter.addiu(A1, S0, 0x0C8); emitter.addiu(A2, S0, 0x0E0)
          emitter.call("gl3d_dispatch_tri")

          emitter.label("glv_exit")
          emitter.move(V0, ZERO)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        else
          return false
        end
        true
      end

      private def self.emit_gl_3d_internal_helpers(emitter : MipsEmitter)
        # ---------------------------------------------------------------------
        # 1. gl3d_ensure_init: preserves A0..A3, returns V1 = GL_STATE_BSS_BASE
        # ---------------------------------------------------------------------
        emitter.label("gl3d_ensure_init")
        emitter.li(V1, MM::GL_STATE_BSS_BASE)
        emitter.lw(T0, 0x00, V1)
        emitter.beqz(T0, "gl3d_do_init")
        emitter.nop
        emitter.jr(RA)
        emitter.nop

        emitter.label("gl3d_do_init")
        emitter.ori(T0, ZERO, 1)
        emitter.sw(T0, 0x00, V1)   # mat_inited = 1
        emitter.sw(ZERO, 0x04, V1) # mat_depth = 0
        emitter.sw(ZERO, 0x0C, V1) # vtx_count = 0
        emitter.sw(ZERO, 0x10, V1) # gl_in_3d = 0
        emitter.li(T1, 0xFFFFFFFF_u32)
        emitter.sw(T1, 0x14, V1) # cur_rgba_255
        emitter.li(T1, 0x80FFFFFF_u32)
        emitter.sw(T1, 0x18, V1)   # cur_rgba_ps2
        emitter.sw(ZERO, 0x1C, V1) # cur_u
        emitter.sw(ZERO, 0x20, V1) # cur_v
        emitter.sw(ZERO, 0x24, V1) # blend_active = 0
        emitter.ori(T1, ZERO, 0x44)
        emitter.sw(T1, 0x28, V1) # alpha1_lo
        emitter.ori(T1, ZERO, 0x80)
        emitter.sw(T1, 0x2C, V1)   # alpha1_fix
        emitter.sw(ZERO, 0x30, V1) # zmsk = 0
        emitter.ori(T1, ZERO, 2)
        emitter.sw(T1, 0x34, V1)   # ztst = GEQUAL
        emitter.sw(T0, 0x38, V1)   # colclamp = 1
        emitter.sw(ZERO, 0x3C, V1) # bound_tex_slot = 0
        emitter.sw(T0, 0x40, V1)   # shade_smooth = 1
        emitter.sw(ZERO, 0x44, V1) # cull_mode = 0
        emitter.ori(T1, ZERO, 3)
        emitter.sw(T1, 0x48, V1)   # point_size = 3
        emitter.sw(ZERO, 0x4C, V1) # alpha_test_bits = 0
        emitter.move(T1, ZERO)
        emitter.lw(T2, 0x6C, V1)
        emitter.bnez(T2, "gl3d_init_tex1")
        emitter.nop
        emitter.ori(T1, ZERO, 0x60)
        emitter.label("gl3d_init_tex1")
        emitter.sw(T1, 0x50, V1)   # tex1_lo = 0x00 if force_nearest else 0x60 (bilinear default)
        emitter.sw(ZERO, 0x54, V1) # clamp_lo = 0x00 (repeat default)
        emitter.sw(ZERO, 0x58, V1) # fog_enabled = 0
        emitter.sw(ZERO, 0x5C, V1) # fog_color = 0
        emitter.lui(T1, 0x4000)
        emitter.sw(T1, 0x60, V1) # fog_start = 2.0f
        emitter.li(T1, 0x4162AAAB_u32)
        emitter.sw(T1, 0x64, V1) # fog_inv_range = 255.0f / 18.0f
        emitter.lui(T1, 0x41A0)
        emitter.sw(T1, 0x68, V1)   # fog_end = 20.0f
        emitter.sw(ZERO, 0x70, V1) # fog_mode = 0 (radial 3D distance)
        emitter.li(T1, 0x3D75C28F_u32)
        emitter.sw(T1, 0x78, V1) # fog_density = 0.06f
        emitter.lui(T1, 0x4080)
        emitter.sw(T1, 0x940, V1) # fog_layer_y_start = 4.0f
        emitter.li(T1, 0xC27F0000_u32)
        emitter.sw(T1, 0x944, V1)   # fog_layer_y_inv_range = -63.75f
        emitter.sw(ZERO, 0x948, V1) # fog_layer_y_end = 0.0f
        emitter.addiu(T2, V1, 0x200)
        16.times do |wi|
          if wi == 0 || wi == 5 || wi == 10 || wi == 15
            emitter.lui(T3, 0x3F80)
            emitter.sw(T3, wi * 4, T2)
          else
            emitter.sw(ZERO, wi * 4, T2)
          end
        end
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 2. gl3d_write_ident(A0 = mat_ptr)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_write_ident")
        emitter.lui(T0, 0x3F80)
        16.times do |wi|
          if wi == 0 || wi == 5 || wi == 10 || wi == 15
            emitter.sw(T0, wi * 4, A0)
          else
            emitter.sw(ZERO, wi * 4, A0)
          end
        end
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 3. gl3d_copy_vtx(A0 = dst_24b, A1 = src_24b)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_copy_vtx")
        6.times do |wi|
          emitter.lw(T0, wi * 4, A1)
          emitter.sw(T0, wi * 4, A0)
        end
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 4. gl3d_set_preset_blend(A0 = mode 0..7, A1 = fix_override_or_neg1)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_set_preset_blend")
        emitter.addiu(SP, SP, -16)
        emitter.sw(RA, 12, SP)
        emitter.call("gl3d_ensure_init") # V1 = GL_STATE_BSS_BASE

        emitter.bnez(A0, "glpb_non_opaque")
        emitter.nop
        # mode 0: Opaque (ABE = 0)
        emitter.sw(ZERO, 0x24, V1)
        emitter.ori(T2, ZERO, 0x44)
        emitter.ori(T3, ZERO, 0x80)
        emitter.j("glpb_emit")
        emitter.nop

        emitter.label("glpb_non_opaque")
        emitter.ori(T0, ZERO, 1)
        emitter.sw(T0, 0x24, V1)    # blend_active = 1
        emitter.ori(T3, ZERO, 0x80) # default FIX = 0x80

        emitter.ori(T1, ZERO, 2); emitter.beq(A0, T1, "glpb_m2")
        emitter.ori(T1, ZERO, 3); emitter.beq(A0, T1, "glpb_m3")
        emitter.ori(T1, ZERO, 4); emitter.beq(A0, T1, "glpb_m4")
        emitter.ori(T1, ZERO, 5); emitter.beq(A0, T1, "glpb_m5")
        emitter.ori(T1, ZERO, 6); emitter.beq(A0, T1, "glpb_m6")
        emitter.ori(T1, ZERO, 7); emitter.beq(A0, T1, "glpb_m7")
        emitter.nop
        # mode 1 (default): Standard Alpha ((Cs - Cd) * As >> 7) + Cd -> 0x44
        emitter.ori(T2, ZERO, 0x44)
        emitter.j("glpb_chk_fix")
        emitter.nop
        emitter.label("glpb_m2") # Additive: ((Cs - 0) * As >> 7) + Cd -> 0x48
        emitter.ori(T2, ZERO, 0x48); emitter.j("glpb_chk_fix"); emitter.nop
        emitter.label("glpb_m3") # Subtractive: ((0 - Cs) * As >> 7) + Cd -> 0x42
        emitter.ori(T2, ZERO, 0x42); emitter.j("glpb_chk_fix"); emitter.nop
        emitter.label("glpb_m4") # FixedMix: ((Cs - Cd) * FIX >> 7) + Cd -> 0x64
        emitter.ori(T2, ZERO, 0x64); emitter.ori(T3, ZERO, 0x40); emitter.j("glpb_chk_fix"); emitter.nop
        emitter.label("glpb_m5") # DestAlpha: ((Cs - Cd) * Ad >> 7) + Cd -> 0x54
        emitter.ori(T2, ZERO, 0x54); emitter.j("glpb_chk_fix"); emitter.nop
        emitter.label("glpb_m6") # PureAdd: ((Cs - 0) * FIX >> 7) + Cd -> 0x68
        emitter.ori(T2, ZERO, 0x68); emitter.j("glpb_chk_fix"); emitter.nop
        emitter.label("glpb_m7") # Difference: ((Cd - Cs) * As >> 7) + Cs -> 0x01
        emitter.ori(T2, ZERO, 0x01)

        emitter.label("glpb_chk_fix")
        emitter.bltz(A1, "glpb_emit")
        emitter.nop
        emitter.andi(T3, A1, 0xFF)

        emitter.label("glpb_emit")
        emitter.sw(T2, 0x28, V1)
        emitter.sw(T3, 0x2C, V1)
        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0x90, T0)
        emitter.beqz(T1, "glpb_done")
        emitter.nop
        emitter.lui(T4, 0x309F)
        emitter.sltu(T4, T1, T4)
        emitter.beqz(T4, "glpb_done")
        emitter.nop
        emitter.sw(T2, 0, T1); emitter.sw(T3, 4, T1); emitter.ori(T4, ZERO, 0x42); emitter.sw(T4, 8, T1); emitter.sw(ZERO, 12, T1)
        emitter.addiu(T1, T1, 16)
        emitter.sw(T1, 0x90, T0)
        emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 1); emitter.sw(T4, 0x94, T0)

        emitter.label("glpb_done")
        emitter.move(V0, ZERO)
        emitter.lw(RA, 12, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 16)

        # ---------------------------------------------------------------------
        # 5. gl3d_build_tex0(A0 = slot_ptr -> V0 = tex0_lo, V1 = tex0_hi)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_build_tex0")
        emitter.lw(T0, 16, A0)  # tbp0
        emitter.lbu(T1, 15, A0) # tbw
        emitter.lbu(T2, 12, A0) # psm
        emitter.lbu(T3, 13, A0) # tw
        emitter.lbu(T4, 14, A0) # th
        emitter.andi(V0, T0, 0x3FFF)
        emitter.sll(T5, T1, 14); emitter.or_(V0, V0, T5)
        emitter.sll(T5, T2, 20); emitter.or_(V0, V0, T5)
        emitter.sll(T5, T3, 26); emitter.or_(V0, V0, T5)
        emitter.andi(T5, T4, 3); emitter.sll(T5, T5, 30); emitter.or_(V0, V0, T5)
        emitter.srl(V1, T4, 2)
        emitter.ori(V1, V1, 0x04) # TCC = 1 (RGBA), TFX = 0 (MODULATE)
        emitter.lw(T5, 0, A0)
        emitter.andi(T5, T5, 2)
        emitter.beqz(T5, "glbt0_ret")
        emitter.nop
        emitter.lw(T6, 20, A0)
        emitter.andi(T6, T6, 0x3FFF)
        emitter.sll(T6, T6, 5)
        emitter.or_(V1, V1, T6)
        emitter.lui(T6, 0x2000)
        emitter.or_(V1, V1, T6)
        emitter.label("glbt0_ret")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 6. gl3d_lerp_rgba(A0 = c0, A1 = c1, F8 = t in [0..1]) -> V0 = lerped RGBA
        #    Uses only T5, T6, T7, V0 and F9, F10 (preserves T0..T4, S0..S7, F1..F8, F15..F30!)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_lerp_rgba")
        emitter.move(V0, ZERO)
        4.times do |bi|
          sh = bi * 8
          if sh == 0
            emitter.andi(T5, A0, 0xFF)
            emitter.andi(T6, A1, 0xFF)
          else
            emitter.srl(T5, A0, sh); emitter.andi(T5, T5, 0xFF)
            emitter.srl(T6, A1, sh); emitter.andi(T6, T6, 0xFF)
          end
          emitter.subu(T7, T6, T5)
          emitter.mtc1(T7, F9); emitter.cvt_s_w(F9, F9)
          emitter.mul_s(F9, F9, F8)
          emitter.cvt_w_s(F9, F9); emitter.mfc1(T7, F9)
          emitter.addu(T5, T5, T7)
          emitter.andi(T5, T5, 0xFF)
          emitter.sll(T5, T5, sh) if sh > 0
          emitter.or_(V0, V0, T5)
        end
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 7. Dispatchers: gl3d_dispatch_line(A0=v0, A1=v1) & gl3d_dispatch_tri(A0=v0, A1=v1, A2=v2)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_dispatch_line")
        emitter.li(T0, MM::GL_STATE_BSS_BASE)
        emitter.lw(T1, 0x10, T0)
        emitter.beqz(T1, "gl3d_emit_line2d")
        emitter.nop
        emitter.j("gl3d_emit_line3d")
        emitter.nop

        emitter.label("gl3d_dispatch_tri")
        emitter.li(T0, MM::GL_STATE_BSS_BASE)
        emitter.lw(T1, 0x10, T0)
        emitter.beqz(T1, "gl3d_emit_tri2d")
        emitter.nop
        emitter.j("gl3d_emit_tri3d")
        emitter.nop

        # ---------------------------------------------------------------------
        # 8. 2D Gouraud + ABE Line & Triangle Emitters (XYOFFSET_1 = 0)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_emit_line2d") # A0 = v0, A1 = v1
        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0x90, T0)
        emitter.beqz(T1, "glel2d_ret")
        emitter.nop
        emitter.lui(T2, 0x309F)
        emitter.sltu(T2, T1, T2)
        emitter.beqz(T2, "glel2d_ret")
        emitter.nop
        emitter.li(T3, MM::GL_STATE_BSS_BASE)
        emitter.ori(T4, ZERO, 1) # Line
        emitter.lw(T5, 0x40, T3); emitter.beqz(T5, "glel2d_ni"); emitter.nop; emitter.ori(T4, T4, 8); emitter.label("glel2d_ni")
        emitter.lw(T5, 0x24, T3); emitter.beqz(T5, "glel2d_na"); emitter.nop; emitter.ori(T4, T4, 0x40); emitter.label("glel2d_na")
        emitter.sw(T4, 0, T1); emitter.sw(ZERO, 4, T1); emitter.sw(ZERO, 8, T1); emitter.sw(ZERO, 12, T1)
        emitter.lui(T6, 0x3F80)
        # v0
        emitter.lw(T4, 20, A0); emitter.sw(T4, 16, T1); emitter.sw(T6, 20, T1); emitter.ori(T5, ZERO, 1); emitter.sw(T5, 24, T1); emitter.sw(ZERO, 28, T1)
        emitter.lw(T4, 0, A0); emitter.sll(T4, T4, 4); emitter.andi(T4, T4, 0xFFFF)
        emitter.lw(T5, 4, A0); emitter.sll(T5, T5, 20); emitter.or_(T4, T4, T5)
        emitter.sw(T4, 32, T1); emitter.sw(ZERO, 36, T1); emitter.ori(T5, ZERO, 0x0D); emitter.sw(T5, 40, T1); emitter.sw(ZERO, 44, T1)
        # v1
        emitter.lw(T4, 20, A1); emitter.sw(T4, 48, T1); emitter.sw(T6, 52, T1); emitter.ori(T5, ZERO, 1); emitter.sw(T5, 56, T1); emitter.sw(ZERO, 60, T1)
        emitter.lw(T4, 0, A1); emitter.sll(T4, T4, 4); emitter.andi(T4, T4, 0xFFFF)
        emitter.lw(T5, 4, A1); emitter.sll(T5, T5, 20); emitter.or_(T4, T4, T5)
        emitter.sw(T4, 64, T1); emitter.sw(ZERO, 68, T1); emitter.ori(T5, ZERO, 0x05); emitter.sw(T5, 72, T1); emitter.sw(ZERO, 76, T1)
        emitter.addiu(T1, T1, 80); emitter.sw(T1, 0x90, T0)
        emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 5); emitter.sw(T4, 0x94, T0)
        emitter.label("glel2d_ret")
        emitter.jr(RA)
        emitter.nop

        emitter.label("gl3d_emit_tri2d") # A0 = v0, A1 = v1, A2 = v2
        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0x90, T0)
        emitter.beqz(T1, "glet2d_ret")
        emitter.nop
        emitter.lui(T2, 0x309F)
        emitter.sltu(T2, T1, T2)
        emitter.beqz(T2, "glet2d_ret")
        emitter.nop
        emitter.li(T3, MM::GL_STATE_BSS_BASE)
        emitter.ori(T4, ZERO, 3) # Triangle
        emitter.lw(T5, 0x40, T3); emitter.beqz(T5, "glet2d_ni"); emitter.nop; emitter.ori(T4, T4, 8); emitter.label("glet2d_ni")
        emitter.lw(T5, 0x24, T3); emitter.beqz(T5, "glet2d_na"); emitter.nop; emitter.ori(T4, T4, 0x40); emitter.label("glet2d_na")
        emitter.sw(T4, 0, T1); emitter.sw(ZERO, 4, T1); emitter.sw(ZERO, 8, T1); emitter.sw(ZERO, 12, T1)
        emitter.lui(T6, 0x3F80)
        [A0, A1, A2].each_with_index do |vreg, idx|
          off = 16 + idx * 32
          kick = (idx == 2) ? 0x05 : 0x0D
          emitter.lw(T4, 20, vreg); emitter.sw(T4, off + 0, T1); emitter.sw(T6, off + 4, T1); emitter.ori(T5, ZERO, 1); emitter.sw(T5, off + 8, T1); emitter.sw(ZERO, off + 12, T1)
          emitter.lw(T4, 0, vreg); emitter.sll(T4, T4, 4); emitter.andi(T4, T4, 0xFFFF)
          emitter.lw(T5, 4, vreg); emitter.sll(T5, T5, 20); emitter.or_(T4, T4, T5)
          emitter.sw(T4, off + 16, T1); emitter.sw(ZERO, off + 20, T1); emitter.ori(T5, ZERO, kick); emitter.sw(T5, off + 24, T1); emitter.sw(ZERO, off + 28, T1)
        end
        emitter.addiu(T1, T1, 112); emitter.sw(T1, 0x90, T0)
        emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 7); emitter.sw(T4, 0x94, T0)
        emitter.label("glet2d_ret")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 9. 3D Point Emitter: gl3d_emit_point3d(A0 = v0_ptr)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_emit_point3d")
        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0x90, T0)
        emitter.beqz(T1, "glep3d_ret")
        emitter.nop
        emitter.lui(T2, 0x309E)
        emitter.sltu(T2, T1, T2)
        emitter.beqz(T2, "glep3d_ret")
        emitter.nop
        emitter.lwc1(F3, 8, A0) # zc
        emitter.lui(T2, 0x3E70) # near = 0.234375f
        emitter.mtc1(T2, F4)
        emitter.c_lt_s(F3, F4)
        emitter.bc1t("glep3d_ret")
        emitter.nop

        emitter.lui(T2, 0x3F80); emitter.mtc1(T2, F5)
        emitter.div_s_fpu(F6, F5, F3) # Q = 1 / zc
        emitter.lwc1(F7, 0x134, T0)   # focal
        emitter.mul_s(F7, F7, F6)

        emitter.lwc1(F1, 0, A0); emitter.mul_s(F1, F1, F7); emitter.cvt_w_s(F1, F1); emitter.mfc1(T3, F1)
        emitter.addiu(T3, T3, 2048) # cx
        emitter.lwc1(F2, 4, A0); emitter.mul_s(F2, F2, F7); emitter.cvt_w_s(F2, F2); emitter.mfc1(T4, F2)
        emitter.ori(T5, ZERO, 2048); emitter.subu(T4, T5, T4) # cy

        # Reject if outside guard band [8..4080]
        emitter.slti(T5, T3, 8); emitter.bnez(T5, "glep3d_ret"); emitter.nop
        emitter.slti(T5, T3, 4080); emitter.beqz(T5, "glep3d_ret"); emitter.nop
        emitter.slti(T5, T4, 8); emitter.bnez(T5, "glep3d_ret"); emitter.nop
        emitter.slti(T5, T4, 4080); emitter.beqz(T5, "glep3d_ret"); emitter.nop

        emitter.lui(T5, 0x4A80); emitter.mtc1(T5, F8)
        emitter.mul_s(F8, F8, F6); emitter.cvt_w_s(F8, F8); emitter.mfc1(T6, F8)
        emitter.bgtz(T6, "glep3d_zlo"); emitter.nop; emitter.ori(T6, ZERO, 1); emitter.label("glep3d_zlo")
        emitter.li(T7, 0x00FFFFFF_u32); emitter.sltu(T8, T7, T6); emitter.beqz(T8, "glep3d_zhi"); emitter.nop; emitter.move(T6, T7); emitter.label("glep3d_zhi")

        emitter.li(T7, MM::GL_STATE_BSS_BASE)
        emitter.lw(T8, 0x48, T7) # point_size (1..16)
        emitter.srl(T9, T8, 1)
        emitter.subu(T3, T3, T9) # x0
        emitter.subu(T4, T4, T9) # y0
        emitter.addu(T5, T3, T8) # x1
        emitter.addu(T9, T4, T8) # y1

        emitter.sll(T3, T3, 4); emitter.andi(T3, T3, 0xFFFF); emitter.sll(T4, T4, 20); emitter.or_(T3, T3, T4)
        emitter.sll(T5, T5, 4); emitter.andi(T5, T5, 0xFFFF); emitter.sll(T9, T9, 20); emitter.or_(T5, T5, T9)

        emitter.lw(T4, 20, A0); emitter.lui(T8, 0x3F80)
        emitter.sw(T4, 0, T1); emitter.sw(T8, 4, T1); emitter.ori(T7, ZERO, 0x01); emitter.sw(T7, 8, T1); emitter.sw(ZERO, 12, T1)
        emitter.sw(T3, 16, T1); emitter.sw(T6, 20, T1); emitter.ori(T7, ZERO, 0x0D); emitter.sw(T7, 24, T1); emitter.sw(ZERO, 28, T1)
        emitter.sw(T5, 32, T1); emitter.sw(T6, 36, T1); emitter.ori(T7, ZERO, 0x05); emitter.sw(T7, 40, T1); emitter.sw(ZERO, 44, T1)
        emitter.addiu(T1, T1, 48); emitter.sw(T1, 0x90, T0)
        emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 3); emitter.sw(T4, 0x94, T0)

        emitter.label("glep3d_ret")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 10. 3D Near-Plane Clipped Line Emitter: gl3d_emit_line3d(A0 = v0_ptr, A1 = v1_ptr)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_emit_line3d")
        emitter.addiu(SP, SP, -80)
        emitter.sw(RA, 76, SP)
        emitter.sw(S0, 72, SP)
        emitter.sw(S1, 68, SP)

        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0x90, T0)
        emitter.beqz(T1, "glel3d_exit")
        emitter.nop
        emitter.lui(T2, 0x309E)
        emitter.sltu(T2, T1, T2)
        emitter.beqz(T2, "glel3d_exit")
        emitter.nop

        # Copy v0 -> 0(SP), v1 -> 24(SP)
        6.times do |wi|
          emitter.lw(T3, wi * 4, A0); emitter.sw(T3, wi * 4, SP)
          emitter.lw(T4, wi * 4, A1); emitter.sw(T4, 24 + wi * 4, SP)
        end

        emitter.lui(T2, 0x3E70) # near = 0.234375f
        emitter.mtc1(T2, F4)
        emitter.lwc1(F1, 8, SP)  # z0
        emitter.lwc1(F2, 32, SP) # z1
        emitter.c_lt_s(F1, F4)
        emitter.bc1f("glel3d_z0_in")
        emitter.nop
        # z0 < near: if z1 < near too -> reject!
        emitter.c_lt_s(F2, F4)
        emitter.bc1t("glel3d_exit")
        emitter.nop
        # Clip v0 to z = near: t = (near - z0) / (z1 - z0)
        emitter.sub_s(F5, F2, F1)
        emitter.sub_s(F8, F4, F1)
        emitter.div_s_fpu(F8, F8, F5)
        emitter.lwc1(F6, 0, SP); emitter.lwc1(F7, 24, SP); emitter.sub_s(F7, F7, F6); emitter.mul_s(F7, F7, F8); emitter.add_s(F6, F6, F7); emitter.swc1(F6, 0, SP)
        emitter.lwc1(F6, 4, SP); emitter.lwc1(F7, 28, SP); emitter.sub_s(F7, F7, F6); emitter.mul_s(F7, F7, F8); emitter.add_s(F6, F6, F7); emitter.swc1(F6, 4, SP)
        emitter.swc1(F4, 8, SP)
        emitter.lw(A0, 20, SP); emitter.lw(A1, 44, SP)
        emitter.call("gl3d_lerp_rgba")
        emitter.sw(V0, 20, SP)
        emitter.j("glel3d_project")
        emitter.nop

        emitter.label("glel3d_z0_in")
        emitter.c_lt_s(F2, F4)
        emitter.bc1f("glel3d_project")
        emitter.nop
        # z1 < near (while z0 >= near): clip v1 to z = near: t = (near - z1) / (z0 - z1) from v1 toward v0
        emitter.sub_s(F5, F1, F2)
        emitter.sub_s(F8, F4, F2)
        emitter.div_s_fpu(F8, F8, F5)
        emitter.lwc1(F6, 24, SP); emitter.lwc1(F7, 0, SP); emitter.sub_s(F7, F7, F6); emitter.mul_s(F7, F7, F8); emitter.add_s(F6, F6, F7); emitter.swc1(F6, 24, SP)
        emitter.lwc1(F6, 28, SP); emitter.lwc1(F7, 4, SP); emitter.sub_s(F7, F7, F6); emitter.mul_s(F7, F7, F8); emitter.add_s(F6, F6, F7); emitter.swc1(F6, 28, SP)
        emitter.swc1(F4, 32, SP)
        emitter.lw(A0, 44, SP); emitter.lw(A1, 20, SP)
        emitter.call("gl3d_lerp_rgba")
        emitter.sw(V0, 44, SP)

        emitter.label("glel3d_project")
        emitter.lui(T0, 0x7000)
        emitter.lw(S0, 0x90, T0)
        emitter.lwc1(F11, 0x134, T0)                   # focal
        emitter.lui(T2, 0x3F80); emitter.mtc1(T2, F12) # 1.0f
        emitter.lui(T2, 0x4A80); emitter.mtc1(T2, F13) # z_scale = 4194304.0f

        2.times do |ei|
          voff = ei * 24
          goff = ei * 32
          kick = (ei == 1) ? 0x05 : 0x0D
          emitter.lwc1(F1, voff + 0, SP)
          emitter.lwc1(F2, voff + 4, SP)
          emitter.lwc1(F3, voff + 8, SP)
          emitter.div_s_fpu(F4, F12, F3) # Q = 1/zc
          emitter.mul_s(F5, F11, F4)     # focal * Q

          emitter.mul_s(F6, F1, F5); emitter.cvt_w_s(F6, F6); emitter.mfc1(T3, F6); emitter.addiu(T3, T3, 2048)
          emitter.bgez(T3, "glel3d_xlo_#{ei}"); emitter.nop; emitter.move(T3, ZERO); emitter.label("glel3d_xlo_#{ei}")
          emitter.ori(T5, ZERO, 4095); emitter.slt(T6, T5, T3); emitter.beqz(T6, "glel3d_xhi_#{ei}"); emitter.nop; emitter.move(T3, T5); emitter.label("glel3d_xhi_#{ei}")

          emitter.mul_s(F6, F2, F5); emitter.cvt_w_s(F6, F6); emitter.mfc1(T4, F6); emitter.ori(T5, ZERO, 2048); emitter.subu(T4, T5, T4)
          emitter.bgez(T4, "glel3d_ylo_#{ei}"); emitter.nop; emitter.move(T4, ZERO); emitter.label("glel3d_ylo_#{ei}")
          emitter.ori(T5, ZERO, 4095); emitter.slt(T6, T5, T4); emitter.beqz(T6, "glel3d_yhi_#{ei}"); emitter.nop; emitter.move(T4, T5); emitter.label("glel3d_yhi_#{ei}")

          emitter.sll(T3, T3, 4); emitter.andi(T3, T3, 0xFFFF); emitter.sll(T4, T4, 20); emitter.or_(T3, T3, T4)

          emitter.mul_s(F6, F13, F4); emitter.cvt_w_s(F6, F6); emitter.mfc1(T4, F6)
          emitter.bgtz(T4, "glel3d_zlo_#{ei}"); emitter.nop; emitter.ori(T4, ZERO, 1); emitter.label("glel3d_zlo_#{ei}")
          emitter.li(T5, 0x00FFFFFF_u32); emitter.sltu(T6, T5, T4); emitter.beqz(T6, "glel3d_zhi_#{ei}"); emitter.nop; emitter.move(T4, T5); emitter.label("glel3d_zhi_#{ei}")

          emitter.lw(T5, voff + 20, SP); emitter.lui(T6, 0x3F80)
          emitter.sw(T5, goff + 0, S0); emitter.sw(T6, goff + 4, S0); emitter.ori(T7, ZERO, 0x01); emitter.sw(T7, goff + 8, S0); emitter.sw(ZERO, goff + 12, S0)
          emitter.sw(T3, goff + 16, S0); emitter.sw(T4, goff + 20, S0); emitter.ori(T7, ZERO, kick); emitter.sw(T7, goff + 24, S0); emitter.sw(ZERO, goff + 28, S0)
        end

        emitter.addiu(S0, S0, 64)
        emitter.sw(S0, 0x90, T0)
        emitter.lw(T4, 0x94, T0); emitter.addiu(T4, T4, 4); emitter.sw(T4, 0x94, T0)

        emitter.label("glel3d_exit")
        emitter.lw(S1, 68, SP)
        emitter.lw(S0, 72, SP)
        emitter.lw(RA, 76, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 80)

        # ---------------------------------------------------------------------
        # 10b. Single-Plane Sutherland-Hodgman Polygon Clipper:
        #      gl3d_clip_poly_plane(A0=src_buf, A1=src_cnt, A2=dst_buf, A3=plane_id 0..4) -> V0=dst_cnt
        #      Planes (inside iff d >= 0):
        #        0 (Near)  : zc - 0.234375 >= 0
        #        1 (Left)  : 6.5*zc + xc   >= 0
        #        2 (Right) : 6.5*zc - xc   >= 0
        #        3 (Bottom): 6.5*zc + yc   >= 0
        #        4 (Top)   : 6.5*zc - yc   >= 0
        # ---------------------------------------------------------------------
        emitter.label("gl3d_clip_poly_plane")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # src_buf
        emitter.sw(S1, 36, SP) # src_cnt
        emitter.sw(S2, 32, SP) # dst_write_ptr
        emitter.sw(S3, 28, SP) # dst_cnt
        emitter.sw(S4, 24, SP) # prev_idx
        emitter.sw(S5, 20, SP) # curr_idx
        emitter.sw(S6, 16, SP) # plane_id

        emitter.move(V0, ZERO)
        emitter.slti(T0, A1, 3)
        emitter.bnez(T0, "glcp_ret")
        emitter.nop

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, ZERO)
        emitter.addiu(S4, S1, -1)
        emitter.move(S5, ZERO)
        emitter.move(S6, A3)

        emitter.lui(T0, 0x3E70); emitter.mtc1(T0, F14) # near = 0.234375f
        emitter.lui(T0, 0x40D0); emitter.mtc1(T0, F15) # guard slope = 6.5f (6.5 * 270 = 1755 < 2047)
        emitter.mtc1(ZERO, F0)

        emitter.label("glcp_loop")
        emitter.sll(T0, S4, 4); emitter.sll(T2, S4, 3); emitter.addu(T0, T0, T2); emitter.addu(T0, S0, T0) # prev_ptr
        emitter.sll(T1, S5, 4); emitter.sll(T2, S5, 3); emitter.addu(T1, T1, T2); emitter.addu(T1, S0, T1) # curr_ptr

        # Compute F3 = d(prev)
        emitter.lwc1(F1, 0, T0); emitter.lwc1(F2, 4, T0); emitter.lwc1(F3, 8, T0)
        emitter.bnez(S6, "glcp_p_gb")
        emitter.nop
        emitter.sub_s(F3, F3, F14)
        emitter.j("glcp_p_done")
        emitter.nop
        emitter.label("glcp_p_gb")
        emitter.mul_s(F4, F3, F15)
        emitter.ori(T2, ZERO, 1); emitter.bne(S6, T2, "glcp_p2"); emitter.nop; emitter.add_s(F3, F4, F1); emitter.j("glcp_p_done"); emitter.nop
        emitter.label("glcp_p2")
        emitter.ori(T2, ZERO, 2); emitter.bne(S6, T2, "glcp_p3"); emitter.nop; emitter.sub_s(F3, F4, F1); emitter.j("glcp_p_done"); emitter.nop
        emitter.label("glcp_p3")
        emitter.ori(T2, ZERO, 3); emitter.bne(S6, T2, "glcp_p4"); emitter.nop; emitter.add_s(F3, F4, F2); emitter.j("glcp_p_done"); emitter.nop
        emitter.label("glcp_p4")
        emitter.sub_s(F3, F4, F2)
        emitter.label("glcp_p_done")

        # Compute F6 = d(curr)
        emitter.lwc1(F1, 0, T1); emitter.lwc1(F2, 4, T1); emitter.lwc1(F6, 8, T1)
        emitter.bnez(S6, "glcp_c_gb")
        emitter.nop
        emitter.sub_s(F6, F6, F14)
        emitter.j("glcp_c_done")
        emitter.nop
        emitter.label("glcp_c_gb")
        emitter.mul_s(F4, F6, F15)
        emitter.ori(T2, ZERO, 1); emitter.bne(S6, T2, "glcp_c2"); emitter.nop; emitter.add_s(F6, F4, F1); emitter.j("glcp_c_done"); emitter.nop
        emitter.label("glcp_c2")
        emitter.ori(T2, ZERO, 2); emitter.bne(S6, T2, "glcp_c3"); emitter.nop; emitter.sub_s(F6, F4, F1); emitter.j("glcp_c_done"); emitter.nop
        emitter.label("glcp_c3")
        emitter.ori(T2, ZERO, 3); emitter.bne(S6, T2, "glcp_c4"); emitter.nop; emitter.add_s(F6, F4, F2); emitter.j("glcp_c_done"); emitter.nop
        emitter.label("glcp_c4")
        emitter.sub_s(F6, F4, F2)
        emitter.label("glcp_c_done")

        emitter.c_lt_s(F3, F0)
        emitter.bc1t("glcp_prev_out")
        emitter.nop
        emitter.ori(T3, ZERO, 1)
        emitter.j("glcp_chk_curr")
        emitter.nop
        emitter.label("glcp_prev_out")
        emitter.move(T3, ZERO)

        emitter.label("glcp_chk_curr")
        emitter.c_lt_s(F6, F0)
        emitter.bc1t("glcp_curr_out")
        emitter.nop
        emitter.ori(T4, ZERO, 1)
        emitter.j("glcp_edge")
        emitter.nop
        emitter.label("glcp_curr_out")
        emitter.move(T4, ZERO)

        emitter.label("glcp_edge")
        emitter.beq(T3, T4, "glcp_no_isect")
        emitter.nop
        emitter.sltiu(T2, S3, 10)
        emitter.beqz(T2, "glcp_no_isect")
        emitter.nop
        emitter.sub_s(F7, F3, F6)     # d_prev - d_curr
        emitter.div_s_fpu(F8, F3, F7) # t = d_prev / (d_prev - d_curr) in [0..1]
        5.times do |fi|
          foff = fi * 4
          emitter.lwc1(F1, foff, T0)
          emitter.lwc1(F2, foff, T1)
          emitter.sub_s(F2, F2, F1)
          emitter.mul_s(F2, F2, F8)
          emitter.add_s(F1, F1, F2)
          emitter.swc1(F1, foff, S2)
        end
        emitter.bnez(S6, "glcp_lerp_c")
        emitter.nop
        emitter.swc1(F14, 8, S2) # exact zc = near on plane 0
        emitter.label("glcp_lerp_c")
        emitter.lw(A0, 20, T0); emitter.lw(A1, 20, T1)
        emitter.call("gl3d_lerp_rgba")
        emitter.sw(V0, 20, S2)
        emitter.addiu(S2, S2, 24)
        emitter.addiu(S3, S3, 1)

        emitter.label("glcp_no_isect")
        emitter.beqz(T4, "glcp_next")
        emitter.nop
        emitter.sltiu(T2, S3, 10)
        emitter.beqz(T2, "glcp_next")
        emitter.nop
        6.times do |wi|
          emitter.lw(T2, wi * 4, T1)
          emitter.sw(T2, wi * 4, S2)
        end
        emitter.addiu(S2, S2, 24)
        emitter.addiu(S3, S3, 1)

        emitter.label("glcp_next")
        emitter.move(S4, S5)
        emitter.addiu(S5, S5, 1)
        emitter.sltu(T2, S5, S1)
        emitter.bnez(T2, "glcp_loop")
        emitter.nop
        emitter.move(V0, S3)

        emitter.label("glcp_ret")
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

        # ---------------------------------------------------------------------
        # 11. 3D Clipped Gouraud + Optional STQ Triangle Emitter:
        #     gl3d_emit_tri3d(A0 = v0_ptr, A1 = v1_ptr, A2 = v2_ptr)
        # ---------------------------------------------------------------------
        emitter.label("gl3d_emit_tri3d")
        emitter.addiu(SP, SP, -160)
        emitter.sw(RA, 156, SP)
        emitter.sw(S0, 152, SP) # GL_STATE_BSS_BASE
        emitter.sw(S1, 148, SP) # out_cnt
        emitter.sw(S2, 144, SP) # poly_base
        emitter.sw(S3, 140, SP) # fan_idx
        emitter.sw(S4, 136, SP) # temp
        emitter.sw(S5, 132, SP) # gif_cursor

        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0x90, T0)
        emitter.beqz(T1, "glet3d_exit")
        emitter.nop
        emitter.lui(T2, 0x309E)
        emitter.sltu(T2, T1, T2)
        emitter.beqz(T2, "glet3d_exit")
        emitter.nop

        emitter.li(S0, MM::GL_STATE_BSS_BASE)
        emitter.lui(T2, 0x3E70); emitter.mtc1(T2, F14) # near = 0.234375f
        emitter.lui(T2, 0x40D0); emitter.mtc1(T2, F15) # guard slope = 6.5f
        emitter.mtc1(ZERO, F0)
        emitter.move(T8, ZERO) # 3-bit near-plane front mask
        emitter.move(T9, ZERO) # 3-bit full guard-band frustum inside mask

        # Copy v0, v1, v2 into buf_a at S0 + 0x600 (stride 24B)
        [A0, A1, A2].each_with_index do |vreg, vi|
          coff = 0x600 + vi * 24
          6.times do |wi|
            emitter.lw(T3, wi * 4, vreg)
            emitter.sw(T3, coff + wi * 4, S0)
          end
          emitter.lwc1(F1, coff + 0, S0) # xc
          emitter.lwc1(F2, coff + 4, S0) # yc
          emitter.lwc1(F3, coff + 8, S0) # zc
          emitter.c_lt_s(F3, F14)
          emitter.bc1t("glet3d_vb_#{vi}")
          emitter.nop
          emitter.ori(T8, T8, (1 << vi))
          emitter.mul_s(F4, F3, F15) # lim = 6.5 * zc
          emitter.sub_s(F5, F0, F4)  # -lim
          emitter.c_lt_s(F1, F5); emitter.bc1t("glet3d_vb_#{vi}"); emitter.nop
          emitter.c_lt_s(F4, F1); emitter.bc1t("glet3d_vb_#{vi}"); emitter.nop
          emitter.c_lt_s(F2, F5); emitter.bc1t("glet3d_vb_#{vi}"); emitter.nop
          emitter.c_lt_s(F4, F2); emitter.bc1t("glet3d_vb_#{vi}"); emitter.nop
          emitter.ori(T9, T9, (1 << vi))
          emitter.label("glet3d_vb_#{vi}")
        end

        emitter.beqz(T8, "glet3d_exit")
        emitter.nop
        emitter.ori(T0, ZERO, 7)
        emitter.bne(T9, T0, "glet3d_clip")
        emitter.nop
        emitter.addiu(S2, S0, 0x600) # fast unclipped path: all 3 vertices strictly inside guard band!
        emitter.ori(S1, ZERO, 3)
        emitter.j("glet3d_fan_init")
        emitter.nop

        # 5-Plane Ping-Pong Sutherland-Hodgman Frustum + Guard-Band Clipper (buf_a <-> buf_b)
        emitter.label("glet3d_clip")
        emitter.addiu(A0, S0, 0x600); emitter.ori(A1, ZERO, 3); emitter.addiu(A2, S0, 0x700); emitter.move(A3, ZERO)
        emitter.call("gl3d_clip_poly_plane")
        emitter.slti(T0, V0, 3); emitter.bnez(T0, "glet3d_exit"); emitter.nop

        emitter.addiu(A0, S0, 0x700); emitter.move(A1, V0); emitter.addiu(A2, S0, 0x600); emitter.ori(A3, ZERO, 1)
        emitter.call("gl3d_clip_poly_plane")
        emitter.slti(T0, V0, 3); emitter.bnez(T0, "glet3d_exit"); emitter.nop

        emitter.addiu(A0, S0, 0x600); emitter.move(A1, V0); emitter.addiu(A2, S0, 0x700); emitter.ori(A3, ZERO, 2)
        emitter.call("gl3d_clip_poly_plane")
        emitter.slti(T0, V0, 3); emitter.bnez(T0, "glet3d_exit"); emitter.nop

        emitter.addiu(A0, S0, 0x700); emitter.move(A1, V0); emitter.addiu(A2, S0, 0x600); emitter.ori(A3, ZERO, 3)
        emitter.call("gl3d_clip_poly_plane")
        emitter.slti(T0, V0, 3); emitter.bnez(T0, "glet3d_exit"); emitter.nop

        emitter.addiu(A0, S0, 0x600); emitter.move(A1, V0); emitter.addiu(A2, S0, 0x700); emitter.ori(A3, ZERO, 4)
        emitter.call("gl3d_clip_poly_plane")
        emitter.slti(T0, V0, 3); emitter.bnez(T0, "glet3d_exit"); emitter.nop

        emitter.move(S1, V0)
        emitter.addiu(S2, S0, 0x700) # poly_base = buf_b

        # Fan polygon (0, fan_idx, fan_idx + 1)
        emitter.label("glet3d_fan_init")
        emitter.ori(S3, ZERO, 1) # fan_idx = 1

        emitter.label("glet3d_fan_loop")
        emitter.addiu(T0, S3, 1)
        emitter.sltu(T1, T0, S1)
        emitter.beqz(T1, "glet3d_exit")
        emitter.nop

        emitter.lui(T0, 0x7000)
        emitter.lw(S5, 0x90, T0)
        emitter.lui(T1, 0x309E)
        emitter.sltu(T1, S5, T1)
        emitter.beqz(T1, "glet3d_exit")
        emitter.nop

        emitter.lwc1(F11, 0x134, T0)                   # focal
        emitter.lui(T2, 0x3F80); emitter.mtc1(T2, F12) # 1.0f
        emitter.lui(T2, 0x4A80); emitter.mtc1(T2, F13) # z_scale

        # Project 3 fan vertices into 0..71(SP) (stride 24B: +0:xy, +4:z24, +8:Q, +12:S, +16:T, +20:col)
        3.times do |k|
          doff = k * 24
          if k == 0
            emitter.move(T4, S2)
          elsif k == 1
            emitter.sll(T4, S3, 4); emitter.sll(T5, S3, 3); emitter.addu(T4, T4, T5); emitter.addu(T4, S2, T4)
          else
            emitter.addiu(T3, S3, 1)
            emitter.sll(T4, T3, 4); emitter.sll(T5, T3, 3); emitter.addu(T4, T4, T5); emitter.addu(T4, S2, T4)
          end

          emitter.lwc1(F1, 0, T4)
          emitter.lwc1(F2, 4, T4)
          emitter.lwc1(F3, 8, T4)
          emitter.lwc1(F4, 12, T4)
          emitter.lwc1(F5, 16, T4)
          emitter.lw(T5, 20, T4); emitter.sw(T5, doff + 20, SP)

          emitter.div_s_fpu(F6, F12, F3) # Q
          emitter.mul_s(F7, F4, F6)      # S = u * Q
          emitter.mul_s(F8, F5, F6)      # T = v * Q
          emitter.swc1(F6, doff + 8, SP)
          emitter.swc1(F7, doff + 12, SP)
          emitter.swc1(F8, doff + 16, SP)

          emitter.mul_s(F9, F11, F6) # focal * Q
          emitter.mul_s(F10, F1, F9); emitter.cvt_w_s(F10, F10); emitter.mfc1(T6, F10); emitter.addiu(T6, T6, 2048)
          emitter.bgez(T6, "glet3d_pxlo_#{k}"); emitter.nop; emitter.move(T6, ZERO); emitter.label("glet3d_pxlo_#{k}")
          emitter.ori(T8, ZERO, 4095); emitter.slt(T9, T8, T6); emitter.beqz(T9, "glet3d_pxhi_#{k}"); emitter.nop; emitter.move(T6, T8); emitter.label("glet3d_pxhi_#{k}")

          emitter.mul_s(F10, F2, F9); emitter.cvt_w_s(F10, F10); emitter.mfc1(T7, F10); emitter.ori(T8, ZERO, 2048); emitter.subu(T7, T8, T7)
          emitter.bgez(T7, "glet3d_pylo_#{k}"); emitter.nop; emitter.move(T7, ZERO); emitter.label("glet3d_pylo_#{k}")
          emitter.ori(T8, ZERO, 4095); emitter.slt(T9, T8, T7); emitter.beqz(T9, "glet3d_pyhi_#{k}"); emitter.nop; emitter.move(T7, T8); emitter.label("glet3d_pyhi_#{k}")

          emitter.sll(T6, T6, 4); emitter.andi(T6, T6, 0xFFFF); emitter.sll(T7, T7, 20); emitter.or_(T6, T6, T7)
          emitter.sw(T6, doff + 0, SP)

          emitter.mul_s(F10, F13, F6); emitter.cvt_w_s(F10, F10); emitter.mfc1(T6, F10)
          emitter.bgtz(T6, "glet3d_pzlo_#{k}"); emitter.nop; emitter.ori(T6, ZERO, 1); emitter.label("glet3d_pzlo_#{k}")
          emitter.li(T8, 0x00FFFFFF_u32); emitter.sltu(T9, T8, T6); emitter.beqz(T9, "glet3d_pzhi_#{k}"); emitter.nop; emitter.move(T6, T8); emitter.label("glet3d_pzhi_#{k}")
          emitter.sw(T6, doff + 4, SP)

          # Compute per-vertex GS FOG (0x0A) coefficient (F << 24 at 72 + k*4(SP)) when fog_enabled != 0
          emitter.lw(T8, 0x58, S0)
          emitter.beqz(T8, "glet3d_nfog_#{k}")
          emitter.nop
          emitter.lw(T9, 0x70, S0) # fog_mode: 0=radial, 1=world-Y, 2=planar-Z, 3=exp, 4=exp2, 5=layered Z+Y
          emitter.ori(T8, ZERO, 1)
          emitter.beq(T9, T8, "glet3d_yfog_#{k}")
          emitter.nop
          emitter.ori(T8, ZERO, 2)
          emitter.beq(T9, T8, "glet3d_zfog_#{k}")
          emitter.nop
          emitter.ori(T8, ZERO, 5)
          emitter.beq(T9, T8, "glet3d_lfog_#{k}")
          emitter.nop

          # Modes 0 (Radial 3D), 3 (Exp), 4 (Exp2): compute Euclidean camera distance sqrt(xc^2 + yc^2 + zc^2)
          emitter.mul_s(F6, F1, F1)
          emitter.mul_s(F7, F2, F2)
          emitter.add_s(F6, F6, F7)
          emitter.mul_s(F7, F3, F3)
          emitter.add_s(F6, F6, F7)
          emitter.sqrt_s(F6, F6)
          emitter.beqz(T9, "glet3d_fogc_#{k}")
          emitter.nop

          # Modes 3 (Exp) & 4 (Exp2): Padé rational Beer-Lambert exp(-u) = 1 / (1 + u*(1 + u*(0.48 + 0.235*u)))
          emitter.lwc1(F4, 0x78, S0) # fog_density
          emitter.mul_s(F6, F6, F4)
          emitter.abs_s(F6, F6)
          emitter.ori(T8, ZERO, 4)
          emitter.bne(T9, T8, "glet3d_exp_eval_#{k}")
          emitter.nop
          emitter.mul_s(F6, F6, F6) # u = (dist * density)^2 for Exp2
          emitter.label("glet3d_exp_eval_#{k}")
          emitter.li(T8, 0x3E70A3D7_u32); emitter.mtc1(T8, F7) # 0.235f
          emitter.li(T8, 0x3EF5C28F_u32); emitter.mtc1(T8, F8) # 0.48f
          emitter.mul_s(F7, F7, F6)
          emitter.add_s(F7, F7, F8)
          emitter.mul_s(F7, F7, F6)
          emitter.add_s(F7, F7, F12) # + 1.0f
          emitter.mul_s(F7, F7, F6)
          emitter.add_s(F7, F7, F12)                           # denom = 1.0f + u*(1.0f + u*(0.48f + 0.235f*u))
          emitter.li(T8, 0x437F0000_u32); emitter.mtc1(T8, F8) # 255.0f
          emitter.div_s_fpu(F4, F8, F7)
          emitter.j("glet3d_fclamp_#{k}")
          emitter.nop

          # Mode 2: Planar Camera-Z depth (zc = F3)
          emitter.label("glet3d_zfog_#{k}")
          emitter.mov_s(F6, F3)
          emitter.j("glet3d_fogc_#{k}")
          emitter.nop

          # Mode 5: Layered Dual Fog (Planar-Z horizon transmittance * World-Y ground/canopy transmittance)
          emitter.label("glet3d_lfog_#{k}")
          emitter.lwc1(F4, 0x68, S0)
          emitter.lwc1(F5, 0x64, S0)
          emitter.sub_s(F4, F4, F3)
          emitter.mul_s(F4, F4, F5)
          emitter.cvt_w_s(F4, F4)
          emitter.mfc1(T6, F4)
          emitter.bgez(T6, "glet3d_lfdlo_#{k}"); emitter.nop; emitter.move(T6, ZERO); emitter.label("glet3d_lfdlo_#{k}")
          emitter.slti(T9, T6, 256); emitter.bnez(T9, "glet3d_lfdhi_#{k}"); emitter.nop; emitter.ori(T6, ZERO, 255); emitter.label("glet3d_lfdhi_#{k}")

          emitter.lwc1(F6, 0x108, T0)
          emitter.lwc1(F7, 0x114, T0); emitter.mul_s(F7, F1, F7); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F7, 0x120, T0); emitter.mul_s(F7, F2, F7); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F7, 0x12C, T0); emitter.mul_s(F7, F3, F7); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F4, 0x948, S0) # fog_layer_y_end
          emitter.lwc1(F5, 0x944, S0) # fog_layer_y_inv_range
          emitter.sub_s(F4, F4, F6)
          emitter.mul_s(F4, F4, F5)
          emitter.cvt_w_s(F4, F4)
          emitter.mfc1(T7, F4)
          emitter.bgez(T7, "glet3d_lfylo_#{k}"); emitter.nop; emitter.move(T7, ZERO); emitter.label("glet3d_lfylo_#{k}")
          emitter.slti(T9, T7, 256); emitter.bnez(T9, "glet3d_lfyhi_#{k}"); emitter.nop; emitter.ori(T7, ZERO, 255); emitter.label("glet3d_lfyhi_#{k}")

          emitter.multu(T6, T7)
          emitter.mflo(T6)
          emitter.addiu(T6, T6, 255)
          emitter.srl(T6, T6, 8)
          emitter.j("glet3d_fstore_#{k}")
          emitter.nop

          # Mode 1: Reconstruct exact post-ModelView world-space Y from post-clipped camera-space (xc, yc, zc):
          # world_y = cam_y(0x108) + xc * R.y(0x114) + yc * U.y(0x120) + zc * F.y(0x12C)
          emitter.label("glet3d_yfog_#{k}")
          emitter.lwc1(F6, 0x108, T0)
          emitter.lwc1(F7, 0x114, T0); emitter.mul_s(F7, F1, F7); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F7, 0x120, T0); emitter.mul_s(F7, F2, F7); emitter.add_s(F6, F6, F7)
          emitter.lwc1(F7, 0x12C, T0); emitter.mul_s(F7, F3, F7); emitter.add_s(F6, F6, F7)

          emitter.label("glet3d_fogc_#{k}")
          emitter.lwc1(F4, 0x68, S0) # fog_end (or y_end / z_end)
          emitter.lwc1(F5, 0x64, S0) # fog_inv_range (signed 255.0f / (y_end - y_start) in height mode)
          emitter.sub_s(F4, F4, F6)  # fog_end - metric
          emitter.mul_s(F4, F4, F5)

          emitter.label("glet3d_fclamp_#{k}")
          emitter.cvt_w_s(F4, F4)
          emitter.mfc1(T6, F4)
          emitter.bgez(T6, "glet3d_fmin_#{k}"); emitter.nop; emitter.move(T6, ZERO); emitter.label("glet3d_fmin_#{k}")
          emitter.slti(T9, T6, 256); emitter.bnez(T9, "glet3d_fmax_#{k}"); emitter.nop; emitter.ori(T6, ZERO, 255); emitter.label("glet3d_fmax_#{k}")

          emitter.label("glet3d_fstore_#{k}")
          emitter.sll(T6, T6, 24)
          emitter.sw(T6, 72 + k * 4, SP)
          emitter.label("glet3d_nfog_#{k}")
        end

        # Optional CULL_BACK (1: cull cross >= 0) / CULL_FRONT (2: cull cross <= 0)
        emitter.lw(T2, 0x44, S0)
        emitter.beqz(T2, "glet3d_emit")
        emitter.nop
        emitter.lw(T3, 0, SP); emitter.lw(T4, 24, SP); emitter.lw(T5, 48, SP)
        emitter.andi(A0, T3, 0xFFFF); emitter.srl(A1, T3, 16)
        emitter.andi(V0, T4, 0xFFFF); emitter.srl(V1, T4, 16)
        emitter.subu(V0, V0, A0); emitter.subu(V1, V1, A1)
        emitter.andi(T9, T5, 0xFFFF); emitter.subu(T9, T9, A0)
        emitter.srl(A0, T5, 16); emitter.subu(A0, A0, A1)
        emitter.mult(V0, A0); emitter.mflo(V0)
        emitter.mult(V1, T9); emitter.mflo(V1)
        emitter.subu(V0, V0, V1) # cross
        emitter.ori(T6, ZERO, 1)
        emitter.bne(T2, T6, "glet3d_cull_front")
        emitter.nop
        emitter.bgez(V0, "glet3d_fan_nx")
        emitter.nop
        emitter.j("glet3d_emit")
        emitter.nop
        emitter.label("glet3d_cull_front")
        emitter.blez(V0, "glet3d_fan_nx")
        emitter.nop

        emitter.label("glet3d_emit")
        emitter.lw(T8, 0x58, S0) # fog_enabled
        emitter.lw(T2, 0x3C, S0) # bound_tex_slot
        emitter.bnez(T2, "glet3d_emit_stq")
        emitter.nop

        emitter.bnez(T8, "glet3d_emit_untex_fog")
        emitter.nop

        # Untextured Gouraud/Flat 3D Triangle without fog (6 QWs)
        emitter.lui(T6, 0x3F80)
        3.times do |k|
          soff = k * 24
          goff = k * 32
          kick = (k == 2) ? 0x05 : 0x0D
          emitter.lw(T3, soff + 20, SP); emitter.sw(T3, goff + 0, S5); emitter.sw(T6, goff + 4, S5); emitter.ori(T4, ZERO, 0x01); emitter.sw(T4, goff + 8, S5); emitter.sw(ZERO, goff + 12, S5)
          emitter.lw(T3, soff + 0, SP); emitter.lw(T4, soff + 4, SP)
          emitter.sw(T3, goff + 16, S5); emitter.sw(T4, goff + 20, S5); emitter.ori(T5, ZERO, kick); emitter.sw(T5, goff + 24, S5); emitter.sw(ZERO, goff + 28, S5)
        end
        emitter.addiu(S5, S5, 96)
        emitter.lui(T0, 0x7000); emitter.sw(S5, 0x90, T0)
        emitter.lw(T1, 0x94, T0); emitter.addiu(T1, T1, 6); emitter.sw(T1, 0x94, T0)
        emitter.j("glet3d_fan_nx")
        emitter.nop

        # Untextured Gouraud/Flat 3D Triangle with FOG (0x0A) + 32-bit PSMZ32 XYZ2/3 (9 QWs)
        emitter.label("glet3d_emit_untex_fog")
        emitter.lui(T6, 0x3F80)
        3.times do |k|
          soff = k * 24
          goff = k * 48
          kick = (k == 2) ? 0x05 : 0x0D
          emitter.lw(T3, soff + 20, SP); emitter.sw(T3, goff + 0, S5); emitter.sw(T6, goff + 4, S5); emitter.ori(T4, ZERO, 0x01); emitter.sw(T4, goff + 8, S5); emitter.sw(ZERO, goff + 12, S5)
          emitter.lw(T4, 72 + k * 4, SP); emitter.sw(ZERO, goff + 16, S5); emitter.sw(T4, goff + 20, S5); emitter.ori(T5, ZERO, 0x0A); emitter.sw(T5, goff + 24, S5); emitter.sw(ZERO, goff + 28, S5)
          emitter.lw(T3, soff + 0, SP); emitter.lw(T4, soff + 4, SP)
          emitter.sw(T3, goff + 32, S5); emitter.sw(T4, goff + 36, S5); emitter.ori(T5, ZERO, kick); emitter.sw(T5, goff + 40, S5); emitter.sw(ZERO, goff + 44, S5)
        end
        emitter.addiu(S5, S5, 144)
        emitter.lui(T0, 0x7000); emitter.sw(S5, 0x90, T0)
        emitter.lw(T1, 0x94, T0); emitter.addiu(T1, T1, 9); emitter.sw(T1, 0x94, T0)
        emitter.j("glet3d_fan_nx")
        emitter.nop

        # Perspective-Correct STQ Textured 3D Triangle (9 QWs without fog, 12 QWs with fog)
        emitter.label("glet3d_emit_stq")
        emitter.bnez(T8, "glet3d_emit_stq_fog")
        emitter.nop
        3.times do |k|
          soff = k * 24
          goff = k * 48
          kick = (k == 2) ? 0x05 : 0x0D
          emitter.lw(T3, soff + 12, SP); emitter.lw(T4, soff + 16, SP); emitter.ori(T5, ZERO, 0x02)
          emitter.sw(T3, goff + 0, S5); emitter.sw(T4, goff + 4, S5); emitter.sw(T5, goff + 8, S5); emitter.sw(ZERO, goff + 12, S5)
          emitter.lw(T3, soff + 20, SP); emitter.lw(T4, soff + 8, SP); emitter.ori(T5, ZERO, 0x01)
          emitter.sw(T3, goff + 16, S5); emitter.sw(T4, goff + 20, S5); emitter.sw(T5, goff + 24, S5); emitter.sw(ZERO, goff + 28, S5)
          emitter.lw(T3, soff + 0, SP); emitter.lw(T4, soff + 4, SP); emitter.ori(T5, ZERO, kick)
          emitter.sw(T3, goff + 32, S5); emitter.sw(T4, goff + 36, S5); emitter.sw(T5, goff + 40, S5); emitter.sw(ZERO, goff + 44, S5)
        end
        emitter.addiu(S5, S5, 144)
        emitter.lui(T0, 0x7000); emitter.sw(S5, 0x90, T0)
        emitter.lw(T1, 0x94, T0); emitter.addiu(T1, T1, 9); emitter.sw(T1, 0x94, T0)
        emitter.j("glet3d_fan_nx")
        emitter.nop

        emitter.label("glet3d_emit_stq_fog")
        3.times do |k|
          soff = k * 24
          goff = k * 64
          kick = (k == 2) ? 0x05 : 0x0D
          emitter.lw(T3, soff + 12, SP); emitter.lw(T4, soff + 16, SP); emitter.ori(T5, ZERO, 0x02)
          emitter.sw(T3, goff + 0, S5); emitter.sw(T4, goff + 4, S5); emitter.sw(T5, goff + 8, S5); emitter.sw(ZERO, goff + 12, S5)
          emitter.lw(T3, soff + 20, SP); emitter.lw(T4, soff + 8, SP); emitter.ori(T5, ZERO, 0x01)
          emitter.sw(T3, goff + 16, S5); emitter.sw(T4, goff + 20, S5); emitter.sw(T5, goff + 24, S5); emitter.sw(ZERO, goff + 28, S5)
          emitter.lw(T4, 72 + k * 4, SP); emitter.ori(T5, ZERO, 0x0A)
          emitter.sw(ZERO, goff + 32, S5); emitter.sw(T4, goff + 36, S5); emitter.sw(T5, goff + 40, S5); emitter.sw(ZERO, goff + 44, S5)
          emitter.lw(T3, soff + 0, SP); emitter.lw(T4, soff + 4, SP); emitter.ori(T5, ZERO, kick)
          emitter.sw(T3, goff + 48, S5); emitter.sw(T4, goff + 52, S5); emitter.sw(T5, goff + 56, S5); emitter.sw(ZERO, goff + 60, S5)
        end
        emitter.addiu(S5, S5, 192)
        emitter.lui(T0, 0x7000); emitter.sw(S5, 0x90, T0)
        emitter.lw(T1, 0x94, T0); emitter.addiu(T1, T1, 12); emitter.sw(T1, 0x94, T0)

        emitter.label("glet3d_fan_nx")
        emitter.addiu(S3, S3, 1)
        emitter.j("glet3d_fan_loop")
        emitter.nop

        emitter.label("glet3d_exit")
        emitter.lw(S5, 132, SP)
        emitter.lw(S4, 136, SP)
        emitter.lw(S3, 140, SP)
        emitter.lw(S2, 144, SP)
        emitter.lw(S1, 148, SP)
        emitter.lw(S0, 152, SP)
        emitter.lw(RA, 156, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 160)
      end
    end
  end
end
