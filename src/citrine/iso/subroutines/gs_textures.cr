module Citrine
  module ISO
    class RuntimeSubroutines
      # GS Texture VRAM layout:
      #   FRAME_1 (640x448 PSMCT32, FBP=0..139)  : TBP 0..4479
      #   ZBUF_1  (640x448 PSMZ32,  ZBP=140..279): TBP 4480..8959
      #   Texture & CLUT Pool (1.81 MB free VRAM): TBP 8960..16383 (7,424 blocks x 256B)
      #
      # EE .bss tables (zeroed at _start, outside GC root scan):
      #   0x002B0124          : gs_active_clut_cbp (optional SetPalette override)
      #   0x002BC000..0x2BC7FF: 64 x 32-byte Texture Descriptor Slots
      #     +0  : flags (bit0=in_use, bit1=has_clut, bit2=bilinear)
      #     +4  : width
      #     +8  : height
      #     +12 : psm (u8), +13: tw (u8), +14: th (u8), +15: tbw (u8)
      #     +16 : tbp0 (u32)
      #     +20 : cbp  (u32)
      #     +24 : start_block (u16), +26: block_count (u16)
      #     +28 : pixel_bytes (u32)
      #   0x002BC800..0x2BCBFF: 7,424-bit GS Block Free Bitmap (232 words)
      #   0x002BD000..0x2BD8FF: 16B-aligned GIF IMAGE upload header & unaligned staging buffer
      GS_TBP_POOL_BASE   = 8960
      GS_TBP_POOL_BLOCKS = 7424

      private def self.emit_gs_texture_internal_helpers(emitter : MipsEmitter)
        # ---------------------------------------------------------------------
        # 1. gs_tex_ceil_log2(A0 = dim -> V0 = k in 0..10 where (1 << k) >= dim)
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_ceil_log2")
        emitter.move(V0, ZERO)
        emitter.ori(T0, ZERO, 1)
        emitter.label("gt_cl2_loop")
        emitter.sltiu(T1, V0, 10)
        emitter.beqz(T1, "gt_cl2_done")
        emitter.nop
        emitter.slt(T1, T0, A0)
        emitter.beqz(T1, "gt_cl2_done")
        emitter.nop
        emitter.sll(T0, T0, 1)
        emitter.addiu(V0, V0, 1)
        emitter.j("gt_cl2_loop")
        emitter.nop
        emitter.label("gt_cl2_done")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 2. gs_tex_to_int(A0 = int32_or_f32 -> V0 = int32)
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_to_int")
        emitter.beqz(A0, "gt_ti_zero")
        emitter.nop
        emitter.lui(T0, 0x0010)
        emitter.sltu(T1, A0, T0)
        emitter.bnez(T1, "gt_ti_raw")
        emitter.nop
        emitter.lui(T0, 0xFFF0)
        emitter.sltu(T1, A0, T0)
        emitter.beqz(T1, "gt_ti_raw")
        emitter.nop
        emitter.mtc1(A0, F1)
        emitter.cvt_w_s(F1, F1)
        emitter.mfc1(V0, F1)
        emitter.jr(RA)
        emitter.nop
        emitter.label("gt_ti_raw")
        emitter.move(V0, A0)
        emitter.jr(RA)
        emitter.nop
        emitter.label("gt_ti_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 3. gs_tex_alloc_blocks(A0 = count -> V0 = start_block 0..7423 or -1)
        #    Aligns start_block to 32-block GS page boundary when count >= 32, else 4-block boundary.
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_alloc_blocks")
        emitter.blez(A0, "gt_ab_fail")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.li(T1, 0xC800)
        emitter.addu(T0, T0, T1) # bitmap base 0x002BC800
        emitter.ori(T8, ZERO, 4)
        emitter.sltiu(T2, A0, 32)
        emitter.bnez(T2, "gt_ab_step_ok")
        emitter.nop
        emitter.ori(T8, ZERO, 32)
        emitter.label("gt_ab_step_ok")

        emitter.move(T1, ZERO) # cand_start = 0
        emitter.li(T9, GS_TBP_POOL_BLOCKS)

        emitter.label("gt_ab_outer")
        emitter.addu(T2, T1, A0)
        emitter.sltu(T3, T9, T2) # limit < cand_start + count?
        emitter.bnez(T3, "gt_ab_fail")
        emitter.nop

        emitter.move(T3, ZERO) # k = 0
        emitter.label("gt_ab_inner")
        emitter.sltu(T4, T3, A0)
        emitter.beqz(T4, "gt_ab_found")
        emitter.nop
        emitter.addu(T4, T1, T3) # bit_idx
        emitter.srl(T5, T4, 5)
        emitter.sll(T5, T5, 2)
        emitter.addu(T5, T0, T5)
        emitter.lw(T6, 0, T5)
        emitter.andi(T7, T4, 31)
        emitter.srlv(T6, T6, T7)
        emitter.andi(T6, T6, 1)
        emitter.bnez(T6, "gt_ab_next_cand")
        emitter.nop
        emitter.addiu(T3, T3, 1)
        emitter.j("gt_ab_inner")
        emitter.nop

        emitter.label("gt_ab_next_cand")
        emitter.addu(T1, T1, T8)
        emitter.j("gt_ab_outer")
        emitter.nop

        # Mark [T1 .. T1 + A0) allocated!
        emitter.label("gt_ab_found")
        emitter.move(T3, ZERO)
        emitter.ori(T2, ZERO, 1)
        emitter.label("gt_ab_mark")
        emitter.sltu(T4, T3, A0)
        emitter.beqz(T4, "gt_ab_ok")
        emitter.nop
        emitter.addu(T4, T1, T3)
        emitter.srl(T5, T4, 5)
        emitter.sll(T5, T5, 2)
        emitter.addu(T5, T0, T5)
        emitter.lw(T6, 0, T5)
        emitter.andi(T7, T4, 31)
        emitter.sllv(T7, T2, T7)
        emitter.or_(T6, T6, T7)
        emitter.sw(T6, 0, T5)
        emitter.addiu(T3, T3, 1)
        emitter.j("gt_ab_mark")
        emitter.nop

        emitter.label("gt_ab_ok")
        emitter.move(V0, T1)
        emitter.jr(RA)
        emitter.nop

        emitter.label("gt_ab_fail")
        emitter.addiu(V0, ZERO, -1)
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 4. gs_tex_free_blocks(A0 = start_block, A1 = count)
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_free_blocks")
        emitter.blez(A1, "gt_fb_done")
        emitter.nop
        emitter.bltz(A0, "gt_fb_done")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.li(T1, 0xC800)
        emitter.addu(T0, T0, T1)
        emitter.ori(T2, ZERO, 1)
        emitter.move(T3, ZERO)
        emitter.label("gt_fb_loop")
        emitter.sltu(T4, T3, A1)
        emitter.beqz(T4, "gt_fb_done")
        emitter.nop
        emitter.addu(T4, A0, T3)
        emitter.sltiu(T5, T4, GS_TBP_POOL_BLOCKS)
        emitter.beqz(T5, "gt_fb_done")
        emitter.nop
        emitter.srl(T5, T4, 5)
        emitter.sll(T5, T5, 2)
        emitter.addu(T5, T0, T5)
        emitter.lw(T6, 0, T5)
        emitter.andi(T7, T4, 31)
        emitter.sllv(T7, T2, T7)
        emitter.nor(T7, T7, ZERO)
        emitter.and_(T6, T6, T7)
        emitter.sw(T6, 0, T5)
        emitter.addiu(T3, T3, 1)
        emitter.j("gt_fb_loop")
        emitter.nop
        emitter.label("gt_fb_done")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 5. gs_tex_dma_kick_wait(A0 = addr, A1 = qwc)
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_dma_kick_wait")
        emitter.blez(A1, "gt_dk_done")
        emitter.nop
        emitter.lui(T0, 0x1000)
        emitter.ori(T0, T0, 0xA000) # D2_CHCR
        emitter.label("gt_dk_pre")
        emitter.lw(T1, 0, T0)
        emitter.andi(T1, T1, 0x0100)
        emitter.bnez(T1, "gt_dk_pre")
        emitter.nop

        emitter.emit(0x0000000F_u32) # sync.l
        emitter.lui(T2, 0x0FFF)
        emitter.ori(T2, T2, 0xFFFF)
        emitter.and_(T2, A0, T2) # physical MADR (maps 0x00/0x20/0x30xxxxxx -> RDRAM)
        emitter.sw(T2, 0x10, T0) # D2_MADR
        emitter.sw(A1, 0x20, T0) # D2_QWC
        emitter.ori(T3, ZERO, 0x0101)
        emitter.sw(T3, 0x00, T0) # start normal DMA2

        emitter.label("gt_dk_post")
        emitter.lw(T1, 0, T0)
        emitter.andi(T1, T1, 0x0100)
        emitter.bnez(T1, "gt_dk_post")
        emitter.nop
        emitter.label("gt_dk_done")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 6. gs_tex_upload_rect(A0=dbp, A1=dbw, A2=dpsm, A3=rrw, 16(SP)=rrh, 20(SP)=src_ptr, 24(SP)=byte_len)
        #    Transfers rectangular pixel/CLUT data into GS VRAM via DMA2 GIF IMAGE mode + TEXFLUSH!
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_upload_rect")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # src_ptr
        emitter.sw(S1, 36, SP) # rem_qwc
        emitter.sw(S2, 32, SP) # chunk_qwc
        emitter.sw(S3, 28, SP) # uncached staging base 0x202BD000
        emitter.sw(A0, 24, SP)
        emitter.sw(A1, 20, SP)
        emitter.sw(A2, 16, SP)
        emitter.sw(A3, 12, SP)

        emitter.lw(S0, 68, SP) # caller 20(SP) = src_ptr
        emitter.lw(T0, 72, SP) # caller 24(SP) = byte_len
        emitter.blez(T0, "gt_ur_ret")
        emitter.nop
        emitter.addiu(T0, T0, 15)
        emitter.srl(S1, T0, 4) # rem_qwc = (byte_len + 15) >> 4

        emitter.call("cio_flush_dcache")

        emitter.lui(S3, 0x202B)
        emitter.ori(S3, S3, 0xD000) # uncached 0x202BD000

        # QW0: GIFTag (NLOOP=4, EOP=0, NREG=1, REGS=0x0E A+D)
        emitter.ori(T0, ZERO, 4); emitter.sw(T0, 0, S3)
        emitter.lui(T0, 0x1000); emitter.sw(T0, 4, S3)
        emitter.ori(T0, ZERO, 0x0E); emitter.sw(T0, 8, S3)
        emitter.sw(ZERO, 12, S3)

        # QW1: BITBLTBUF (0x50) -> hi32 = (dpsm << 24) | (dbw << 16) | dbp
        emitter.lw(T1, 24, SP) # dbp
        emitter.lw(T2, 20, SP) # dbw
        emitter.lw(T3, 16, SP) # dpsm
        emitter.andi(T1, T1, 0x3FFF)
        emitter.andi(T2, T2, 0x3F)
        emitter.sll(T2, T2, 16)
        emitter.or_(T1, T1, T2)
        emitter.andi(T3, T3, 0x3F)
        emitter.sll(T3, T3, 24)
        emitter.or_(T1, T1, T3)
        emitter.sw(ZERO, 16, S3)
        emitter.sw(T1, 20, S3)
        emitter.ori(T0, ZERO, 0x50); emitter.sw(T0, 24, S3)
        emitter.sw(ZERO, 28, S3)

        # QW2: TRXPOS (0x51) = 0
        emitter.sw(ZERO, 32, S3)
        emitter.sw(ZERO, 36, S3)
        emitter.ori(T0, ZERO, 0x51); emitter.sw(T0, 40, S3)
        emitter.sw(ZERO, 44, S3)

        # QW3: TRXREG (0x52) -> w0 = rrw, w1 = rrh
        emitter.lw(T1, 12, SP) # rrw
        emitter.lw(T2, 64, SP) # caller 16(SP) = rrh
        emitter.sw(T1, 48, S3)
        emitter.sw(T2, 52, S3)
        emitter.ori(T0, ZERO, 0x52); emitter.sw(T0, 56, S3)
        emitter.sw(ZERO, 60, S3)

        # QW4: TRXDIR (0x53) = 0 (Host -> Local)
        emitter.sw(ZERO, 64, S3)
        emitter.sw(ZERO, 68, S3)
        emitter.ori(T0, ZERO, 0x53); emitter.sw(T0, 72, S3)
        emitter.sw(ZERO, 76, S3)

        emitter.move(A0, S3)
        emitter.ori(A1, ZERO, 5)
        emitter.call("gs_tex_dma_kick_wait")

        # Check if S0 is 16-byte aligned for zero-copy direct DMA
        emitter.andi(T0, S0, 0xF)
        emitter.bnez(T0, "gt_ur_unaligned")
        emitter.nop

        emitter.label("gt_ur_aligned_loop")
        emitter.blez(S1, "gt_ur_texflush")
        emitter.nop
        emitter.ori(S2, ZERO, 32760)
        emitter.slt(T0, S1, S2)
        emitter.beqz(T0, "gt_ur_al_tag")
        emitter.nop
        emitter.move(S2, S1)
        emitter.label("gt_ur_al_tag")
        emitter.move(T1, S2)
        emitter.bne(S2, S1, "gt_ur_al_no_eop")
        emitter.nop
        emitter.ori(T1, T1, 0x8000) # EOP on final IMAGE slice
        emitter.label("gt_ur_al_no_eop")
        emitter.sw(T1, 0, S3)
        emitter.lui(T2, 0x0800) # FLG = 2 (IMAGE)
        emitter.sw(T2, 4, S3)
        emitter.sw(ZERO, 8, S3)
        emitter.sw(ZERO, 12, S3)

        emitter.move(A0, S3)
        emitter.ori(A1, ZERO, 1)
        emitter.call("gs_tex_dma_kick_wait")

        emitter.move(A0, S0)
        emitter.move(A1, S2)
        emitter.call("gs_tex_dma_kick_wait")

        emitter.sll(T0, S2, 4)
        emitter.addu(S0, S0, T0)
        emitter.subu(S1, S1, S2)
        emitter.j("gt_ur_aligned_loop")
        emitter.nop

        # Unaligned fallback: copy up to 128 QWs (2048B) at a time into 0x202BD100 with tag at 0x202BD0F0
        emitter.label("gt_ur_unaligned")
        emitter.blez(S1, "gt_ur_texflush")
        emitter.nop
        emitter.ori(S2, ZERO, 128)
        emitter.slt(T0, S1, S2)
        emitter.beqz(T0, "gt_ur_un_cp_init")
        emitter.nop
        emitter.move(S2, S1)
        emitter.label("gt_ur_un_cp_init")
        emitter.addiu(T1, S3, 0x00F0) # tag at +0xF0, data at +0x100
        emitter.move(T2, S2)
        emitter.bne(S2, S1, "gt_ur_un_no_eop")
        emitter.nop
        emitter.ori(T2, T2, 0x8000)
        emitter.label("gt_ur_un_no_eop")
        emitter.sw(T2, 0, T1)
        emitter.lui(T3, 0x0800)
        emitter.sw(T3, 4, T1)
        emitter.sw(ZERO, 8, T1)
        emitter.sw(ZERO, 12, T1)

        emitter.addiu(T4, S3, 0x0100)
        emitter.sll(T5, S2, 4) # bytes
        emitter.label("gt_ur_un_cp")
        emitter.lbu(T6, 0, S0)
        emitter.sb(T6, 0, T4)
        emitter.addiu(S0, S0, 1)
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T5, T5, -1)
        emitter.bgtz(T5, "gt_ur_un_cp")
        emitter.nop

        emitter.addiu(A0, S3, 0x00F0)
        emitter.addiu(A1, S2, 1)
        emitter.call("gs_tex_dma_kick_wait")
        emitter.subu(S1, S1, S2)
        emitter.j("gt_ur_unaligned")
        emitter.nop

        # Emit TEXA (0x3B: TA0=0x00, AEM=0, TA1=0x80) + TEXFLUSH (0x3F) so PSMCT16/PSMCT24 expand A=1 -> 0x80 full opacity!
        emitter.label("gt_ur_texflush")
        emitter.ori(T0, ZERO, 0x8002); emitter.sw(T0, 0, S3)
        emitter.lui(T0, 0x1000); emitter.sw(T0, 4, S3)
        emitter.ori(T0, ZERO, 0x0E); emitter.sw(T0, 8, S3)
        emitter.sw(ZERO, 12, S3)
        emitter.sw(ZERO, 16, S3)
        emitter.ori(T0, ZERO, 0x80); emitter.sw(T0, 20, S3)
        emitter.ori(T0, ZERO, 0x3B); emitter.sw(T0, 24, S3)
        emitter.sw(ZERO, 28, S3)
        emitter.sw(ZERO, 32, S3)
        emitter.sw(ZERO, 36, S3)
        emitter.ori(T0, ZERO, 0x3F); emitter.sw(T0, 40, S3)
        emitter.sw(ZERO, 44, S3)
        emitter.move(A0, S3)
        emitter.ori(A1, ZERO, 3)
        emitter.call("gs_tex_dma_kick_wait")

        emitter.label("gt_ur_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # 7. gs_tex_build_tex0(A0 = slot_ptr -> V0 = tex0_lo, V1 = tex0_hi)
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_build_tex0")
        emitter.lw(T0, 16, A0)  # tbp0
        emitter.lbu(T1, 15, A0) # tbw
        emitter.lbu(T2, 12, A0) # psm
        emitter.lbu(T3, 13, A0) # tw
        emitter.lbu(T4, 14, A0) # th

        emitter.andi(V0, T0, 0x3FFF)
        emitter.sll(T5, T1, 14); emitter.or_(V0, V0, T5)
        emitter.sll(T5, T2, 20); emitter.or_(V0, V0, T5)
        emitter.sll(T5, T3, 26); emitter.or_(V0, V0, T5)
        emitter.andi(T5, T4, 3)
        emitter.sll(T5, T5, 30); emitter.or_(V0, V0, T5)

        emitter.srl(V1, T4, 2)
        emitter.ori(V1, V1, 0x04) # TCC = 1 (RGBA), TFX = 0 (MODULATE)

        emitter.lw(T5, 0, A0)   # flags
        emitter.andi(T5, T5, 2) # has_clut?
        emitter.beqz(T5, "gt_bt0_done")
        emitter.nop
        emitter.lw(T6, 20, A0) # slot cbp
        emitter.lui(T7, PERIPH_UPPER)
        emitter.lw(T8, 0x0124, T7) # gs_active_clut_cbp override
        emitter.beqz(T8, "gt_bt0_cbp_ok")
        emitter.nop
        emitter.move(T6, T8)
        emitter.label("gt_bt0_cbp_ok")
        emitter.andi(T6, T6, 0x3FFF)
        emitter.sll(T6, T6, 5)
        emitter.or_(V1, V1, T6)
        emitter.lui(T6, 0x2000) # CLD = 1 (load CLUT into GS CLUT cache!)
        emitter.or_(V1, V1, T6)

        emitter.label("gt_bt0_done")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 8. gs_tex_scale_tint(A0 = rgba8888 -> V0 = gs_rgba_0x80)
        # ---------------------------------------------------------------------
        emitter.label("gs_tex_scale_tint")
        emitter.bnez(A0, "gt_st_nz")
        emitter.nop
        emitter.li(V0, 0x80808080_u32)
        emitter.jr(RA)
        emitter.nop
        emitter.label("gt_st_nz")
        emitter.andi(T0, A0, 0xFF); emitter.addiu(T0, T0, 1); emitter.srl(V0, T0, 1)
        emitter.srl(T0, A0, 8); emitter.andi(T0, T0, 0xFF); emitter.addiu(T0, T0, 1); emitter.srl(T0, T0, 1); emitter.sll(T0, T0, 8); emitter.or_(V0, V0, T0)
        emitter.srl(T0, A0, 16); emitter.andi(T0, T0, 0xFF); emitter.addiu(T0, T0, 1); emitter.srl(T0, T0, 1); emitter.sll(T0, T0, 16); emitter.or_(V0, V0, T0)
        emitter.srl(T0, A0, 24); emitter.andi(T0, T0, 0xFF); emitter.addiu(T0, T0, 1); emitter.srl(T0, T0, 1); emitter.sll(T0, T0, 24); emitter.or_(V0, V0, T0)
        emitter.jr(RA)
        emitter.nop
      end

      def self.emit_gs_texture_stub(sname : String, emitter : MipsEmitter) : Bool
        case sname
        when "Citrine_UploadTextureRaw"
          # A0=w, A1=h, A2=psm, A3=pixels_ptr, 16(SP)=clut_ptr, 20(SP)=bilinear -> V0=handle (1..64) or 0
          emitter.j("gs_tex_upload_entry")
          emitter.nop

          emit_gs_texture_internal_helpers(emitter)

          emitter.label("gs_tex_upload_entry")
          emitter.addiu(SP, SP, -80)
          emitter.sw(RA, 76, SP)
          emitter.sw(S0, 72, SP) # w
          emitter.sw(S1, 68, SP) # h
          emitter.sw(S2, 64, SP) # psm
          emitter.sw(S3, 60, SP) # pixels_ptr
          emitter.sw(S4, 56, SP) # clut_ptr
          emitter.sw(S5, 52, SP) # slot_idx
          emitter.sw(S6, 48, SP) # slot_ptr
          emitter.sw(S7, 44, SP) # tbw

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.andi(S2, A2, 0x3F)
          emitter.move(S3, A3)
          emitter.lw(S4, 96, SP)  # caller 16(SP) = clut_ptr
          emitter.lw(T0, 100, SP) # caller 20(SP) = bilinear
          emitter.sw(T0, 40, SP)

          emitter.blez(S0, "gt_upr_fail")
          emitter.nop
          emitter.blez(S1, "gt_upr_fail")
          emitter.nop
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S3, T0)
          emitter.bnez(T0, "gt_upr_fail")
          emitter.nop

          # Find free descriptor slot 0..63 in 0x002BC000
          emitter.lui(T0, PERIPH_UPPER)
          emitter.li(T1, 0xC000)
          emitter.addu(S6, T0, T1)
          emitter.move(S5, ZERO)
          emitter.label("gt_upr_slot_scan")
          emitter.sltiu(T2, S5, 64)
          emitter.beqz(T2, "gt_upr_fail")
          emitter.nop
          emitter.lw(T3, 0, S6)
          emitter.beqz(T3, "gt_upr_slot_ok")
          emitter.nop
          emitter.addiu(S6, S6, 32)
          emitter.addiu(S5, S5, 1)
          emitter.j("gt_upr_slot_scan")
          emitter.nop

          emitter.label("gt_upr_slot_ok")
          # Compute tbw, pixel_bytes (36(SP)), tex_blocks (32(SP)), clut_blocks (28(SP))
          emitter.ori(T0, ZERO, 0x13) # PSMT8
          emitter.beq(S2, T0, "gt_upr_psmt8")
          emitter.nop
          emitter.ori(T0, ZERO, 0x14) # PSMT4
          emitter.beq(S2, T0, "gt_upr_psmt4")
          emitter.nop
          emitter.ori(T0, ZERO, 0x02) # PSMCT16
          emitter.beq(S2, T0, "gt_upr_psmct16")
          emitter.nop

          # Default PSMCT32: page = 64x32 (32 blocks), pixel_bytes = w * h * 4
          emitter.addiu(T1, S0, 63)
          emitter.srl(S7, T1, 6) # tbw = (w + 63) >> 6
          emitter.addiu(T2, S1, 31)
          emitter.srl(T2, T2, 5) # pages_y = (h + 31) >> 5
          emitter.multu(S7, T2)
          emitter.mflo(T3)
          emitter.sll(T3, T3, 5) # tex_blocks = pages_x * pages_y * 32
          emitter.multu(S0, S1)
          emitter.mflo(T4)
          emitter.sll(T4, T4, 2) # pixel_bytes
          emitter.move(T5, ZERO) # clut_blocks = 0
          emitter.j("gt_upr_alloc")
          emitter.nop

          emitter.label("gt_upr_psmct16")
          emitter.addiu(T1, S0, 63)
          emitter.srl(S7, T1, 6)
          emitter.addiu(T2, S1, 63)
          emitter.srl(T2, T2, 6)
          emitter.multu(S7, T2)
          emitter.mflo(T3)
          emitter.sll(T3, T3, 5)
          emitter.multu(S0, S1)
          emitter.mflo(T4)
          emitter.sll(T4, T4, 1)
          emitter.move(T5, ZERO)
          emitter.j("gt_upr_alloc")
          emitter.nop

          emitter.label("gt_upr_psmt8")
          # PSMT8: GS page = 128x64 (TBW multiple of 2!), clut = 4 blocks (16x16x4 = 1024B)
          emitter.addiu(T1, S0, 127)
          emitter.srl(T1, T1, 7) # pages_x
          emitter.sll(S7, T1, 1) # tbw = pages_x * 2
          emitter.addiu(T2, S1, 63)
          emitter.srl(T2, T2, 6) # pages_y
          emitter.multu(T1, T2)
          emitter.mflo(T3)
          emitter.sll(T3, T3, 5) # tex_blocks
          emitter.multu(S0, S1)
          emitter.mflo(T4)         # pixel_bytes = w * h
          emitter.ori(T5, ZERO, 4) # clut_blocks = 4
          emitter.j("gt_upr_alloc")
          emitter.nop

          emitter.label("gt_upr_psmt4")
          emitter.addiu(T1, S0, 127)
          emitter.srl(T1, T1, 7)
          emitter.sll(S7, T1, 1)
          emitter.addiu(T2, S1, 127)
          emitter.srl(T2, T2, 7)
          emitter.multu(T1, T2)
          emitter.mflo(T3)
          emitter.sll(T3, T3, 5)
          emitter.multu(S0, S1)
          emitter.mflo(T4)
          emitter.addiu(T4, T4, 1)
          emitter.srl(T4, T4, 1)   # pixel_bytes = (w * h + 1) >> 1
          emitter.ori(T5, ZERO, 1) # clut_blocks = 1

          emitter.label("gt_upr_alloc")
          emitter.sw(T4, 36, SP) # pixel_bytes
          emitter.sw(T3, 32, SP) # tex_blocks
          emitter.sw(T5, 28, SP) # clut_blocks

          emitter.addu(A0, T3, T5) # total_blocks
          emitter.call("gs_tex_alloc_blocks")
          emitter.bltz(V0, "gt_upr_fail")
          emitter.nop
          emitter.sh(V0, 24, S6)
          emitter.lw(T3, 32, SP)
          emitter.lw(T5, 28, SP)
          emitter.addu(T6, T3, T5)
          emitter.sh(T6, 26, S6) # block_count

          emitter.li(T7, GS_TBP_POOL_BASE)
          emitter.addu(T7, T7, V0) # tbp0
          emitter.sw(T7, 16, S6)
          emitter.addu(T8, T7, T3) # cbp = tbp0 + tex_blocks
          emitter.bnez(T5, "gt_upr_set_cbp")
          emitter.nop
          emitter.move(T8, ZERO)
          emitter.label("gt_upr_set_cbp")
          emitter.sw(T8, 20, S6)

          emitter.sw(S0, 4, S6) # width
          emitter.sw(S1, 8, S6) # height
          emitter.sb(S2, 12, S6)
          emitter.sb(S7, 15, S6)
          emitter.lw(T4, 36, SP)
          emitter.sw(T4, 28, S6)

          emitter.move(A0, S0)
          emitter.call("gs_tex_ceil_log2")
          emitter.sb(V0, 13, S6) # tw
          emitter.move(A0, S1)
          emitter.call("gs_tex_ceil_log2")
          emitter.sb(V0, 14, S6) # th

          # flags: bit0=1 (in_use), bit1=(has_clut), bit2=(bilinear == 1), bit3=(explicit_nearest: bilinear == 2)
          emitter.ori(T0, ZERO, 1)
          emitter.lw(T5, 28, SP)
          emitter.beqz(T5, "gt_upr_fl_bil")
          emitter.nop
          emitter.ori(T0, T0, 2)
          emitter.label("gt_upr_fl_bil")
          emitter.lw(T1, 40, SP)
          emitter.beqz(T1, "gt_upr_fl_st")
          emitter.nop
          emitter.ori(T2, ZERO, 2)
          emitter.beq(T1, T2, "gt_upr_fl_near")
          emitter.nop
          emitter.ori(T0, T0, 4)
          emitter.j("gt_upr_fl_st")
          emitter.nop
          emitter.label("gt_upr_fl_near")
          emitter.ori(T0, T0, 8)
          emitter.label("gt_upr_fl_st")
          emitter.sw(T0, 0, S6)

          # Upload pixels via gs_tex_upload_rect(tbp0, tbw, psm, w, h, pixels_ptr, pixel_bytes)
          emitter.lw(A0, 16, S6)
          emitter.move(A1, S7)
          emitter.move(A2, S2)
          emitter.move(A3, S0)
          emitter.sw(S1, 16, SP)
          emitter.sw(S3, 20, SP)
          emitter.lw(T4, 28, S6)
          emitter.sw(T4, 24, SP)
          emitter.call("gs_tex_upload_rect")

          # Upload CLUT if clut_ptr >= 0x00100000 and cbp != 0
          emitter.lw(T8, 20, S6)
          emitter.beqz(T8, "gt_upr_done")
          emitter.nop
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S4, T0)
          emitter.bnez(T0, "gt_upr_done")
          emitter.nop

          emitter.move(A0, T8)        # dbp = cbp
          emitter.ori(A1, ZERO, 1)    # dbw = 1
          emitter.move(A2, ZERO)      # dpsm = PSMCT32 (0)
          emitter.ori(T0, ZERO, 0x14) # PSMT4?
          emitter.beq(S2, T0, "gt_upr_clut4")
          emitter.nop
          emitter.ori(A3, ZERO, 16) # 16x16 = 256 colors (1024B)
          emitter.sw(A3, 16, SP)
          emitter.sw(S4, 20, SP)
          emitter.ori(T1, ZERO, 1024)
          emitter.sw(T1, 24, SP)
          emitter.call("gs_tex_upload_rect")
          emitter.j("gt_upr_done")
          emitter.nop

          emitter.label("gt_upr_clut4")
          emitter.ori(A3, ZERO, 8) # 8x2 = 16 colors (64B)
          emitter.ori(T1, ZERO, 2)
          emitter.sw(T1, 16, SP)
          emitter.sw(S4, 20, SP)
          emitter.ori(T1, ZERO, 64)
          emitter.sw(T1, 24, SP)
          emitter.call("gs_tex_upload_rect")

          emitter.label("gt_upr_done")
          emitter.addiu(V0, S5, 1) # handle = 1..64
          emitter.j("gt_upr_ret")
          emitter.nop

          emitter.label("gt_upr_fail")
          emitter.move(V0, ZERO)
          emitter.label("gt_upr_ret")
          emitter.lw(S7, 44, SP)
          emitter.lw(S6, 48, SP)
          emitter.lw(S5, 52, SP)
          emitter.lw(S4, 56, SP)
          emitter.lw(S3, 60, SP)
          emitter.lw(S2, 64, SP)
          emitter.lw(S1, 68, SP)
          emitter.lw(S0, 72, SP)
          emitter.lw(RA, 76, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 80)
        when "Citrine_UpdateTextureRaw"
          # A0 = handle (1..64), A1 = pixels_ptr, A2 = clut_ptr -> V0 = 1/0
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # slot_ptr
          emitter.sw(S1, 36, SP) # pixels_ptr
          emitter.sw(S2, 32, SP) # clut_ptr

          emitter.lui(T0, 0x0004)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "gt_upd_id_ok")
          emitter.nop
          emitter.lw(A0, 0, A0)
          emitter.label("gt_upd_id_ok")
          emitter.addiu(T0, A0, -1)
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "gt_upd_fail")
          emitter.nop

          emitter.sll(T0, T0, 5)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xC000)
          emitter.addu(T1, T1, T2)
          emitter.addu(S0, T1, T0)
          emitter.lw(T3, 0, S0)
          emitter.beqz(T3, "gt_upd_fail")
          emitter.nop

          emitter.move(S1, A1)
          emitter.move(S2, A2)

          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S1, T0)
          emitter.bnez(T0, "gt_upd_chk_clut")
          emitter.nop
          emitter.lw(A0, 16, S0)  # tbp0
          emitter.lbu(A1, 15, S0) # tbw
          emitter.lbu(A2, 12, S0) # psm
          emitter.lw(A3, 4, S0)   # w
          emitter.lw(T1, 8, S0)   # h
          emitter.sw(T1, 16, SP)
          emitter.sw(S1, 20, SP)
          emitter.lw(T2, 28, S0) # pixel_bytes
          emitter.sw(T2, 24, SP)
          emitter.call("gs_tex_upload_rect")

          emitter.label("gt_upd_chk_clut")
          emitter.lw(A0, 20, S0) # cbp
          emitter.beqz(A0, "gt_upd_ok")
          emitter.nop
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S2, T0)
          emitter.bnez(T0, "gt_upd_ok")
          emitter.nop
          emitter.ori(A1, ZERO, 1)
          emitter.move(A2, ZERO)
          emitter.lbu(T1, 12, S0)
          emitter.ori(T2, ZERO, 0x14)
          emitter.beq(T1, T2, "gt_upd_c4")
          emitter.nop
          emitter.ori(A3, ZERO, 16)
          emitter.sw(A3, 16, SP)
          emitter.sw(S2, 20, SP)
          emitter.ori(T3, ZERO, 1024)
          emitter.sw(T3, 24, SP)
          emitter.call("gs_tex_upload_rect")
          emitter.j("gt_upd_ok")
          emitter.nop
          emitter.label("gt_upd_c4")
          emitter.ori(A3, ZERO, 8)
          emitter.ori(T3, ZERO, 2); emitter.sw(T3, 16, SP)
          emitter.sw(S2, 20, SP)
          emitter.ori(T3, ZERO, 64); emitter.sw(T3, 24, SP)
          emitter.call("gs_tex_upload_rect")

          emitter.label("gt_upd_ok")
          emitter.ori(V0, ZERO, 1)
          emitter.j("gt_upd_ret")
          emitter.nop
          emitter.label("gt_upd_fail")
          emitter.move(V0, ZERO)
          emitter.label("gt_upd_ret")
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_UnloadTexture"
          # A0 = handle or Texture struct ptr -> V0 = 1/0
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)

          emitter.lui(T0, 0x0004)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "gt_unl_id")
          emitter.nop
          emitter.lw(A0, 0, A0)
          emitter.label("gt_unl_id")
          emitter.addiu(T0, A0, -1)
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "gt_unl_fail")
          emitter.nop

          emitter.sll(T0, T0, 5)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xC000)
          emitter.addu(T1, T1, T2)
          emitter.addu(S0, T1, T0)
          emitter.lw(T3, 0, S0)
          emitter.beqz(T3, "gt_unl_fail")
          emitter.nop

          emitter.lhu(A0, 24, S0) # start_block
          emitter.lhu(A1, 26, S0) # block_count
          emitter.call("gs_tex_free_blocks")
          8.times { |w| emitter.sw(ZERO, w * 4, S0) }
          emitter.ori(V0, ZERO, 1)
          emitter.j("gt_unl_ret")
          emitter.nop
          emitter.label("gt_unl_fail")
          emitter.move(V0, ZERO)
          emitter.label("gt_unl_ret")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_TextureQuery"
          # A0 = handle_or_tex (0 for pool query), A1 = field -> V0
          # fields: 0=in_use, 1=width, 2=height, 3=tbp0, 4=cbp, 5=psm, 6=block_count, 7=free_pool_blocks
          emitter.ori(T0, ZERO, 7)
          emitter.bne(A1, T0, "gt_tq_slot")
          emitter.nop
          # Count free (0) bits across 7,424 blocks (232 words at 0x002BC800)
          emitter.lui(T0, PERIPH_UPPER)
          emitter.li(T1, 0xC800)
          emitter.addu(T0, T0, T1)
          emitter.li(V0, GS_TBP_POOL_BLOCKS)
          emitter.ori(T2, ZERO, 232)
          emitter.label("gt_tq_wloop")
          emitter.blez(T2, "gt_tq_ret_now")
          emitter.nop
          emitter.lw(T3, 0, T0)
          emitter.beqz(T3, "gt_tq_wnext")
          emitter.nop
          emitter.label("gt_tq_bloop")
          emitter.addiu(T4, T3, -1)
          emitter.and_(T3, T3, T4) # clear lowest set bit
          emitter.addiu(V0, V0, -1)
          emitter.bnez(T3, "gt_tq_bloop")
          emitter.nop
          emitter.label("gt_tq_wnext")
          emitter.addiu(T0, T0, 4)
          emitter.addiu(T2, T2, -1)
          emitter.j("gt_tq_wloop")
          emitter.nop
          emitter.label("gt_tq_ret_now")
          emitter.jr(RA)
          emitter.nop

          emitter.label("gt_tq_slot")
          emitter.lui(T0, 0x0004)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "gt_tq_id")
          emitter.nop
          emitter.lw(A0, 0, A0)
          emitter.label("gt_tq_id")
          emitter.addiu(T0, A0, -1)
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "gt_tq_zero")
          emitter.nop
          emitter.sll(T0, T0, 5)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xC000)
          emitter.addu(T1, T1, T2)
          emitter.addu(T0, T1, T0)
          emitter.lw(T3, 0, T0)
          emitter.beqz(T3, "gt_tq_zero")
          emitter.nop

          emitter.beqz(A1, "gt_tq_f0")
          emitter.nop
          emitter.ori(T1, ZERO, 1); emitter.beq(A1, T1, "gt_tq_f1"); emitter.nop
          emitter.ori(T1, ZERO, 2); emitter.beq(A1, T1, "gt_tq_f2"); emitter.nop
          emitter.ori(T1, ZERO, 3); emitter.beq(A1, T1, "gt_tq_f3"); emitter.nop
          emitter.ori(T1, ZERO, 4); emitter.beq(A1, T1, "gt_tq_f4"); emitter.nop
          emitter.ori(T1, ZERO, 5); emitter.beq(A1, T1, "gt_tq_f5"); emitter.nop
          emitter.lhu(V0, 26, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("gt_tq_f0"); emitter.ori(V0, ZERO, 1); emitter.jr(RA); emitter.nop
          emitter.label("gt_tq_f1"); emitter.lw(V0, 4, T0); emitter.jr(RA); emitter.nop
          emitter.label("gt_tq_f2"); emitter.lw(V0, 8, T0); emitter.jr(RA); emitter.nop
          emitter.label("gt_tq_f3"); emitter.lw(V0, 16, T0); emitter.jr(RA); emitter.nop
          emitter.label("gt_tq_f4"); emitter.lw(V0, 20, T0); emitter.jr(RA); emitter.nop
          emitter.label("gt_tq_f5"); emitter.lbu(V0, 12, T0); emitter.jr(RA); emitter.nop
          emitter.label("gt_tq_zero")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_SetPalette"
          # A0 = palette_cbp_or_handle (0 resets to texture's own CLUT)
          emitter.lui(T0, 0x0004)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "gt_sp_val")
          emitter.nop
          emitter.lw(A0, 0, A0)
          emitter.label("gt_sp_val")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.sw(A0, 0x0124, T0)
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_LoadTexture"
          # A0 = path_str -> V0 = handle (1..64) or 0
          # Streams CBT1 from VFS/.PAK/HDD/Host, CSM1-swizzles CLUT, uploads to GS VRAM, and frees EE RAM!
          emitter.addiu(SP, SP, -80)
          emitter.sw(RA, 76, SP)
          emitter.sw(S0, 72, SP) # path_str
          emitter.sw(S1, 68, SP) # w
          emitter.sw(S2, 64, SP) # h
          emitter.sw(S3, 60, SP) # psm
          emitter.sw(S4, 56, SP) # pal_buf_ptr (swizzled)
          emitter.sw(S5, 52, SP) # pix_buf_ptr
          emitter.sw(S6, 48, SP) # cur_file_offset
          emitter.sw(S7, 44, SP) # raw_pal_buf

          emitter.move(S0, A0)
          emitter.move(S4, ZERO)
          emitter.move(S5, ZERO)
          emitter.move(S7, ZERO)

          # Read 14-byte CBT1 header into SP + 24..39
          emitter.move(A0, S0)
          emitter.move(A1, ZERO)
          emitter.addiu(A2, SP, 24)
          emitter.ori(A3, ZERO, 14)
          emitter.call("Citrine_FsReadChunk")
          emitter.slti(T0, V0, 10)
          emitter.bnez(T0, "gt_lt_fail")
          emitter.nop

          # Verify "CBT1" (0x31544243)
          emitter.lw(T0, 24, SP)
          emitter.li(T1, 0x31544243_u32)
          emitter.bne(T0, T1, "gt_lt_fail")
          emitter.nop

          emitter.lhu(S1, 28, SP) # width
          emitter.lhu(S2, 30, SP) # height
          emitter.lbu(S3, 32, SP) # psm
          emitter.lbu(T2, 33, SP) # has_palette

          emitter.ori(S6, ZERO, 10)
          emitter.beqz(T2, "gt_lt_read_pix_len")
          emitter.nop

          # Read pal_size (LE32 at 34..37(SP))
          emitter.lbu(T3, 34, SP)
          emitter.lbu(T4, 35, SP); emitter.sll(T4, T4, 8); emitter.or_(T3, T3, T4)
          emitter.lbu(T4, 36, SP); emitter.sll(T4, T4, 16); emitter.or_(T3, T3, T4)
          emitter.lbu(T4, 37, SP); emitter.sll(T4, T4, 24); emitter.or_(T3, T3, T4)
          emitter.sw(T3, 40, SP) # pal_size
          emitter.ori(S6, ZERO, 14)
          emitter.blez(T3, "gt_lt_read_pix_len")
          emitter.nop

          emitter.move(A0, T3)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.move(S7, V0) # raw_pal_buf

          emitter.lw(A0, 40, SP)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.move(S4, V0) # swizzled_pal_buf

          emitter.move(A0, S0)
          emitter.move(A1, S6)
          emitter.move(A2, S7)
          emitter.lw(A3, 40, SP)
          emitter.call("Citrine_FsReadChunk")
          emitter.lw(T3, 40, SP)
          emitter.addu(S6, S6, T3)

          # CSM1-swizzle (for 256-entry PSMT8) + scale alpha (a + 1) >> 1 into S4!
          emitter.srl(T0, T3, 2) # entry_count = pal_size / 4
          emitter.move(T1, ZERO) # i = 0
          emitter.label("gt_lt_pal_loop")
          emitter.sltu(T2, T1, T0)
          emitter.beqz(T2, "gt_lt_pal_done")
          emitter.nop
          emitter.sll(T2, T1, 2)
          emitter.addu(T2, S7, T2)
          emitter.lw(T4, 0, T2) # RGBA8888
          emitter.srl(T5, T4, 24)
          emitter.beqz(T5, "gt_lt_pal_a_ok")
          emitter.nop
          emitter.addiu(T5, T5, 1)
          emitter.srl(T5, T5, 1) # 255 -> 0x80
          emitter.label("gt_lt_pal_a_ok")
          emitter.li(T6, 0x00FFFFFF_u32)
          emitter.and_(T4, T4, T6)
          emitter.sll(T5, T5, 24)
          emitter.or_(T4, T4, T5)

          # If PSMT8 (0x13) and 256 entries, apply CSM1 swizzle: dst = (i & ~0x18) | ((i & 8) << 1) | ((i & 16) >> 1)
          emitter.move(T7, T1)
          emitter.ori(T8, ZERO, 0x13)
          emitter.bne(S3, T8, "gt_lt_pal_st")
          emitter.nop
          emitter.addiu(T8, ZERO, -25) # ~0x18
          emitter.and_(T7, T1, T8)
          emitter.andi(T8, T1, 0x08); emitter.sll(T8, T8, 1); emitter.or_(T7, T7, T8)
          emitter.andi(T8, T1, 0x10); emitter.srl(T8, T8, 1); emitter.or_(T7, T7, T8)

          emitter.label("gt_lt_pal_st")
          emitter.sll(T7, T7, 2)
          emitter.addu(T7, S4, T7)
          emitter.sw(T4, 0, T7)
          emitter.addiu(T1, T1, 1)
          emitter.j("gt_lt_pal_loop")
          emitter.nop

          emitter.label("gt_lt_pal_done")
          emitter.move(A0, S7)
          emitter.call("Citrine_PointerFree")
          emitter.move(S7, ZERO)

          # Read pixels_size (4 bytes at S6)
          emitter.label("gt_lt_read_pix_len")
          emitter.move(A0, S0)
          emitter.move(A1, S6)
          emitter.addiu(A2, SP, 24)
          emitter.ori(A3, ZERO, 4)
          emitter.call("Citrine_FsReadChunk")
          emitter.slti(T0, V0, 4)
          emitter.bnez(T0, "gt_lt_fail")
          emitter.nop
          emitter.lw(T3, 24, SP) # pixels_size (24(SP) is 4B-aligned!)
          emitter.blez(T3, "gt_lt_fail")
          emitter.nop
          emitter.sw(T3, 40, SP)
          emitter.addiu(S6, S6, 4)

          emitter.move(A0, T3)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.move(S5, V0)

          emitter.move(A0, S0)
          emitter.move(A1, S6)
          emitter.move(A2, S5)
          emitter.lw(A3, 40, SP)
          emitter.call("Citrine_FsReadChunk")
          emitter.blez(V0, "gt_lt_fail")
          emitter.nop

          # If PSMCT32 (0x00), scale each pixel's alpha byte (a + 1) >> 1 in-place
          emitter.bnez(S3, "gt_lt_do_upload")
          emitter.nop
          emitter.lw(T0, 40, SP)
          emitter.srl(T0, T0, 2) # pixel count
          emitter.move(T1, S5)
          emitter.label("gt_lt_rgba32_a")
          emitter.blez(T0, "gt_lt_do_upload")
          emitter.nop
          emitter.lbu(T2, 3, T1)
          emitter.beqz(T2, "gt_lt_rgba32_nx")
          emitter.nop
          emitter.addiu(T2, T2, 1)
          emitter.srl(T2, T2, 1)
          emitter.sb(T2, 3, T1)
          emitter.label("gt_lt_rgba32_nx")
          emitter.addiu(T1, T1, 4)
          emitter.addiu(T0, T0, -1)
          emitter.j("gt_lt_rgba32_a")
          emitter.nop

          emitter.label("gt_lt_do_upload")
          emitter.move(A0, S1)
          emitter.move(A1, S2)
          emitter.move(A2, S3)
          emitter.move(A3, S5)
          emitter.sw(S4, 16, SP)
          emitter.sw(ZERO, 20, SP) # bilinear = 0 by default
          emitter.call("Citrine_UploadTextureRaw")
          emitter.move(S6, V0) # save handle!

          emitter.move(A0, S5)
          emitter.call("Citrine_PointerFree")
          emitter.beqz(S4, "gt_lt_ret_ok")
          emitter.nop
          emitter.move(A0, S4)
          emitter.call("Citrine_PointerFree")
          emitter.label("gt_lt_ret_ok")
          emitter.move(V0, S6)
          emitter.j("gt_lt_ret")
          emitter.nop

          emitter.label("gt_lt_fail")
          emitter.beqz(S7, "gt_lt_f2")
          emitter.nop
          emitter.move(A0, S7); emitter.call("Citrine_PointerFree")
          emitter.label("gt_lt_f2")
          emitter.beqz(S5, "gt_lt_f3")
          emitter.nop
          emitter.move(A0, S5); emitter.call("Citrine_PointerFree")
          emitter.label("gt_lt_f3")
          emitter.beqz(S4, "gt_lt_f4")
          emitter.nop
          emitter.move(A0, S4); emitter.call("Citrine_PointerFree")
          emitter.label("gt_lt_f4")
          emitter.move(V0, ZERO)

          emitter.label("gt_lt_ret")
          emitter.lw(S7, 44, SP)
          emitter.lw(S6, 48, SP)
          emitter.lw(S5, 52, SP)
          emitter.lw(S4, 56, SP)
          emitter.lw(S3, 60, SP)
          emitter.lw(S2, 64, SP)
          emitter.lw(S1, 68, SP)
          emitter.lw(S0, 72, SP)
          emitter.lw(RA, 76, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 80)
        when "Citrine_DrawTexture"
          # A0 = vreg_arg_ptr, A1 = mode (0=DrawTexture, 1=DrawTextureRec, 2=DrawTexturePro)
          emitter.addiu(SP, SP, -96)
          emitter.sw(RA, 92, SP)
          emitter.sw(S0, 88, SP) # arg_ptr
          emitter.sw(S1, 84, SP) # mode
          emitter.sw(S2, 80, SP) # slot_ptr
          emitter.sw(S3, 76, SP) # u0 (10.4)
          emitter.sw(S4, 72, SP) # v0 (10.4)
          emitter.sw(S5, 68, SP) # u1 (10.4)
          emitter.sw(S6, 64, SP) # v1 (10.4)
          emitter.sw(S7, 60, SP) # draw_buf_ptr

          emitter.lui(T0, 0x7000)
          emitter.lw(S7, 0x90, T0)
          emitter.beqz(S7, "gt_dt_ret")
          emitter.nop
          emitter.lui(T1, 0x309F)
          emitter.sltu(T1, S7, T1)
          emitter.beqz(T1, "gt_dt_ret")
          emitter.nop

          emitter.move(S0, A0)
          emitter.move(S1, A1)

          # Unwrap handle at 0(S0)
          emitter.lw(T0, 0, S0)
          emitter.lui(T1, 0x0004)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "gt_dt_hid")
          emitter.nop
          emitter.lw(T0, 0, T0)
          emitter.label("gt_dt_hid")
          emitter.addiu(T0, T0, -1)
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "gt_dt_ret")
          emitter.nop
          emitter.sll(T0, T0, 5)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xC000)
          emitter.addu(T1, T1, T2)
          emitter.addu(S2, T1, T0)
          emitter.lw(T3, 0, S2)
          emitter.beqz(T3, "gt_dt_ret")
          emitter.nop

          # Scratch layout in SP:
          #   16(SP)=dx, 20(SP)=dy, 24(SP)=dw, 28(SP)=dh, 32(SP)=ox, 36(SP)=oy,
          #   40(SP)=rot_int, 44(SP)=tint, 48(SP)=flip, 52(SP)=rot_raw_f32
          emitter.bnez(S1, "gt_dt_m12")
          emitter.nop

          # Mode 0: DrawTexture(tex, dx, dy, tint)
          emitter.lw(A0, 4, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 16, SP)
          emitter.lw(A0, 8, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 20, SP)
          emitter.lw(T0, 4, S2); emitter.sw(T0, 24, SP) # dw = tex_w
          emitter.lw(T1, 8, S2); emitter.sw(T1, 28, SP) # dh = tex_h
          emitter.sw(ZERO, 32, SP); emitter.sw(ZERO, 36, SP)
          emitter.sw(ZERO, 40, SP); emitter.sw(ZERO, 48, SP)
          emitter.lw(T2, 12, S0); emitter.sw(T2, 44, SP) # tint
          emitter.move(S3, ZERO)
          emitter.move(S4, ZERO)
          emitter.sll(S5, T0, 4)
          emitter.sll(S6, T1, 4)
          emitter.j("gt_dt_emit_state")
          emitter.nop

          emitter.label("gt_dt_m12")
          # Mode 1 & 2 share sx(4), sy(8), sw(12), sh(16), dx(20), dy(24)
          emitter.lw(A0, 4, S0); emitter.call("gs_tex_to_int"); emitter.move(S3, V0)    # sx
          emitter.lw(A0, 8, S0); emitter.call("gs_tex_to_int"); emitter.move(S4, V0)    # sy
          emitter.lw(A0, 12, S0); emitter.call("gs_tex_to_int"); emitter.move(S5, V0)   # sw
          emitter.lw(A0, 16, S0); emitter.call("gs_tex_to_int"); emitter.move(S6, V0)   # sh
          emitter.lw(A0, 20, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 16, SP) # dx
          emitter.lw(A0, 24, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 20, SP) # dy

          emitter.move(T8, ZERO) # flip
          emitter.bgez(S5, "gt_dt_sw_pos")
          emitter.nop
          emitter.subu(S5, ZERO, S5)
          emitter.ori(T8, T8, 1)
          emitter.label("gt_dt_sw_pos")
          emitter.bgez(S6, "gt_dt_sh_pos")
          emitter.nop
          emitter.subu(S6, ZERO, S6)
          emitter.ori(T8, T8, 2)
          emitter.label("gt_dt_sh_pos")
          emitter.sw(T8, 48, SP)

          emitter.ori(T0, ZERO, 1)
          emitter.bne(S1, T0, "gt_dt_m2")
          emitter.nop
          # Mode 1: DrawTextureRec
          emitter.sw(S5, 24, SP)
          emitter.sw(S6, 28, SP)
          emitter.sw(ZERO, 32, SP); emitter.sw(ZERO, 36, SP); emitter.sw(ZERO, 40, SP)
          emitter.lw(T2, 28, S0); emitter.sw(T2, 44, SP)
          emitter.j("gt_dt_uv_fin")
          emitter.nop

          # Mode 2: DrawTexturePro
          emitter.label("gt_dt_m2")
          emitter.lw(A0, 28, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 24, SP) # dw
          emitter.lw(A0, 32, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 28, SP) # dh
          emitter.lw(T0, 36, S0); emitter.sw(T0, 52, SP)
          emitter.lui(T1, 0x7FFF); emitter.ori(T1, T1, 0xFFFF); emitter.and_(T0, T0, T1)
          emitter.sw(T0, 40, SP)                                                        # non-zero if rotation != +-0.0
          emitter.lw(A0, 40, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 32, SP) # ox
          emitter.lw(A0, 44, S0); emitter.call("gs_tex_to_int"); emitter.sw(V0, 36, SP) # oy
          emitter.lw(T2, 48, S0); emitter.sw(T2, 44, SP)                                # tint
          emitter.lw(T3, 52, S0)
          emitter.lw(T4, 48, SP); emitter.or_(T4, T4, T3); emitter.sw(T4, 48, SP)

          emitter.label("gt_dt_uv_fin")
          emitter.addu(S5, S3, S5)
          emitter.addu(S6, S4, S6)
          emitter.sll(S3, S3, 4)
          emitter.sll(S4, S4, 4)
          emitter.sll(S5, S5, 4)
          emitter.sll(S6, S6, 4)
          emitter.lw(T4, 48, SP)
          emitter.andi(T5, T4, 1)
          emitter.beqz(T5, "gt_dt_fl_y")
          emitter.nop
          emitter.move(T6, S3); emitter.move(S3, S5); emitter.move(S5, T6)
          emitter.label("gt_dt_fl_y")
          emitter.andi(T5, T4, 2)
          emitter.beqz(T5, "gt_dt_emit_state")
          emitter.nop
          emitter.move(T6, S4); emitter.move(S4, S6); emitter.move(S6, T6)

          emitter.label("gt_dt_emit_state")
          # QW_TEXA: TEXA (0x3B) -> TA0=0x00 (A=0 transparent), AEM=0, TA1=0x80 (A=1 opaque for PSMCT16/PSMCT24!)
          emitter.sw(ZERO, 0, S7)
          emitter.ori(T0, ZERO, 0x80); emitter.sw(T0, 4, S7)
          emitter.ori(T0, ZERO, 0x3B); emitter.sw(T0, 8, S7)
          emitter.sw(ZERO, 12, S7)
          emitter.addiu(S7, S7, 16)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x94, T0)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, 0x94, T0)

          # QW0: TEX0_1 (0x06)
          emitter.move(A0, S2)
          emitter.call("gs_tex_build_tex0")
          emitter.sw(V0, 0, S7)
          emitter.sw(V1, 4, S7)
          emitter.ori(T0, ZERO, 0x06); emitter.sw(T0, 8, S7)
          emitter.sw(ZERO, 12, S7)

          # Clamp UV upper bounds at 0x3FFF so 1024px textures (1024 << 4 == 0x4000) never wrap to 0
          [S3, S4, S5, S6].each_with_index do |uvr, uvi|
            lbl = "gt_dt_uvc_#{uvi}"
            emitter.sltiu(T0, uvr, 0x4000)
            emitter.bnez(T0, lbl)
            emitter.nop
            emitter.ori(uvr, ZERO, 0x3FFF)
            emitter.label(lbl)
          end

          # QW1: TEX1_1 (0x14) -> 0x00 if force_nearest active; else 0x60 if bilinear flag set, 0x40 when downscaling, else 0x00
          emitter.li(T1, Citrine::Runtime::MemoryMap::GL_STATE_BSS_BASE)
          emitter.lw(T1, 0x6C, T1)
          emitter.move(T2, ZERO)
          emitter.bnez(T1, "gt_dt_tex1_st")
          emitter.nop
          emitter.lw(T1, 0, S2)
          emitter.andi(T3, T1, 8) # explicit_nearest (bilinear == 2)?
          emitter.bnez(T3, "gt_dt_tex1_st")
          emitter.nop
          emitter.andi(T1, T1, 4)
          emitter.bnez(T1, "gt_dt_tex1_full")
          emitter.nop
          # Check if downscaling (dw * 16 < |u1 - u0| or dh * 16 < |v1 - v0|)
          emitter.subu(T3, S5, S3)
          emitter.bgez(T3, "gt_dt_du_pos")
          emitter.nop
          emitter.subu(T3, ZERO, T3)
          emitter.label("gt_dt_du_pos")
          emitter.lw(T4, 24, SP) # dw
          emitter.sll(T4, T4, 4)
          emitter.slt(T5, T4, T3)
          emitter.bnez(T5, "gt_dt_tex1_min")
          emitter.nop
          emitter.subu(T3, S6, S4)
          emitter.bgez(T3, "gt_dt_dv_pos")
          emitter.nop
          emitter.subu(T3, ZERO, T3)
          emitter.label("gt_dt_dv_pos")
          emitter.lw(T4, 28, SP) # dh
          emitter.sll(T4, T4, 4)
          emitter.slt(T5, T4, T3)
          emitter.bnez(T5, "gt_dt_tex1_min")
          emitter.nop
          emitter.move(T2, ZERO)
          emitter.j("gt_dt_tex1_st")
          emitter.nop
          emitter.label("gt_dt_tex1_min")
          emitter.ori(T2, ZERO, 0x40) # MMIN = LINEAR (1), MMAG = NEAREST (0)
          emitter.j("gt_dt_tex1_st")
          emitter.nop
          emitter.label("gt_dt_tex1_full")
          emitter.ori(T2, ZERO, 0x60) # MMIN = LINEAR (1), MMAG = LINEAR (1)
          emitter.label("gt_dt_tex1_st")
          emitter.sw(T2, 16, S7)
          emitter.sw(ZERO, 20, S7)
          emitter.ori(T0, ZERO, 0x14); emitter.sw(T0, 24, S7)
          emitter.sw(ZERO, 28, S7)

          # QW2: ALPHA_1 (0x42) -> (Cs - Cd) * As >> 7 + Cd
          emitter.ori(T0, ZERO, 0x44); emitter.sw(T0, 32, S7)
          emitter.ori(T0, ZERO, 0x80); emitter.sw(T0, 36, S7)
          emitter.ori(T0, ZERO, 0x42); emitter.sw(T0, 40, S7)
          emitter.sw(ZERO, 44, S7)

          # QW3: RGBAQ (0x01)
          emitter.lw(A0, 44, SP)
          emitter.call("gs_tex_scale_tint")
          emitter.sw(V0, 48, S7)
          emitter.lui(T0, 0x3F80); emitter.sw(T0, 52, S7)
          emitter.ori(T0, ZERO, 0x01); emitter.sw(T0, 56, S7)
          emitter.sw(ZERO, 60, S7)

          emitter.lw(T0, 40, SP) # rot_int
          emitter.bnez(T0, "gt_dt_rotated")
          emitter.nop

          # Fast Axis-Aligned SPRITE (5 QWs -> 9 QWs total!)
          emitter.ori(T0, ZERO, 0x0156) # Sprite(6) | TME(0x10) | ABE(0x40) | FST(0x100)
          emitter.sw(T0, 64, S7); emitter.sw(ZERO, 68, S7); emitter.sw(ZERO, 72, S7); emitter.sw(ZERO, 76, S7)

          emitter.andi(T1, S3, 0x3FFF)
          emitter.andi(T2, S4, 0x3FFF); emitter.sll(T2, T2, 16); emitter.or_(T1, T1, T2)
          emitter.sw(T1, 80, S7); emitter.sw(ZERO, 84, S7); emitter.ori(T0, ZERO, 0x03); emitter.sw(T0, 88, S7); emitter.sw(ZERO, 92, S7)

          emitter.lw(T1, 16, SP); emitter.lw(T2, 32, SP); emitter.subu(T1, T1, T2) # x0 = dx - ox
          emitter.lw(T3, 20, SP); emitter.lw(T4, 36, SP); emitter.subu(T3, T3, T4) # y0 = dy - oy
          emitter.sll(T5, T1, 4); emitter.andi(T5, T5, 0xFFFF)
          emitter.sll(T6, T3, 4); emitter.sll(T6, T6, 16); emitter.or_(T5, T5, T6)
          emitter.sw(T5, 96, S7); emitter.sw(ZERO, 100, S7); emitter.ori(T0, ZERO, 0x0D); emitter.sw(T0, 104, S7); emitter.sw(ZERO, 108, S7)

          emitter.andi(T5, S5, 0x3FFF)
          emitter.andi(T6, S6, 0x3FFF); emitter.sll(T6, T6, 16); emitter.or_(T5, T5, T6)
          emitter.sw(T5, 112, S7); emitter.sw(ZERO, 116, S7); emitter.ori(T0, ZERO, 0x03); emitter.sw(T0, 120, S7); emitter.sw(ZERO, 124, S7)

          emitter.lw(T5, 24, SP); emitter.addu(T1, T1, T5) # x1 = x0 + dw
          emitter.lw(T6, 28, SP); emitter.addu(T3, T3, T6) # y1 = y0 + dh
          emitter.sll(T5, T1, 4); emitter.andi(T5, T5, 0xFFFF)
          emitter.sll(T6, T3, 4); emitter.sll(T6, T6, 16); emitter.or_(T5, T5, T6)
          emitter.sw(T5, 128, S7); emitter.sw(ZERO, 132, S7); emitter.ori(T0, ZERO, 0x05); emitter.sw(T0, 136, S7); emitter.sw(ZERO, 140, S7)

          emitter.addiu(S7, S7, 144)
          emitter.lui(T0, 0x7000)
          emitter.sw(S7, 0x90, T0)
          emitter.lw(T1, 0x94, T0)
          emitter.addiu(T1, T1, 9)
          emitter.sw(T1, 0x94, T0)
          emitter.j("gt_dt_ret")
          emitter.nop

          # Rotated Quad: 2 Textured Triangles (13 QWs -> 17 QWs total!)
          emitter.label("gt_dt_rotated")
          # Convert raw rotation at 52(SP) (Int32 or Float32 degrees) to Float32 radians
          emitter.lw(T0, 52, SP)
          emitter.lui(T1, 0x0010)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "gt_dt_rot_i32")
          emitter.nop
          emitter.lui(T1, 0xFFF0)
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "gt_dt_rot_f32")
          emitter.nop
          emitter.label("gt_dt_rot_i32")
          emitter.mtc1(T0, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.j("gt_dt_rot_rad")
          emitter.nop
          emitter.label("gt_dt_rot_f32")
          emitter.mtc1(T0, F1)
          emitter.label("gt_dt_rot_rad")
          emitter.li(T1, 0x3C8EFA35_u32)
          emitter.mtc1(T1, F2)
          emitter.mul_s(F1, F1, F2)
          emitter.mfc1(A0, F1)
          emitter.sw(A0, 52, SP)
          emitter.call("Citrine_MathCos")
          emitter.sw(V0, 40, SP) # cos_r
          emitter.lw(A0, 52, SP)
          emitter.call("Citrine_MathSin")
          emitter.sw(V0, 52, SP) # sin_r

          emitter.lwc1(F6, 40, SP)                                                                          # c
          emitter.lwc1(F7, 52, SP)                                                                          # s
          emitter.lw(T0, 16, SP); emitter.mtc1(T0, F8); emitter.cvt_s_w(F8, F8)                             # dx
          emitter.lw(T0, 20, SP); emitter.mtc1(T0, F9); emitter.cvt_s_w(F9, F9)                             # dy
          emitter.lw(T0, 32, SP); emitter.subu(T1, ZERO, T0); emitter.mtc1(T1, F2); emitter.cvt_s_w(F2, F2) # xL = -ox
          emitter.lw(T2, 24, SP); emitter.addu(T2, T1, T2); emitter.mtc1(T2, F3); emitter.cvt_s_w(F3, F3)   # xR = dw - ox
          emitter.lw(T0, 36, SP); emitter.subu(T1, ZERO, T0); emitter.mtc1(T1, F4); emitter.cvt_s_w(F4, F4) # yT = -oy
          emitter.lw(T2, 28, SP); emitter.addu(T2, T1, T2); emitter.mtc1(T2, F5); emitter.cvt_s_w(F5, F5)   # yB = dh - oy
          emitter.lui(T0, 0x4180); emitter.mtc1(T0, F10)                                                    # 16.0f subpixel scale

          # Compute 4 packed XYZ words into T0..T3: v0(xL,yT), v1(xR,yT), v2(xR,yB), v3(xL,yB)
          [{F2, F4, T0}, {F3, F4, T1}, {F3, F5, T2}, {F2, F5, T3}].each do |(fx, fy, dst_r)|
            emitter.mul_s(F0, fx, F6); emitter.mul_s(F1, fy, F7); emitter.sub_s(F0, F0, F1); emitter.add_s(F0, F0, F8); emitter.mul_s(F0, F0, F10); emitter.cvt_w_s(F0, F0); emitter.mfc1(dst_r, F0); emitter.andi(dst_r, dst_r, 0xFFFF)
            emitter.mul_s(F0, fx, F7); emitter.mul_s(F1, fy, F6); emitter.add_s(F0, F0, F1); emitter.add_s(F0, F0, F9); emitter.mul_s(F0, F0, F10); emitter.cvt_w_s(F0, F0); emitter.mfc1(T8, F0); emitter.sll(T8, T8, 16); emitter.or_(dst_r, dst_r, T8)
          end

          # Pack 4 UV words into T4..T7: uv0(u0,v0), uv1(u1,v0), uv2(u1,v1), uv3(u0,v1)
          emitter.andi(T8, S3, 0x3FFF); emitter.andi(T9, S4, 0x3FFF); emitter.sll(T9, T9, 16); emitter.or_(T4, T8, T9)
          emitter.andi(T8, S5, 0x3FFF); emitter.or_(T5, T8, T9)
          emitter.andi(T9, S6, 0x3FFF); emitter.sll(T9, T9, 16); emitter.or_(T6, T8, T9)
          emitter.andi(T8, S3, 0x3FFF); emitter.or_(T7, T8, T9)

          # QW4: PRIM = Triangle(3) | TME | ABE | FST = 0x0153
          emitter.ori(T8, ZERO, 0x0153)
          emitter.sw(T8, 64, S7); emitter.sw(ZERO, 68, S7); emitter.sw(ZERO, 72, S7); emitter.sw(ZERO, 76, S7)

          # Tri 1: (v0, v1, v2) + Tri 2: (v0, v2, v3)
          [
            {T4, T0, 0x0D, 80},
            {T5, T1, 0x0D, 112},
            {T6, T2, 0x05, 144},
            {T4, T0, 0x0D, 176},
            {T6, T2, 0x0D, 208},
            {T7, T3, 0x05, 240},
          ].each do |(uv_r, xyz_r, kick_reg, off)|
            emitter.sw(uv_r, off, S7); emitter.sw(ZERO, off + 4, S7); emitter.ori(T8, ZERO, 0x03); emitter.sw(T8, off + 8, S7); emitter.sw(ZERO, off + 12, S7)
            emitter.sw(xyz_r, off + 16, S7); emitter.sw(ZERO, off + 20, S7); emitter.ori(T8, ZERO, kick_reg); emitter.sw(T8, off + 24, S7); emitter.sw(ZERO, off + 28, S7)
          end

          emitter.addiu(S7, S7, 272)
          emitter.lui(T0, 0x7000)
          emitter.sw(S7, 0x90, T0)
          emitter.lw(T1, 0x94, T0)
          emitter.addiu(T1, T1, 17)
          emitter.sw(T1, 0x94, T0)

          emitter.label("gt_dt_ret")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(S7, 60, SP)
          emitter.lw(S6, 64, SP)
          emitter.lw(S5, 68, SP)
          emitter.lw(S4, 72, SP)
          emitter.lw(S3, 76, SP)
          emitter.lw(S2, 80, SP)
          emitter.lw(S1, 84, SP)
          emitter.lw(S0, 88, SP)
          emitter.lw(RA, 92, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 96)
        else
          return false
        end
        true
      end
    end
  end
end
