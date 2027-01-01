module Citrine
  module ISO
    class RuntimeSubroutines
      def self.emit_graphics_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?, digit_table_addr : UInt32, font_table_addr : UInt32, texture_table_addr : UInt32, sched_addr : UInt32 = 0_u32, button_msg_addrs : Hash(String, UInt32) = Hash(String, UInt32).new) : Bool
        case sname
        when "Citrine_BeginDrawing"
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0xF4, T0) # snapshot post-init scratch watermark on first user BeginDrawing
          emitter.bnez(T2, "bd_wm_ready")
          emitter.nop
          emitter.lw(T2, 0xA0, T0)
          emitter.bnez(T2, "bd_wm_set")
          emitter.nop
          emitter.lui(T2, 0x0040)
          emitter.label("bd_wm_set")
          emitter.sw(T2, 0xF4, T0)
          emitter.label("bd_wm_ready")
          emitter.lui(T1, 0x3080)
          emitter.ori(T1, T1, 0x0010)
          emitter.sw(T1, 0x90, T0)
          emitter.sw(ZERO, 0x94, T0)
          # If previous frame left a custom sub-viewport / scissor active, reset to full screen automatically
          emitter.lw(T2, MM::SPRAM_VP_ACTIVE, T0)
          emitter.beqz(T2, "bd_vp_clean")
          emitter.nop
          emitter.sw(ZERO, MM::SPRAM_VP_ACTIVE, T0)
          emitter.lw(T3, MM::SPRAM_VIDEO_MODE, T0)
          emitter.ori(T4, ZERO, 447)
          emitter.ori(T5, ZERO, 2)
          emitter.bne(T3, T5, "bd_sc_emit")
          emitter.nop
          emitter.ori(T4, ZERO, 511)
          emitter.label("bd_sc_emit")
          emitter.lui(T2, 0x027F) # SCAX0=0, SCAX1=639 (0x027F << 16)
          emitter.sll(T4, T4, 16) # SCAY0=0, SCAY1=447/511
          emitter.sw(T2, 0, T1)
          emitter.sw(T4, 4, T1)
          emitter.ori(T5, ZERO, 0x40) # GS SCISSOR_1
          emitter.sw(T5, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.sw(T1, 0x90, T0)
          emitter.ori(T5, ZERO, 1)
          emitter.sw(T5, 0x94, T0)
          emitter.label("bd_vp_clean")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ClearBackground" # A0 = color (RGBA)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "clr_bg_ret")
          emitter.nop
          emitter.ori(T2, ZERO, 6)
          emitter.sw(T2, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.sw(ZERO, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.sw(A0, 16, T1)
          emitter.lui(T2, 0x3F80)
          emitter.sw(T2, 20, T1)
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, 24, T1)
          emitter.sw(ZERO, 28, T1)
          emitter.sw(ZERO, 32, T1)
          emitter.sw(ZERO, 36, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 40, T1)
          emitter.sw(ZERO, 44, T1)
          emitter.lui(T2, 0x1C00)
          emitter.ori(T2, T2, 0x2800)
          emitter.sw(T2, 48, T1)
          emitter.sw(ZERO, 52, T1)
          emitter.ori(T3, ZERO, 5)
          emitter.sw(T3, 56, T1)
          emitter.sw(ZERO, 60, T1)
          emitter.addiu(T1, T1, 64)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T2, 0x94, T0)
          emitter.addiu(T2, T2, 4)
          emitter.sw(T2, 0x94, T0)
          emitter.label("clr_bg_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawRectangle" # A0=x, A1=y, A2=w, A3=h, 16(SP)=color
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "draw_rect_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "draw_rect_ret")
          emitter.nop
          emitter.lw(T4, 16, SP)
          emitter.srl(T8, T4, 24)
          emitter.beqz(T8, "draw_rect_ret")
          emitter.ori(T2, ZERO, 6)
          emitter.ori(T7, ZERO, 0xFF)
          emitter.beq(T8, T7, "draw_rect_prim")
          emitter.nop
          # Translucent 2D rectangle: emit ALPHA_1 = (0x44, 0x80), scale alpha 1..254 -> 1..0x80, set ABE=1
          emitter.addiu(T8, T8, 1); emitter.srl(T8, T8, 1); emitter.sll(T8, T8, 24)
          emitter.li(T7, 0x00FFFFFF_u32); emitter.and_(T4, T4, T7); emitter.or_(T4, T4, T8)
          emitter.ori(T7, ZERO, 0x44); emitter.sw(T7, 0, T1)
          emitter.ori(T7, ZERO, 0x80); emitter.sw(T7, 4, T1)
          emitter.ori(T7, ZERO, 0x42); emitter.sw(T7, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.lw(T7, 0x94, T0); emitter.addiu(T7, T7, 1); emitter.sw(T7, 0x94, T0)
          emitter.ori(T2, ZERO, 0x46)
          emitter.label("draw_rect_prim")
          emitter.sw(T2, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.sw(ZERO, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.sw(T4, 16, T1)
          emitter.lui(T2, 0x3F80)
          emitter.sw(T2, 20, T1)
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, 24, T1)
          emitter.sw(ZERO, 28, T1)
          emitter.sll(T2, A0, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, A1, 4)
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 32, T1)
          emitter.sw(ZERO, 36, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 40, T1)
          emitter.sw(ZERO, 44, T1)
          emitter.addu(T2, A0, A2)
          emitter.sll(T2, T2, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.addu(T3, A1, A3)
          emitter.sll(T3, T3, 4)
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 48, T1)
          emitter.sw(ZERO, 52, T1)
          emitter.ori(T3, ZERO, 5)
          emitter.sw(T3, 56, T1)
          emitter.sw(ZERO, 60, T1)
          emitter.addiu(T1, T1, 64)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T2, 0x94, T0)
          emitter.addiu(T2, T2, 4)
          emitter.sw(T2, 0x94, T0)
          emitter.label("draw_rect_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawLine" # A0=x1, A1=y1, A2=x2, A3=y2, 16(SP)=color
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "draw_line_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "draw_line_ret")
          emitter.nop
          emitter.lw(T4, 16, SP)
          emitter.srl(T8, T4, 24)
          emitter.beqz(T8, "draw_line_ret")
          emitter.ori(T2, ZERO, 1)
          emitter.ori(T7, ZERO, 0xFF)
          emitter.beq(T8, T7, "draw_line_prim")
          emitter.nop
          emitter.addiu(T8, T8, 1); emitter.srl(T8, T8, 1); emitter.sll(T8, T8, 24)
          emitter.li(T7, 0x00FFFFFF_u32); emitter.and_(T4, T4, T7); emitter.or_(T4, T4, T8)
          emitter.ori(T7, ZERO, 0x44); emitter.sw(T7, 0, T1)
          emitter.ori(T7, ZERO, 0x80); emitter.sw(T7, 4, T1)
          emitter.ori(T7, ZERO, 0x42); emitter.sw(T7, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.lw(T7, 0x94, T0); emitter.addiu(T7, T7, 1); emitter.sw(T7, 0x94, T0)
          emitter.ori(T2, ZERO, 0x41)
          emitter.label("draw_line_prim")
          emitter.sw(T2, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.sw(ZERO, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.sw(T4, 16, T1)
          emitter.lui(T2, 0x3F80)
          emitter.sw(T2, 20, T1)
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, 24, T1)
          emitter.sw(ZERO, 28, T1)

          # Convert A0, A1, A2, A3 from Int32 or IEEE-754 Float32 to 12.4 GS subpixels
          emitter.li(T7, 0x7FFFFFFF_u32)
          emitter.li(T8, 0x00800000_u32)
          emitter.li(T9, 0x41800000_u32) # 16.0_f32
          emitter.mtc1(T9, F2)
          [A0, A1, A2, A3].each_with_index do |creg, ci|
            emitter.and_(T9, creg, T7); emitter.sltu(T9, T9, T8); emitter.beqz(T9, "dln_flt_#{ci}"); emitter.nop
            emitter.sll(creg, creg, 4); emitter.j("dln_cl_#{ci}"); emitter.nop
            emitter.label("dln_flt_#{ci}")
            emitter.mtc1(creg, F1); emitter.mul_s(F1, F1, F2); emitter.cvt_w_s(F1, F1); emitter.mfc1(creg, F1)
            emitter.label("dln_cl_#{ci}")
            emitter.bgez(creg, "dln_ok_#{ci}"); emitter.nop; emitter.move(creg, ZERO); emitter.label("dln_ok_#{ci}")
          end

          emitter.andi(T2, A0, 0xFFFF)
          emitter.sll(T3, A1, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 32, T1)
          emitter.sw(ZERO, 36, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 40, T1)
          emitter.sw(ZERO, 44, T1)
          emitter.andi(T2, A2, 0xFFFF)
          emitter.sll(T3, A3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 48, T1)
          emitter.sw(ZERO, 52, T1)
          emitter.ori(T3, ZERO, 5)
          emitter.sw(T3, 56, T1)
          emitter.sw(ZERO, 60, T1)
          emitter.addiu(T1, T1, 64)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T2, 0x94, T0)
          emitter.addiu(T2, T2, 4)
          emitter.sw(T2, 0x94, T0)
          emitter.label("draw_line_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawCircle" # A0=cx, A1=cy, A2=radius, A3=color
          emitter.j("draw_circ_code")
          emitter.nop
          emitter.label("draw_circ_trig_tbl")
          # 25 packed Q14 (sin_i16 << 16) | (cos_i16 & 0xFFFF) entries (0..360 deg in 15-deg steps)
          [
            0x00004000_u32, 0x10903DD2_u32, 0x2000376D_u32, 0x2D412D41_u32, 0x376D2000_u32,
            0x3DD21090_u32, 0x40000000_u32, 0x3DD2EF70_u32, 0x376DE000_u32, 0x2D41D2BF_u32,
            0x2000C893_u32, 0x1090C22E_u32, 0x0000C000_u32, 0xEF70C22E_u32, 0xE000C893_u32,
            0xD2BFD2BF_u32, 0xC893E000_u32, 0xC22EEF70_u32, 0xC0000000_u32, 0xC22E1090_u32,
            0xC8932000_u32, 0xD2BF2D41_u32, 0xE000376D_u32, 0xEF703DD2_u32, 0x00004000_u32,
          ].each { |w| emitter.emit(w) }

          emitter.label("draw_circ_code")
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "draw_circ_ret")
          emitter.nop
          emitter.li(T9, 0x309EE000_u32)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "draw_circ_ret")
          emitter.nop

          # Convert cx (A0), cy (A1), radius (A2) from Int32 or IEEE-754 Float32 to 12.4 GS subpixels
          emitter.li(T4, 0x7FFFFFFF_u32)
          emitter.li(T5, 0x00800000_u32)
          emitter.li(T6, 0x41800000_u32) # 16.0_f32
          emitter.mtc1(T6, F2)

          emitter.and_(T7, A0, T4); emitter.sltu(T7, T7, T5); emitter.beqz(T7, "circ_cx_flt"); emitter.nop
          emitter.sll(A0, A0, 4); emitter.j("circ_cx_ok"); emitter.nop
          emitter.label("circ_cx_flt")
          emitter.mtc1(A0, F1); emitter.mul_s(F1, F1, F2); emitter.cvt_w_s(F1, F1); emitter.mfc1(A0, F1)
          emitter.label("circ_cx_ok")

          emitter.and_(T7, A1, T4); emitter.sltu(T7, T7, T5); emitter.beqz(T7, "circ_cy_flt"); emitter.nop
          emitter.sll(A1, A1, 4); emitter.j("circ_cy_ok"); emitter.nop
          emitter.label("circ_cy_flt")
          emitter.mtc1(A1, F1); emitter.mul_s(F1, F1, F2); emitter.cvt_w_s(F1, F1); emitter.mfc1(A1, F1)
          emitter.label("circ_cy_ok")

          emitter.and_(T7, A2, T4); emitter.sltu(T7, T7, T5); emitter.beqz(T7, "circ_r_flt"); emitter.nop
          emitter.sll(A2, A2, 4); emitter.j("circ_r_ok"); emitter.nop
          emitter.label("circ_r_flt")
          emitter.mtc1(A2, F1); emitter.mul_s(F1, F1, F2); emitter.cvt_w_s(F1, F1); emitter.mfc1(A2, F1)
          emitter.label("circ_r_ok")

          emitter.blez(A2, "draw_circ_ret")
          emitter.nop
          emitter.srl(T8, A3, 24)
          emitter.beqz(T8, "draw_circ_ret")
          emitter.ori(T2, ZERO, 5) # PRIM = 5 (GS TRIANGLE_FAN)
          emitter.ori(T7, ZERO, 0xFF)
          emitter.beq(T8, T7, "draw_circ_prim")
          emitter.nop
          emitter.addiu(T8, T8, 1); emitter.srl(T8, T8, 1); emitter.sll(T8, T8, 24)
          emitter.li(T7, 0x00FFFFFF_u32); emitter.and_(A3, A3, T7); emitter.or_(A3, A3, T8)
          emitter.ori(T7, ZERO, 0x44); emitter.sw(T7, 0, T1)
          emitter.ori(T7, ZERO, 0x80); emitter.sw(T7, 4, T1)
          emitter.ori(T7, ZERO, 0x42); emitter.sw(T7, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.lw(T7, 0x94, T0); emitter.addiu(T7, T7, 1); emitter.sw(T7, 0x94, T0)
          emitter.ori(T2, ZERO, 0x45) # ABE=1 | TRIANGLE_FAN (0x45)

          emitter.label("draw_circ_prim")
          # QW 0: PRIM (0x00), QW 1: RGBAQ (0x01), QW 2: Center XYZ3 (0x0D)
          emitter.sw(T2, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.sw(ZERO, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.sw(A3, 16, T1)
          emitter.lui(T2, 0x3F80)
          emitter.sw(T2, 20, T1)
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, 24, T1)
          emitter.sw(ZERO, 28, T1)

          emitter.move(T2, A0)
          emitter.bgez(T2, "circ_c0x"); emitter.nop; emitter.move(T2, ZERO); emitter.label("circ_c0x")
          emitter.andi(T2, T2, 0xFFFF)
          emitter.move(T3, A1)
          emitter.bgez(T3, "circ_c0y"); emitter.nop; emitter.move(T3, ZERO); emitter.label("circ_c0y")
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 32, T1)
          emitter.sw(ZERO, 36, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 40, T1)
          emitter.sw(ZERO, 44, T1)
          emitter.addiu(T1, T1, 48)

          # Emit 25 perimeter vertices (k=0 -> XYZ3 0x0D, k=1..24 -> XYZ2 0x05)
          emitter.la(T4, "draw_circ_trig_tbl")
          emitter.move(T5, ZERO) # k = 0..24
          emitter.label("circ_fan_loop")
          emitter.lh(T6, 0, T4) # cos_q14
          emitter.lh(T7, 2, T4) # sin_q14
          emitter.mult(A2, T6)
          emitter.mflo(T8)
          emitter.addiu(T8, T8, 8192)
          emitter.sra(T8, T8, 14)
          emitter.addu(T8, A0, T8)
          emitter.bgez(T8, "circ_vx_ok"); emitter.nop; emitter.move(T8, ZERO); emitter.label("circ_vx_ok")
          emitter.andi(T8, T8, 0xFFFF)

          emitter.mult(A2, T7)
          emitter.mflo(T9)
          emitter.addiu(T9, T9, 8192)
          emitter.sra(T9, T9, 14)
          emitter.addu(T9, A1, T9)
          emitter.bgez(T9, "circ_vy_ok"); emitter.nop; emitter.move(T9, ZERO); emitter.label("circ_vy_ok")
          emitter.sll(T9, T9, 16)
          emitter.or_(T8, T8, T9)

          emitter.sw(T8, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.ori(T9, ZERO, 0x05) # XYZ2 kick
          emitter.bnez(T5, "circ_store_reg")
          emitter.nop
          emitter.ori(T9, ZERO, 0x0D) # k=0 -> XYZ3 no kick
          emitter.label("circ_store_reg")
          emitter.sw(T9, 8, T1)
          emitter.sw(ZERO, 12, T1)

          emitter.addiu(T1, T1, 16)
          emitter.addiu(T4, T4, 4)
          emitter.addiu(T5, T5, 1)
          emitter.sltiu(T9, T5, 25)
          emitter.bnez(T9, "circ_fan_loop")
          emitter.nop

          emitter.sw(T1, 0x90, T0)
          emitter.lw(T2, 0x94, T0)
          emitter.addiu(T2, T2, 28)
          emitter.sw(T2, 0x94, T0)
          emitter.label("draw_circ_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawTriangle" # A0=x1, A1=y1, A2=x2, A3=y2, 16(SP)=x3, 20(SP)=y3, 24(SP)=color
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "draw_tri_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "draw_tri_ret")
          emitter.nop
          emitter.lw(T5, 16, SP) # x3
          emitter.lw(T6, 20, SP) # y3
          emitter.lw(T4, 24, SP) # color
          emitter.srl(T8, T4, 24)
          emitter.beqz(T8, "draw_tri_ret")
          emitter.ori(T2, ZERO, 3)
          emitter.ori(T7, ZERO, 0xFF)
          emitter.beq(T8, T7, "draw_tri_prim")
          emitter.nop
          emitter.addiu(T8, T8, 1); emitter.srl(T8, T8, 1); emitter.sll(T8, T8, 24)
          emitter.li(T7, 0x00FFFFFF_u32); emitter.and_(T4, T4, T7); emitter.or_(T4, T4, T8)
          emitter.ori(T7, ZERO, 0x44); emitter.sw(T7, 0, T1)
          emitter.ori(T7, ZERO, 0x80); emitter.sw(T7, 4, T1)
          emitter.ori(T7, ZERO, 0x42); emitter.sw(T7, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.lw(T7, 0x94, T0); emitter.addiu(T7, T7, 1); emitter.sw(T7, 0x94, T0)
          emitter.ori(T2, ZERO, 0x43)
          emitter.label("draw_tri_prim")
          # 5 QWs: PRIM(3=Triangle), RGBAQ, XYZ3(v1), XYZ3(v2), XYZ2(v3)
          emitter.sw(T2, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.sw(ZERO, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.sw(T4, 16, T1)
          emitter.lui(T2, 0x3F80)
          emitter.sw(T2, 20, T1)
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, 24, T1)
          emitter.sw(ZERO, 28, T1)
          # Convert A0, A1, A2, A3, T5, T6 from Int32 or IEEE-754 Float32 to 12.4 GS subpixels
          emitter.li(T7, 0x7FFFFFFF_u32)
          emitter.li(T8, 0x00800000_u32)
          emitter.li(T9, 0x41800000_u32) # 16.0_f32
          emitter.mtc1(T9, F2)
          [A0, A1, A2, A3, T5, T6].each_with_index do |creg, ci|
            emitter.and_(T9, creg, T7); emitter.sltu(T9, T9, T8); emitter.beqz(T9, "dtri_flt_#{ci}"); emitter.nop
            emitter.sll(creg, creg, 4); emitter.j("dtri_cl_#{ci}"); emitter.nop
            emitter.label("dtri_flt_#{ci}")
            emitter.mtc1(creg, F1); emitter.mul_s(F1, F1, F2); emitter.cvt_w_s(F1, F1); emitter.mfc1(creg, F1)
            emitter.label("dtri_cl_#{ci}")
            emitter.bgez(creg, "dtri_ok_#{ci}"); emitter.nop; emitter.move(creg, ZERO); emitter.label("dtri_ok_#{ci}")
          end

          # v1 -> XYZ3 (0x0D)
          emitter.andi(T2, A0, 0xFFFF)
          emitter.sll(T3, A1, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 32, T1)
          emitter.sw(ZERO, 36, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 40, T1)
          emitter.sw(ZERO, 44, T1)
          # v2 -> XYZ3 (0x0D)
          emitter.andi(T2, A2, 0xFFFF)
          emitter.sll(T3, A3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 48, T1)
          emitter.sw(ZERO, 52, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 56, T1)
          emitter.sw(ZERO, 60, T1)
          # v3 -> XYZ2 (0x05, drawing kick)
          emitter.andi(T2, T5, 0xFFFF)
          emitter.sll(T3, T6, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 64, T1)
          emitter.sw(ZERO, 68, T1)
          emitter.ori(T2, ZERO, 0x05)
          emitter.sw(T2, 72, T1)
          emitter.sw(ZERO, 76, T1)
          emitter.addiu(T1, T1, 80)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T2, 0x94, T0)
          emitter.addiu(T2, T2, 5)
          emitter.sw(T2, 0x94, T0)
          emitter.label("draw_tri_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawQuad" # A0=x1, A1=y1, A2=x2, A3=y2, 16(SP)=x3, 20(SP)=y3, 24(SP)=x4, 28(SP)=y4, 32(SP)=color
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP)
          emitter.sw(S1, 52, SP)
          emitter.sw(S2, 48, SP)
          emitter.sw(S3, 44, SP)
          emitter.sw(S4, 40, SP)
          emitter.move(S0, A0)   # x1
          emitter.move(S1, A1)   # y1
          emitter.lw(S2, 80, SP) # x3
          emitter.lw(S3, 84, SP) # y3
          emitter.lw(S4, 96, SP) # color
          # Triangle 1: (x1,y1), (x2,y2), (x3,y3)
          emitter.sw(S2, 16, SP)
          emitter.sw(S3, 20, SP)
          emitter.sw(S4, 24, SP)
          emitter.call("Citrine_DrawTriangle")
          # Triangle 2: (x1,y1), (x3,y3), (x4,y4)
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.move(A2, S2)
          emitter.move(A3, S3)
          emitter.lw(T0, 88, SP) # x4
          emitter.lw(T1, 92, SP) # y4
          emitter.sw(T0, 16, SP)
          emitter.sw(T1, 20, SP)
          emitter.sw(S4, 24, SP)
          emitter.call("Citrine_DrawTriangle")
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_EndDrawing"
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)

          # 1. Record user frame GIF QWC (0x7000014C) while staging stays in 2 MB RDRAM backbuffer
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0x94, T0)  # user QWC
          emitter.sw(T2, 0x14C, T0) # SPRAM_LAST_GIF_QWC

          # 2. Pre-VSync EE Cleanup (while GS PCRTC peacefully finishes scanning out Frame N-1):
          #    Rewind Tier-1 Per-Frame Scratch Pool (0x700000A0 -> 0x700000F4) in O(1)!
          emitter.label("end_draw_pre_cleanup")
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0xF4, T0)
          emitter.bnez(T1, "ed_scr_wm_ok")
          emitter.nop
          emitter.lui(T1, 0x0040)
          emitter.label("ed_scr_wm_ok")
          emitter.sw(T1, 0xA0, T0)

          # Tier 4 Opportunistic Pre-VSync Idle GC: run mark-coalesce-sweep BEFORE V-Blank
          # when >= 64 KB (0x00010000) has been allocated since the last GC cycle, OR every 128 frames
          # when gc_alloc_since_cycle > 0, and GC is enabled!
          emitter.lw(T1, 0x58, T0) # gc_disabled
          emitter.bnez(T1, "ed_skip_vblank_gc")
          emitter.nop
          emitter.lw(T2, 0x60, T0) # gc_alloc_since_cycle
          emitter.blez(T2, "ed_skip_vblank_gc")
          emitter.nop
          emitter.lui(T3, (Citrine::Runtime::MemoryMap::GC_VBLANK_THRESHOLD >> 16).to_i32)
          emitter.sltu(T4, T2, T3)
          emitter.beqz(T4, "ed_do_vblank_gc")
          emitter.nop
          emitter.lw(T3, 4, T0) # frame_counter
          emitter.addiu(T3, T3, 1)
          emitter.andi(T3, T3, 127)
          emitter.bnez(T3, "ed_skip_vblank_gc")
          emitter.nop
          emitter.label("ed_do_vblank_gc")
          emitter.call("Citrine_GCCycle")
          emitter.label("ed_skip_vblank_gc")

          # Hardware SPRAM & Stack Canary Check before V-Blank!
          emitter.call("Citrine_CheckCanary")

          # Snapshot pre-VSync EE CPU work cycles (mfc0 T2, $9 - work_start_cycles) into 24(SP)
          emitter.emit((0x10_u32 << 26) | (10_u32 << 16) | (9_u32 << 11)) # mfc0 T2, $9
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, MM::SPRAM_WORK_PRE_CYCLES, T0)
          emitter.bnez(T1, "ed_has_work_base")
          emitter.nop
          emitter.lw(T1, MM::SPRAM_PREV_VSYNC_CYCLES, T0)
          emitter.label("ed_has_work_base")
          emitter.move(T3, ZERO)
          emitter.beqz(T1, "ed_save_cpu_cyc")
          emitter.nop
          emitter.subu(T3, T2, T1)
          emitter.label("ed_save_cpu_cyc")
          emitter.sw(T3, 24, SP) # pre-VSync EE CPU + GC cycles

          # 3. Wait for target V-Blank rising edge(s) (SPRAM_TARGET_VBLANKS: 1 = 60 FPS, 2 = 30 FPS, ...)
          emitter.lw(S2, MM::SPRAM_TARGET_VBLANKS, T0)
          emitter.bgtz(S2, "ed_vb_min_ok")
          emitter.nop
          emitter.ori(S2, ZERO, 1)
          emitter.label("ed_vb_min_ok")
          emitter.sltiu(T4, S2, 11)
          emitter.bnez(T4, "ed_vb_loop")
          emitter.nop
          emitter.ori(S2, ZERO, 10)
          emitter.label("ed_vb_loop")
          emitter.vsync_wait("ed")
          emitter.addiu(S2, S2, -1)
          emitter.bgtz(S2, "ed_vb_loop")
          emitter.nop

          # Sample exact V-Blank rising-edge EE COP0 Count ($9, 295 ticks/us) -> SPRAM_LAST_FRAME_US & SPRAM_PREV_VSYNC_CYCLES
          emitter.emit((0x10_u32 << 26) | (10_u32 << 16) | (9_u32 << 11)) # mfc0 T2, $9
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, MM::SPRAM_PREV_VSYNC_CYCLES, T0)
          emitter.bnez(T2, "ed_cnt_nz")
          emitter.nop
          emitter.ori(T2, ZERO, 1)
          emitter.label("ed_cnt_nz")
          emitter.sw(T2, MM::SPRAM_PREV_VSYNC_CYCLES, T0)
          emitter.sw(T2, 28, SP) # V-Blank start cycles
          emitter.beqz(T1, "ed_skip_frame_us")
          emitter.nop
          emitter.subu(T3, T2, T1)
          emitter.ori(T4, ZERO, 295)
          emitter.divu(T3, T4)
          emitter.mflo(T3)
          emitter.sw(T3, MM::SPRAM_LAST_FRAME_US, T0)
          emitter.label("ed_skip_frame_us")

          # 4. Immediate V-Blank (t = 0.000 ms) 1.2 GB/s RDRAM -> GS GIF DMA Blitz + GIF_STAT FIFO Drain!
          emitter.lw(S0, 0x94, T0) # total QWC
          emitter.blez(S0, "end_draw_post_dma")
          emitter.nop

          emitter.lui(S1, 0x3080) # S1 = current tag uncached-accelerated addr (starts at 0x30800000)

          emitter.label("end_draw_chunk_loop")
          emitter.ori(T2, ZERO, 32760) # safely under 32,767 15-bit GIFTag NLOOP limit!
          emitter.sltu(T3, T2, S0)
          emitter.beqz(T3, "end_draw_last_chunk")
          emitter.nop
          emitter.move(S2, T2)
          emitter.jump("end_draw_kick_chunk")
          emitter.nop
          emitter.label("end_draw_last_chunk")
          emitter.move(S2, S0)

          emitter.label("end_draw_kick_chunk")
          # Wait for any prior DMA Channel 2 transfer to complete
          emitter.lui(T3, 0x1000)
          emitter.ori(T3, T3, 0xA000) # D2_CHCR
          emitter.label("end_draw_dma_pre_wait")
          emitter.lw(T4, 0, T3)
          emitter.andi(T4, T4, 0x0100)
          emitter.bnez(T4, "end_draw_dma_pre_wait")
          emitter.nop

          # Write GIFTag at S1 in ascending address order (0..12) for R5900 UCAB write-combining:
          # NLOOP = S2, EOP = 1 (0x8000), NREG = 1 (0x10000000_00000000), REGS = 0x0E (A+D)
          emitter.ori(T3, S2, 0x8000)
          emitter.sw(T3, 0, S1)
          emitter.lui(T3, 0x1000)
          emitter.sw(T3, 4, S1)
          emitter.ori(T3, ZERO, 0x0E)
          emitter.sw(T3, 8, S1)
          emitter.sw(ZERO, 12, S1)

          # Drain EE uncached/UCAB write-back buffer (sync.l = 0x0000000F) before starting DMAC
          emitter.emit(0x0000000F_u32)

          # Physical MADR = S1 & 0x0FFFFFFF (maps 0x00xxxxxx, 0x20xxxxxx, and 0x30xxxxxx to RDRAM!)
          emitter.lui(T5, 0x0FFF)
          emitter.ori(T5, T5, 0xFFFF)
          emitter.and_(T4, S1, T5)

          emitter.lui(T3, 0x1000)
          emitter.ori(T3, T3, 0xA010) # D2_MADR
          emitter.sw(T4, 0, T3)
          emitter.lui(T3, 0x1000)
          emitter.ori(T3, T3, 0xA020) # D2_QWC
          emitter.addiu(T4, S2, 1)    # chunk QWs + 1 GIFTag QW
          emitter.sw(T4, 0, T3)
          emitter.lui(T3, 0x1000)
          emitter.ori(T3, T3, 0xA000) # D2_CHCR
          emitter.ori(T4, ZERO, 0x0101)
          emitter.sw(T4, 0, T3)

          emitter.label("end_draw_dma_wait")
          emitter.lw(T4, 0, T3)
          emitter.andi(T4, T4, 0x0100)
          emitter.bnez(T4, "end_draw_dma_wait")
          emitter.nop

          emitter.subu(S0, S0, S2)
          emitter.blez(S0, "end_draw_chunks_done")
          emitter.nop
          # Next chunk tag sits right at S1 + (S2 * 16) (overwriting last 16B of already-sent chunk!)
          emitter.sll(T5, S2, 4)
          emitter.addu(S1, S1, T5)
          emitter.jump("end_draw_chunk_loop")
          emitter.nop

          emitter.label("end_draw_chunks_done")
          # Drain EE GIF_STAT (0x10003020: FQC bits 28:24 & OPH/APATH bits 11:10 == 0) so all 16-QW GIF FIFO
          # primitives reach the GS drawing pipe inside V-Blank with zero GS_IMR IRQ conflicts!
          emitter.lui(T3, 0x1000)
          emitter.ori(T3, T3, 0x3020) # GIF_STAT
          emitter.lui(T2, 0x1F00)
          emitter.ori(T2, T2, 0x0C00)
          emitter.ori(T5, ZERO, 4096)
          emitter.label("end_draw_gif_fifo_wait")
          emitter.lw(T4, 0, T3)
          emitter.and_(T4, T4, T2)
          emitter.beqz(T4, "end_draw_gif_fifo_done")
          emitter.addiu(T5, T5, -1)
          emitter.bnez(T5, "end_draw_gif_fifo_wait")
          emitter.nop
          emitter.label("end_draw_gif_fifo_done")

          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x90, T0)
          emitter.sw(ZERO, 0x94, T0)

          # 5. Record combined active work microseconds (EE CPU + GC + V-Blank GIF DMA/GS FINISH) -> SPRAM_LAST_WORK_US
          emitter.label("end_draw_post_dma")
          emitter.emit((0x10_u32 << 26) | (10_u32 << 16) | (9_u32 << 11)) # mfc0 T2, $9
          emitter.lui(T0, 0x7000)
          emitter.bnez(T2, "ed_post_nz")
          emitter.nop
          emitter.ori(T2, ZERO, 1)
          emitter.label("ed_post_nz")
          emitter.sw(T2, MM::SPRAM_WORK_PRE_CYCLES, T0) # baseline for next frame's EE CPU work
          emitter.lw(T3, 24, SP)                        # pre-VSync EE CPU cycles
          emitter.beqz(T3, "ed_skip_work_us")
          emitter.nop
          emitter.lw(T1, 28, SP) # V-Blank start cycles
          emitter.subu(T4, T2, T1)
          emitter.addu(T3, T3, T4)
          emitter.ori(T4, ZERO, 295)
          emitter.divu(T3, T4)
          emitter.mflo(T3)
          emitter.sw(T3, MM::SPRAM_LAST_WORK_US, T0)
          emitter.label("ed_skip_work_us")

          # Increment hardware frame counter at 0x70000004
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 4, T0)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, 4, T0)

          emitter.lui(T0, 0x7000)
          emitter.lw(T5, 16, T0)    # save Port 0 current buttons
          emitter.sw(T5, 20, T0)    # store Port 0 previous buttons at 0x70000014
          emitter.lw(T6, 36, T0)    # save Port 1 current buttons
          emitter.sw(T6, 40, T0)    # store Port 1 previous buttons at 0x70000028
          emitter.lw(T7, 0x180, T0) # save Port 2 current buttons
          emitter.sw(T7, 0x184, T0) # store Port 2 previous buttons at 0x70000184
          emitter.lw(T8, 0x194, T0) # save Port 3 current buttons
          emitter.sw(T8, 0x198, T0) # store Port 3 previous buttons at 0x70000198
          emitter.sw(ZERO, 16, T0)  # clear current buttons to prevent OR accumulation in pad driver
          emitter.sw(ZERO, 36, T0)
          emitter.sw(ZERO, 0x180, T0)
          emitter.sw(ZERO, 0x194, T0)

          # Poll DualShock 2 controllers so live pad and analog data stay updated
          emitter.li(T9, PadRuntimePayload::POLL_ENTRY)
          emitter.jalr(T9)
          emitter.nop

          # Merge PINE virtual pad mailbox (0x7000004C: lo16 = held Port 0 mask, hi16 = 1-frame tap mask)
          emitter.lui(T0, 0x7000)
          emitter.lw(T4, MM::SPRAM_VIRTUAL_PAD, T0)
          emitter.beqz(T4, "ed_vpad_done")
          emitter.nop
          emitter.andi(T5, T4, 0xFFFF)
          emitter.srl(T6, T4, 16)
          emitter.or_(T7, T5, T6)
          emitter.lw(T1, 16, T0)
          emitter.or_(T1, T1, T7)
          emitter.sw(T1, 16, T0)
          emitter.sw(T5, MM::SPRAM_VIRTUAL_PAD, T0)
          emitter.label("ed_vpad_done")

          if sched_addr > 0_u32
            # Check Virtual Input Schedule for automated test harnesses (supports Ports 0..3)
            emitter.lui(T0, 0x7000)
            emitter.lw(T1, 4, T0) # T1 = current hardware frame counter
            emitter.li(T8, sched_addr)

            emitter.label("ed_sched_loop")
            emitter.lw(T6, 0, T8) # entry.start_frame
            emitter.li(T5, 0xFFFFFFFF_u32)
            emitter.beq(T6, T5, "ed_sched_done")
            emitter.nop
            emitter.sltu(T7, T1, T6)
            emitter.bnez(T7, "ed_sched_next")
            emitter.nop
            emitter.lhu(T4, 6, T8) # duration_frames
            emitter.addu(T6, T6, T4)
            emitter.sltu(T7, T1, T6)
            emitter.beqz(T7, "ed_sched_next")
            emitter.nop

            # Apply schedule button mask across Ports 0..3
            emitter.lhu(T4, 4, T8) # button_mask
            emitter.lbu(T3, 8, T8) # port
            emitter.bnez(T3, "ed_sched_chk_p1")
            emitter.nop
            emitter.lw(T7, 16, T0); emitter.or_(T7, T7, T4); emitter.sw(T7, 16, T0)
            emitter.jump("ed_sched_next")
            emitter.nop

            emitter.label("ed_sched_chk_p1")
            emitter.ori(T5, ZERO, 1)
            emitter.bne(T3, T5, "ed_sched_chk_p2")
            emitter.nop
            emitter.lw(T7, 36, T0); emitter.or_(T7, T7, T4); emitter.sw(T7, 36, T0)
            emitter.jump("ed_sched_next")
            emitter.nop

            emitter.label("ed_sched_chk_p2")
            emitter.ori(T5, ZERO, 2)
            emitter.bne(T3, T5, "ed_sched_apply_p3")
            emitter.nop
            emitter.lw(T7, 0x180, T0); emitter.or_(T7, T7, T4); emitter.sw(T7, 0x180, T0)
            emitter.jump("ed_sched_next")
            emitter.nop

            emitter.label("ed_sched_apply_p3")
            emitter.lw(T7, 0x194, T0); emitter.or_(T7, T7, T4); emitter.sw(T7, 0x194, T0)

            emitter.label("ed_sched_next")
            emitter.addiu(T8, T8, 16)
            emitter.jump("ed_sched_loop")
            emitter.nop

            emitter.label("ed_sched_done")
          end

          # Compute Edge Transitions for Port 0..3:
          emitter.lui(T0, 0x7000)
          [{16, 20, 24, 28}, {36, 40, 44, 48}, {0x180, 0x184, 0x188, 0x18C}, {0x194, 0x198, 0x19C, 0x1A0}].each do |(c_off, p_off, pr_off, rl_off)|
            emitter.lw(T1, c_off, T0)
            emitter.lw(T5, p_off, T0)
            emitter.nor(T7, T5, ZERO)
            emitter.and_(T8, T1, T7)
            emitter.sw(T8, pr_off, T0)
            emitter.nor(T7, T1, ZERO)
            emitter.and_(T7, T5, T7)
            emitter.sw(T7, rl_off, T0)
          end

          # Check newly pressed button edges for console logging
          unless button_msg_addrs.empty?
            emitter.lw(T8, 24, T0)  # pressed Port 0
            emitter.lw(T6, 44, T0)  # pressed Port 1
            emitter.or_(T8, T8, T6) # combined pressed
            emitter.beqz(T8, "ed_no_btns")
            emitter.nop

            button_masks = [
              {"cross", 0x4000},
              {"triangle", 0x1000},
              {"circle", 0x2000},
              {"square", 0x8000},
              {"r1", 0x0800},
              {"l1", 0x0400},
              {"r2", 0x0200},
              {"l2", 0x0100},
              {"start", 0x0008},
              {"select", 0x0001},
              {"up", 0x0010},
              {"right", 0x0020},
              {"down", 0x0040},
              {"left", 0x0080},
              {"l3", 0x0002},
              {"r3", 0x0004},
            ]
            button_masks.each do |name, mask|
              if addr = button_msg_addrs[name]?
                emitter.andi(T7, T8, mask)
                emitter.beqz(T7, "ed_btn_#{name}")
                emitter.nop
                emitter.li(A0, addr)
                emitter.call("debug_puts")
                emitter.lui(T0, 0x7000)
                emitter.lw(T8, 24, T0)
                emitter.lw(T6, 44, T0)
                emitter.or_(T8, T8, T6)
                emitter.label("ed_btn_#{name}")
              end
            end
            emitter.label("ed_no_btns")
          end

          # Continuously mix live frame entropy into SPRAM 0x700000E0
          # sample = (COP0 Count) ^ (Timer 1 H-Blank) ^ (Pad Buttons)
          emitter.emit((0x10_u32 << 26) | (2_u32 << 16) | (9_u32 << 11)) # mfc0 V0, Count
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 16, T0) # Pad buttons at 0x70000010
          emitter.xor_(V0, V0, T1)
          emitter.lui(T2, 0x1000)
          emitter.lw(T3, 0x0800, T2) # Timer 1 H-Blank at 0x10000800
          emitter.xor_(V0, V0, T3)
          emitter.lw(T4, 0xE0, T0) # entropy pool at 0x700000E0
          emitter.xor_(T4, T4, V0)
          emitter.lui(T5, 0x9E37)
          emitter.ori(T5, T5, 0x79B9) # Golden ratio constant
          emitter.multu(T4, T5)
          emitter.mflo(T4)
          emitter.sw(T4, 0xE0, T0)

          # Step all active fibers
          emitter.call("Citrine_StepFibers")

          emitter.label("end_draw_done")
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.addiu(SP, SP, 48)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_InitWindow"
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_CloseWindow"
          emitter.ori(V0, ZERO, 0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_SetVideoMode" # A0 = mode (0 = EDTV_480P progressive, 1 = NTSC_480I, 2 = PAL_576I)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)

          emitter.move(S0, ZERO)
          emitter.ori(T0, ZERO, 1)
          emitter.beq(A0, T0, "svm_keep_arg")
          emitter.nop
          emitter.ori(T0, ZERO, 2)
          emitter.bne(A0, T0, "svm_mode_ready")
          emitter.nop
          emitter.label("svm_keep_arg")
          emitter.move(S0, A0)

          emitter.label("svm_mode_ready")
          emitter.vsync_wait("svm")

          emitter.beqz(S0, "svm_do_480p")
          emitter.nop
          emitter.ori(T0, ZERO, 1)
          emitter.beq(S0, T0, "svm_do_ntsc")
          emitter.nop

          # Mode 2: PAL 576i (interlace = 1, mode = 3, ffmd = 0)
          emitter.ori(A0, ZERO, 1)
          emitter.ori(A1, ZERO, 3)
          emitter.move(A2, ZERO)
          emitter.ori(V1, ZERO, 2)
          emitter.syscall_inst
          emitter.nop
          emitter.lui(T1, 0x001b)
          emitter.ori(T1, T1, 0xf9ff)
          emitter.dsll32(T1, T1, 0)
          emitter.lui(T2, 0x0184)
          emitter.ori(T2, T2, 0x8290)
          emitter.or_(T3, T1, T2)
          emitter.j("svm_apply_regs")
          emitter.nop

          # Mode 1: NTSC 480i (interlace = 1, mode = 2, ffmd = 0)
          emitter.label("svm_do_ntsc")
          emitter.ori(A0, ZERO, 1)
          emitter.ori(A1, ZERO, 2)
          emitter.move(A2, ZERO)
          emitter.ori(V1, ZERO, 2)
          emitter.syscall_inst
          emitter.nop
          emitter.lui(T1, 0x001b)
          emitter.ori(T1, T1, 0xf9ff)
          emitter.dsll32(T1, T1, 0)
          emitter.lui(T2, 0x0183)
          emitter.ori(T2, T2, 0x2290)
          emitter.or_(T3, T1, T2)
          emitter.j("svm_apply_regs")
          emitter.nop

          # Mode 0: EDTV 480p Progressive (interlace = 0, mode = 0x50, ffmd = 0)
          emitter.label("svm_do_480p")
          emitter.move(A0, ZERO)
          emitter.ori(A1, ZERO, 0x0050)
          emitter.move(A2, ZERO)
          emitter.ori(V1, ZERO, 2)
          emitter.syscall_inst
          emitter.nop
          emitter.lui(T1, 0x001b)
          emitter.ori(T1, T1, 0xf4ff)
          emitter.dsll32(T1, T1, 0)
          emitter.lui(T2, 0x0082)
          emitter.ori(T2, T2, 0x30e8)
          emitter.or_(T3, T1, T2)

          emitter.label("svm_apply_regs")
          emitter.lui(T0, 0x1200)
          emitter.ori(T1, ZERO, 0xFF65)
          emitter.sd(T1, 0, T0)
          emitter.ori(T1, ZERO, 0x1400)
          emitter.sd(T1, 0x70, T0)
          emitter.sd(T1, 0x90, T0)
          emitter.sd(T3, 0x80, T0)
          emitter.sd(T3, 0xa0, T0)
          emitter.sd(ZERO, 0xe0, T0)
          emitter.emit(0x0000000F_u32) # sync.l

          emitter.lui(T0, 0x7000)
          emitter.sw(S0, MM::SPRAM_VIDEO_MODE, T0)
          emitter.move(V0, S0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_GetVideoMode"
          emitter.lui(T0, 0x7000)
          emitter.lw(V0, MM::SPRAM_VIDEO_MODE, T0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_LoadTexture", "Citrine_DrawTexture", "Citrine_UnloadTexture",
             "Citrine_UploadTextureRaw", "Citrine_UpdateTextureRaw", "Citrine_TextureQuery",
             "Citrine_SetPalette"
          return emit_gs_texture_stub(sname, emitter)
        when "Citrine_DrawText" # A0=str_ptr, A1=x, A2=y, A3=font_size, 16(SP)=color
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "dt_ret_early")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "dt_ret_early")
          emitter.nop

          emitter.lw(T4, 16, SP) # color from caller's frame
          emitter.ori(T2, ZERO, 10)
          emitter.sltu(T3, T2, A3) # 1 if font_size > 10 else 0
          emitter.move(A3, T3)     # scale_shift (0 for 1x, 1 for 2x)
          emitter.ori(T6, ZERO, 6)
          emitter.sllv(T6, T6, A3) # char advance = 6 << scale_shift

          # Save callee-saved registers and return address
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)

          emitter.move(S0, A0) # str_ptr
          emitter.move(S1, A1) # curr_x
          emitter.move(S2, A2) # curr_y

          emitter.label("dt_char_loop")
          emitter.lbu(T2, 0, S0)
          emitter.beqz(T2, "dt_done")
          emitter.nop

          # Mid-frame GS GIF DMA auto-flush if staging cursor approaches 1.91 MB (>= 0x309E8000),
          # preventing heavy 3D + 2D HUD frames from ever overflowing 0x30A00000 into HEAP_BASE!
          emitter.li(T9, 0x309E8000_u32)
          emitter.sltu(T9, T1, T9)
          emitter.bnez(T9, "dt_buf_ok")
          emitter.nop
          emitter.lw(T3, 0x94, T0)
          emitter.blez(T3, "dt_fl_reset")
          emitter.nop
          emitter.lui(T5, 0x3080)
          emitter.lui(T7, 0x1000); emitter.ori(T7, T7, 0xA000)
          emitter.label("dt_fl_loop")
          emitter.ori(T8, ZERO, 32760)
          emitter.sltu(T9, T8, T3)
          emitter.beqz(T9, "dt_fl_last")
          emitter.nop
          emitter.move(V1, T8)
          emitter.j("dt_fl_kick")
          emitter.nop
          emitter.label("dt_fl_last")
          emitter.move(V1, T3)
          emitter.label("dt_fl_kick")
          emitter.label("dt_fl_pre")
          emitter.lw(T8, 0, T7); emitter.andi(T8, T8, 0x0100); emitter.bnez(T8, "dt_fl_pre"); emitter.nop
          emitter.ori(T8, V1, 0x8000); emitter.sw(T8, 0, T5)
          emitter.lui(T8, 0x1000); emitter.sw(T8, 4, T5)
          emitter.ori(T8, ZERO, 0x0E); emitter.sw(T8, 8, T5)
          emitter.sw(ZERO, 12, T5)
          emitter.emit(0x0000000F_u32) # sync.l
          emitter.lui(T9, 0x0FFF); emitter.ori(T9, T9, 0xFFFF); emitter.and_(T8, T5, T9)
          emitter.sw(T8, 0x10, T7) # D2_MADR
          emitter.addiu(T8, V1, 1)
          emitter.sw(T8, 0x20, T7) # D2_QWC
          emitter.ori(T8, ZERO, 0x0101)
          emitter.sw(T8, 0x00, T7) # D2_CHCR
          emitter.label("dt_fl_post")
          emitter.lw(T8, 0, T7); emitter.andi(T8, T8, 0x0100); emitter.bnez(T8, "dt_fl_post"); emitter.nop
          emitter.subu(T3, T3, V1)
          emitter.blez(T3, "dt_fl_reset")
          emitter.nop
          emitter.sll(T8, V1, 4); emitter.addu(T5, T5, T8)
          emitter.j("dt_fl_loop")
          emitter.nop
          emitter.label("dt_fl_reset")
          emitter.lui(T1, 0x3080); emitter.ori(T1, T1, 0x0010)
          emitter.sw(T1, 0x90, T0)
          emitter.sw(ZERO, 0x94, T0)
          emitter.lbu(T2, 0, S0)
          emitter.label("dt_buf_ok")

          # Hard safety ceiling at GIF_DMA_UNCACHED_SAFE (0x309F0000)
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "dt_done")
          emitter.nop

          # Check newline '\n' (0x0A)
          emitter.ori(T3, ZERO, 0x0A)
          emitter.bne(T2, T3, "dt_check_space")
          emitter.nop
          emitter.move(S1, A1) # reset curr_x to start x
          emitter.ori(T3, ZERO, 8)
          emitter.sllv(T3, T3, A3)
          emitter.addu(S2, S2, T3) # curr_y += 8 << scale_shift
          emitter.addiu(S0, S0, 1)
          emitter.jump("dt_char_loop")
          emitter.nop

          emitter.label("dt_check_space")
          # Check space (0x20)
          emitter.ori(T3, ZERO, 0x20)
          emitter.bne(T2, T3, "dt_render_glyph")
          emitter.nop
          emitter.addu(S1, S1, T6)
          emitter.addiu(S0, S0, 1)
          emitter.jump("dt_char_loop")
          emitter.nop

          emitter.label("dt_render_glyph")
          if font_table_addr > 0
            # Map lowercase 'a' (0x61) .. 'z' (0x7A) to uppercase
            emitter.addiu(T3, T2, -0x61)
            emitter.ori(T5, ZERO, 26)
            emitter.sltu(T5, T3, T5)
            emitter.beqz(T5, "dt_check_ascii")
            emitter.nop
            emitter.addiu(T2, T2, -32)

            emitter.label("dt_check_ascii")
            # Check printable range: 0x20 .. 0x7E (95 characters)
            emitter.addiu(T3, T2, -0x20)
            emitter.ori(T5, ZERO, 95)
            emitter.sltu(T5, T3, T5)
            emitter.bnez(T5, "dt_valid_char")
            emitter.nop
            # Out of range fallback: '?' (0x3F - 0x20 = 31)
            emitter.ori(T3, ZERO, 31)

            emitter.label("dt_valid_char")
            # T3 = char_index (0..94)
            # Offset in table = T3 * 128 (16 quads * 8 bytes = 128 bytes)
            emitter.sll(T5, T3, 7) # T5 = T3 << 7
            emitter.li(T7, font_table_addr)
            emitter.addu(T7, T7, T5) # T7 = src_ptr

            # base_pos = ((curr_y << 4) << 16) | (curr_x << 4)
            emitter.sll(T8, S1, 4)
            emitter.andi(T8, T8, 0xFFFF)
            emitter.sll(T9, S2, 4)
            emitter.sll(T9, T9, 16)
            emitter.or_(T8, T8, T9) # T8 = base_pos

            emitter.ori(T5, ZERO, 16) # up to 16 quads
            emitter.label("dt_quad_loop")
            emitter.lw(T2, 0, T7)            # XYZ3_delta
            emitter.lw(T3, 4, T7)            # XYZ2_delta
            emitter.beqz(T3, "dt_next_char") # 0 marks end of active quads
            emitter.nop

            emitter.sllv(T2, T2, A3)
            emitter.sllv(T3, T3, A3)
            emitter.addu(T2, T2, T8)
            emitter.addu(T3, T3, T8)

            emitter.ori(T9, ZERO, 6) # PRIM = Sprite/Quad
            emitter.sw(T9, 0, T1)
            emitter.sw(ZERO, 4, T1)
            emitter.sw(ZERO, 8, T1)
            emitter.sw(ZERO, 12, T1)
            emitter.sw(T4, 16, T1) # RGBAQ = color
            emitter.lui(T9, 0x3F80)
            emitter.sw(T9, 20, T1)
            emitter.ori(T9, ZERO, 1)
            emitter.sw(T9, 24, T1)
            emitter.sw(ZERO, 28, T1)
            emitter.sw(T2, 32, T1) # XYZ3
            emitter.sw(ZERO, 36, T1)
            emitter.ori(T9, ZERO, 0x0D)
            emitter.sw(T9, 40, T1)
            emitter.sw(ZERO, 44, T1)
            emitter.sw(T3, 48, T1) # XYZ2
            emitter.sw(ZERO, 52, T1)
            emitter.ori(T9, ZERO, 5)
            emitter.sw(T9, 56, T1)
            emitter.sw(ZERO, 60, T1)

            emitter.addiu(T1, T1, 64)
            emitter.sw(T1, 0x90, T0)
            emitter.lw(T9, 0x94, T0)
            emitter.addiu(T9, T9, 4)
            emitter.sw(T9, 0x94, T0)

            emitter.addiu(T7, T7, 8)
            emitter.addiu(T5, T5, -1)
            emitter.bnez(T5, "dt_quad_loop")
            emitter.nop
            emitter.jump("dt_next_char")
            emitter.nop
          elsif digit_table_addr > 0
            # Fallback to digit-only table
            emitter.addiu(T3, T2, -0x30)
            emitter.ori(T5, ZERO, 10)
            emitter.sltu(T5, T3, T5)
            emitter.beqz(T5, "dt_draw_glyph_box")
            emitter.nop

            emitter.sll(T5, T3, 6)
            emitter.sll(T7, T3, 5)
            emitter.sll(T8, T3, 3)
            emitter.addu(T5, T5, T7)
            emitter.addu(T5, T5, T8) # T5 = d * 104
            emitter.li(T7, digit_table_addr)
            emitter.addu(T7, T7, T5) # T7 = src_ptr

            # base_pos = ((curr_y << 4) << 16) | (curr_x << 4)
            emitter.sll(T8, S1, 4)
            emitter.andi(T8, T8, 0xFFFF)
            emitter.sll(T9, S2, 4)
            emitter.sll(T9, T9, 16)
            emitter.or_(T8, T8, T9) # T8 = base_pos

            emitter.ori(T5, ZERO, 13) # 13 quads
            emitter.label("dt_digit_quad_loop")
            emitter.lw(T2, 0, T7) # XYZ3_delta
            emitter.lw(T3, 4, T7) # XYZ2_delta
            emitter.beqz(T3, "dt_digit_quad_skip")
            emitter.nop

            emitter.sllv(T2, T2, A3)
            emitter.sllv(T3, T3, A3)
            emitter.addu(T2, T2, T8)
            emitter.addu(T3, T3, T8)

            emitter.ori(T9, ZERO, 6) # PRIM = Sprite/Quad
            emitter.sw(T9, 0, T1)
            emitter.sw(ZERO, 4, T1)
            emitter.sw(ZERO, 8, T1)
            emitter.sw(ZERO, 12, T1)
            emitter.sw(T4, 16, T1) # RGBAQ = color
            emitter.lui(T9, 0x3F80)
            emitter.sw(T9, 20, T1)
            emitter.ori(T9, ZERO, 1)
            emitter.sw(T9, 24, T1)
            emitter.sw(ZERO, 28, T1)
            emitter.sw(T2, 32, T1) # XYZ3
            emitter.sw(ZERO, 36, T1)
            emitter.ori(T9, ZERO, 0x0D)
            emitter.sw(T9, 40, T1)
            emitter.sw(ZERO, 44, T1)
            emitter.sw(T3, 48, T1) # XYZ2
            emitter.sw(ZERO, 52, T1)
            emitter.ori(T9, ZERO, 5)
            emitter.sw(T9, 56, T1)
            emitter.sw(ZERO, 60, T1)

            emitter.addiu(T1, T1, 64)
            emitter.sw(T1, 0x90, T0)
            emitter.lw(T9, 0x94, T0)
            emitter.addiu(T9, T9, 4)
            emitter.sw(T9, 0x94, T0)

            emitter.label("dt_digit_quad_skip")
            emitter.addiu(T7, T7, 8)
            emitter.addiu(T5, T5, -1)
            emitter.bnez(T5, "dt_digit_quad_loop")
            emitter.nop
            emitter.jump("dt_next_char")
            emitter.nop
          end

          # Fallback for non-digit or missing table: draw glyph box
          emitter.label("dt_draw_glyph_box")
          emitter.ori(T9, ZERO, 6)
          emitter.sw(T9, 0, T1)
          emitter.sw(ZERO, 4, T1)
          emitter.sw(ZERO, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.sw(T4, 16, T1)
          emitter.lui(T9, 0x3F80)
          emitter.sw(T9, 20, T1)
          emitter.ori(T9, ZERO, 1)
          emitter.sw(T9, 24, T1)
          emitter.sw(ZERO, 28, T1)
          emitter.sll(T2, S1, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, S2, 4)
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 32, T1)
          emitter.sw(ZERO, 36, T1)
          emitter.ori(T9, ZERO, 0x0D)
          emitter.sw(T9, 40, T1)
          emitter.sw(ZERO, 44, T1)
          emitter.ori(T5, ZERO, 5)
          emitter.sllv(T5, T5, A3)
          emitter.addu(T2, S1, T5)
          emitter.sll(T2, T2, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T5, ZERO, 7)
          emitter.sllv(T5, T5, A3)
          emitter.addu(T3, S2, T5)
          emitter.sll(T3, T3, 4)
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 48, T1)
          emitter.sw(ZERO, 52, T1)
          emitter.ori(T9, ZERO, 5)
          emitter.sw(T9, 56, T1)
          emitter.sw(ZERO, 60, T1)
          emitter.addiu(T1, T1, 64)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T9, 0x94, T0)
          emitter.addiu(T9, T9, 4)
          emitter.sw(T9, 0x94, T0)

          emitter.label("dt_next_char")
          emitter.addu(S1, S1, T6)
          emitter.addiu(S0, S0, 1)
          emitter.jump("dt_char_loop")
          emitter.nop

          emitter.label("dt_done")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.jr(RA)
          emitter.nop

          emitter.label("dt_ret_early")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_SetBlendMode" # A0 = mode (0=opaque, 1=alpha, 2=add, 3=sub, 4=fixed, 5=dest_alpha, 6=pure_add, 7=diff)
          emitter.addiu(A1, ZERO, -1)
          emitter.jump("gl3d_set_preset_blend")
          emitter.nop
        when "Citrine_ClearDepthBuffer" # Clears 640x448 ZBUF_1 (ZBP=140, PSMZ32) to Z=0 and enables GEQUAL Z-test
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "cdb_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "cdb_ret")
          emitter.nop
          # 1. FRAME_1 (0x4C): mask all color writes (FBMSK = 0xFFFFFFFF), FBP=0, FBW=10
          emitter.lui(T2, 0x000A)
          emitter.addiu(T3, ZERO, -1)
          emitter.sw(T2, 0, T1); emitter.sw(T3, 4, T1); emitter.ori(T4, ZERO, 0x4C); emitter.sw(T4, 8, T1); emitter.sw(ZERO, 12, T1)
          # 2. ZBUF_1 (0x4E): ZBP=140 (0x8C), PSM=0 (PSMZ32), ZMSK=0 (writable)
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
          emitter.beqz(T5, "cdb_rect_rdy")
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
          emitter.label("cdb_rect_rdy")
          emitter.sw(T6, 80, T1); emitter.sw(ZERO, 84, T1); emitter.ori(T4, ZERO, 0x0D); emitter.sw(T4, 88, T1); emitter.sw(ZERO, 92, T1)
          emitter.sw(T7, 96, T1); emitter.sw(ZERO, 100, T1); emitter.ori(T4, ZERO, 0x05); emitter.sw(T4, 104, T1); emitter.sw(ZERO, 108, T1)
          # 5. Restore FRAME_1 (FBMSK=0) & enable reversed-Z TEST_1 (ZTE=1, ZTST=2 GEQUAL -> 0x00050000)
          emitter.lui(T2, 0x000A)
          emitter.sw(T2, 112, T1); emitter.sw(ZERO, 116, T1); emitter.ori(T4, ZERO, 0x4C); emitter.sw(T4, 120, T1); emitter.sw(ZERO, 124, T1)
          emitter.lui(T2, 0x0005)
          emitter.sw(T2, 128, T1); emitter.sw(ZERO, 132, T1); emitter.ori(T4, ZERO, 0x47); emitter.sw(T4, 136, T1); emitter.sw(ZERO, 140, T1)
          emitter.addiu(T1, T1, 144)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T4, 0x94, T0)
          emitter.addiu(T4, T4, 9)
          emitter.sw(T4, 0x94, T0)
          emitter.label("cdb_ret")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_SetViewport" # A0 = op (0=reset, 1=set_viewport, 2=set_scissor), A1 = x, A2 = y, A3 = w, 16(SP) = h
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, MM::SPRAM_VIDEO_MODE, T0)
          emitter.ori(T8, ZERO, 448)
          emitter.ori(T3, ZERO, 2)
          emitter.bne(T2, T3, "svp_sh_ok")
          emitter.nop
          emitter.ori(T8, ZERO, 512)
          emitter.label("svp_sh_ok")

          emitter.bnez(A0, "svp_set_custom")
          emitter.nop
          # op == 0: reset full-screen viewport & GS SCISSOR_1
          emitter.sw(ZERO, MM::SPRAM_VP_ACTIVE, T0)
          emitter.sw(ZERO, MM::SPRAM_VP_X, T0)
          emitter.sw(ZERO, MM::SPRAM_VP_Y, T0)
          emitter.ori(T2, ZERO, 640)
          emitter.sw(T2, MM::SPRAM_VP_W, T0)
          emitter.sw(T8, MM::SPRAM_VP_H, T0)
          emitter.ori(T2, ZERO, 320)
          emitter.sw(T2, MM::SPRAM_VP_CX, T0)
          emitter.srl(T2, T8, 1)
          emitter.sw(T2, MM::SPRAM_VP_CY, T0)
          emitter.lui(T2, 0x3F80)
          emitter.sw(T2, MM::SPRAM_VP_FOCAL_SCALE, T0)
          emitter.move(A1, ZERO)
          emitter.ori(T5, ZERO, 639)
          emitter.move(A2, ZERO)
          emitter.addiu(T6, T8, -1)
          emitter.j("svp_emit_scissor")
          emitter.nop

          emitter.label("svp_set_custom")
          emitter.lw(T4, 16, SP)    # h
          emitter.addiu(T7, T8, -1) # max_y = screen_h - 1
          # Clamp x0 (A1) to [0..639]
          emitter.bgez(A1, "svp_x0_lo"); emitter.nop; emitter.move(A1, ZERO); emitter.label("svp_x0_lo")
          emitter.ori(T2, ZERO, 639)
          emitter.slt(T3, T2, A1); emitter.beqz(T3, "svp_x0_hi"); emitter.nop; emitter.move(A1, T2); emitter.label("svp_x0_hi")
          # Clamp y0 (A2) to [0..max_y]
          emitter.bgez(A2, "svp_y0_lo"); emitter.nop; emitter.move(A2, ZERO); emitter.label("svp_y0_lo")
          emitter.slt(T3, T7, A2); emitter.beqz(T3, "svp_y0_hi"); emitter.nop; emitter.move(A2, T7); emitter.label("svp_y0_hi")
          # Compute x1 (T5) = clamp(x0 + max(w, 1) - 1, x0..639)
          emitter.bgtz(A3, "svp_w_ok"); emitter.nop; emitter.ori(A3, ZERO, 1); emitter.label("svp_w_ok")
          emitter.addu(T5, A1, A3); emitter.addiu(T5, T5, -1)
          emitter.ori(T2, ZERO, 639)
          emitter.slt(T3, T2, T5); emitter.beqz(T3, "svp_x1_hi"); emitter.nop; emitter.move(T5, T2); emitter.label("svp_x1_hi")
          # Compute y1 (T6) = clamp(y0 + max(h, 1) - 1, y0..max_y)
          emitter.bgtz(T4, "svp_h_ok"); emitter.nop; emitter.ori(T4, ZERO, 1); emitter.label("svp_h_ok")
          emitter.addu(T6, A2, T4); emitter.addiu(T6, T6, -1)
          emitter.slt(T3, T7, T6); emitter.beqz(T3, "svp_y1_hi"); emitter.nop; emitter.move(T6, T7); emitter.label("svp_y1_hi")

          # op == 2 updates GS SCISSOR_1 only without altering 3D projection viewport
          emitter.ori(T2, ZERO, 2)
          emitter.beq(A0, T2, "svp_emit_scissor")
          emitter.nop

          # op == 1: update active 3D sub-viewport center & focal scale
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, MM::SPRAM_VP_ACTIVE, T0)
          emitter.sw(A1, MM::SPRAM_VP_X, T0)
          emitter.sw(A2, MM::SPRAM_VP_Y, T0)
          emitter.subu(T2, T5, A1); emitter.addiu(T2, T2, 1); emitter.sw(T2, MM::SPRAM_VP_W, T0) # eff_w
          emitter.subu(T3, T6, A2); emitter.addiu(T3, T3, 1); emitter.sw(T3, MM::SPRAM_VP_H, T0) # eff_h
          emitter.srl(T4, T2, 1); emitter.addu(T4, A1, T4); emitter.sw(T4, MM::SPRAM_VP_CX, T0)
          emitter.srl(T4, T3, 1); emitter.addu(T4, A2, T4); emitter.sw(T4, MM::SPRAM_VP_CY, T0)

          emitter.mtc1(T2, F1); emitter.cvt_s_w(F1, F1)
          emitter.ori(T4, ZERO, 640); emitter.mtc1(T4, F2); emitter.cvt_s_w(F2, F2)
          emitter.div_s_fpu(F1, F1, F2)
          emitter.mtc1(T3, F3); emitter.cvt_s_w(F3, F3)
          emitter.mtc1(T8, F4); emitter.cvt_s_w(F4, F4)
          emitter.div_s_fpu(F3, F3, F4)
          emitter.c_lt_s(F3, F1)
          emitter.bc1f("svp_fsc_ok")
          emitter.nop
          emitter.mov_s(F1, F3)
          emitter.label("svp_fsc_ok")
          emitter.swc1(F1, MM::SPRAM_VP_FOCAL_SCALE, T0)

          emitter.label("svp_emit_scissor")
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "svp_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "svp_ret")
          emitter.nop
          emitter.andi(T2, A1, 0x7FF)
          emitter.andi(T3, T5, 0x7FF)
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.andi(T3, A2, 0x7FF)
          emitter.andi(T4, T6, 0x7FF)
          emitter.sll(T4, T4, 16)
          emitter.or_(T3, T3, T4)
          emitter.sw(T2, 0, T1)
          emitter.sw(T3, 4, T1)
          emitter.ori(T4, ZERO, 0x40) # GS SCISSOR_1 (0x40)
          emitter.sw(T4, 8, T1)
          emitter.sw(ZERO, 12, T1)
          emitter.addiu(T1, T1, 16)
          emitter.sw(T1, 0x90, T0)
          emitter.lw(T4, 0x94, T0)
          emitter.addiu(T4, T4, 1)
          emitter.sw(T4, 0x94, T0)
          emitter.label("svp_ret")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        else
          return emit_graphics_3d_stub(sname, emitter, profile)
        end
        true
      end
    end
  end
end
