module Citrine
  module ISO
    class RuntimeSubroutines
      # Emits shared SIF RPC, Block I/O, Path Router, and Standard MBR + FAT32 + VFAT LFN engine
      private def self.emit_peripheral_internal_helpers(emitter : MipsEmitter)
        # ---------------------------------------------------------------------
        # 1. String literals for IOP module paths
        # ---------------------------------------------------------------------
        emitter.label("str_iop_mcman")
        emitter.emit_string("rom0:MCMAN")
        emitter.label("str_iop_mcserv")
        emitter.emit_string("rom0:MCSERV")
        emitter.label("str_iop_fileio")
        emitter.emit_string("rom0:FILEIO")
        emitter.label("str_iop_libsd")
        emitter.emit_string("rom0:LIBSD")
        emitter.label("str_iop_cio_cd")
        emitter.emit_string("cdrom0:\\CIO.IRX;1")
        emitter.label("str_iop_cio_host")
        emitter.emit_string("host:CIO.IRX")

        # ---------------------------------------------------------------------
        # 2. Helper: cio_flush_dcache (FlushCache(0) = Writeback + Invalidate D-Cache)
        # ---------------------------------------------------------------------
        emitter.label("cio_flush_dcache")
        emitter.move(A0, ZERO)
        emitter.ori(V1, ZERO, 0x64)
        emitter.syscall_inst
        emitter.nop
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 3. Helper: cio_delay_ee (A0 = loop count)
        # ---------------------------------------------------------------------
        emitter.label("cio_delay_ee")
        emitter.blez(A0, "cio_dly_ee_done")
        emitter.nop
        emitter.label("cio_dly_ee_loop")
        emitter.addiu(A0, A0, -1)
        emitter.bgtz(A0, "cio_dly_ee_loop")
        emitter.nop
        emitter.label("cio_dly_ee_done")
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # 4. Helper: cio_sif_load_module (A0 = path_ptr -> V0 = mod_id >= 0)
        # ---------------------------------------------------------------------
        emitter.label("cio_sif_load_module")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(GP, 24, SP)
        emitter.sw(A0, 20, SP)
        emitter.call("cio_flush_dcache")
        emitter.lw(A0, 20, SP)
        emitter.move(A1, ZERO)
        emitter.move(A2, ZERO)
        emitter.li(GP, PAD_PAYLOAD_GP)
        emitter.li(T9, SIF_LOAD_MOD_ADDR)
        emitter.jalr(T9)
        emitter.nop
        emitter.lw(GP, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        # ---------------------------------------------------------------------
        # 5. Helper: cio_sif_bind (A0 = cd_ptr, A1 = sid -> V0 = 1 bound, 0 failed)
        # ---------------------------------------------------------------------
        emitter.label("cio_sif_bind")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(GP, 40, SP)
        emitter.sw(S0, 36, SP)
        emitter.sw(S1, 32, SP)
        emitter.sw(S2, 28, SP)
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.ori(S2, ZERO, 400)
        emitter.label("cio_bind_retry")
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, ZERO)
        emitter.li(GP, PAD_PAYLOAD_GP)
        emitter.li(T9, SIF_BIND_RPC_ADDR)
        emitter.jalr(T9)
        emitter.nop
        emitter.lw(T0, 36, S0) # cd->server
        emitter.bnez(T0, "cio_bind_ok")
        emitter.nop
        emitter.li(A0, 20_000)
        emitter.call("cio_delay_ee")
        emitter.addiu(S2, S2, -1)
        emitter.bgtz(S2, "cio_bind_retry")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.j("cio_bind_ret")
        emitter.nop
        emitter.label("cio_bind_ok")
        emitter.ori(V0, ZERO, 1)
        emitter.label("cio_bind_ret")
        emitter.lw(S2, 28, SP)
        emitter.lw(S1, 32, SP)
        emitter.lw(S0, 36, SP)
        emitter.lw(GP, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # 6. Helper: cio_sif_call
        #    A0 = cd_ptr, A1 = fno, A2 = send_ptr, A3 = ssize,
        #    caller 16(SP) = recv_ptr, caller 20(SP) = rsize
        # ---------------------------------------------------------------------
        emitter.label("cio_sif_call")
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(GP, 56, SP)
        emitter.sw(S0, 52, SP)
        emitter.sw(S1, 48, SP)
        emitter.sw(S2, 44, SP)
        emitter.sw(S3, 40, SP)
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)
        emitter.call("cio_flush_dcache")

        emitter.lw(T0, 80, SP) # caller 16(SP) = recv_ptr
        emitter.lw(T1, 84, SP) # caller 20(SP) = rsize
        emitter.sw(S3, 16, SP) # ssize
        emitter.sw(T0, 20, SP) # recv_ptr
        emitter.sw(T1, 24, SP) # rsize
        emitter.sw(ZERO, 28, SP)
        emitter.sw(ZERO, 32, SP)
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, ZERO)
        emitter.move(A3, S2)
        emitter.li(GP, PAD_PAYLOAD_GP)
        emitter.li(T9, SIF_CALL_RPC_ADDR)
        emitter.jalr(T9)
        emitter.nop
        emitter.lw(GP, 56, SP)
        emitter.call("cio_flush_dcache")
        emitter.lw(S3, 40, SP)
        emitter.lw(S2, 44, SP)
        emitter.lw(S1, 48, SP)
        emitter.lw(S0, 52, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 64)

        # ---------------------------------------------------------------------
        # 7. Service Initializers: cio_ensure_fileio, cio_ensure_mc, cio_ensure_cio
        # ---------------------------------------------------------------------
        emitter.label("cio_ensure_fileio")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(V0, 0x00, S0)
        emitter.bnez(V0, "ens_fio_ret")
        emitter.nop
        emitter.addiu(A0, S0, 0x0200)
        emitter.li(A1, 0x80000001_u32)
        emitter.call("cio_sif_bind")
        emitter.bnez(V0, "ens_fio_mark")
        emitter.nop
        emitter.la(A0, "str_iop_fileio")
        emitter.call("cio_sif_load_module")
        emitter.addiu(A0, S0, 0x0200)
        emitter.li(A1, 0x80000001_u32)
        emitter.call("cio_sif_bind")
        emitter.beqz(V0, "ens_fio_ret")
        emitter.nop
        emitter.label("ens_fio_mark")
        emitter.ori(V0, ZERO, 1)
        emitter.sw(V0, 0x00, S0)
        emitter.label("ens_fio_ret")
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        emitter.label("cio_ensure_mc")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(V0, 0x04, S0)
        emitter.bnez(V0, "ens_mc_ret")
        emitter.nop
        emitter.call("cio_ensure_fileio")
        emitter.la(A0, "str_iop_mcman")
        emitter.call("cio_sif_load_module")
        emitter.la(A0, "str_iop_mcserv")
        emitter.call("cio_sif_load_module")
        emitter.addiu(A0, S0, 0x0240)
        emitter.li(A1, 0x80000400_u32)
        emitter.call("cio_sif_bind")
        emitter.beqz(V0, "ens_mc_ret")
        emitter.nop
        # mcInit (fno = 0x70): send[0]=0, send[4]=-217
        emitter.addiu(T0, S0, 0x0600)
        emitter.sw(ZERO, 0, T0)
        emitter.addiu(T1, ZERO, -217)
        emitter.sw(T1, 16, T0)
        emitter.addiu(A0, S0, 0x0240)
        emitter.ori(A1, ZERO, 0x70)
        emitter.move(A2, T0)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(T0, 16, SP)
        emitter.ori(T2, ZERO, 16)
        emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.ori(V0, ZERO, 1)
        emitter.sw(V0, 0x04, S0)
        emitter.label("ens_mc_ret")
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        emitter.label("cio_ensure_cio")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(V0, 0x08, S0)
        emitter.bnez(V0, "ens_cio_ret")
        emitter.nop
        emitter.la(A0, "str_iop_libsd")
        emitter.call("cio_sif_load_module")
        emitter.la(A0, "str_iop_cio_cd")
        emitter.call("cio_sif_load_module")
        emitter.bgez(V0, "ens_cio_bind")
        emitter.nop
        emitter.la(A0, "str_iop_cio_host")
        emitter.call("cio_sif_load_module")
        emitter.label("ens_cio_bind")
        emitter.addiu(A0, S0, 0x0280)
        emitter.li(A1, CitrineIoIrxBuilder::RPC_SERVER_ID)
        emitter.call("cio_sif_bind")
        emitter.beqz(V0, "ens_cio_ret")
        emitter.nop
        emitter.ori(V0, ZERO, 1)
        emitter.sw(V0, 0x08, S0)
        emitter.label("ens_cio_ret")
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        # ---------------------------------------------------------------------
        # 8. Helper: cio_run_probe (populates 0x002B0010..0x002B002B once)
        # ---------------------------------------------------------------------
        emitter.label("cio_run_probe")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(T0, 0x0C, S0)
        emitter.bnez(T0, "cprobe_done")
        emitter.nop
        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "cprobe_done")
        emitter.nop
        emitter.addiu(T1, S0, 0x0600)
        emitter.addiu(A0, S0, 0x0280)
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_PROBE)
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP)
        emitter.ori(T2, ZERO, 32)
        emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.addiu(T1, S0, 0x0600)
        emitter.lw(T2, 0, T1); emitter.sw(T2, 0x10, S0)
        emitter.lw(T2, 4, T1); emitter.sw(T2, 0x14, S0)
        emitter.lw(T2, 8, T1); emitter.sw(T2, 0x18, S0)
        emitter.lw(T2, 12, T1); emitter.sw(T2, 0x1C, S0)
        emitter.lw(T2, 16, T1); emitter.sw(T2, 0x20, S0)
        emitter.lw(T2, 20, T1); emitter.sw(T2, 0x24, S0)
        emitter.lw(T2, 24, T1); emitter.sw(T2, 0x28, S0)
        emitter.lw(T2, 28, T1); emitter.sw(T2, 0x2C, S0)
        # Copy MAC bytes into Net config at 0xB0..0xB5 as well
        emitter.lw(T2, 8, T1); emitter.sw(T2, 0xB0, S0)
        emitter.lhu(T2, 12, T1); emitter.sh(T2, 0xB4, S0)
        emitter.ori(T0, ZERO, 1)
        emitter.sw(T0, 0x0C, S0)
        emitter.label("cprobe_done")
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # 9. Helper: cio_alloc_string_slice (A0 = src_bytes, A1 = len -> V0 = String)
        # ---------------------------------------------------------------------
        emitter.label("cio_alloc_string_slice")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(S1, 20, SP)
        emitter.move(S0, A0)
        emitter.bgez(A1, "cas_len_pos")
        emitter.nop
        emitter.move(A1, ZERO)
        emitter.label("cas_len_pos")
        emitter.move(S1, A1)
        emitter.addiu(A0, S1, 1)
        emitter.call("Citrine_StringAlloc")
        emitter.move(T0, S0)
        emitter.move(T1, V0)
        emitter.move(T2, S1)
        emitter.label("cas_cp_loop")
        emitter.blez(T2, "cas_cp_done")
        emitter.nop
        emitter.lbu(T3, 0, T0)
        emitter.sb(T3, 0, T1)
        emitter.addiu(T0, T0, 1)
        emitter.addiu(T1, T1, 1)
        emitter.addiu(T2, T2, -1)
        emitter.j("cas_cp_loop")
        emitter.nop
        emitter.label("cas_cp_done")
        emitter.sb(ZERO, 0, T1)
        emitter.lw(S1, 20, SP)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        # ---------------------------------------------------------------------
        # 10. Helper: cio_single_sector_io
        #     A0 = dev_id (0=ATA, 1=USB), A1 = lba, A2 = buf_512_ptr, A3 = is_write (0/1)
        #     Returns V0 = 1 on success, 0 on error
        # ---------------------------------------------------------------------
        emitter.label("cio_single_sector_io")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)

        emitter.call("cio_run_probe")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0x10, T0) # probe flags
        emitter.bnez(S0, "ssio_chk_usb")
        emitter.nop
        emitter.andi(T1, T1, 0x01) # hdd_present?
        emitter.beqz(T1, "ssio_fail")
        emitter.nop
        emitter.j("ssio_prep")
        emitter.nop
        emitter.label("ssio_chk_usb")
        emitter.andi(T1, T1, 0x20) # usb_msc_present?
        emitter.beqz(T1, "ssio_fail")
        emitter.nop

        emitter.label("ssio_prep")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600) # rpc_buf
        emitter.sw(S1, 0, T1)         # lba
        emitter.ori(T2, ZERO, 1)
        emitter.sw(T2, 4, T1) # count = 1

        emitter.beqz(S3, "ssio_cmd_rd")
        emitter.nop
        # Copy 512 bytes from S2 -> rpc_buf + 0x40
        emitter.addiu(T3, T1, 0x40)
        emitter.move(T4, S2)
        emitter.ori(T5, ZERO, 512)
        emitter.label("ssio_wr_cp")
        emitter.lbu(T6, 0, T4)
        emitter.sb(T6, 0, T3)
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(T5, T5, -1)
        emitter.bgtz(T5, "ssio_wr_cp")
        emitter.nop
        emitter.bnez(S0, "ssio_cmd_usb_wr")
        emitter.nop
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_ATA_WRITE)
        emitter.j("ssio_do_rpc")
        emitter.nop
        emitter.label("ssio_cmd_usb_wr")
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_USB_MSC_WRITE)
        emitter.j("ssio_do_rpc")
        emitter.nop

        emitter.label("ssio_cmd_rd")
        emitter.bnez(S0, "ssio_cmd_usb_rd")
        emitter.nop
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_ATA_READ)
        emitter.j("ssio_do_rpc")
        emitter.nop
        emitter.label("ssio_cmd_usb_rd")
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_USB_MSC_READ)

        emitter.label("ssio_do_rpc")
        emitter.addiu(A0, T0, 0x0280) # cd_cio
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 576) # 64 + 512
        emitter.sw(T1, 16, SP)
        emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T2, 0x0600, T0) # status == 0 on success
        emitter.bnez(T2, "ssio_fail")
        emitter.nop
        emitter.bnez(S3, "ssio_ok")
        emitter.nop
        # Copy 512 bytes from rpc_buf + 0x40 -> S2
        emitter.addiu(T3, T0, 0x0640)
        emitter.move(T4, S2)
        emitter.ori(T5, ZERO, 512)
        emitter.label("ssio_rd_cp")
        emitter.lbu(T6, 0, T3)
        emitter.sb(T6, 0, T4)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T5, T5, -1)
        emitter.bgtz(T5, "ssio_rd_cp")
        emitter.nop

        emitter.label("ssio_ok")
        emitter.ori(V0, ZERO, 1)
        emitter.j("ssio_ret")
        emitter.nop
        emitter.label("ssio_fail")
        emitter.move(V0, ZERO)
        emitter.label("ssio_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # 11. Helper: cio_block_io_loop
        #     A0 = dev_id, A1 = lba, A2 = count, A3 = buf_ptr, caller 16(SP) = is_write
        # ---------------------------------------------------------------------
        emitter.label("cio_block_io_loop")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)
        emitter.sw(S4, 24, SP)
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)
        emitter.lw(S4, 64, SP) # caller 16(SP)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, S3, T0)
        emitter.bnez(T0, "biol_fail")
        emitter.nop
        emitter.blez(S2, "biol_fail")
        emitter.nop
        emitter.label("biol_sec")
        emitter.blez(S2, "biol_ok")
        emitter.nop
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S3)
        emitter.move(A3, S4)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "biol_fail")
        emitter.nop
        emitter.addiu(S1, S1, 1)
        emitter.addiu(S2, S2, -1)
        emitter.addiu(S3, S3, 512)
        emitter.j("biol_sec")
        emitter.nop
        emitter.label("biol_ok")
        emitter.ori(V0, ZERO, 1)
        emitter.j("biol_ret")
        emitter.nop
        emitter.label("biol_fail")
        emitter.move(V0, ZERO)
        emitter.label("biol_ret")
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # 12. Helper: cio_classify_path (A0 = path_str -> V0 = kind, V1 = norm_ptr)
        #     Kinds: 0=invalid, 1=FILEIO(cdrom0/host), 2=MC(mc0/mc1), 3=FAT32(hdd0), 4=FAT32(mass)
        # ---------------------------------------------------------------------
        emitter.label("cio_classify_path")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(S1, 20, SP)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, A0, T0)
        emitter.bnez(T0, "cpath_inv")
        emitter.nop
        emitter.move(S0, A0)
        emitter.lui(S1, PERIPH_UPPER)

        # Scan for ':' in first 12 chars
        emitter.move(T0, ZERO)
        emitter.label("cpath_colon_scan")
        emitter.sltiu(T1, T0, 12)
        emitter.beqz(T1, "cpath_bare")
        emitter.nop
        emitter.addu(T2, S0, T0)
        emitter.lbu(T3, 0, T2)
        emitter.beqz(T3, "cpath_bare")
        emitter.nop
        emitter.ori(T4, ZERO, 0x3A) # ':'
        emitter.beq(T3, T4, "cpath_has_colon")
        emitter.nop
        emitter.addiu(T0, T0, 1)
        emitter.j("cpath_colon_scan")
        emitter.nop

        emitter.label("cpath_has_colon")
        # T0 = index of ':', T2 = ptr to ':'
        # Lowercase first char S0[0] into T5
        emitter.lbu(T5, 0, S0)
        emitter.ori(T5, T5, 0x20)
        emitter.lbu(T6, 1, S0)
        emitter.ori(T6, T6, 0x20)

        # Check "hdd..." ('h', 'd') -> kind 3
        emitter.ori(T7, ZERO, 0x68) # 'h'
        emitter.bne(T5, T7, "cpath_chk_mass")
        emitter.nop
        emitter.ori(T7, ZERO, 0x64) # 'd'
        emitter.bne(T6, T7, "cpath_chk_host")
        emitter.nop
        emitter.ori(V0, ZERO, 3)
        emitter.j("cpath_copy_fat_sub")
        emitter.nop

        # Check "host:" ('h', 'o') -> kind 1
        emitter.label("cpath_chk_host")
        emitter.call("cio_ensure_fileio")
        emitter.addiu(V1, S1, 0x03C0)
        emitter.ori(T3, ZERO, 0x68); emitter.sb(T3, 0, V1)
        emitter.ori(T3, ZERO, 0x6F); emitter.sb(T3, 1, V1)
        emitter.ori(T3, ZERO, 0x73); emitter.sb(T3, 2, V1)
        emitter.ori(T3, ZERO, 0x74); emitter.sb(T3, 3, V1)
        emitter.ori(T3, ZERO, 0x3A); emitter.sb(T3, 4, V1)
        # Re-find ':' in S0
        emitter.move(T2, S0)
        emitter.label("cpath_host_fc")
        emitter.lbu(T3, 0, T2)
        emitter.ori(T4, ZERO, 0x3A)
        emitter.addiu(T2, T2, 1)
        emitter.bne(T3, T4, "cpath_host_fc")
        emitter.nop
        # Skip single leading '/' if not drive path
        emitter.lbu(T3, 0, T2)
        emitter.ori(T4, ZERO, 0x2F)
        emitter.bne(T3, T4, "cpath_host_cp")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.label("cpath_host_cp")
        emitter.addiu(T4, V1, 5)
        emitter.label("cpath_host_cpl")
        emitter.lbu(T3, 0, T2)
        emitter.sb(T3, 0, T4)
        emitter.beqz(T3, "cpath_host_done")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T4, T4, 1)
        emitter.j("cpath_host_cpl")
        emitter.nop
        emitter.label("cpath_host_done")
        emitter.ori(V0, ZERO, 1)
        emitter.j("cpath_ret")
        emitter.nop

        # Check "mass..." or "usb..." -> kind 4, "mc0:"/"mc1:" -> kind 2
        emitter.label("cpath_chk_mass")
        emitter.ori(T7, ZERO, 0x75) # 'u' (usb:)
        emitter.beq(T5, T7, "cpath_is_mass")
        emitter.nop
        emitter.ori(T7, ZERO, 0x6D) # 'm'
        emitter.bne(T5, T7, "cpath_chk_cdrom")
        emitter.nop
        emitter.ori(T7, ZERO, 0x61) # 'a' (mass:)
        emitter.beq(T6, T7, "cpath_is_mass")
        emitter.nop
        emitter.ori(T7, ZERO, 0x63) # 'c' (mc0:/mc1:)
        emitter.bne(T6, T7, "cpath_inv")
        emitter.nop

        # "mc0:" or "mc1:"
        emitter.call("cio_ensure_mc")
        emitter.lbu(T3, 2, S0)
        emitter.andi(T4, T3, 1) # port 0 or 1
        emitter.sw(T4, 0x5C, S1)
        emitter.addiu(V1, S1, 0x03C0)
        emitter.ori(T5, ZERO, 0x6D); emitter.sb(T5, 0, V1)
        emitter.ori(T5, ZERO, 0x63); emitter.sb(T5, 1, V1)
        emitter.addiu(T5, T4, 0x30); emitter.sb(T5, 2, V1)
        emitter.ori(T5, ZERO, 0x3A); emitter.sb(T5, 3, V1)
        emitter.ori(T5, ZERO, 0x2F); emitter.sb(T5, 4, V1)
        emitter.addiu(T2, S0, 4)
        emitter.lbu(T5, 0, T2)
        emitter.ori(T6, ZERO, 0x2F)
        emitter.beq(T5, T6, "cpath_mc_skip_sl")
        emitter.nop
        emitter.ori(T6, ZERO, 0x5C)
        emitter.bne(T5, T6, "cpath_mc_cp_start")
        emitter.nop
        emitter.label("cpath_mc_skip_sl")
        emitter.addiu(T2, T2, 1)
        emitter.label("cpath_mc_cp_start")
        emitter.addiu(T4, V1, 5)
        emitter.label("cpath_mc_cp")
        emitter.lbu(T5, 0, T2)
        emitter.ori(T6, ZERO, 0x5C)
        emitter.bne(T5, T6, "cpath_mc_st")
        emitter.nop
        emitter.ori(T5, ZERO, 0x2F)
        emitter.label("cpath_mc_st")
        emitter.sb(T5, 0, T4)
        emitter.beqz(T5, "cpath_mc_done")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T4, T4, 1)
        emitter.j("cpath_mc_cp")
        emitter.nop
        emitter.label("cpath_mc_done")
        emitter.ori(V0, ZERO, 2)
        emitter.j("cpath_ret")
        emitter.nop

        emitter.label("cpath_is_mass")
        emitter.ori(V0, ZERO, 4)
        emitter.label("cpath_copy_fat_sub")
        # Copy sub-path after ':' into 0x03C0 (converting '\' -> '/', trimming leading '/')
        emitter.addiu(V1, S1, 0x03C0)
        emitter.addiu(T2, T2, 1) # right after ':'
        emitter.label("cpath_fat_trim")
        emitter.lbu(T3, 0, T2)
        emitter.ori(T4, ZERO, 0x2F)
        emitter.beq(T3, T4, "cpath_fat_adv")
        emitter.nop
        emitter.ori(T4, ZERO, 0x5C)
        emitter.bne(T3, T4, "cpath_fat_cp_init")
        emitter.nop
        emitter.label("cpath_fat_adv")
        emitter.addiu(T2, T2, 1)
        emitter.j("cpath_fat_trim")
        emitter.nop
        emitter.label("cpath_fat_cp_init")
        emitter.move(T4, V1)
        emitter.label("cpath_fat_cp")
        emitter.lbu(T3, 0, T2)
        emitter.ori(T5, ZERO, 0x5C)
        emitter.bne(T3, T5, "cpath_fat_st")
        emitter.nop
        emitter.ori(T3, ZERO, 0x2F)
        emitter.label("cpath_fat_st")
        emitter.sb(T3, 0, T4)
        emitter.beqz(T3, "cpath_ret")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T4, T4, 1)
        emitter.j("cpath_fat_cp")
        emitter.nop

        # Check "cdrom0:", "cdrom:", "pak:", "vfs:" -> kind 1
        emitter.label("cpath_chk_cdrom")
        emitter.ori(T7, ZERO, 0x70) # 'p' (pak:)
        emitter.beq(T5, T7, "cpath_is_cd_or_vfs")
        emitter.nop
        emitter.ori(T7, ZERO, 0x76) # 'v' (vfs:)
        emitter.beq(T5, T7, "cpath_is_cd_or_vfs")
        emitter.nop
        emitter.ori(T7, ZERO, 0x63) # 'c' (cdrom0:)
        emitter.bne(T5, T7, "cpath_inv")
        emitter.nop
        emitter.label("cpath_is_cd_or_vfs")
        emitter.call("cio_ensure_fileio")
        emitter.addiu(V1, S1, 0x03C0)
        emitter.ori(T3, ZERO, 0x63); emitter.sb(T3, 0, V1)
        emitter.ori(T3, ZERO, 0x64); emitter.sb(T3, 1, V1)
        emitter.ori(T3, ZERO, 0x72); emitter.sb(T3, 2, V1)
        emitter.ori(T3, ZERO, 0x6F); emitter.sb(T3, 3, V1)
        emitter.ori(T3, ZERO, 0x6D); emitter.sb(T3, 4, V1)
        emitter.ori(T3, ZERO, 0x30); emitter.sb(T3, 5, V1)
        emitter.ori(T3, ZERO, 0x3A); emitter.sb(T3, 6, V1)
        emitter.ori(T3, ZERO, 0x5C); emitter.sb(T3, 7, V1)
        emitter.move(T2, S0)
        emitter.label("cpath_cd_fc")
        emitter.lbu(T3, 0, T2)
        emitter.ori(T4, ZERO, 0x3A)
        emitter.addiu(T2, T2, 1)
        emitter.bne(T3, T4, "cpath_cd_fc")
        emitter.nop
        emitter.lbu(T3, 0, T2)
        emitter.ori(T4, ZERO, 0x2F)
        emitter.beq(T3, T4, "cpath_cd_sk")
        emitter.nop
        emitter.ori(T4, ZERO, 0x5C)
        emitter.bne(T3, T4, "cpath_cd_cp0")
        emitter.nop
        emitter.label("cpath_cd_sk")
        emitter.addiu(T2, T2, 1)
        emitter.label("cpath_cd_cp0")
        emitter.addiu(T4, V1, 8)
        emitter.move(T8, ZERO) # has_semi = 0
        emitter.label("cpath_cd_cp")
        emitter.lbu(T3, 0, T2)
        emitter.beqz(T3, "cpath_cd_fin")
        emitter.nop
        emitter.ori(T5, ZERO, 0x2F)
        emitter.bne(T3, T5, "cpath_cd_chk_low")
        emitter.nop
        emitter.ori(T3, ZERO, 0x5C)
        emitter.label("cpath_cd_chk_low")
        emitter.addiu(T5, T3, -0x61)
        emitter.sltiu(T6, T5, 26)
        emitter.beqz(T6, "cpath_cd_chk_semi")
        emitter.nop
        emitter.addiu(T3, T3, -0x20)
        emitter.label("cpath_cd_chk_semi")
        emitter.ori(T5, ZERO, 0x3B) # ';'
        emitter.bne(T3, T5, "cpath_cd_st")
        emitter.nop
        emitter.ori(T8, ZERO, 1)
        emitter.label("cpath_cd_st")
        emitter.sb(T3, 0, T4)
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T4, T4, 1)
        emitter.j("cpath_cd_cp")
        emitter.nop
        emitter.label("cpath_cd_fin")
        emitter.bnez(T8, "cpath_cd_nul")
        emitter.nop
        emitter.addiu(T5, V1, 8)
        emitter.beq(T4, T5, "cpath_cd_nul")
        emitter.nop
        emitter.ori(T3, ZERO, 0x3B); emitter.sb(T3, 0, T4)
        emitter.ori(T3, ZERO, 0x31); emitter.sb(T3, 1, T4)
        emitter.addiu(T4, T4, 2)
        emitter.label("cpath_cd_nul")
        emitter.sb(ZERO, 0, T4)
        emitter.ori(V0, ZERO, 1)
        emitter.j("cpath_ret")
        emitter.nop

        # Bare path -> "host:<path>"
        emitter.label("cpath_bare")
        emitter.call("cio_ensure_fileio")
        emitter.addiu(V1, S1, 0x03C0)
        emitter.ori(T3, ZERO, 0x68); emitter.sb(T3, 0, V1)
        emitter.ori(T3, ZERO, 0x6F); emitter.sb(T3, 1, V1)
        emitter.ori(T3, ZERO, 0x73); emitter.sb(T3, 2, V1)
        emitter.ori(T3, ZERO, 0x74); emitter.sb(T3, 3, V1)
        emitter.ori(T3, ZERO, 0x3A); emitter.sb(T3, 4, V1)
        emitter.move(T2, S0)
        emitter.addiu(T4, V1, 5)
        emitter.label("cpath_bare_cp")
        emitter.lbu(T3, 0, T2)
        emitter.sb(T3, 0, T4)
        emitter.beqz(T3, "cpath_bare_ok")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T4, T4, 1)
        emitter.j("cpath_bare_cp")
        emitter.nop
        emitter.label("cpath_bare_ok")
        emitter.ori(V0, ZERO, 1)
        emitter.j("cpath_ret")
        emitter.nop

        emitter.label("cpath_inv")
        emitter.move(V0, ZERO)
        emitter.move(V1, ZERO)
        emitter.label("cpath_ret")
        emitter.lw(S1, 20, SP)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        emit_vfs_and_cdvd_helpers(emitter)
        emit_fat32_core_helpers(emitter)
      end

      # -----------------------------------------------------------------------
      # Direct CDVD 2048B Sector I/O, Boot `DISC.TOC` Loader, and Laser-Head-Aware
      # Nearest-Replica VFS Resolver (`min |replica.disc_lba - last_optical_lba|`)
      # -----------------------------------------------------------------------
      private def self.emit_vfs_and_cdvd_helpers(emitter : MipsEmitter)
        # 1. cio_cdvd_read_2sec(A0 = lba, A1 = sector_count 1..2 -> V0 = 1 ok / 0 fail)
        #    Reads 1 or 2 2048B optical sectors into 0x002B0640 and updates vfs_last_optical_lba (0x010C)!
        emitter.label("cio_cdvd_read_2sec")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.move(S1, A0) # lba
        emitter.move(S2, A1) # count 1..2
        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "cd2s_fail")
        emitter.nop
        emitter.lui(S0, PERIPH_UPPER)
        emitter.addiu(T1, S0, 0x0600)
        emitter.sw(S1, 0, T1)
        emitter.sw(S2, 4, T1)
        emitter.addiu(A0, S0, 0x0280) # cd_cio
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_CDVD_READ)
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 64)
        emitter.sw(T1, 16, SP)
        emitter.ori(T2, ZERO, 4160) # 64 + 4096
        emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(T0, 0x0600, S0)
        emitter.bnez(T0, "cd2s_fail")
        emitter.nop
        # Update vfs_last_optical_lba = lba + count
        emitter.addu(T2, S1, S2)
        emitter.sw(T2, 0x010C, S0)
        emitter.ori(V0, ZERO, 1)
        emitter.j("cd2s_ret")
        emitter.nop
        emitter.label("cd2s_fail")
        emitter.move(V0, ZERO)
        emitter.label("cd2s_ret")
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # 1b. cio_cdvd_read_bulk(A0 = lba, A1 = sector_count 1..32, A2 = ee_16b_aligned_dst_ptr -> V0 = 1/0)
        #     Reads up to 32 sectors (64 KB) in ONE sceCdRead and DMAs directly over SIF1 into A2!
        emitter.label("cio_cdvd_read_bulk")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP) # lba
        emitter.sw(S2, 32, SP) # count
        emitter.sw(S3, 28, SP) # dst_ptr
        emitter.move(S1, A0)
        emitter.move(S2, A1)
        emitter.move(S3, A2)
        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "cdblk_fail")
        emitter.nop
        emitter.lui(S0, PERIPH_UPPER)
        emitter.addiu(T1, S0, 0x0600)
        emitter.sw(S1, 0, T1)
        emitter.sw(S2, 4, T1)
        emitter.addiu(A0, S0, 0x0280) # cd_cio
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_CDVD_READ_BULK)
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(S3, 16, SP) # recv_ptr = S3 (16B-aligned EE destination!)
        emitter.sll(T2, S2, 11)
        emitter.sw(T2, 20, SP) # rsize = count * 2048
        emitter.call("cio_sif_call")
        emitter.lui(S0, PERIPH_UPPER)
        emitter.addu(T2, S1, S2)
        emitter.sw(T2, 0x010C, S0) # update vfs_last_optical_lba
        emitter.ori(V0, ZERO, 1)
        emitter.j("cdblk_ret")
        emitter.nop
        emitter.label("cdblk_fail")
        emitter.move(V0, ZERO)
        emitter.label("cdblk_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # 2. cio_cdvd_read_bytes(A0 = base_lba, A1 = byte_offset, A2 = dst_ptr, A3 = byte_count -> V0 = bytes_read)
        #    Streams arbitrary byte slices across 2048B optical sectors with zero size limit!
        emitter.label("cio_cdvd_read_bytes")
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # cur_lba
        emitter.sw(S1, 52, SP) # off_in_sec
        emitter.sw(S2, 48, SP) # dst_ptr
        emitter.sw(S3, 44, SP) # remaining
        emitter.sw(S4, 40, SP) # total_copied
        emitter.sw(S5, 36, SP) # secs_this_iter

        emitter.blez(A3, "cdrb_zero")
        emitter.nop
        emitter.srl(T0, A1, 11)
        emitter.addu(S0, A0, T0)   # cur_lba = base_lba + (byte_offset >> 11)
        emitter.andi(S1, A1, 2047) # off_in_sec = byte_offset & 2047
        emitter.move(S2, A2)
        emitter.move(S3, A3)
        emitter.move(S4, ZERO)

        emitter.label("cdrb_loop")
        emitter.blez(S3, "cdrb_done")
        emitter.nop

        # Fast zero-copy bulk DMA path when sector-aligned (S1 == 0), dst 16B-aligned, and S3 >= 2048!
        emitter.bnez(S1, "cdrb_small")
        emitter.nop
        emitter.andi(T0, S2, 15)
        emitter.bnez(T0, "cdrb_small")
        emitter.nop
        emitter.srl(S5, S3, 11) # full sectors remaining
        emitter.blez(S5, "cdrb_small")
        emitter.nop
        emitter.sltiu(T0, S5, 33)
        emitter.bnez(T0, "cdrb_bulk_go")
        emitter.nop
        emitter.ori(S5, ZERO, 32)
        emitter.label("cdrb_bulk_go")
        emitter.move(A0, S0)
        emitter.move(A1, S5)
        emitter.move(A2, S2)
        emitter.call("cio_cdvd_read_bulk")
        emitter.beqz(V0, "cdrb_done")
        emitter.nop
        emitter.addu(S0, S0, S5)
        emitter.sll(T0, S5, 11)
        emitter.addu(S2, S2, T0)
        emitter.subu(S3, S3, T0)
        emitter.addu(S4, S4, T0)
        emitter.j("cdrb_loop")
        emitter.nop

        emitter.label("cdrb_small")
        # Read 2 sectors (4096B) if S1 + S3 > 2048, else 1 sector (2048B)
        emitter.addu(T0, S1, S3)
        emitter.sltiu(T1, T0, 2049)
        emitter.bnez(T1, "cdrb_1sec")
        emitter.nop
        emitter.ori(S5, ZERO, 2)
        emitter.j("cdrb_do_rd")
        emitter.nop
        emitter.label("cdrb_1sec")
        emitter.ori(S5, ZERO, 1)

        emitter.label("cdrb_do_rd")
        emitter.move(A0, S0)
        emitter.move(A1, S5)
        emitter.call("cio_cdvd_read_2sec")
        emitter.beqz(V0, "cdrb_done")
        emitter.nop

        # avail = (S5 * 2048) - S1; take = min(S3, avail)
        emitter.sll(T0, S5, 11)
        emitter.subu(T0, T0, S1)
        emitter.slt(T1, S3, T0)
        emitter.beqz(T1, "cdrb_take_ok")
        emitter.nop
        emitter.move(T0, S3)
        emitter.label("cdrb_take_ok")
        # Copy T0 bytes from (0x002B0640 + S1) -> S2 (fast word loop when 4B aligned)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T2, T2, 0x0640)
        emitter.addu(T2, T2, S1) # src
        emitter.or_(T3, T2, S2)
        emitter.andi(T3, T3, 3)
        emitter.bnez(T3, "cdrb_bcopy")
        emitter.nop
        emitter.label("cdrb_wcopy")
        emitter.sltiu(T4, T0, 4)
        emitter.bnez(T4, "cdrb_bcopy")
        emitter.nop
        emitter.lw(T5, 0, T2)
        emitter.sw(T5, 0, S2)
        emitter.addiu(T2, T2, 4)
        emitter.addiu(S2, S2, 4)
        emitter.addiu(S3, S3, -4)
        emitter.addiu(S4, S4, 4)
        emitter.addiu(T0, T0, -4)
        emitter.j("cdrb_wcopy")
        emitter.nop

        emitter.label("cdrb_bcopy")
        emitter.blez(T0, "cdrb_adv")
        emitter.nop
        emitter.lbu(T5, 0, T2)
        emitter.sb(T5, 0, S2)
        emitter.addiu(T2, T2, 1)
        emitter.addiu(S2, S2, 1)
        emitter.addiu(S3, S3, -1)
        emitter.addiu(S4, S4, 1)
        emitter.addiu(T0, T0, -1)
        emitter.j("cdrb_bcopy")
        emitter.nop

        emitter.label("cdrb_adv")
        emitter.addu(S0, S0, S5)
        emitter.move(S1, ZERO)
        emitter.j("cdrb_loop")
        emitter.nop

        emitter.label("cdrb_zero")
        emitter.move(S4, ZERO)
        emitter.label("cdrb_done")
        emitter.move(V0, S4)
        emitter.lw(S5, 36, SP)
        emitter.lw(S4, 40, SP)
        emitter.lw(S3, 44, SP)
        emitter.lw(S2, 48, SP)
        emitter.lw(S1, 52, SP)
        emitter.lw(S0, 56, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 64)

        # 3. cio_ensure_disc_toc(-> V0 = toc_ptr or 0)
        #    Reads PVD (LBA 16) + Root Directory sectors to locate "DISC.TOC;1" and caches it on EE heap!
        emitter.label("cio_ensure_disc_toc")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP) # root_lba
        emitter.sw(S2, 32, SP) # root_secs
        emitter.sw(S3, 28, SP) # toc_lba
        emitter.sw(S4, 24, SP) # toc_size

        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(T0, 0x0100, S0)
        emitter.bgtz(T0, "edtoc_cached")
        emitter.nop
        emitter.bltz(T0, "edtoc_none")
        emitter.nop

        # Read PVD at LBA 16
        emitter.ori(A0, ZERO, 16)
        emitter.ori(A1, ZERO, 1)
        emitter.call("cio_cdvd_read_2sec")
        emitter.beqz(V0, "edtoc_mark_none")
        emitter.nop
        emitter.lui(S0, PERIPH_UPPER)
        emitter.addiu(T0, S0, 0x0640)
        # Verify "CD001" ('C'=0x43, 'D'=0x44 at +1, +2)
        emitter.lbu(T1, 1, T0)
        emitter.ori(T2, ZERO, 0x43)
        emitter.bne(T1, T2, "edtoc_mark_none")
        emitter.nop
        # Root Directory Record at PVD + 156: extent_lba at +158 (LE32), data_len at +166 (LE32)
        emitter.lhu(T1, 158, T0)
        emitter.lhu(T2, 160, T0)
        emitter.sll(T2, T2, 16)
        emitter.or_(S1, T1, T2) # root_lba
        emitter.lhu(T3, 166, T0)
        emitter.lhu(T4, 168, T0)
        emitter.sll(T4, T4, 16)
        emitter.or_(S2, T3, T4)
        emitter.addiu(S2, S2, 2047)
        emitter.srl(S2, S2, 11) # root_secs = (root_len + 2047) >> 11 (handles unpadded DVD root dirs < 2048B!)

        emitter.label("edtoc_sec_loop")
        emitter.blez(S2, "edtoc_mark_none")
        emitter.nop
        emitter.move(A0, S1)
        emitter.ori(A1, ZERO, 1)
        emitter.call("cio_cdvd_read_2sec")
        emitter.beqz(V0, "edtoc_mark_none")
        emitter.nop
        emitter.lui(S0, PERIPH_UPPER)
        emitter.addiu(T0, S0, 0x0640) # sector base
        emitter.move(T1, ZERO)        # offset in sector

        emitter.label("edtoc_rec_loop")
        emitter.sltiu(T2, T1, 2048)
        emitter.beqz(T2, "edtoc_next_sec")
        emitter.nop
        emitter.addu(T3, T0, T1)
        emitter.lbu(T4, 0, T3) # rec_len
        emitter.beqz(T4, "edtoc_next_sec")
        emitter.nop
        emitter.lbu(T5, 32, T3) # name_len
        emitter.sltiu(T6, T5, 8)
        emitter.bnez(T6, "edtoc_rec_adv")
        emitter.nop
        # Match "DISC.TOC" at T3 + 33..40
        emitter.lbu(T6, 33, T3); emitter.ori(T7, ZERO, 0x44); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 34, T3); emitter.ori(T7, ZERO, 0x49); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 35, T3); emitter.ori(T7, ZERO, 0x53); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 36, T3); emitter.ori(T7, ZERO, 0x43); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 37, T3); emitter.ori(T7, ZERO, 0x2E); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 38, T3); emitter.ori(T7, ZERO, 0x54); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 39, T3); emitter.ori(T7, ZERO, 0x4F); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop
        emitter.lbu(T6, 40, T3); emitter.ori(T7, ZERO, 0x43); emitter.bne(T6, T7, "edtoc_rec_adv"); emitter.nop

        # Found DISC.TOC! Extract unaligned LE32 extent_lba (+2..+5) and data_len (+10..+13)
        emitter.lbu(S3, 2, T3)
        emitter.lbu(T6, 3, T3); emitter.sll(T6, T6, 8); emitter.or_(S3, S3, T6)
        emitter.lbu(T6, 4, T3); emitter.sll(T6, T6, 16); emitter.or_(S3, S3, T6)
        emitter.lbu(T6, 5, T3); emitter.sll(T6, T6, 24); emitter.or_(S3, S3, T6)

        emitter.lbu(S4, 10, T3)
        emitter.lbu(T6, 11, T3); emitter.sll(T6, T6, 8); emitter.or_(S4, S4, T6)
        emitter.lbu(T6, 12, T3); emitter.sll(T6, T6, 16); emitter.or_(S4, S4, T6)
        emitter.lbu(T6, 13, T3); emitter.sll(T6, T6, 24); emitter.or_(S4, S4, T6)
        emitter.blez(S4, "edtoc_mark_none")
        emitter.nop

        # Allocate atomic non-GC-scanned buffer on global EE heap so DISC.TOC persists across frames/arenas
        emitter.move(A0, S4)
        emitter.call("Citrine_PointerMallocAtomic")
        emitter.move(S2, V0) # toc_ptr

        emitter.move(A0, S3)
        emitter.move(A1, ZERO)
        emitter.move(A2, S2)
        emitter.move(A3, S4)
        emitter.call("cio_cdvd_read_bytes")
        emitter.blez(V0, "edtoc_mark_none")
        emitter.nop

        # Check "DTOC" (0x434F5444)
        emitter.lw(T0, 0, S2)
        emitter.li(T1, 0x434F5444_u32)
        emitter.bne(T0, T1, "edtoc_mark_none")
        emitter.nop
        emitter.lw(T2, 8, S2) # entry_count
        emitter.lui(S0, PERIPH_UPPER)
        emitter.sw(S2, 0x0104, S0)
        emitter.sw(T2, 0x0108, S0)
        emitter.ori(T0, ZERO, 1)
        emitter.sw(T0, 0x0100, S0)
        # Reset vfs_last_optical_lba to 0 after boot TOC load so initial zone/outer LBA starts cleanly!
        emitter.sw(ZERO, 0x010C, S0)
        emitter.move(V0, S2)
        emitter.j("edtoc_ret")
        emitter.nop

        emitter.label("edtoc_rec_adv")
        emitter.addu(T1, T1, T4)
        emitter.j("edtoc_rec_loop")
        emitter.nop

        emitter.label("edtoc_next_sec")
        emitter.addiu(S1, S1, 1)
        emitter.addiu(S2, S2, -1)
        emitter.j("edtoc_sec_loop")
        emitter.nop

        emitter.label("edtoc_mark_none")
        emitter.lui(S0, PERIPH_UPPER)
        emitter.addiu(T0, ZERO, -1)
        emitter.sw(T0, 0x0100, S0)
        emitter.label("edtoc_none")
        emitter.move(V0, ZERO)
        emitter.j("edtoc_ret")
        emitter.nop

        emitter.label("edtoc_cached")
        emitter.lw(V0, 0x0104, S0)
        emitter.label("edtoc_ret")
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # 4. cio_vfs_resolve(A0 = path_str -> V0 = disc_lba or 0, V1 = byte_size)
        #    Checks if path is eligible for VFS/optical lookup (bare path, pak:, vfs:, or cdrom0:),
        #    hashes normalized path with FNV-1a, scans DISC.TOC, and picks the physical replica
        #    minimizing |entry.disc_lba - vfs_last_optical_lba|!
        emitter.label("cio_vfs_resolve")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP) # path_str
        emitter.sw(S2, 32, SP) # hash
        emitter.sw(S3, 28, SP) # best_lba
        emitter.sw(S4, 24, SP) # best_size
        emitter.sw(S5, 20, SP) # best_dist

        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, A0, T0)
        emitter.bnez(T0, "vfsr_none")
        emitter.nop
        emitter.move(S1, A0)

        # Check for device prefix ':' in first 12 chars
        emitter.move(T0, ZERO)
        emitter.label("vfsr_cscan")
        emitter.sltiu(T1, T0, 12)
        emitter.beqz(T1, "vfsr_no_dev")
        emitter.nop
        emitter.addu(T2, S1, T0)
        emitter.lbu(T3, 0, T2)
        emitter.beqz(T3, "vfsr_no_dev")
        emitter.nop
        emitter.ori(T4, ZERO, 0x3A) # ':'
        emitter.beq(T3, T4, "vfsr_has_dev")
        emitter.nop
        emitter.addiu(T0, T0, 1)
        emitter.j("vfsr_cscan")
        emitter.nop

        emitter.label("vfsr_has_dev")
        # Only allow "cdrom0:", "cdrom:", "pak:", "vfs:" — reject host:, mc0:, mc1:, hdd0:, mass:, usb:
        emitter.lbu(T4, 0, S1)
        emitter.ori(T4, T4, 0x20)
        emitter.ori(T5, ZERO, 0x63) # 'c'
        emitter.beq(T4, T5, "vfsr_adv_colon")
        emitter.nop
        emitter.ori(T5, ZERO, 0x70) # 'p'
        emitter.beq(T4, T5, "vfsr_adv_colon")
        emitter.nop
        emitter.ori(T5, ZERO, 0x76) # 'v'
        emitter.bne(T4, T5, "vfsr_none")
        emitter.nop
        emitter.label("vfsr_adv_colon")
        emitter.addiu(S1, T2, 1) # advance past ':'
        emitter.j("vfsr_trim")
        emitter.nop

        emitter.label("vfsr_no_dev")
        # If bare path and vfs_host_override (0x0118) == 1, let caller try host: first unless explicitly pak:/cdrom0:
        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(T0, 0x0118, S0)
        emitter.bnez(T0, "vfsr_none")
        emitter.nop

        emitter.label("vfsr_trim")
        # Trim leading "./", "/", "\"
        emitter.lbu(T0, 0, S1)
        emitter.ori(T1, ZERO, 0x2F) # '/'
        emitter.beq(T0, T1, "vfsr_sk1")
        emitter.nop
        emitter.ori(T1, ZERO, 0x5C) # '\'
        emitter.beq(T0, T1, "vfsr_sk1")
        emitter.nop
        emitter.ori(T1, ZERO, 0x2E) # '.'
        emitter.bne(T0, T1, "vfsr_hash_start")
        emitter.nop
        emitter.lbu(T2, 1, S1)
        emitter.ori(T1, ZERO, 0x2F)
        emitter.bne(T2, T1, "vfsr_hash_start")
        emitter.nop
        emitter.addiu(S1, S1, 2)
        emitter.j("vfsr_trim")
        emitter.nop
        emitter.label("vfsr_sk1")
        emitter.addiu(S1, S1, 1)
        emitter.j("vfsr_trim")
        emitter.nop

        emitter.label("vfsr_hash_start")
        emitter.lbu(T0, 0, S1)
        emitter.beqz(T0, "vfsr_none") # empty root path
        emitter.nop

        # Compute FNV-1a 32-bit hash of normalized path (stopping at ';' or '\0')
        emitter.li(S2, 0x811C9DC5_u32)
        emitter.li(T8, 0x01000193_u32)
        emitter.move(T0, S1)
        emitter.label("vfsr_hloop")
        emitter.lbu(T1, 0, T0)
        emitter.beqz(T1, "vfsr_hdone")
        emitter.nop
        emitter.ori(T2, ZERO, 0x3B) # ';'
        emitter.beq(T1, T2, "vfsr_hdone")
        emitter.nop
        emitter.ori(T2, ZERO, 0x5C) # '\' -> '/'
        emitter.bne(T1, T2, "vfsr_hcase")
        emitter.nop
        emitter.ori(T1, ZERO, 0x2F)
        emitter.label("vfsr_hcase")
        emitter.addiu(T2, T1, -0x41)
        emitter.sltiu(T3, T2, 26)
        emitter.beqz(T3, "vfsr_hstep")
        emitter.nop
        emitter.addiu(T1, T1, 0x20)
        emitter.label("vfsr_hstep")
        emitter.xor_(S2, S2, T1)
        emitter.multu(S2, T8)
        emitter.mflo(S2)
        emitter.addiu(T0, T0, 1)
        emitter.j("vfsr_hloop")
        emitter.nop

        emitter.label("vfsr_hdone")
        emitter.call("cio_ensure_disc_toc")
        emitter.beqz(V0, "vfsr_none")
        emitter.nop

        emitter.lui(S0, PERIPH_UPPER)
        emitter.lw(T0, 0x0104, S0)     # toc_ptr
        emitter.lw(T1, 0x0108, S0)     # entry_count
        emitter.lw(T2, 0x010C, S0)     # head_lba (last_optical_lba)
        emitter.addiu(T3, T0, 16)      # current entry ptr
        emitter.move(S3, ZERO)         # best_lba = 0
        emitter.move(S4, ZERO)         # best_size = 0
        emitter.li(S5, 0xFFFFFFFF_u32) # best_dist = UINT32_MAX

        emitter.label("vfsr_scan")
        emitter.blez(T1, "vfsr_scan_done")
        emitter.nop
        emitter.lw(T4, 0, T3) # path_hash
        emitter.beq(T4, S2, "vfsr_match")
        emitter.nop
        emitter.lw(T5, 4, T3) # alt_hash
        emitter.bne(T5, S2, "vfsr_next")
        emitter.nop

        emitter.label("vfsr_match")
        emitter.lw(T6, 8, T3)  # cand_lba
        emitter.lw(T7, 12, T3) # cand_size
        # dist = |cand_lba - head_lba|
        emitter.sltu(T8, T6, T2)
        emitter.bnez(T8, "vfsr_d_rev")
        emitter.nop
        emitter.subu(T8, T6, T2)
        emitter.j("vfsr_d_cmp")
        emitter.nop
        emitter.label("vfsr_d_rev")
        emitter.subu(T8, T2, T6)

        emitter.label("vfsr_d_cmp")
        emitter.sltu(T9, T8, S5)
        emitter.beqz(T9, "vfsr_next")
        emitter.nop
        emitter.move(S5, T8)
        emitter.move(S3, T6)
        emitter.move(S4, T7)

        emitter.label("vfsr_next")
        emitter.addiu(T3, T3, 64)
        emitter.addiu(T1, T1, -1)
        emitter.j("vfsr_scan")
        emitter.nop

        emitter.label("vfsr_scan_done")
        emitter.beqz(S3, "vfsr_none")
        emitter.nop
        emitter.sw(S3, 0x0114, S0) # vfs_last_resolved_lba
        emitter.sw(S4, 0x011C, S0) # vfs_last_resolved_size
        emitter.move(V0, S3)
        emitter.move(V1, S4)
        emitter.j("vfsr_ret")
        emitter.nop

        emitter.label("vfsr_none")
        emitter.move(V0, ZERO)
        emitter.move(V1, ZERO)
        emitter.label("vfsr_ret")
        emitter.lw(S5, 20, SP)
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # 5. cio_build_hdd_cache_path(A0 = raw_path_str -> V0 = 0x002B0500 "hdd0:/CACHE/<key>" or 0)
        emitter.label("cio_build_hdd_cache_path")
        emitter.lui(T2, 0x0010)
        emitter.sltu(T2, A0, T2)
        emitter.bnez(T2, "vhdd_b_fail")
        emitter.nop
        emitter.move(T7, A0)

        # Strip optionalpak:/vfs:/cdrom0: prefix if present, or reject hdd0:/mc0:/host:/mass: if T8==1
        emitter.move(T0, ZERO)
        emitter.label("vhdd_cscan")
        emitter.sltiu(T1, T0, 12)
        emitter.beqz(T1, "vhdd_trim")
        emitter.nop
        emitter.addu(T2, T7, T0)
        emitter.lbu(T3, 0, T2)
        emitter.beqz(T3, "vhdd_trim")
        emitter.nop
        emitter.ori(T4, ZERO, 0x3A) # ':'
        emitter.beq(T3, T4, "vhdd_has_col")
        emitter.nop
        emitter.addiu(T0, T0, 1)
        emitter.j("vhdd_cscan")
        emitter.nop

        emitter.label("vhdd_has_col")
        emitter.bnez(A1, "vhdd_b_fail") # when A1==1 (transparent lookup), reject ANY explicit device prefix!
        emitter.nop
        emitter.addiu(T7, T2, 1) # when A1==0 (install_to_hdd), strip device prefix

        emitter.label("vhdd_trim")
        emitter.lbu(T0, 0, T7)
        emitter.ori(T1, ZERO, 0x2F)
        emitter.beq(T0, T1, "vhdd_sk1")
        emitter.nop
        emitter.ori(T1, ZERO, 0x5C)
        emitter.beq(T0, T1, "vhdd_sk1")
        emitter.nop
        emitter.ori(T1, ZERO, 0x2E)
        emitter.bne(T0, T1, "vhdd_chk_assets")
        emitter.nop
        emitter.lbu(T2, 1, T7)
        emitter.ori(T1, ZERO, 0x2F)
        emitter.bne(T2, T1, "vhdd_chk_assets")
        emitter.nop
        emitter.addiu(T7, T7, 2)
        emitter.j("vhdd_trim")
        emitter.nop
        emitter.label("vhdd_sk1")
        emitter.addiu(T7, T7, 1)
        emitter.j("vhdd_trim")
        emitter.nop

        emitter.label("vhdd_chk_assets")
        emitter.lbu(T0, 0, T7); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x61); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.lbu(T0, 1, T7); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x73); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.lbu(T0, 2, T7); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x73); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.lbu(T0, 3, T7); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x65); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.lbu(T0, 4, T7); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x74); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.lbu(T0, 5, T7); emitter.ori(T0, T0, 0x20); emitter.ori(T1, ZERO, 0x73); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.lbu(T0, 6, T7); emitter.ori(T1, ZERO, 0x2F); emitter.beq(T0, T1, "vhdd_sk_assets"); emitter.nop
        emitter.ori(T1, ZERO, 0x5C); emitter.bne(T0, T1, "vhdd_build"); emitter.nop
        emitter.label("vhdd_sk_assets")
        emitter.addiu(T7, T7, 7)

        emitter.label("vhdd_build")
        emitter.lbu(T0, 0, T7)
        emitter.beqz(T0, "vhdd_b_fail")
        emitter.nop
        emitter.lui(T8, PERIPH_UPPER)
        emitter.addiu(V0, T8, 0x0500)
        "hdd0:/CACHE/".bytes.each_with_index do |b, idx|
          emitter.ori(T0, ZERO, b.to_i32)
          emitter.sb(T0, idx, V0)
        end
        emitter.addiu(T1, V0, 12)
        emitter.move(T2, T7)
        emitter.ori(T3, ZERO, 100)
        emitter.label("vhdd_kloop")
        emitter.blez(T3, "vhdd_kdone")
        emitter.nop
        emitter.lbu(T4, 0, T2)
        emitter.beqz(T4, "vhdd_kdone")
        emitter.nop
        emitter.ori(T5, ZERO, 0x3B)
        emitter.beq(T4, T5, "vhdd_kdone")
        emitter.nop
        emitter.ori(T5, ZERO, 0x2F)
        emitter.beq(T4, T5, "vhdd_uscore")
        emitter.nop
        emitter.ori(T5, ZERO, 0x5C)
        emitter.bne(T4, T5, "vhdd_kcase")
        emitter.nop
        emitter.label("vhdd_uscore")
        emitter.ori(T4, ZERO, 0x5F)
        emitter.j("vhdd_kst")
        emitter.nop
        emitter.label("vhdd_kcase")
        emitter.addiu(T5, T4, -0x41)
        emitter.sltiu(T6, T5, 26)
        emitter.beqz(T6, "vhdd_kst")
        emitter.nop
        emitter.addiu(T4, T4, 0x20)
        emitter.label("vhdd_kst")
        emitter.sb(T4, 0, T1)
        emitter.addiu(T1, T1, 1)
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T3, T3, -1)
        emitter.j("vhdd_kloop")
        emitter.nop
        emitter.label("vhdd_kdone")
        emitter.sb(ZERO, 0, T1)
        emitter.jr(RA)
        emitter.nop
        emitter.label("vhdd_b_fail")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        # 6. cio_try_hdd_cache(A0 = raw_path_str -> V0 = 0x002B0500 "hdd0:/CACHE/<key>" if present on HDD, else 0)
        emitter.label("cio_try_hdd_cache")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0x0120, T0) # vfs_hdd_cache_active
        emitter.bnez(T1, "vhdd_active")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        emitter.label("vhdd_active")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)

        emitter.ori(A1, ZERO, 1) # reject explicit prefixes
        emitter.call("cio_build_hdd_cache_path")
        emitter.beqz(V0, "vhdd_miss")
        emitter.nop
        emitter.move(S2, V0)
        emitter.lui(S1, PERIPH_UPPER)

        # Check if "/CACHE/<flat_key>" (S2 + 5) exists as a file on FAT32 dev 0!
        emitter.move(A0, ZERO)
        emitter.call("fat32_mount")
        emitter.beqz(V0, "vhdd_miss")
        emitter.nop
        emitter.move(S0, V0) # vol_ptr
        emitter.move(A0, ZERO)
        emitter.move(A1, S0)
        emitter.addiu(A2, S2, 5) # "/CACHE/<flat_key>"
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "vhdd_miss")
        emitter.nop
        emitter.lbu(T0, 0, V1)
        emitter.beqz(T0, "vhdd_miss")
        emitter.nop
        emitter.move(A0, ZERO)
        emitter.move(A1, S0)
        emitter.move(A2, V0)
        emitter.move(A3, V1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "vhdd_miss")
        emitter.nop
        emitter.lw(T0, 0xF0, S1) # attr
        emitter.andi(T0, T0, 0x10)
        emitter.bnez(T0, "vhdd_miss")
        emitter.nop
        emitter.move(V0, S2) # hit! Return "hdd0:/CACHE/<flat_key>"
        emitter.j("vhdd_ret")
        emitter.nop

        emitter.label("vhdd_miss")
        emitter.move(V0, ZERO)
        emitter.label("vhdd_ret")
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end
    end
  end
end
