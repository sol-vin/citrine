module Citrine
  module ISO
    class RuntimeSubroutines
      # SPU2 Sound RAM Allocation Map (2 MB = 0x200000 bytes):
      #   0x00000..0x1FFFF : S.IRX optical .cas / embedded multi-track streaming buffers
      #   0x20000..0x23FFF : Dedicated ping-pong .cvf VideoStream ADPCM buffers (Voice 22: 0x20000 / 0x22000)
      #   0x24000..0x1FFFFF: Dynamic runtime .vag SFX pool (1.86 MB, Voices 2..21 round-robin)
      #
      # EE .bss SPU2 SFX Table at 0x002BCC00..0x002BCFFF (64 slots x 16 bytes, handle = 0x4001..0x4040):
      #   +0  : spu_addr  (u32, 0 = free)
      #   +4  : byte_size (u32, 64B-aligned)
      #   +8  : pitch_reg (u16)
      #   +10 : last_voice(u16)
      #   +12 : loop_addr (u32, 0 = one-shot, spu_addr = looping)
      # Cursor & RR state:
      #   0x002B0130 : spu_sfx_next_addr (initialized to 0x24000)
      #   0x002B0134 : spu_sfx_voice_rr  (cycles Voices 2..21)
      SPU_SFX_POOL_BASE  = 0x00024000
      SPU_SFX_POOL_LIMIT = 0x00200000
      SPU_SFX_HANDLE_TAG =     0x4000

      def self.emit_audio_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_SendSoundCmd"
          # Synchronous, stack-safe EE->IOP SIF0 sound command dispatch (replaces stack-racy PadRuntimePayload::SOUND_PLAY_ENTRY).
          # Uses dedicated 16B-aligned static .bss staging at 0x002BFE80..0x002BFE9F, FlushCache(0),
          # bounded SifSetDma retry, and synchronous SifDmaStat completion polling.
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)

          emitter.lui(T0, 0x0048)
          emitter.lw(T1, 0x3A48, T0) # IOP SIF cmd receive buffer initialized by PadRuntimePayload::INIT_ENTRY
          emitter.beqz(T1, "ssc_done")
          emitter.nop

          emitter.lui(S1, PERIPH_UPPER)
          emitter.ori(S1, S1, 0xFE80) # 0x002BFE80 (16B-aligned static SifCmdHeader_t + SifDmaTransfer_t)

          # SifCmdHeader_t (16 bytes at 0(S1)): psize=16, dest=0, cid=0x0B, opt=A0
          emitter.ori(T2, ZERO, 0x10)
          emitter.sw(T2, 0, S1)
          emitter.sw(ZERO, 4, S1)
          emitter.ori(T2, ZERO, 0x0B)
          emitter.sw(T2, 8, S1)
          emitter.sw(A0, 12, S1)

          # SifDmaTransfer_t (16 bytes at 16(S1)): src=S1, dest=T1, size=16, attr=0x44 (SIF_DMA_INT_O | SIF_DMA_ERT)
          emitter.sw(S1, 16, S1)
          emitter.sw(T1, 20, S1)
          emitter.ori(T2, ZERO, 0x10)
          emitter.sw(T2, 24, S1)
          emitter.ori(T2, ZERO, 0x44)
          emitter.sw(T2, 28, S1)

          # FlushCache(0): writeback D-Cache before SIF0 DMA reads 0x002BFE80
          emitter.move(A0, ZERO)
          emitter.ori(V1, ZERO, 0x64)
          emitter.syscall_inst
          emitter.nop

          # Retry sceSifSetDma(&dmat, 1) (syscall 0x77) up to 4096 spins if SIF0 queue is momentarily full
          emitter.ori(S2, ZERO, 4096)
          emitter.label("ssc_set_retry")
          emitter.addiu(A0, S1, 16)
          emitter.ori(A1, ZERO, 1)
          emitter.ori(V1, ZERO, 0x77)
          emitter.syscall_inst
          emitter.nop
          emitter.bnez(V0, "ssc_wait_init")
          emitter.nop
          emitter.addiu(S2, S2, -1)
          emitter.bgtz(S2, "ssc_set_retry")
          emitter.nop
          emitter.j("ssc_done")
          emitter.nop

          # Poll sceSifDmaStat(dma_id) (syscall 0x76) until < 0 (transfer complete)
          emitter.label("ssc_wait_init")
          emitter.move(S0, V0)
          emitter.ori(S2, ZERO, 0xFFFF)
          emitter.label("ssc_wait_stat")
          emitter.move(A0, S0)
          emitter.ori(V1, ZERO, 0x76)
          emitter.syscall_inst
          emitter.nop
          emitter.bltz(V0, "ssc_done")
          emitter.nop
          emitter.addiu(S2, S2, -1)
          emitter.bgtz(S2, "ssc_wait_stat")
          emitter.nop

          emitter.label("ssc_done")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_SpuUploadRaw"
          # A0 = spu_addr, A1 = src_ptr, A2 = byte_len -> V0 = 1/0
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # cur_spu_addr
          emitter.sw(S1, 36, SP) # cur_src_ptr
          emitter.sw(S2, 32, SP) # rem_bytes
          emitter.sw(S3, 28, SP) # chunk_aligned

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, A2)
          emitter.blez(S2, "spuu_fail")
          emitter.nop
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S1, T0)
          emitter.bnez(T0, "spuu_fail")
          emitter.nop

          emitter.call("cio_ensure_cio")
          emitter.beqz(V0, "spuu_fail")
          emitter.nop

          emitter.label("spuu_loop")
          emitter.blez(S2, "spuu_ok")
          emitter.nop
          emitter.ori(T0, ZERO, 4096)
          emitter.slt(T1, S2, T0)
          emitter.bnez(T1, "spuu_tail")
          emitter.nop
          emitter.move(S3, T0)
          emitter.move(T2, T0) # copy_bytes = 4096
          emitter.j("spuu_copy")
          emitter.nop

          emitter.label("spuu_tail")
          emitter.move(T2, S2) # copy_bytes = rem
          emitter.addiu(S3, S2, 15)
          emitter.addiu(T3, ZERO, -16)
          emitter.and_(S3, S3, T3) # 16B-aligned transfer size

          emitter.label("spuu_copy")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.addiu(T1, T0, 0x0600)
          emitter.sw(S0, 0, T1) # spu_addr
          emitter.sw(S3, 4, T1) # aligned byte_len
          emitter.addiu(T3, T1, 0x40)

          # Zero last 16B of chunk so tail padding is clean ADPCM silence
          emitter.addu(T4, T3, S3)
          emitter.sw(ZERO, -16, T4)
          emitter.sw(ZERO, -12, T4)
          emitter.sw(ZERO, -8, T4)
          emitter.sw(ZERO, -4, T4)

          emitter.move(T4, S1)
          emitter.move(T5, T2)
          emitter.label("spuu_bcp")
          emitter.blez(T5, "spuu_rpc")
          emitter.nop
          emitter.lbu(T6, 0, T4)
          emitter.sb(T6, 0, T3)
          emitter.addiu(T4, T4, 1)
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T5, T5, -1)
          emitter.j("spuu_bcp")
          emitter.nop

          emitter.label("spuu_rpc")
          emitter.addiu(A0, T0, 0x0280) # cd_cio
          emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_SPU2_UPLOAD)
          emitter.move(A2, T1)
          emitter.addiu(A3, S3, 64)
          emitter.sw(T1, 16, SP)
          emitter.ori(T5, ZERO, 16)
          emitter.sw(T5, 20, SP)
          emitter.call("cio_sif_call")

          emitter.addu(S0, S0, S3)
          emitter.addu(S1, S1, S3)
          emitter.subu(S2, S2, S3)
          emitter.j("spuu_loop")
          emitter.nop

          emitter.label("spuu_ok")
          emitter.ori(V0, ZERO, 1)
          emitter.j("spuu_ret")
          emitter.nop
          emitter.label("spuu_fail")
          emitter.move(V0, ZERO)
          emitter.label("spuu_ret")
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_SpuVoiceControl"
          # Raw voice mode: A0=voice(1..23), A1=op(0=stop,1=play,2=vol,3=pitch), A2=spu_addr, A3=loop_addr, 16(SP)=pitch, 20(SP)=vol
          # Handle mode:    A0=sfx_handle(0x4001..0x4040), A1=2(set_vol 0..255 in A2) or A1=3(set_pitch mult_f32_or_reg in A2)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(A0, 36, SP)
          emitter.sw(A1, 32, SP)
          emitter.sw(A2, 28, SP)
          emitter.sw(A3, 24, SP)

          # Check if A0 is an SFX handle (0x4001..0x4040) for per-handle volume/pitch updates
          emitter.addiu(T0, A0, -(SPU_SFX_HANDLE_TAG + 1))
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "spuv_raw_voice")
          emitter.nop

          emitter.sll(T0, T0, 4)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xCC00)
          emitter.addu(T2, T1, T2)
          emitter.addu(T0, T2, T0) # slot_ptr
          emitter.lw(T3, 0, T0)
          emitter.beqz(T3, "spuv_fail")
          emitter.nop

          emitter.ori(T4, ZERO, 2)
          emitter.bne(A1, T4, "spuv_chk_hpitch")
          emitter.nop
          # op == 2: set handle volume (0..255 in A2)
          emitter.move(T5, A2)
          emitter.bgez(T5, "spuv_vlo_ok"); emitter.nop; emitter.move(T5, ZERO); emitter.label("spuv_vlo_ok")
          emitter.slti(T6, T5, 256); emitter.bnez(T6, "spuv_vhi_ok"); emitter.nop; emitter.ori(T5, ZERO, 255); emitter.label("spuv_vhi_ok")
          emitter.sb(T5, 11, T0)  # store cur_vol (0..255)
          emitter.lbu(T7, 10, T0) # last_voice
          emitter.blez(T7, "spuv_ok_fast")
          emitter.nop
          emitter.sw(T7, 36, SP) # voice = last_voice
          emitter.sll(T8, T5, 6); emitter.srl(T9, T5, 2); emitter.or_(T8, T8, T9)
          emitter.sw(T8, 68, SP) # vol = 0..0x3FFF
          emitter.j("spuv_raw_voice")
          emitter.nop

          emitter.label("spuv_chk_hpitch")
          emitter.ori(T4, ZERO, 3)
          emitter.bne(A1, T4, "spuv_chk_hdur")
          emitter.nop
          # op == 3: set handle pitch (IEEE-754 float multiplier or raw pitch_reg in A2)
          emitter.lhu(T5, 12, T0) # base_pitch_reg
          emitter.lui(T6, 0x0080)
          emitter.sltu(T7, A2, T6)
          emitter.bnez(T7, "spuv_p_raw")
          emitter.nop
          emitter.mtc1(T5, F1); emitter.cvt_s_w(F1, F1)
          emitter.mtc1(A2, F2)
          emitter.mul_s(F1, F1, F2)
          emitter.cvt_w_s(F1, F1); emitter.mfc1(T5, F1)
          emitter.j("spuv_p_clamp")
          emitter.nop
          emitter.label("spuv_p_raw")
          emitter.move(T5, A2)
          emitter.label("spuv_p_clamp")
          emitter.slti(T6, T5, 64); emitter.beqz(T6, "spuv_plo_ok"); emitter.nop; emitter.ori(T5, ZERO, 64); emitter.label("spuv_plo_ok")
          emitter.li(T6, 0x3FFF); emitter.slt(T7, T6, T5); emitter.beqz(T7, "spuv_phi_ok"); emitter.nop; emitter.move(T5, T6); emitter.label("spuv_phi_ok")
          emitter.sh(T5, 8, T0)   # cur_pitch_reg
          emitter.lbu(T7, 10, T0) # last_voice
          emitter.blez(T7, "spuv_ok_fast")
          emitter.nop
          emitter.sw(T7, 36, SP) # voice = last_voice
          emitter.sw(T5, 64, SP) # pitch = cur_pitch_reg
          emitter.j("spuv_raw_voice")
          emitter.nop

          emitter.label("spuv_chk_hdur")
          emitter.ori(T4, ZERO, 4)
          emitter.bne(A1, T4, "spuv_fail")
          emitter.nop
          # op == 4: query loaded .vag sound duration in seconds (IEEE-754 Float32 in V0)
          emitter.lw(T5, 4, T0)   # aligned_size (bytes)
          emitter.lhu(T6, 12, T0) # base_pitch_reg (hz = reg * 375 / 32)
          emitter.blez(T5, "spuv_fail")
          emitter.nop
          emitter.blez(T6, "spuv_fail")
          emitter.nop
          emitter.srl(T5, T5, 4) # 16B ADPCM blocks
          emitter.ori(T7, ZERO, 28)
          emitter.multu(T5, T7)
          emitter.mflo(T5) # total PCM samples
          emitter.mtc1(T5, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.ori(T7, ZERO, 375)
          emitter.multu(T6, T7)
          emitter.mflo(T6)
          emitter.mtc1(T6, F2)
          emitter.cvt_s_w(F2, F2)
          emitter.li(T7, 0x3D000000_u32) # 0.03125_f32 (1/32)
          emitter.mtc1(T7, F3)
          emitter.mul_s(F2, F2, F3)
          emitter.div_s_fpu(F1, F1, F2)
          emitter.mfc1(V0, F1)
          emitter.j("spuv_ret")
          emitter.nop

          emitter.label("spuv_ok_fast")
          emitter.ori(V0, ZERO, 1)
          emitter.j("spuv_ret")
          emitter.nop

          emitter.label("spuv_raw_voice")
          emitter.call("cio_ensure_cio")
          emitter.beqz(V0, "spuv_fail")
          emitter.nop

          emitter.lui(S0, PERIPH_UPPER)
          emitter.addiu(T0, S0, 0x0600)
          emitter.lw(T1, 36, SP); emitter.sw(T1, 0, T0)  # voice
          emitter.lw(T1, 32, SP); emitter.sw(T1, 4, T0)  # op
          emitter.lw(T1, 28, SP); emitter.sw(T1, 8, T0)  # spu_addr
          emitter.lw(T1, 24, SP); emitter.sw(T1, 12, T0) # loop_addr
          emitter.lw(T1, 64, SP); emitter.sw(T1, 16, T0) # caller 16(SP) = pitch
          emitter.lw(T1, 68, SP)                         # caller 20(SP) = vol
          emitter.sw(T1, 20, T0)                         # vol_l
          emitter.sw(T1, 24, T0)                         # vol_r

          emitter.addiu(A0, S0, 0x0280)
          emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_SPU2_VOICE)
          emitter.move(A2, T0)
          emitter.ori(A3, ZERO, 32)
          emitter.sw(T0, 16, SP)
          emitter.ori(T2, ZERO, 16)
          emitter.sw(T2, 20, SP)
          emitter.call("cio_sif_call")
          emitter.ori(V0, ZERO, 1)
          emitter.j("spuv_ret")
          emitter.nop
          emitter.label("spuv_fail")
          emitter.move(V0, ZERO)
          emitter.label("spuv_ret")
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_AudioPlayLbaStream"
          # A0 = start_lba, A1 = num_banks, A2 = pitch_reg -> V0 = 1
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)

          emitter.andi(S0, A1, 0x3FFF)
          emitter.bgtz(S0, "apls_b_ok")
          emitter.nop
          emitter.ori(S0, ZERO, 1)
          emitter.label("apls_b_ok")
          emitter.andi(S1, A2, 0x3FFF)
          emitter.bgtz(S1, "apls_p_ok")
          emitter.nop
          emitter.ori(S1, ZERO, 0x0800) # 24 kHz default
          emitter.label("apls_p_ok")

          # Update vfs_last_optical_lba at 0x002B010C so VFS knows laser head is at stream start!
          emitter.lui(T0, PERIPH_UPPER)
          emitter.sw(A0, 0x010C, T0)

          # Cmd 6: 0x60000000 | (start_lba & 0x0FFFFFFF)
          emitter.li(T1, 0x0FFFFFFF_u32)
          emitter.and_(A0, A0, T1)
          emitter.lui(T2, 0x6000)
          emitter.or_(A0, A0, T2)
          emitter.call("Citrine_SendSoundCmd")

          # Cmd 7: 0x70000000 | (pitch_reg << 14) | num_banks
          emitter.sll(T0, S1, 14)
          emitter.or_(A0, T0, S0)
          emitter.lui(T2, 0x7000)
          emitter.or_(A0, A0, T2)
          emitter.call("Citrine_SendSoundCmd")

          emitter.ori(V0, ZERO, 1)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_LoadSound"
          # A0 = path_str -> V0 = SFX handle (0x4001..0x4040) or 0 if not found
          # Streams Sony VAGp 48B header + ADPCM blocks from VFS/.PAK/HDD/Host into SPU2 Sound RAM!
          emitter.addiu(SP, SP, -96)
          emitter.sw(RA, 92, SP)
          emitter.sw(S0, 88, SP) # path_str
          emitter.sw(S1, 84, SP) # slot_idx
          emitter.sw(S2, 80, SP) # slot_ptr
          emitter.sw(S3, 76, SP) # spu_addr
          emitter.sw(S4, 72, SP) # data_size
          emitter.sw(S5, 68, SP) # pitch_reg
          emitter.sw(S6, 64, SP) # staging_buf (4096B)
          emitter.sw(S7, 60, SP) # file_off / loop_flag

          emitter.move(S0, A0)
          emitter.move(S6, ZERO)

          # Read 48-byte VAGp header into SP + 8..55 (use 8(SP)..55(SP), after call finishes!)
          emitter.ori(A0, ZERO, 4096)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.move(S6, V0)

          emitter.move(A0, S0)
          emitter.move(A1, ZERO)
          emitter.move(A2, S6)
          emitter.ori(A3, ZERO, 64) # 48B header + first 16B ADPCM block
          emitter.call("Citrine_FsReadChunk")
          emitter.slti(T0, V0, 48)
          emitter.bnez(T0, "lsnd_fail")
          emitter.nop

          # Check "VAGp" ('V'=0x56, 'A'=0x41, 'G'=0x47, 'p'=0x70)
          emitter.lbu(T0, 0, S6); emitter.ori(T1, ZERO, 0x56); emitter.bne(T0, T1, "lsnd_fail"); emitter.nop
          emitter.lbu(T0, 1, S6); emitter.ori(T1, ZERO, 0x41); emitter.bne(T0, T1, "lsnd_fail"); emitter.nop
          emitter.lbu(T0, 2, S6); emitter.ori(T1, ZERO, 0x47); emitter.bne(T0, T1, "lsnd_fail"); emitter.nop

          # Big-Endian data_size at +12..+15
          emitter.lbu(T0, 12, S6); emitter.sll(S4, T0, 24)
          emitter.lbu(T0, 13, S6); emitter.sll(T0, T0, 16); emitter.or_(S4, S4, T0)
          emitter.lbu(T0, 14, S6); emitter.sll(T0, T0, 8); emitter.or_(S4, S4, T0)
          emitter.lbu(T0, 15, S6); emitter.or_(S4, S4, T0)
          emitter.blez(S4, "lsnd_fail")
          emitter.nop

          # Big-Endian sample_rate at +16..+19 -> pitch_reg = (sr * 4096 + 24000) / 48000
          emitter.lbu(T0, 16, S6); emitter.sll(T1, T0, 24)
          emitter.lbu(T0, 17, S6); emitter.sll(T0, T0, 16); emitter.or_(T1, T1, T0)
          emitter.lbu(T0, 18, S6); emitter.sll(T0, T0, 8); emitter.or_(T1, T1, T0)
          emitter.lbu(T0, 19, S6); emitter.or_(T1, T1, T0)
          emitter.bgtz(T1, "lsnd_sr_ok")
          emitter.nop
          emitter.li(T1, 22_050)
          emitter.label("lsnd_sr_ok")
          emitter.sll(T2, T1, 12) # sr * 4096
          emitter.addiu(T2, T2, 24_000)
          emitter.li(T3, 48_000)
          emitter.divu(T2, T3)
          emitter.mflo(S5)

          # Check first ADPCM block flag byte at +49 (bit 1 = 0x02 -> loop)
          emitter.lbu(T0, 49, S6)
          emitter.andi(S7, T0, 0x02)

          # Find free SFX slot 0..63 in 0x002BCC00
          emitter.lui(T0, PERIPH_UPPER)
          emitter.li(T1, 0xCC00)
          emitter.addu(S2, T0, T1)
          emitter.move(S1, ZERO)
          emitter.label("lsnd_slot_scan")
          emitter.sltiu(T2, S1, 64)
          emitter.beqz(T2, "lsnd_fail")
          emitter.nop
          emitter.lw(T3, 0, S2)
          emitter.beqz(T3, "lsnd_slot_ok")
          emitter.nop
          emitter.addiu(S2, S2, 16)
          emitter.addiu(S1, S1, 1)
          emitter.j("lsnd_slot_scan")
          emitter.nop

          emitter.label("lsnd_slot_ok")
          emitter.lw(S3, 0x0130, T0) # spu_sfx_next_addr
          emitter.bnez(S3, "lsnd_cur_ok")
          emitter.nop
          emitter.li(S3, SPU_SFX_POOL_BASE)
          emitter.label("lsnd_cur_ok")
          emitter.addiu(T2, S4, 63)
          emitter.addiu(T3, ZERO, -64)
          emitter.and_(T2, T2, T3) # 64B-aligned size
          emitter.addu(T4, S3, T2)
          emitter.li(T5, SPU_SFX_POOL_LIMIT)
          emitter.sltu(T6, T5, T4)
          emitter.bnez(T6, "lsnd_fail")
          emitter.nop
          emitter.sw(T4, 0x0130, T0) # bump spu_sfx_next_addr
          emitter.sw(T2, 56, SP)     # save aligned_size at 56(SP)

          # Stream S4 bytes from file offset 48 into SPU2 at S3 in 4096B chunks!
          emitter.sw(S7, 52, SP)    # save loop_flag
          emitter.ori(S7, ZERO, 48) # file_off = 48
          emitter.sw(S3, 48, SP)    # save base spu_addr

          emitter.label("lsnd_up_loop")
          emitter.blez(S4, "lsnd_up_done")
          emitter.nop
          emitter.ori(T0, ZERO, 4096)
          emitter.slt(T1, S4, T0)
          emitter.beqz(T1, "lsnd_rd_c")
          emitter.nop
          emitter.move(T0, S4)
          emitter.label("lsnd_rd_c")
          emitter.sw(T0, 44, SP)

          emitter.move(A0, S0)
          emitter.move(A1, S7)
          emitter.move(A2, S6)
          emitter.move(A3, T0)
          emitter.call("Citrine_FsReadChunk")
          emitter.blez(V0, "lsnd_up_done")
          emitter.nop
          emitter.sw(V0, 44, SP)

          emitter.move(A0, S3)
          emitter.move(A1, S6)
          emitter.move(A2, V0)
          emitter.call("Citrine_SpuUploadRaw")
          emitter.beqz(V0, "lsnd_fail")
          emitter.nop

          emitter.lw(T0, 44, SP)
          emitter.addu(S3, S3, T0)
          emitter.addu(S7, S7, T0)
          emitter.subu(S4, S4, T0)
          emitter.j("lsnd_up_loop")
          emitter.nop

          emitter.label("lsnd_up_done")
          emitter.lw(T1, 48, SP) # base spu_addr
          emitter.lw(T2, 56, SP) # aligned_size
          emitter.lw(T3, 52, SP) # loop_flag
          emitter.sw(T1, 0, S2)
          emitter.sw(T2, 4, S2)
          emitter.sh(S5, 8, S2)    # cur_pitch_reg
          emitter.sb(ZERO, 10, S2) # last_voice = 0
          emitter.ori(T4, ZERO, 255)
          emitter.sb(T4, 11, S2) # cur_vol = 255
          emitter.sh(S5, 12, S2) # base_pitch_reg
          emitter.sltu(T4, ZERO, T3)
          emitter.sh(T4, 14, S2) # is_loop (0 or 1)

          emitter.move(A0, S6)
          emitter.call("Citrine_PointerFree")
          emitter.addiu(V0, S1, SPU_SFX_HANDLE_TAG + 1) # 0x4001..0x4040
          emitter.j("lsnd_ret")
          emitter.nop

          emitter.label("lsnd_fail")
          emitter.beqz(S6, "lsnd_f_ret")
          emitter.nop
          emitter.move(A0, S6)
          emitter.call("Citrine_PointerFree")
          emitter.label("lsnd_f_ret")
          emitter.move(V0, ZERO)

          emitter.label("lsnd_ret")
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
        when "Citrine_UnloadSound"
          # A0 = handle (0x4001..0x4040) -> V0 = 1/0
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)

          emitter.addiu(T0, A0, -(SPU_SFX_HANDLE_TAG + 1))
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "usnd_fail")
          emitter.nop

          emitter.sll(T0, T0, 4)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xCC00)
          emitter.addu(T2, T1, T2)
          emitter.addu(S0, T2, T0)
          emitter.lw(T3, 0, S0) # spu_addr
          emitter.beqz(T3, "usnd_fail")
          emitter.nop

          emitter.lbu(A0, 10, S0) # last_voice
          emitter.blez(A0, "usnd_reclaim")
          emitter.nop
          emitter.move(A1, ZERO) # stop
          emitter.move(A2, ZERO)
          emitter.move(A3, ZERO)
          emitter.sw(ZERO, 16, SP)
          emitter.sw(ZERO, 20, SP)
          emitter.call("Citrine_SpuVoiceControl")

          emitter.label("usnd_reclaim")
          emitter.lui(T1, PERIPH_UPPER)
          emitter.sw(ZERO, 0, S0)
          emitter.sw(ZERO, 4, S0)
          emitter.sw(ZERO, 8, S0)
          emitter.sw(ZERO, 12, S0)

          # Recompute spu_sfx_next_addr as max(SPU_SFX_POOL_BASE, max(spu_addr + aligned_size))
          # across all 64 slots so FIFO or arbitrary-order room sound unloading reclaims 100%
          # of transient room SPU2 RAM even while persistent boot sounds remain resident!
          emitter.li(T6, SPU_SFX_POOL_BASE)
          emitter.li(T2, 0xCC00)
          emitter.addu(T2, T1, T2)
          emitter.ori(T3, ZERO, 64)
          emitter.label("usnd_max_scan")
          emitter.blez(T3, "usnd_store_max")
          emitter.nop
          emitter.lw(T4, 0, T2)
          emitter.beqz(T4, "usnd_max_next")
          emitter.nop
          emitter.lw(T5, 4, T2)
          emitter.addu(T4, T4, T5)
          emitter.sltu(T7, T6, T4)
          emitter.beqz(T7, "usnd_max_next")
          emitter.nop
          emitter.move(T6, T4)
          emitter.label("usnd_max_next")
          emitter.addiu(T2, T2, 16)
          emitter.addiu(T3, T3, -1)
          emitter.j("usnd_max_scan")
          emitter.nop
          emitter.label("usnd_store_max")
          emitter.sw(T6, 0x0130, T1)

          emitter.label("usnd_ok")
          emitter.ori(V0, ZERO, 1)
          emitter.j("usnd_ret")
          emitter.nop
          emitter.label("usnd_fail")
          emitter.move(V0, ZERO)
          emitter.label("usnd_ret")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_AudioGetFreeMemory"
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(T1, 0x0130, T0)
          emitter.bnez(T1, "agfm_calc")
          emitter.nop
          emitter.li(T1, SPU_SFX_POOL_BASE)
          emitter.label("agfm_calc")
          emitter.li(V0, SPU_SFX_POOL_LIMIT)
          emitter.subu(V0, V0, T1)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_PlaySound", "Citrine_PlayCDDA"
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP)
          emitter.sw(S1, 52, SP)
          emitter.sw(S2, 48, SP)

          # 1. Check if A0 is a dynamic SPU2 .vag SFX handle (0x4001..0x4040)
          emitter.addiu(T0, A0, -(SPU_SFX_HANDLE_TAG + 1))
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "psnd_chk_str")
          emitter.nop

          emitter.sll(T0, T0, 4)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xCC00)
          emitter.addu(T2, T1, T2)
          emitter.addu(S0, T2, T0)
          emitter.lw(A2, 0, S0) # spu_addr
          emitter.beqz(A2, "psnd_fail")
          emitter.nop

          # Pick round-robin Voice 2..21 (20 polyphonic SFX voices!)
          emitter.lw(T3, 0x0134, T1)
          emitter.addiu(T4, T3, 1)
          emitter.sw(T4, 0x0134, T1)
          emitter.ori(T5, ZERO, 20)
          emitter.divu(T3, T5)
          emitter.mfhi(A0)
          emitter.addiu(A0, A0, 2) # voice 2..21
          emitter.sb(A0, 10, S0)   # remember last_voice (u8 at +10, preserving cur_vol at +11!)

          emitter.ori(A1, ZERO, 1) # op = PLAY
          emitter.move(A3, ZERO)
          emitter.lhu(T6, 14, S0) # is_loop
          emitter.beqz(T6, "psnd_loop_rdy")
          emitter.nop
          emitter.move(A3, A2) # loop_addr = spu_addr
          emitter.label("psnd_loop_rdy")
          emitter.lhu(T6, 8, S0) # cur_pitch_reg
          emitter.sw(T6, 16, SP)
          emitter.lbu(T6, 11, S0) # cur_vol (0..255) -> 0..0x3FFF
          emitter.sll(T7, T6, 6)
          emitter.srl(T8, T6, 2)
          emitter.or_(T6, T7, T8)
          emitter.sw(T6, 20, SP)
          emitter.call("Citrine_SpuVoiceControl")
          emitter.j("psnd_ret")
          emitter.nop

          # 2. Check if A0 >= 0x00100000 (String pointer: "track01.cas" or arbitrary VFS .cas path!)
          emitter.label("psnd_chk_str")
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "cdda_idx_check")
          emitter.nop
          emitter.move(S0, A0)

          # Check legacy "trackXX.cas" pattern ('t','r','a','c','k' + 2 digits at +5, +6)
          emitter.lbu(T0, 0, S0); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x74); emitter.bne(T0, T1, "psnd_vfs_cas"); emitter.nop
          emitter.lbu(T0, 1, S0); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x72); emitter.bne(T0, T1, "psnd_vfs_cas"); emitter.nop
          emitter.lbu(T2, 5, S0); emitter.addiu(T2, T2, -0x30); emitter.sltiu(T4, T2, 10); emitter.beqz(T4, "psnd_vfs_cas"); emitter.nop
          emitter.lbu(T3, 6, S0); emitter.addiu(T3, T3, -0x30); emitter.sltiu(T4, T3, 10); emitter.beqz(T4, "psnd_vfs_cas"); emitter.nop
          emitter.li(T4, 10)
          emitter.mult(T2, T4)
          emitter.mflo(T2)
          emitter.addu(A0, T2, T3)
          emitter.addiu(A0, A0, -1)
          emitter.bgez(A0, "cdda_map_track")
          emitter.nop
          emitter.move(A0, ZERO)
          emitter.j("cdda_map_track")
          emitter.nop

          # Arbitrary path .cas streaming via VFS + CasHeader!
          emitter.label("psnd_vfs_cas")
          emitter.move(A0, S0)
          emitter.call("cio_vfs_resolve")
          emitter.beqz(V0, "psnd_fail")
          emitter.nop
          emitter.move(S1, V0) # disc_lba
          emitter.move(S2, V1) # byte_size

          # Read 32B CAS\1 header at disc_lba into SP + 16..47
          emitter.move(A0, S1)
          emitter.move(A1, ZERO)
          emitter.addiu(A2, SP, 16)
          emitter.ori(A3, ZERO, 32)
          emitter.call("cio_cdvd_read_bytes")
          emitter.slti(T0, V0, 16)
          emitter.bnez(T0, "psnd_fail")
          emitter.nop

          emitter.lhu(A2, 28, SP) # pitch_reg at CasHeader +12 (16 + 12 = 28(SP))
          emitter.addiu(T1, S2, -2048)
          emitter.bgtz(T1, "psnd_cas_sz_ok")
          emitter.nop
          emitter.ori(T1, ZERO, 32768)
          emitter.label("psnd_cas_sz_ok")
          emitter.li(T2, 16383)
          emitter.addu(T1, T1, T2)
          emitter.srl(A1, T1, 14)  # num_banks = ceil(adpcm_bytes / 16384) (CasConfig 8-sector 16 KB banks!)
          emitter.addiu(A0, S1, 1) # ADPCM starts at disc_lba + 1!
          emitter.call("Citrine_AudioPlayLbaStream")
          emitter.j("psnd_ret")
          emitter.nop

          emitter.label("cdda_idx_check")
          emitter.ori(T0, ZERO, 0x0100)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "cdda_play_entry")
          emitter.nop

          emitter.label("cdda_map_track")
          emitter.andi(A0, A0, 0xFF)
          emitter.ori(A0, A0, 0x0100)

          emitter.label("cdda_play_entry")
          emitter.call("Citrine_SendSoundCmd")
          emitter.ori(V0, ZERO, 1)
          emitter.j("psnd_ret")
          emitter.nop

          emitter.label("psnd_fail")
          emitter.move(V0, ZERO)
          emitter.label("psnd_ret")
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_StopSound"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)

          emitter.addiu(T0, A0, -(SPU_SFX_HANDLE_TAG + 1))
          emitter.sltiu(T1, T0, 64)
          emitter.beqz(T1, "stsnd_stream")
          emitter.nop

          emitter.sll(T0, T0, 4)
          emitter.lui(T1, PERIPH_UPPER)
          emitter.li(T2, 0xCC00)
          emitter.addu(T2, T1, T2)
          emitter.addu(T0, T2, T0)
          emitter.lbu(A0, 10, T0) # last_voice
          emitter.blez(A0, "stsnd_done")
          emitter.nop
          emitter.sb(ZERO, 10, T0)
          emitter.move(A1, ZERO)
          emitter.move(A2, ZERO)
          emitter.move(A3, ZERO)
          emitter.sw(ZERO, 16, SP)
          emitter.sw(ZERO, 20, SP)
          emitter.call("Citrine_SpuVoiceControl")
          emitter.j("stsnd_done")
          emitter.nop

          emitter.label("stsnd_stream")
          emitter.move(A0, ZERO)
          emitter.call("Citrine_SendSoundCmd")
          emitter.label("stsnd_done")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StopCDDA"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.move(A0, ZERO)
          emitter.call("Citrine_SendSoundCmd")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_GetCDDAStatus"
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_SetVolume"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(A0, 24, SP)
          emitter.andi(A0, A0, 0xFF)
          emitter.ori(A0, A0, 0x1000) # cmd 0x1000 | vol
          emitter.call("Citrine_SendSoundCmd")
          emitter.lw(V0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_AudioSeekStream"
          # A0 = seconds (Int32 or IEEE-754 Float32) or pre-encoded bank cmd (0x00020000..0x0002FFFF)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(A0, 24, SP)

          # Check if A0 is already a pre-encoded 0x0002XXXX bank seek command: (A0 >> 16) == 2
          emitter.srl(T0, A0, 16)
          emitter.ori(T1, ZERO, 2)
          emitter.beq(T0, T1, "seek_play_entry")
          emitter.nop

          # Detect IEEE-754 normalized Float32: (A0 & 0x7FFFFFFF) >= 0x00800000
          emitter.lui(T0, 0x7FFF)
          emitter.ori(T0, T0, 0xFFFF)
          emitter.and_(T1, A0, T0)
          emitter.lui(T2, 0x0080)
          emitter.sltu(T4, T1, T2)
          emitter.beqz(T4, "seek_from_f32")
          emitter.nop

          # Integer seconds -> milliseconds in T3 (clamping negative to 0)
          emitter.blez(A0, "seek_zero_ms")
          emitter.nop
          emitter.li(T2, 1000)
          emitter.mult(A0, T2)
          emitter.mflo(T3)
          emitter.j("seek_calc_bank")
          emitter.nop

          emitter.label("seek_from_f32")
          emitter.bltz(A0, "seek_zero_ms")
          emitter.nop
          emitter.mtc1(A0, F1)
          emitter.li(T2, 0x447A0000_u32) # 1000.0_f32
          emitter.mtc1(T2, F2)
          emitter.mul_s(F1, F1, F2)
          emitter.cvt_w_s(F1, F1)
          emitter.mfc1(T3, F1)
          emitter.bgez(T3, "seek_calc_bank")
          emitter.nop

          emitter.label("seek_zero_ms")
          emitter.move(T3, ZERO)

          emitter.label("seek_calc_bank")
          seek_bank_dur = profile.try(&.bank_dur_ms) || 1195_u32
          emitter.li(T2, seek_bank_dur.to_i)
          emitter.divu(T3, T2)
          emitter.mflo(T1)
          emitter.andi(T1, T1, 0xFFFF)
          emitter.lui(A0, 0x0002)
          emitter.or_(A0, A0, T1)

          emitter.label("seek_play_entry")
          emitter.call("Citrine_SendSoundCmd")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_PauseStream"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.ori(A0, ZERO, 2)
          emitter.call("Citrine_SendSoundCmd")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_ResumeStream"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.ori(A0, ZERO, 3)
          emitter.call("Citrine_SendSoundCmd")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_CdvdSeekEntropy"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)

          emitter.emit((0x10_u32 << 26) | (16_u32 << 16) | (9_u32 << 11)) # mfc0 S0, Count

          emitter.bnez(A0, "cdvd_seek_has_lba")
          emitter.nop
          emitter.sll(A0, S0, 3)
          emitter.label("cdvd_seek_has_lba")
          emitter.lui(T0, 0x00FF)
          emitter.ori(T0, T0, 0xFFFF)
          emitter.and_(A0, A0, T0)
          emitter.lui(T0, 0x5300)
          emitter.or_(A0, A0, T0)

          emitter.call("Citrine_SendSoundCmd")

          emitter.emit((0x10_u32 << 26) | (17_u32 << 16) | (9_u32 << 11)) # mfc0 S1, Count
          emitter.subu(V0, S1, S0)

          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0xE0, T0)
          emitter.xor_(T1, T1, V0)
          emitter.lui(T2, 0x9E37)
          emitter.ori(T2, T2, 0x79B9)
          emitter.multu(T1, T2)
          emitter.mflo(T1)
          emitter.sw(T1, 0xE0, T0)

          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        else
          return false
        end
        true
      end
    end
  end
end
