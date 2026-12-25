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
          emitter.ori(T2, ZERO, 6)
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
          emitter.ori(T2, ZERO, 1)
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
          emitter.sll(T2, A2, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, A3, 4)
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
          emitter.label("draw_line_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawCircle" # A0=cx, A1=cy, A2=radius, A3=color
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x90, T0)
          emitter.beqz(T1, "draw_circ_ret")
          emitter.nop
          emitter.lui(T9, 0x309F)
          emitter.sltu(T9, T1, T9)
          emitter.beqz(T9, "draw_circ_ret")
          emitter.nop
          # If A2 is an IEEE-754 float (> 0x30000000), convert to integer
          emitter.lui(T4, 0x3000)
          emitter.sltu(T5, T4, A2)
          emitter.beqz(T5, "circ_rad_is_int")
          emitter.nop
          emitter.srl(T6, A2, 23)
          emitter.andi(T6, T6, 0xFF)
          emitter.addiu(T6, T6, -127)
          emitter.lui(T7, 0x007F)
          emitter.ori(T7, T7, 0xFFFF)
          emitter.and_(T8, A2, T7)
          emitter.lui(T7, 0x0080)
          emitter.or_(T8, T8, T7)
          emitter.ori(T9, ZERO, 23)
          emitter.subu(T9, T9, T6)
          emitter.srav(A2, T8, T9)
          emitter.label("circ_rad_is_int")
          emitter.ori(T2, ZERO, 6)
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
          emitter.subu(T2, A0, A2)
          emitter.sll(T2, T2, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.subu(T3, A1, A2)
          emitter.sll(T3, T3, 4)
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
          emitter.addu(T3, A1, A2)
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
          # 5 QWs: PRIM(3=Triangle), RGBAQ, XYZ3(v1), XYZ3(v2), XYZ2(v3)
          emitter.ori(T2, ZERO, 3)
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
          # v1 -> XYZ3 (0x0D)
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
          # v2 -> XYZ3 (0x0D)
          emitter.sll(T2, A2, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, A3, 4)
          emitter.sll(T3, T3, 16)
          emitter.or_(T2, T2, T3)
          emitter.sw(T2, 48, T1)
          emitter.sw(ZERO, 52, T1)
          emitter.ori(T2, ZERO, 0x0D)
          emitter.sw(T2, 56, T1)
          emitter.sw(ZERO, 60, T1)
          # v3 -> XYZ2 (0x05, drawing kick)
          emitter.sll(T2, T5, 4)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.sll(T3, T6, 4)
          emitter.sll(T3, T3, 16)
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

          emitter.lui(T0, 0x7000)
          emitter.lw(S0, 0x94, T0) # S0 = remaining QWC
          emitter.blez(S0, "end_draw_vsync")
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
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x90, T0)
          emitter.sw(ZERO, 0x94, T0)

          emitter.label("end_draw_vsync")
          # Rewind Tier 1 Per-Frame Scratch Pool (0x700000A0) to post-init watermark (0x700000F4) in O(1)!
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0xF4, T0)
          emitter.bnez(T1, "ed_scr_wm_ok")
          emitter.nop
          emitter.lui(T1, 0x0040)
          emitter.label("ed_scr_wm_ok")
          emitter.sw(T1, 0xA0, T0)

          # Tier 4 Opportunistic V-Blank Idle GC: run mark-coalesce-sweep during pre-VSync window
          # when >= 256 KB (0x00040000) has been allocated since the last GC cycle and GC is enabled!
          emitter.lw(T1, 0x58, T0) # gc_disabled
          emitter.bnez(T1, "ed_skip_vblank_gc")
          emitter.nop
          emitter.lw(T2, 0x60, T0) # gc_alloc_since_cycle
          emitter.lui(T3, 0x0004)  # 256 KB opportunistic threshold
          emitter.sltu(T4, T2, T3)
          emitter.bnez(T4, "ed_skip_vblank_gc")
          emitter.nop
          emitter.call("Citrine_GCCycle")
          emitter.label("ed_skip_vblank_gc")

          # Hardware SPRAM Canary Check every V-Blank!
          emitter.call("Citrine_CheckCanary")

          # Wait for GS VSync
          emitter.vsync_wait("ed")
          # Increment hardware frame counter at 0x70000004
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 4, T0)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, 4, T0)

          emitter.lui(T0, 0x7000)
          emitter.lw(T5, 16, T0)   # save Port 0 current buttons
          emitter.sw(T5, 20, T0)   # store Port 0 previous buttons at 0x70000014
          emitter.lw(T6, 36, T0)   # save Port 1 current buttons
          emitter.sw(T6, 40, T0)   # store Port 1 previous buttons at 0x70000028
          emitter.sw(ZERO, 16, T0) # clear current buttons to prevent OR accumulation in pad driver
          emitter.sw(ZERO, 36, T0)

          # Poll DualShock 2 controllers so live pad and analog data stay updated
          emitter.li(T9, PadRuntimePayload::POLL_ENTRY)
          emitter.jalr(T9)
          emitter.nop

          if sched_addr > 0_u32
            # Check Virtual Input Schedule for automated test harnesses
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

            # Apply schedule button mask
            emitter.lhu(T4, 4, T8) # button_mask
            emitter.lbu(T3, 8, T8) # port
            emitter.bnez(T3, "ed_sched_apply_p1")
            emitter.nop
            emitter.lw(T7, 16, T0)
            emitter.or_(T7, T7, T4)
            emitter.sw(T7, 16, T0)
            emitter.jump("ed_sched_next")
            emitter.nop

            emitter.label("ed_sched_apply_p1")
            emitter.lw(T7, 36, T0)
            emitter.or_(T7, T7, T4)
            emitter.sw(T7, 36, T0)

            emitter.label("ed_sched_next")
            emitter.addiu(T8, T8, 16)
            emitter.jump("ed_sched_loop")
            emitter.nop

            emitter.label("ed_sched_done")
          end

          # Compute Edge Transitions for Port 0:
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 16, T0)    # live Port 0 current buttons (0x70000010)
          emitter.lw(T5, 20, T0)    # Port 0 previous buttons (0x70000014)
          emitter.nor(T7, T5, ZERO) # ~prev
          emitter.and_(T8, T1, T7)  # newly pressed edges (curr & ~prev)
          emitter.sw(T8, 24, T0)    # store pressed at 0x70000018
          emitter.nor(T7, T1, ZERO) # ~curr
          emitter.and_(T7, T5, T7)  # newly released edges (prev & ~curr)
          emitter.sw(T7, 28, T0)    # store released at 0x7000001C

          # Compute Edge Transitions for Port 1:
          emitter.lw(T2, 36, T0)    # live Port 1 current buttons (0x70000024)
          emitter.lw(T6, 40, T0)    # Port 1 previous buttons (0x70000028)
          emitter.nor(T7, T6, ZERO) # ~prev
          emitter.and_(T9, T2, T7)  # newly pressed edges (curr & ~prev)
          emitter.sw(T9, 44, T0)    # store pressed at 0x7000002C
          emitter.nor(T7, T2, ZERO) # ~curr
          emitter.and_(T7, T6, T7)  # newly released edges (prev & ~curr)
          emitter.sw(T7, 48, T0)    # store released at 0x70000030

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
        when "Citrine_BeginMode3D" # A0 = Camera3D struct ptr (0:pos_vec3, 4:target_vec3)
          emitter.lui(T0, 0x7000)
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x100, T0) # mode3d_active = 1
          emitter.lui(T1, 0x4387)   # focal_len = 270.0f
          emitter.sw(T1, 0x134, T0)

          # Default camera if A0 < 0x00100000: pos=(0, 5, 10), target=(0, 0, 0)
          emitter.lui(T2, 0x0010)
          emitter.sltu(T3, A0, T2)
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
          emitter.lw(T2, 0, A0) # pos Vector3
          emitter.beqz(T2, "bm3d_ret")
          emitter.nop
          emitter.lw(T4, 0, T2)
          emitter.lw(T5, 4, T2)
          emitter.lw(T6, 8, T2)
          emitter.sw(T4, 0x104, T0) # cx
          emitter.sw(T5, 0x108, T0) # cy
          emitter.sw(T6, 0x10C, T0) # cz
          emitter.lw(T3, 4, A0)     # target Vector3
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

          # right = normalize(cross(fwd, (0,1,0))) = normalize((-fz, 0, fx))
          emitter.neg_s(F4, F3) # rx_raw = -fz
          emitter.mov_s(F6, F1) # rz_raw = fx
          emitter.mul_s(F7, F4, F4)
          emitter.mul_s(F5, F6, F6)
          emitter.add_s(F7, F7, F5)
          emitter.sqrt_s(F7, F7)
          emitter.mfc1(T7, F7)
          emitter.lui(T8, 0x38D1)
          emitter.sltu(T8, T8, T7)
          emitter.bnez(T8, "bm3d_right_div")
          emitter.nop
          emitter.lui(T7, 0x3F80)
          emitter.mtc1(T7, F4)
          emitter.mtc1(ZERO, F6)
          emitter.mtc1(T7, F7)
          emitter.label("bm3d_right_div")
          emitter.div_s_fpu(F4, F4, F7) # rx
          emitter.div_s_fpu(F6, F6, F7) # rz
          emitter.swc1(F4, 0x110, T0)
          emitter.sw(ZERO, 0x114, T0)
          emitter.swc1(F6, 0x118, T0)

          # up = cross(right, fwd): right=(rx, 0, rz), fwd=(fx, fy, fz)
          # ux = 0*fz - rz*fy = -rz*fy; uy = rz*fx - rx*fz; uz = rx*fy
          emitter.mul_s(F5, F6, F2)
          emitter.neg_s(F5, F5)
          emitter.swc1(F5, 0x11C, T0) # ux
          emitter.mul_s(F5, F6, F1)
          emitter.mul_s(F7, F4, F3)
          emitter.sub_s(F5, F5, F7)
          emitter.swc1(F5, 0x120, T0) # uy
          emitter.mul_s(F5, F4, F2)
          emitter.swc1(F5, 0x124, T0) # uz

          emitter.label("bm3d_ret")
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

          emitter.lui(T8, 0x3E80) # near plane = 0.25f
          emitter.mtc1(T8, F6)
          emitter.c_lt_s(F6, F5) # z_cam > 0.25f?
          emitter.bc1t("proj3d_vis")
          emitter.nop
          emitter.move(T7, ZERO)
          emitter.ori(V0, ZERO, 320)
          emitter.ori(V1, ZERO, 224)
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
          emitter.addiu(V0, V0, 320)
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
          emitter.ori(V1, ZERO, 224)
          emitter.subu(V1, V1, T8)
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
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_DrawGrid" # A0 = slices (Int32), A1 = spacing (Float32)
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # i
          emitter.sw(S1, 52, SP) # half
          emitter.sw(S2, 48, SP) # spacing_f32
          emitter.sw(S3, 44, SP) # extent_f32
          emitter.sw(S4, 40, SP) # p1_x
          emitter.sw(S5, 36, SP) # p1_y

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
          emitter.mfc1(S3, F3) # extent

          emitter.subu(S0, ZERO, S1) # i = -half
          emitter.label("dg_loop")
          emitter.slt(T0, S1, S0) # i > half?
          emitter.bnez(T0, "dg_done")
          emitter.nop
          emitter.mtc1(S0, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.mtc1(S2, F2)
          emitter.mul_s(F0, F1, F2)
          emitter.mfc1(T1, F0)
          emitter.sw(T1, 28, SP) # coord = i * spacing

          # Line 1: (-extent, 0, coord) -> (+extent, 0, coord)
          emitter.mtc1(S3, F1)
          emitter.neg_s(F1, F1)
          emitter.mtc1(ZERO, F2)
          emitter.lwc1(F3, 28, SP)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dg_line2")
          emitter.move(S4, V0)
          emitter.move(S5, V1)
          emitter.mtc1(S3, F1)
          emitter.mtc1(ZERO, F2)
          emitter.lwc1(F3, 28, SP)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dg_line2")
          emitter.nop
          emitter.move(A0, S4)
          emitter.move(A1, S5)
          emitter.move(A2, V0)
          emitter.move(A3, V1)
          emitter.li(T0, 0xFF554538_u32)
          emitter.sw(T0, 16, SP)
          emitter.call("Citrine_DrawLine")

          emitter.label("dg_line2")
          # Line 2: (coord, 0, -extent) -> (coord, 0, +extent)
          emitter.lwc1(F1, 28, SP)
          emitter.mtc1(ZERO, F2)
          emitter.mtc1(S3, F3)
          emitter.neg_s(F3, F3)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dg_next")
          emitter.move(S4, V0)
          emitter.move(S5, V1)
          emitter.lwc1(F1, 28, SP)
          emitter.mtc1(ZERO, F2)
          emitter.mtc1(S3, F3)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dg_next")
          emitter.nop
          emitter.move(A0, S4)
          emitter.move(A1, S5)
          emitter.move(A2, V0)
          emitter.move(A3, V1)
          emitter.li(T0, 0xFF554538_u32)
          emitter.sw(T0, 16, SP)
          emitter.call("Citrine_DrawLine")

          emitter.label("dg_next")
          emitter.addiu(S0, S0, 1)
          emitter.jump("dg_loop")

          emitter.label("dg_done")
          emitter.move(V0, ZERO)
          emitter.lw(S5, 36, SP)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_DrawCube", "Citrine_DrawCubeWires" # A0 = arg_ptr
          is_wires = (sname == "Citrine_DrawCubeWires")
          lbl_p = is_wires ? "dcw" : "dcs"
          emitter.addiu(SP, SP, -144)
          emitter.sw(RA, 140, SP)
          emitter.sw(S0, 136, SP) # color
          emitter.sw(S1, 132, SP)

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
          emitter.jump("#{lbl_p}_proj")

          emitter.label("#{lbl_p}_7arg")
          emitter.lwc1(F1, 0, A0)
          emitter.lwc1(F2, 4, A0)
          emitter.lwc1(F3, 8, A0)
          emitter.lwc1(F4, 12, A0)
          emitter.lwc1(F5, 16, A0)
          emitter.lwc1(F6, 20, A0)
          emitter.lw(S0, 24, A0)

          emitter.label("#{lbl_p}_proj")
          emitter.lui(T0, 0x3F00) # 0.5f
          emitter.mtc1(T0, F7)
          emitter.mul_s(F4, F4, F7) # hw
          emitter.mul_s(F5, F5, F7) # hh
          emitter.mul_s(F6, F6, F7) # hl
          # Store x0..z1 at 96..116(SP)
          emitter.sub_s(F0, F1, F4)
          emitter.swc1(F0, 96, SP)
          emitter.add_s(F0, F1, F4)
          emitter.swc1(F0, 100, SP)
          emitter.sub_s(F0, F2, F5)
          emitter.swc1(F0, 104, SP)
          emitter.add_s(F0, F2, F5)
          emitter.swc1(F0, 108, SP)
          emitter.sub_s(F0, F3, F6)
          emitter.swc1(F0, 112, SP)
          emitter.add_s(F0, F3, F6)
          emitter.swc1(F0, 116, SP)

          # Project 8 corners into 32..92(SP) (leaving 16..28(SP) free for Citrine_DrawTriangle!)
          8.times do |ci|
            xo = (ci & 1) != 0 ? 100 : 96
            yo = (ci & 2) != 0 ? 108 : 104
            zo = (ci & 4) != 0 ? 116 : 112
            emitter.lwc1(F1, xo, SP)
            emitter.lwc1(F2, yo, SP)
            emitter.lwc1(F3, zo, SP)
            emitter.call("Citrine_Project3D")
            emitter.beqz(T7, "#{lbl_p}_exit")
            emitter.nop
            emitter.sw(V0, 32 + ci * 8, SP)
            emitter.sw(V1, 36 + ci * 8, SP)
          end

          if is_wires
            edges = [
              {0, 1}, {1, 3}, {3, 2}, {2, 0},
              {4, 5}, {5, 7}, {7, 6}, {6, 4},
              {0, 4}, {1, 5}, {2, 6}, {3, 7},
            ]
            edges.each do |e0, e1|
              emitter.lw(A0, 32 + e0 * 8, SP)
              emitter.lw(A1, 36 + e0 * 8, SP)
              emitter.lw(A2, 32 + e1 * 8, SP)
              emitter.lw(A3, 36 + e1 * 8, SP)
              emitter.sw(S0, 16, SP)
              emitter.call("Citrine_DrawLine")
            end
          else
            faces = [
              {4, 5, 7, 6}, # Front (+Z)
              {1, 0, 2, 3}, # Back (-Z)
              {5, 1, 3, 7}, # Right (+X)
              {0, 4, 6, 2}, # Left (-X)
              {2, 3, 7, 6}, # Top (+Y)
              {0, 1, 5, 4}, # Bottom (-Y)
            ]
            faces.each do |c0, c1, c2, c3|
              # Tri 1: c0, c1, c2
              emitter.lw(A0, 32 + c0 * 8, SP)
              emitter.lw(A1, 36 + c0 * 8, SP)
              emitter.lw(A2, 32 + c1 * 8, SP)
              emitter.lw(A3, 36 + c1 * 8, SP)
              emitter.lw(T0, 32 + c2 * 8, SP)
              emitter.lw(T1, 36 + c2 * 8, SP)
              emitter.sw(T0, 16, SP)
              emitter.sw(T1, 20, SP)
              emitter.sw(S0, 24, SP)
              emitter.call("Citrine_DrawTriangle")
              # Tri 2: c0, c2, c3
              emitter.lw(A0, 32 + c0 * 8, SP)
              emitter.lw(A1, 36 + c0 * 8, SP)
              emitter.lw(A2, 32 + c2 * 8, SP)
              emitter.lw(A3, 36 + c2 * 8, SP)
              emitter.lw(T0, 32 + c3 * 8, SP)
              emitter.lw(T1, 36 + c3 * 8, SP)
              emitter.sw(T0, 16, SP)
              emitter.sw(T1, 20, SP)
              emitter.sw(S0, 24, SP)
              emitter.call("Citrine_DrawTriangle")
            end
          end

          emitter.label("#{lbl_p}_exit")
          emitter.move(V0, ZERO)
          emitter.lw(S1, 132, SP)
          emitter.lw(S0, 136, SP)
          emitter.lw(RA, 140, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 144)
        when "Citrine_DrawTriangle3D" # A0 = arg_ptr (either 4 args [v1,v2,v3,col] or 10 args [x1..z3,col])
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # arg_ptr
          emitter.sw(S1, 52, SP) # color
          emitter.sw(S2, 48, SP) # x1
          emitter.sw(S3, 44, SP) # y1
          emitter.sw(S4, 40, SP) # x2
          emitter.sw(S5, 36, SP) # y2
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
          # 4-arg overload: v1=0(S0), v2=4(S0), v3=8(S0), color=12(S0)
          emitter.lw(S1, 12, S0)
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T0)
          emitter.lwc1(F3, 8, T0)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dt3d_done")
          emitter.move(S2, V0)
          emitter.move(S3, V1)
          emitter.lw(T0, 4, S0)
          emitter.beqz(T0, "dt3d_done")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T0)
          emitter.lwc1(F3, 8, T0)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dt3d_done")
          emitter.move(S4, V0)
          emitter.move(S5, V1)
          emitter.lw(T0, 8, S0)
          emitter.beqz(T0, "dt3d_done")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T0)
          emitter.lwc1(F3, 8, T0)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dt3d_done")
          emitter.nop
          emitter.jump("dt3d_emit")

          emitter.label("dt3d_10arg")
          emitter.lw(S1, 36, S0)
          emitter.lwc1(F1, 0, S0)
          emitter.lwc1(F2, 4, S0)
          emitter.lwc1(F3, 8, S0)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dt3d_done")
          emitter.move(S2, V0)
          emitter.move(S3, V1)
          emitter.lwc1(F1, 12, S0)
          emitter.lwc1(F2, 16, S0)
          emitter.lwc1(F3, 20, S0)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dt3d_done")
          emitter.move(S4, V0)
          emitter.move(S5, V1)
          emitter.lwc1(F1, 24, S0)
          emitter.lwc1(F2, 28, S0)
          emitter.lwc1(F3, 32, S0)
          emitter.call("Citrine_Project3D")
          emitter.beqz(T7, "dt3d_done")
          emitter.nop

          emitter.label("dt3d_emit")
          emitter.move(A0, S2)
          emitter.move(A1, S3)
          emitter.move(A2, S4)
          emitter.move(A3, S5)
          emitter.sw(V0, 16, SP)
          emitter.sw(V1, 20, SP)
          emitter.sw(S1, 24, SP)
          emitter.call("Citrine_DrawTriangle")

          emitter.label("dt3d_done")
          emitter.move(V0, ZERO)
          emitter.lw(S5, 36, SP)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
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
          emitter.sw(S6, 128, SP) # tex_slot_ptr (or 0)
          emitter.sw(S7, 124, SP) # sin_a

          emitter.lw(T0, 0, A0) # model
          emitter.lui(T1, 0x0004)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "#{lbl_m}_done")
          emitter.nop

          # Extract position Vector3 at 4(A0) -> save px, py, pz at 64..72(SP)
          emitter.lw(T1, 4, A0)
          emitter.beqz(T1, "#{lbl_m}_done")
          emitter.nop
          emitter.lw(T2, 0, T1)
          emitter.lw(T3, 4, T1)
          emitter.lw(T4, 8, T1)
          emitter.sw(T2, 64, SP) # px
          emitter.sw(T3, 68, SP) # py
          emitter.sw(T4, 72, SP) # pz

          if is_ex
            # DrawModelEx: 0:model, 4:pos, 8:axis, 12:angle_f32, 16:scale_vec3, 20:tint
            emitter.lw(T5, 20, A0)
            emitter.sw(T5, 96, SP) # base_tint
            emitter.lw(T2, 12, A0) # angle
            emitter.sw(T0, 112, SP) # save model across MathSin/MathCos
            emitter.lw(T3, 16, A0)  # scale_vec3
            emitter.lui(T4, 0x3F80)
            emitter.beqz(T3, "#{lbl_m}_sc_def")
            emitter.nop
            emitter.lw(T4, 0, T3)
            emitter.label("#{lbl_m}_sc_def")
            emitter.sw(T4, 76, SP)  # scale
            emitter.sw(T2, 116, SP) # angle
            emitter.move(A0, T2)
            emitter.call("Citrine_MathCos")
            emitter.sw(V0, 80, SP) # cos_a
            emitter.lw(A0, 116, SP)
            emitter.call("Citrine_MathSin")
            emitter.move(S7, V0)    # sin_a in S7!
            emitter.lw(T0, 112, SP) # restore model
          else
            # DrawModel: 0:model, 4:pos, 8:scale_f32, 12:tint
            emitter.lw(T2, 8, A0)
            emitter.sw(T2, 76, SP) # scale
            emitter.lw(T5, 12, A0)
            emitter.sw(T5, 96, SP) # base_tint
            emitter.lui(T3, 0x3F80)
            emitter.sw(T3, 80, SP) # cos_a = 1.0f
            emitter.move(S7, ZERO) # sin_a = 0.0f
          end

          # model.meshes = 4(model), model.materials = 8(model)
          emitter.lw(S0, 4, T0)
          emitter.beqz(S0, "#{lbl_m}_done")
          emitter.nop
          emitter.lw(T1, 0, S0) # meshes.size
          emitter.blez(T1, "#{lbl_m}_done")
          emitter.nop
          emitter.sw(T1, 104, SP)
          emitter.lw(T2, 8, T0)
          emitter.sw(T2, 108, SP) # mats_arr
          emitter.sw(ZERO, 100, SP) # mesh_idx = 0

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

          # Resolve material for mesh.material_index (28(mesh))
          emitter.lw(S5, 96, SP) # default to base_tint
          emitter.bnez(S5, "#{lbl_m}_tint_nz")
          emitter.nop
          emitter.li(S5, 0xFFFFFFFF_u32)
          emitter.label("#{lbl_m}_tint_nz")
          emitter.move(S6, ZERO) # tex_slot_ptr = 0

          emitter.lw(T3, 108, SP) # mats_arr
          emitter.beqz(T3, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.lw(A1, 28, V0) # material_index
          emitter.bltz(A1, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.lw(T4, 0, T3)  # mats.size
          emitter.sltu(T5, A1, T4)
          emitter.beqz(T5, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.move(A0, T3)
          emitter.call("Citrine_ArrayGet")
          emitter.beqz(V0, "#{lbl_m}_prep_geom")
          emitter.nop

          emitter.lw(T6, 4, V0) # Material#color
          emitter.beqz(T6, "#{lbl_m}_chk_mtex")
          emitter.nop
          emitter.move(S5, T6)

          emitter.label("#{lbl_m}_chk_mtex")
          emitter.lw(T7, 0, V0) # Material#texture (Texture struct ptr or 0)
          emitter.lui(T8, 0x0004)
          emitter.sltu(T8, T7, T8)
          emitter.bnez(T8, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.lw(T7, 0, T7) # Texture#handle
          emitter.addiu(T7, T7, -1)
          emitter.sltiu(T8, T7, 64)
          emitter.beqz(T8, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.sll(T7, T7, 5)
          emitter.lui(T8, PERIPH_UPPER)
          emitter.li(T9, 0xC000)
          emitter.addu(T8, T8, T9)
          emitter.addu(T7, T8, T7)
          emitter.lw(T8, 0, T7) # in_use
          emitter.beqz(T8, "#{lbl_m}_prep_geom")
          emitter.nop
          emitter.move(S6, T7) # valid GS texture slot!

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
          emitter.lw(T3, 12, V0)  # mesh.texcoords
          emitter.beqz(T3, "#{lbl_m}_clear_tex")
          emitter.nop
          emitter.lw(T4, 0, T3)   # texcoords.size
          emitter.blez(T4, "#{lbl_m}_clear_tex")
          emitter.nop
          emitter.lw(T4, 8, T3)
          emitter.sw(T4, 92, SP)

          # Precompute (tex_w * 16.0f) at 84(SP) and (tex_h * 16.0f) at 88(SP), and emit GS TEX0_1/TEX1_1/ALPHA_1/RGBAQ/PRIM!
          emitter.lui(T8, 0x4180) # 16.0f
          emitter.mtc1(T8, F8)
          emitter.lw(T5, 4, S6); emitter.mtc1(T5, F9); emitter.cvt_s_w(F9, F9); emitter.mul_s(F9, F9, F8); emitter.swc1(F9, 84, SP)
          emitter.lw(T6, 8, S6); emitter.mtc1(T6, F9); emitter.cvt_s_w(F9, F9); emitter.mul_s(F9, F9, F8); emitter.swc1(F9, 88, SP)

          emitter.lui(T8, 0x7000)
          emitter.lw(T9, 0x90, T8)
          emitter.beqz(T9, "#{lbl_m}_clear_tex")
          emitter.nop
          emitter.lui(T5, 0x309F)
          emitter.sltu(T5, T9, T5)
          emitter.beqz(T5, "#{lbl_m}_done")
          emitter.nop

          emitter.move(A0, S6)
          emitter.call("gs_tex_build_tex0")
          emitter.lui(T8, 0x7000)
          emitter.lw(T9, 0x90, T8)
          emitter.sw(V0, 0, T9); emitter.sw(V1, 4, T9); emitter.ori(T5, ZERO, 0x06); emitter.sw(T5, 8, T9); emitter.sw(ZERO, 12, T9)
          emitter.ori(T5, ZERO, 0x60) # bilinear 3D texture sampling
          emitter.sw(T5, 16, T9); emitter.sw(ZERO, 20, T9); emitter.ori(T5, ZERO, 0x14); emitter.sw(T5, 24, T9); emitter.sw(ZERO, 28, T9)
          emitter.ori(T5, ZERO, 0x44); emitter.sw(T5, 32, T9); emitter.ori(T5, ZERO, 0x80); emitter.sw(T5, 36, T9); emitter.ori(T5, ZERO, 0x42); emitter.sw(T5, 40, T9); emitter.sw(ZERO, 44, T9)

          emitter.move(A0, S5)
          emitter.call("gs_tex_scale_tint")
          emitter.lui(T8, 0x7000)
          emitter.lw(T9, 0x90, T8)
          emitter.sw(V0, 48, T9); emitter.lui(T5, 0x3F80); emitter.sw(T5, 52, T9); emitter.ori(T5, ZERO, 0x01); emitter.sw(T5, 56, T9); emitter.sw(ZERO, 60, T9)
          emitter.ori(T5, ZERO, 0x0153) # Triangle | TME | ABE | FST
          emitter.sw(T5, 64, T9); emitter.sw(ZERO, 68, T9); emitter.sw(ZERO, 72, T9); emitter.sw(ZERO, 76, T9)
          emitter.addiu(T9, T9, 80)
          emitter.sw(T9, 0x90, T8)
          emitter.lw(T5, 0x94, T8); emitter.addiu(T5, T5, 5); emitter.sw(T5, 0x94, T8)
          emitter.j("#{lbl_m}_no_uvs")
          emitter.nop

          emitter.label("#{lbl_m}_clear_tex")
          emitter.move(S6, ZERO)

          emitter.label("#{lbl_m}_no_uvs")
          emitter.lw(S4, 0, S2) # indices.size
          emitter.li(T0, 12288) # up to 4,096 triangles per sub-mesh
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

          emitter.move(S3, ZERO) # idx = 0
          emitter.label("#{lbl_m}_tri_loop")
          emitter.addiu(T0, S3, 2)
          emitter.slt(T1, T0, S4)
          emitter.beqz(T1, "#{lbl_m}_next_mesh")
          emitter.nop

          # Project 3 vertices of triangle (S3, S3+1, S3+2) -> store sx,sy at 40..60(SP) and uv at 28..36(SP)
          3.times do |vi|
            emitter.addiu(T0, S3, vi)
            emitter.sll(T0, T0, 2)
            emitter.addu(T0, S2, T0)
            emitter.lw(T1, 0, T0) # vertex index v_idx

            # Compute packed 10.4 UV if S6 != 0
            emitter.beqz(S6, "#{lbl_m}_no_uv_v#{vi}")
            emitter.nop
            emitter.lw(T4, 92, SP) # uvs_data_ptr
            emitter.sll(T5, T1, 3) # v_idx * 8 bytes (u, v floats)
            emitter.addu(T5, T4, T5)
            emitter.lwc1(F8, 0, T5)  # u (0..1)
            emitter.lwc1(F9, 4, T5)  # v (0..1)
            emitter.lwc1(F10, 84, SP) # tex_w * 16
            emitter.mul_s(F8, F8, F10)
            emitter.cvt_w_s(F8, F8)
            emitter.mfc1(T6, F8)
            emitter.andi(T6, T6, 0x3FFF)
            emitter.lwc1(F10, 88, SP) # tex_h * 16
            emitter.mul_s(F9, F9, F10)
            emitter.cvt_w_s(F9, F9)
            emitter.mfc1(T8, F9)
            emitter.andi(T8, T8, 0x3FFF)
            emitter.sll(T8, T8, 16)
            emitter.or_(T6, T6, T8)
            emitter.sw(T6, 28 + vi * 4, SP)
            emitter.label("#{lbl_m}_no_uv_v#{vi}")

            emitter.sll(T2, T1, 3)
            emitter.sll(T3, T1, 2)
            emitter.addu(T2, T2, T3)
            emitter.addu(T2, S1, T2)
            emitter.lwc1(F1, 0, T2)  # vx
            emitter.lwc1(F2, 4, T2)  # vy
            emitter.lwc1(F3, 8, T2)  # vz
            emitter.lwc1(F4, 76, SP) # scale
            emitter.mul_s(F1, F1, F4)
            emitter.mul_s(F2, F2, F4)
            emitter.mul_s(F3, F3, F4)
            emitter.lwc1(F5, 80, SP) # cos_a
            emitter.mtc1(S7, F6)     # sin_a
            emitter.mul_s(F7, F1, F5)
            emitter.mul_s(F4, F3, F6)
            emitter.sub_s(F0, F7, F4) # rx
            emitter.mul_s(F7, F1, F6)
            emitter.mul_s(F4, F3, F5)
            emitter.add_s(F3, F7, F4) # rz
            emitter.mov_s(F1, F0)
            emitter.lwc1(F4, 64, SP) # px
            emitter.lwc1(F5, 68, SP) # py
            emitter.lwc1(F6, 72, SP) # pz
            emitter.add_s(F1, F1, F4)
            emitter.add_s(F2, F2, F5)
            emitter.add_s(F3, F3, F6)
            emitter.call("Citrine_Project3D")
            emitter.beqz(T7, "#{lbl_m}_next_tri")
            emitter.nop
            emitter.sw(V0, 40 + vi * 8, SP)
            emitter.sw(V1, 44 + vi * 8, SP)
          end

          emitter.bnez(S6, "#{lbl_m}_emit_tex_tri")
          emitter.nop

          # Untextured triangle
          emitter.lw(A0, 40, SP)
          emitter.lw(A1, 44, SP)
          emitter.lw(A2, 48, SP)
          emitter.lw(A3, 52, SP)
          emitter.lw(T0, 56, SP)
          emitter.lw(T1, 60, SP)
          emitter.sw(T0, 16, SP)
          emitter.sw(T1, 20, SP)
          emitter.sw(S5, 24, SP)
          emitter.call("Citrine_DrawTriangle")
          emitter.j("#{lbl_m}_next_tri")
          emitter.nop

          # Hardware-textured GS triangle (6 QWs: UV0, XYZ3, UV1, XYZ3, UV2, XYZ2)
          emitter.label("#{lbl_m}_emit_tex_tri")
          emitter.lui(T8, 0x7000)
          emitter.lw(T9, 0x90, T8)
          emitter.lui(T0, 0x309F)
          emitter.sltu(T0, T9, T0)
          emitter.beqz(T0, "#{lbl_m}_done")
          emitter.nop

          3.times do |vi|
            kick = (vi == 2) ? 0x05 : 0x0D
            off = vi * 32
            emitter.lw(T0, 28 + vi * 4, SP)
            emitter.sw(T0, off, T9); emitter.sw(ZERO, off + 4, T9); emitter.ori(T1, ZERO, 0x03); emitter.sw(T1, off + 8, T9); emitter.sw(ZERO, off + 12, T9)
            emitter.lw(T2, 40 + vi * 8, SP); emitter.sll(T2, T2, 4); emitter.andi(T2, T2, 0xFFFF)
            emitter.lw(T3, 44 + vi * 8, SP); emitter.sll(T3, T3, 4); emitter.sll(T3, T3, 16); emitter.or_(T2, T2, T3)
            emitter.sw(T2, off + 16, T9); emitter.sw(ZERO, off + 20, T9); emitter.ori(T1, ZERO, kick); emitter.sw(T1, off + 24, T9); emitter.sw(ZERO, off + 28, T9)
          end
          emitter.addiu(T9, T9, 96)
          emitter.sw(T9, 0x90, T8)
          emitter.lw(T0, 0x94, T8); emitter.addiu(T0, T0, 6); emitter.sw(T0, 0x94, T8)

          emitter.label("#{lbl_m}_next_tri")
          emitter.addiu(S3, S3, 3)
          emitter.jump("#{lbl_m}_tri_loop")

          emitter.label("#{lbl_m}_next_mesh")
          emitter.lw(T0, 100, SP)
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 100, SP)
          emitter.j("#{lbl_m}_mesh_loop")
          emitter.nop

          emitter.label("#{lbl_m}_done")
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

          # --- Citrine::GL Immediate Mode Pipeline (SPRAM 0x70000140..0x700001BF) ---
        when "Citrine_GLBegin" # A0 = GLMode (0..7)
          emitter.lui(T0, 0x7000)
          emitter.sw(A0, 0x140, T0)   # gl_mode
          emitter.sw(ZERO, 0x148, T0) # gl_vtx_count = 0
          emitter.lw(T1, 0x144, T0)
          emitter.bnez(T1, "glb_col_ok")
          emitter.nop
          emitter.li(T1, 0xFFFFFFFF_u32)
          emitter.sw(T1, 0x144, T0)
          emitter.label("glb_col_ok")
          # Ensure GL scale defaults to (1, 1) if uninitialized
          emitter.lw(T2, 0x17C, T0)
          emitter.bnez(T2, "glb_sc_ok")
          emitter.nop
          emitter.ori(T2, ZERO, 1)
          emitter.sw(T2, 0x178, T0) # sx = 1
          emitter.sw(T2, 0x17C, T0) # sy = 1
          emitter.label("glb_sc_ok")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLEnd"
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x140, T0) # mode
          emitter.ori(T2, ZERO, 3)  # LINE_LOOP
          emitter.bne(T1, T2, "gle_done")
          emitter.nop
          emitter.lw(T3, 0x148, T0) # vtx_count
          emitter.sltiu(T4, T3, 2)
          emitter.bnez(T4, "gle_done")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.lw(A0, 0x158, T0) # prev_x
          emitter.lw(A1, 0x15C, T0) # prev_y
          emitter.lw(A2, 0x150, T0) # first_x
          emitter.lw(A3, 0x154, T0) # first_y
          emitter.lw(T4, 0x144, T0)
          emitter.sw(T4, 16, SP)
          emitter.call("Citrine_DrawLine")
          emitter.lui(T0, 0x7000)
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.label("gle_done")
          emitter.sw(ZERO, 0x148, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLColor" # A0 = packed_color
          emitter.lui(T0, 0x7000)
          emitter.sw(A0, 0x144, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLVertex" # A0 = x (Int32 or Float32), A1 = y (Int32 or Float32)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # tx
          emitter.sw(S1, 36, SP) # ty

          # Convert A0 / A1 from IEEE-754 Float32 if exponent >= 0x30 (|val| >= ~1e-8 and > 0x0FFFFFFF)
          emitter.lui(T2, 0x3000)
          emitter.lui(T3, 0x7FFF)
          emitter.ori(T3, T3, 0xFFFF)
          emitter.and_(T4, A0, T3)
          emitter.sltu(T5, T2, T4)
          emitter.beqz(T5, "glv_x_int")
          emitter.move(S0, A0)
          emitter.mtc1(A0, F1)
          emitter.cvt_w_s(F1, F1)
          emitter.mfc1(S0, F1)
          emitter.label("glv_x_int")

          emitter.and_(T4, A1, T3)
          emitter.sltu(T5, T2, T4)
          emitter.beqz(T5, "glv_y_int")
          emitter.move(S1, A1)
          emitter.mtc1(A1, F1)
          emitter.cvt_w_s(F1, F1)
          emitter.mfc1(S1, F1)
          emitter.label("glv_y_int")

          # Apply active GL affine transform: x' = x*sx + tx, y' = y*sy + ty
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x178, T0) # sx
          emitter.bnez(T1, "glv_sx_ok")
          emitter.nop
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x178, T0)
          emitter.sw(T1, 0x17C, T0)
          emitter.label("glv_sx_ok")
          emitter.mult(S0, T1)
          emitter.mflo(S0)
          emitter.lw(T2, 0x170, T0) # tx
          emitter.addu(S0, S0, T2)

          emitter.lw(T1, 0x17C, T0) # sy
          emitter.mult(S1, T1)
          emitter.mflo(S1)
          emitter.lw(T2, 0x174, T0) # ty
          emitter.addu(S1, S1, T2)

          emitter.lw(T3, 0x148, T0) # vtx_count
          emitter.lw(T4, 0x140, T0) # gl_mode
          emitter.lw(T5, 0x144, T0) # gl_color

          # Dispatch by GLMode
          emitter.beqz(T4, "glv_points")
          emitter.ori(T6, ZERO, 1)
          emitter.beq(T4, T6, "glv_lines")
          emitter.ori(T6, ZERO, 2)
          emitter.beq(T4, T6, "glv_line_strip")
          emitter.ori(T6, ZERO, 3)
          emitter.beq(T4, T6, "glv_line_strip") # LINE_LOOP shares strip vertex step
          emitter.ori(T6, ZERO, 4)
          emitter.beq(T4, T6, "glv_triangles")
          emitter.ori(T6, ZERO, 5)
          emitter.beq(T4, T6, "glv_tri_strip")
          emitter.ori(T6, ZERO, 6)
          emitter.beq(T4, T6, "glv_tri_fan")
          emitter.ori(T6, ZERO, 7)
          emitter.beq(T4, T6, "glv_quads")
          emitter.nop
          emitter.jump("glv_done")

          emitter.label("glv_points")
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.ori(A2, ZERO, 2)
          emitter.ori(A3, ZERO, 2)
          emitter.sw(T5, 16, SP)
          emitter.call("Citrine_DrawRectangle")
          emitter.jump("glv_done")

          emitter.label("glv_lines")
          emitter.andi(T6, T3, 1)
          emitter.bnez(T6, "glv_lines_emit")
          emitter.nop
          emitter.sw(S0, 0x150, T0)
          emitter.sw(S1, 0x154, T0)
          emitter.addiu(T3, T3, 1)
          emitter.sw(T3, 0x148, T0)
          emitter.jump("glv_done")
          emitter.label("glv_lines_emit")
          emitter.lw(A0, 0x150, T0)
          emitter.lw(A1, 0x154, T0)
          emitter.move(A2, S0)
          emitter.move(A3, S1)
          emitter.sw(T5, 16, SP)
          emitter.addiu(T3, T3, 1)
          emitter.sw(T3, 0x148, T0)
          emitter.call("Citrine_DrawLine")
          emitter.jump("glv_done")

          emitter.label("glv_line_strip")
          emitter.bnez(T3, "glv_ls_next")
          emitter.nop
          emitter.sw(S0, 0x150, T0) # first
          emitter.sw(S1, 0x154, T0)
          emitter.sw(S0, 0x158, T0) # prev
          emitter.sw(S1, 0x15C, T0)
          emitter.ori(T3, ZERO, 1)
          emitter.sw(T3, 0x148, T0)
          emitter.jump("glv_done")
          emitter.label("glv_ls_next")
          emitter.lw(A0, 0x158, T0)
          emitter.lw(A1, 0x15C, T0)
          emitter.sw(S0, 0x158, T0)
          emitter.sw(S1, 0x15C, T0)
          emitter.addiu(T3, T3, 1)
          emitter.sw(T3, 0x148, T0)
          emitter.move(A2, S0)
          emitter.move(A3, S1)
          emitter.sw(T5, 16, SP)
          emitter.call("Citrine_DrawLine")
          emitter.jump("glv_done")

          emitter.label("glv_triangles")
          emitter.ori(T6, ZERO, 3)
          emitter.divu(T3, T6)
          emitter.mfhi(T6) # vtx_count % 3
          emitter.addiu(T3, T3, 1)
          emitter.sw(T3, 0x148, T0)
          emitter.bnez(T6, "glv_tri_12")
          emitter.nop
          emitter.sw(S0, 0x150, T0)
          emitter.sw(S1, 0x154, T0)
          emitter.jump("glv_done")
          emitter.label("glv_tri_12")
          emitter.ori(T7, ZERO, 1)
          emitter.bne(T6, T7, "glv_tri_emit")
          emitter.nop
          emitter.sw(S0, 0x158, T0)
          emitter.sw(S1, 0x15C, T0)
          emitter.jump("glv_done")
          emitter.label("glv_tri_emit")
          emitter.lw(A0, 0x150, T0)
          emitter.lw(A1, 0x154, T0)
          emitter.lw(A2, 0x158, T0)
          emitter.lw(A3, 0x15C, T0)
          emitter.sw(S0, 16, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(T5, 24, SP)
          emitter.call("Citrine_DrawTriangle")
          emitter.jump("glv_done")

          emitter.label("glv_tri_strip")
          emitter.addiu(T6, T3, 1)
          emitter.sw(T6, 0x148, T0)
          emitter.bnez(T3, "glv_ts_1")
          emitter.nop
          emitter.sw(S0, 0x150, T0)
          emitter.sw(S1, 0x154, T0)
          emitter.jump("glv_done")
          emitter.label("glv_ts_1")
          emitter.ori(T7, ZERO, 1)
          emitter.bne(T3, T7, "glv_ts_emit")
          emitter.nop
          emitter.sw(S0, 0x158, T0)
          emitter.sw(S1, 0x15C, T0)
          emitter.jump("glv_done")
          emitter.label("glv_ts_emit")
          emitter.lw(A0, 0x150, T0)
          emitter.lw(A1, 0x154, T0)
          emitter.lw(A2, 0x158, T0)
          emitter.lw(A3, 0x15C, T0)
          emitter.sw(A2, 0x150, T0)
          emitter.sw(A3, 0x154, T0)
          emitter.sw(S0, 0x158, T0)
          emitter.sw(S1, 0x15C, T0)
          emitter.sw(S0, 16, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(T5, 24, SP)
          emitter.call("Citrine_DrawTriangle")
          emitter.jump("glv_done")

          emitter.label("glv_tri_fan")
          emitter.addiu(T6, T3, 1)
          emitter.sw(T6, 0x148, T0)
          emitter.bnez(T3, "glv_tf_1")
          emitter.nop
          emitter.sw(S0, 0x150, T0) # fan center
          emitter.sw(S1, 0x154, T0)
          emitter.jump("glv_done")
          emitter.label("glv_tf_1")
          emitter.ori(T7, ZERO, 1)
          emitter.bne(T3, T7, "glv_tf_emit")
          emitter.nop
          emitter.sw(S0, 0x158, T0)
          emitter.sw(S1, 0x15C, T0)
          emitter.jump("glv_done")
          emitter.label("glv_tf_emit")
          emitter.lw(A0, 0x150, T0)
          emitter.lw(A1, 0x154, T0)
          emitter.lw(A2, 0x158, T0)
          emitter.lw(A3, 0x15C, T0)
          emitter.sw(S0, 0x158, T0)
          emitter.sw(S1, 0x15C, T0)
          emitter.sw(S0, 16, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(T5, 24, SP)
          emitter.call("Citrine_DrawTriangle")
          emitter.jump("glv_done")

          emitter.label("glv_quads")
          emitter.andi(T6, T3, 3) # vtx_count % 4
          emitter.addiu(T3, T3, 1)
          emitter.sw(T3, 0x148, T0)
          emitter.ori(T7, ZERO, 3)
          emitter.beq(T6, T7, "glv_quad_emit")
          emitter.nop
          emitter.sll(T6, T6, 3)
          emitter.addu(T7, T0, T6)
          emitter.sw(S0, 0x150, T7)
          emitter.sw(S1, 0x154, T7)
          emitter.jump("glv_done")
          emitter.label("glv_quad_emit")
          emitter.lw(A0, 0x150, T0)
          emitter.lw(A1, 0x154, T0)
          emitter.lw(A2, 0x158, T0)
          emitter.lw(A3, 0x15C, T0)
          emitter.lw(T6, 0x160, T0)
          emitter.lw(T7, 0x164, T0)
          emitter.sw(T6, 16, SP)
          emitter.sw(T7, 20, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 28, SP)
          emitter.sw(T5, 32, SP)
          emitter.call("Citrine_DrawQuad")

          emitter.label("glv_done")
          emitter.move(V0, ZERO)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_GLPushMatrix"
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x180, T0) # stack_depth (0..3)
          emitter.andi(T2, T1, 3)
          emitter.sll(T2, T2, 4)
          emitter.addu(T3, T0, T2)
          emitter.lw(T4, 0x170, T0)
          emitter.lw(T5, 0x174, T0)
          emitter.lw(T6, 0x178, T0)
          emitter.lw(T7, 0x17C, T0)
          emitter.bnez(T6, "glpush_ok")
          emitter.nop
          emitter.ori(T6, ZERO, 1)
          emitter.ori(T7, ZERO, 1)
          emitter.sw(T6, 0x178, T0)
          emitter.sw(T7, 0x17C, T0)
          emitter.label("glpush_ok")
          emitter.sw(T4, 0x184, T3)
          emitter.sw(T5, 0x188, T3)
          emitter.sw(T6, 0x18C, T3)
          emitter.sw(T7, 0x190, T3)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, 0x180, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLPopMatrix"
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x180, T0)
          emitter.blez(T1, "glpop_done")
          emitter.nop
          emitter.addiu(T1, T1, -1)
          emitter.sw(T1, 0x180, T0)
          emitter.andi(T2, T1, 3)
          emitter.sll(T2, T2, 4)
          emitter.addu(T3, T0, T2)
          emitter.lw(T4, 0x184, T3)
          emitter.lw(T5, 0x188, T3)
          emitter.lw(T6, 0x18C, T3)
          emitter.lw(T7, 0x190, T3)
          emitter.sw(T4, 0x170, T0)
          emitter.sw(T5, 0x174, T0)
          emitter.sw(T6, 0x178, T0)
          emitter.sw(T7, 0x17C, T0)
          emitter.label("glpop_done")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLTranslate" # A0 = dx, A1 = dy
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x170, T0)
          emitter.addu(T1, T1, A0)
          emitter.sw(T1, 0x170, T0)
          emitter.lw(T2, 0x174, T0)
          emitter.addu(T2, T2, A1)
          emitter.sw(T2, 0x174, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLScale" # A0 = sx, A1 = sy
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x178, T0)
          emitter.bnez(T1, "glsc_ok")
          emitter.nop
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x17C, T0)
          emitter.label("glsc_ok")
          emitter.mult(T1, A0)
          emitter.mflo(T1)
          emitter.sw(T1, 0x178, T0)
          emitter.lw(T2, 0x17C, T0)
          emitter.mult(T2, A1)
          emitter.mflo(T2)
          emitter.sw(T2, 0x17C, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_GLLoadIdentity"
          emitter.lui(T0, 0x7000)
          emitter.sw(ZERO, 0x170, T0)
          emitter.sw(ZERO, 0x174, T0)
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 0x178, T0)
          emitter.sw(T1, 0x17C, T0)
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
