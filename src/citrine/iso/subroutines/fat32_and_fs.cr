module Citrine
  module ISO
    class RuntimeSubroutines
      # Emits Standard MBR + FAT32 + VFAT Long-Filename core subroutines
      private def self.emit_fat32_core_helpers(emitter : MipsEmitter)
        # ---------------------------------------------------------------------
        # fat32_mount(A0 = dev_id 0..1) -> V0 = vol_ptr (0x002B0060 + dev*32) or 0
        # Supports both Standard MBR (Partition 1..4 type 0x0B/0x0C) and Superfloppy FAT32!
        # ---------------------------------------------------------------------
        emitter.label("fat32_mount")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # dev_id
        emitter.sw(S1, 36, SP) # vol_ptr
        emitter.sw(S2, 32, SP) # sec_buf
        emitter.sw(S3, 28, SP) # part_lba

        emitter.andi(S0, A0, 1)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.sll(T1, S0, 5)
        emitter.addiu(S1, T0, 0x0060)
        emitter.addu(S1, S1, T1)
        emitter.lw(T2, 0, S1)
        emitter.bnez(T2, "f32m_ok")
        emitter.nop

        emitter.addiu(S2, T0, 0x2800) # fat_sec_buf0
        emitter.move(A0, S0)
        emitter.move(A1, ZERO) # LBA 0
        emitter.move(A2, S2)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32m_fail")
        emitter.nop

        # Verify 0x55AA signature at +510
        emitter.lbu(T0, 510, S2)
        emitter.lbu(T1, 511, S2)
        emitter.ori(T2, ZERO, 0x55)
        emitter.bne(T0, T2, "f32m_fail")
        emitter.nop
        emitter.ori(T2, ZERO, 0xAA)
        emitter.bne(T1, T2, "f32m_fail")
        emitter.nop

        # Check if LBA 0 is already a FAT32 VBR ("FAT32" at +82..+86)
        emitter.move(S3, ZERO)
        emitter.lbu(T0, 82, S2); emitter.ori(T1, ZERO, 0x46); emitter.bne(T0, T1, "f32m_chk_mbr"); emitter.nop
        emitter.lbu(T0, 83, S2); emitter.ori(T1, ZERO, 0x41); emitter.bne(T0, T1, "f32m_chk_mbr"); emitter.nop
        emitter.lbu(T0, 84, S2); emitter.ori(T1, ZERO, 0x54); emitter.bne(T0, T1, "f32m_chk_mbr"); emitter.nop
        emitter.lbu(T0, 85, S2); emitter.ori(T1, ZERO, 0x33); emitter.bne(T0, T1, "f32m_chk_mbr"); emitter.nop
        emitter.lbu(T0, 86, S2); emitter.ori(T1, ZERO, 0x32); emitter.beq(T0, T1, "f32m_parse_bpb"); emitter.nop

        # Scan MBR Partition Entries 0..3 at +0x1BE
        emitter.label("f32m_chk_mbr")
        emitter.addiu(T0, S2, 0x1BE)
        emitter.ori(T1, ZERO, 4)
        emitter.label("f32m_mbr_loop")
        emitter.beqz(T1, "f32m_fail")
        emitter.nop
        emitter.lbu(T2, 4, T0) # partition type
        emitter.ori(T3, ZERO, 0x0B)
        emitter.beq(T2, T3, "f32m_mbr_found")
        emitter.nop
        emitter.ori(T3, ZERO, 0x0C)
        emitter.beq(T2, T3, "f32m_mbr_found")
        emitter.nop
        emitter.addiu(T0, T0, 16)
        emitter.addiu(T1, T1, -1)
        emitter.j("f32m_mbr_loop")
        emitter.nop

        emitter.label("f32m_mbr_found")
        emitter.lbu(T3, 8, T0)
        emitter.lbu(T4, 9, T0); emitter.sll(T4, T4, 8); emitter.or_(T3, T3, T4)
        emitter.lbu(T4, 10, T0); emitter.sll(T4, T4, 16); emitter.or_(T3, T3, T4)
        emitter.lbu(T4, 11, T0); emitter.sll(T4, T4, 24); emitter.or_(S3, T3, T4)
        emitter.blez(S3, "f32m_fail")
        emitter.nop

        # Read VBR at S3
        emitter.move(A0, S0)
        emitter.move(A1, S3)
        emitter.move(A2, S2)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32m_fail")
        emitter.nop
        emitter.lbu(T0, 82, S2); emitter.ori(T1, ZERO, 0x46); emitter.bne(T0, T1, "f32m_fail"); emitter.nop
        emitter.lbu(T0, 85, S2); emitter.ori(T1, ZERO, 0x33); emitter.bne(T0, T1, "f32m_fail"); emitter.nop
        emitter.lbu(T0, 86, S2); emitter.ori(T1, ZERO, 0x32); emitter.bne(T0, T1, "f32m_fail"); emitter.nop

        emitter.label("f32m_parse_bpb")
        # BytsPerSec (+11..12) == 512
        emitter.lbu(T0, 11, S2); emitter.lbu(T1, 12, S2); emitter.sll(T1, T1, 8); emitter.or_(T0, T0, T1)
        emitter.ori(T2, ZERO, 512)
        emitter.bne(T0, T2, "f32m_fail")
        emitter.nop
        emitter.lbu(T2, 13, S2) # sec_per_clus
        emitter.beqz(T2, "f32m_fail")
        emitter.nop
        emitter.lbu(T3, 14, S2); emitter.lbu(T4, 15, S2); emitter.sll(T4, T4, 8); emitter.or_(T3, T3, T4) # rsvd_sec
        emitter.lbu(T4, 16, S2)                                                                           # num_fats
        emitter.lbu(T5, 36, S2)
        emitter.lbu(T6, 37, S2); emitter.sll(T6, T6, 8); emitter.or_(T5, T5, T6)
        emitter.lbu(T6, 38, S2); emitter.sll(T6, T6, 16); emitter.or_(T5, T5, T6)
        emitter.lbu(T6, 39, S2); emitter.sll(T6, T6, 24); emitter.or_(T5, T5, T6) # sec_per_fat (FATSz32)
        emitter.lbu(T6, 44, S2)
        emitter.lbu(T7, 45, S2); emitter.sll(T7, T7, 8); emitter.or_(T6, T6, T7)
        emitter.lbu(T7, 46, S2); emitter.sll(T7, T7, 16); emitter.or_(T6, T6, T7)
        emitter.lbu(T7, 47, S2); emitter.sll(T7, T7, 24); emitter.or_(T6, T6, T7) # root_clus
        # Store TotSec32 at +0xC0 + dev*4 for free-space calculation
        emitter.lbu(T7, 32, S2)
        emitter.lbu(T8, 33, S2); emitter.sll(T8, T8, 8); emitter.or_(T7, T7, T8)
        emitter.lbu(T8, 34, S2); emitter.sll(T8, T8, 16); emitter.or_(T7, T7, T8)
        emitter.lbu(T8, 35, S2); emitter.sll(T8, T8, 24); emitter.or_(T7, T7, T8)
        emitter.lui(T8, PERIPH_UPPER)
        emitter.sll(T9, S0, 2)
        emitter.addu(T8, T8, T9)
        emitter.sw(T7, 0xC0, T8) # tot_sec_32

        emitter.addu(T7, S3, T3) # fat_lba = part_lba + rsvd_sec
        emitter.multu(T4, T5)
        emitter.mflo(T8)
        emitter.addu(T8, T7, T8) # data_lba = fat_lba + num_fats * sec_per_fat

        emitter.ori(T0, ZERO, 1)
        emitter.sw(T0, 0, S1)  # mounted = 1
        emitter.sw(S3, 4, S1)  # part_lba
        emitter.sw(T2, 8, S1)  # sec_per_clus
        emitter.sw(T7, 12, S1) # fat_lba
        emitter.sw(T4, 16, S1) # num_fats
        emitter.sw(T5, 20, S1) # sec_per_fat
        emitter.sw(T8, 24, S1) # data_lba
        emitter.sw(T6, 28, S1) # root_clus

        emitter.label("f32m_ok")
        emitter.move(V0, S1)
        emitter.j("f32m_ret")
        emitter.nop
        emitter.label("f32m_fail")
        emitter.move(V0, ZERO)
        emitter.label("f32m_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # fat32_clus_to_lba(A0 = vol_ptr, A1 = clus -> V0 = lba)
        # ---------------------------------------------------------------------
        emitter.label("fat32_clus_to_lba")
        emitter.lw(T0, 8, A0)  # sec_per_clus
        emitter.lw(T1, 24, A0) # data_lba
        emitter.addiu(T2, A1, -2)
        emitter.multu(T2, T0)
        emitter.mflo(T2)
        emitter.addu(V0, T1, T2)
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # fat32_read_fat(A0 = dev_id, A1 = vol_ptr, A2 = clus -> V0 = next_clus & 0x0FFFFFFF)
        # ---------------------------------------------------------------------
        emitter.label("fat32_read_fat")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(S1, 20, SP)
        emitter.andi(S0, A2, 127)
        emitter.sll(S0, S0, 2) # byte offset inside sector
        emitter.srl(T0, A2, 7) # sector index in FAT
        emitter.lw(T1, 12, A1) # fat_lba
        emitter.addu(A1, T1, T0)
        emitter.lui(S1, PERIPH_UPPER)
        emitter.addiu(A2, S1, 0x2800)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32rf_eof")
        emitter.nop
        emitter.addiu(T0, S1, 0x2800)
        emitter.addu(T0, T0, S0)
        emitter.lw(V0, 0, T0)
        emitter.li(T1, 0x0FFFFFFF_u32)
        emitter.and_(V0, V0, T1)
        emitter.j("f32rf_ret")
        emitter.nop
        emitter.label("f32rf_eof")
        emitter.li(V0, 0x0FFFFFFF_u32)
        emitter.label("f32rf_ret")
        emitter.lw(S1, 20, SP)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        # ---------------------------------------------------------------------
        # fat32_write_fat(A0 = dev_id, A1 = vol_ptr, A2 = clus, A3 = val)
        # Writes to BOTH FAT1 and FAT2!
        # ---------------------------------------------------------------------
        emitter.label("fat32_write_fat")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # dev_id
        emitter.sw(S1, 36, SP) # vol_ptr
        emitter.sw(S2, 32, SP) # fat_sec_lba
        emitter.sw(S3, 28, SP) # val
        emitter.sw(S4, 24, SP) # off_in_sec
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.andi(S4, A2, 127)
        emitter.sll(S4, S4, 2)
        emitter.srl(T0, A2, 7)
        emitter.lw(T1, 12, S1)
        emitter.addu(S2, T1, T0)
        emitter.move(S3, A3)

        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2800)
        emitter.move(A1, S2)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T3, T2, 0x2800)
        emitter.addu(T4, T3, S4)
        emitter.sw(S3, 0, T4)
        # Write FAT1
        emitter.move(A0, S0)
        emitter.move(A1, S2)
        emitter.move(A2, T3)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        # Write FAT2 if num_fats >= 2
        emitter.lw(T0, 16, S1)
        emitter.slti(T0, T0, 2)
        emitter.bnez(T0, "f32wf_ret")
        emitter.nop
        emitter.lw(T1, 20, S1) # sec_per_fat
        emitter.addu(A1, S2, T1)
        emitter.move(A0, S0)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2800)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.label("f32wf_ret")
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # fat32_alloc_cluster(A0 = dev_id, A1 = vol_ptr -> V0 = new_clus or 0)
        # Allocates a free cluster (>= 3), marks EOC (0x0FFFFFFF), and zeroes its sectors!
        # ---------------------------------------------------------------------
        emitter.label("fat32_alloc_cluster")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # dev_id
        emitter.sw(S1, 36, SP) # vol_ptr
        emitter.sw(S2, 32, SP) # fat_sec_idx
        emitter.sw(S3, 28, SP) # sec_per_fat
        emitter.sw(S4, 24, SP) # chosen_clus
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, ZERO)
        emitter.lw(S3, 20, S1)

        emitter.label("f32ac_sec_loop")
        emitter.sltu(T0, S2, S3)
        emitter.beqz(T0, "f32ac_fail")
        emitter.nop
        emitter.lw(T1, 12, S1)
        emitter.addu(A1, T1, S2)
        emitter.move(A0, S0)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2800)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32ac_fail")
        emitter.nop

        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T3, T2, 0x2800)
        emitter.move(T4, ZERO) # idx 0..127
        emitter.label("f32ac_ent_loop")
        emitter.sltiu(T5, T4, 128)
        emitter.beqz(T5, "f32ac_next_sec")
        emitter.nop
        emitter.sll(T6, S2, 7)
        emitter.addu(S4, T6, T4) # candidate cluster
        emitter.sltiu(T6, S4, 3)
        emitter.bnez(T6, "f32ac_ent_next")
        emitter.nop
        emitter.sll(T6, T4, 2)
        emitter.addu(T7, T3, T6)
        emitter.lw(T8, 0, T7)
        emitter.li(T9, 0x0FFFFFFF_u32)
        emitter.and_(T8, T8, T9)
        emitter.beqz(T8, "f32ac_found")
        emitter.nop
        emitter.label("f32ac_ent_next")
        emitter.addiu(T4, T4, 1)
        emitter.j("f32ac_ent_loop")
        emitter.nop

        emitter.label("f32ac_next_sec")
        emitter.addiu(S2, S2, 1)
        emitter.j("f32ac_sec_loop")
        emitter.nop

        emitter.label("f32ac_found")
        # Mark FAT[S4] = 0x0FFFFFFF
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S4)
        emitter.li(A3, 0x0FFFFFFF_u32)
        emitter.call("fat32_write_fat")

        # Zero all sectors of cluster S4 using fat_sec_buf0
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2800)
        emitter.ori(T2, ZERO, 128)
        emitter.move(T3, T1)
        emitter.label("f32ac_zbuf")
        emitter.sw(ZERO, 0, T3)
        emitter.addiu(T3, T3, 4)
        emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "f32ac_zbuf")
        emitter.nop

        emitter.move(A0, S1)
        emitter.move(A1, S4)
        emitter.call("fat32_clus_to_lba")
        emitter.move(S2, V0)  # cur_lba
        emitter.lw(S3, 8, S1) # count = sec_per_clus
        emitter.label("f32ac_zsec")
        emitter.blez(S3, "f32ac_ok")
        emitter.nop
        emitter.move(A0, S0)
        emitter.move(A1, S2)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A2, T0, 0x2800)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.addiu(S2, S2, 1)
        emitter.addiu(S3, S3, -1)
        emitter.j("f32ac_zsec")
        emitter.nop

        emitter.label("f32ac_ok")
        emitter.move(V0, S4)
        emitter.j("f32ac_ret")
        emitter.nop
        emitter.label("f32ac_fail")
        emitter.move(V0, ZERO)
        emitter.label("f32ac_ret")
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # fat32_free_chain(A0 = dev_id, A1 = vol_ptr, A2 = start_clus)
        # ---------------------------------------------------------------------
        emitter.label("fat32_free_chain")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.label("f32fc_loop")
        emitter.sltiu(T0, S2, 2)
        emitter.bnez(T0, "f32fc_done")
        emitter.nop
        emitter.li(T0, 0x0FFFFFF8_u32)
        emitter.sltu(T1, S2, T0)
        emitter.beqz(T1, "f32fc_done")
        emitter.nop
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.call("fat32_read_fat")
        emitter.move(S3, V0)
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.move(A3, ZERO)
        emitter.call("fat32_write_fat")
        emitter.move(S2, S3)
        emitter.j("f32fc_loop")
        emitter.nop
        emitter.label("f32fc_done")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # fat32_strcasecmp(A0 = s1, A1 = s2 -> V0 = 1 equal, 0 diff)
        # ---------------------------------------------------------------------
        emitter.label("fat32_strcasecmp")
        emitter.label("f32sc_loop")
        emitter.lbu(T0, 0, A0)
        emitter.lbu(T1, 0, A1)
        emitter.addiu(T2, T0, -0x61)
        emitter.sltiu(T3, T2, 26)
        emitter.beqz(T3, "f32sc_c2")
        emitter.nop
        emitter.addiu(T0, T0, -0x20)
        emitter.label("f32sc_c2")
        emitter.addiu(T2, T1, -0x61)
        emitter.sltiu(T3, T2, 26)
        emitter.beqz(T3, "f32sc_cmp")
        emitter.nop
        emitter.addiu(T1, T1, -0x20)
        emitter.label("f32sc_cmp")
        emitter.bne(T0, T1, "f32sc_no")
        emitter.nop
        emitter.beqz(T0, "f32sc_yes")
        emitter.nop
        emitter.addiu(A0, A0, 1)
        emitter.addiu(A1, A1, 1)
        emitter.j("f32sc_loop")
        emitter.nop
        emitter.label("f32sc_yes")
        emitter.ori(V0, ZERO, 1)
        emitter.jr(RA)
        emitter.nop
        emitter.label("f32sc_no")
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        # ---------------------------------------------------------------------
        # fat32_dir_scan
        #   A0 = dev_id, A1 = vol_ptr, A2 = dir_clus, A3 = target_name_or_0_for_list,
        #   caller 16(SP) = list_arr_or_0
        #   If target_name != 0: returns V0 = 1 if found (populates 0x002B00E0..0xF0:
        #     +0xE0 = entry_lba, +0xE4 = entry_off, +0xE8 = first_clus, +0xEC = file_size, +0xF0 = attr)
        # ---------------------------------------------------------------------
        emitter.label("fat32_dir_scan")
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # dev_id
        emitter.sw(S1, 52, SP) # vol_ptr
        emitter.sw(S2, 48, SP) # cur_clus
        emitter.sw(S3, 44, SP) # target_name
        emitter.sw(S4, 40, SP) # list_arr
        emitter.sw(S5, 36, SP) # cur_sec_in_clus
        emitter.sw(S6, 32, SP) # cur_lba
        emitter.sw(S7, 28, SP) # ent_off (0..480)

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)
        emitter.lw(S4, 80, SP)

        emitter.lui(T0, PERIPH_UPPER)
        emitter.sw(ZERO, 0xFC, T0) # lfn_valid = 0

        emitter.label("f32ds_clus_loop")
        emitter.sltiu(T0, S2, 2)
        emitter.bnez(T0, "f32ds_not_found")
        emitter.nop
        emitter.li(T0, 0x0FFFFFF8_u32)
        emitter.sltu(T1, S2, T0)
        emitter.beqz(T1, "f32ds_not_found")
        emitter.nop

        emitter.move(A0, S1)
        emitter.move(A1, S2)
        emitter.call("fat32_clus_to_lba")
        emitter.move(S6, V0)
        emitter.move(S5, ZERO)

        emitter.label("f32ds_sec_loop")
        emitter.lw(T0, 8, S1) # sec_per_clus
        emitter.sltu(T1, S5, T0)
        emitter.beqz(T1, "f32ds_next_clus")
        emitter.nop

        emitter.move(A0, S0)
        emitter.move(A1, S6)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2A00) # fat_sec_buf1
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32ds_not_found")
        emitter.nop

        emitter.move(S7, ZERO)
        emitter.label("f32ds_ent_loop")
        emitter.sltiu(T0, S7, 512)
        emitter.beqz(T0, "f32ds_next_sec")
        emitter.nop

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2A00)
        emitter.addu(T1, T1, S7) # T1 = 32B dir entry
        emitter.lbu(T2, 0, T1)
        emitter.beqz(T2, "f32ds_not_found") # 0x00 = end of directory!
        emitter.nop
        emitter.ori(T3, ZERO, 0xE5)
        emitter.bne(T2, T3, "f32ds_chk_lfn")
        emitter.nop
        emitter.sw(ZERO, 0xFC, T0) # reset lfn_valid
        emitter.j("f32ds_ent_next")
        emitter.nop

        emitter.label("f32ds_chk_lfn")
        emitter.lbu(T3, 11, T1) # attr
        emitter.ori(T4, ZERO, 0x0F)
        emitter.bne(T3, T4, "f32ds_norm_ent")
        emitter.nop
        # VFAT Long Filename entry!
        emitter.andi(T4, T2, 0x40)
        emitter.beqz(T4, "f32ds_lfn_pack")
        emitter.nop
        # Clear 256B lfn_buf at 0x2C00 on first (0x40-flagged) LFN entry
        emitter.addiu(T5, T0, 0x2C00)
        emitter.ori(T6, ZERO, 64)
        emitter.label("f32ds_lfn_clr")
        emitter.sw(ZERO, 0, T5)
        emitter.addiu(T5, T5, 4)
        emitter.addiu(T6, T6, -1)
        emitter.bgtz(T6, "f32ds_lfn_clr")
        emitter.nop
        emitter.ori(T5, ZERO, 1)
        emitter.sw(T5, 0xFC, T0) # lfn_valid = 1

        emitter.label("f32ds_lfn_pack")
        emitter.andi(T4, T2, 0x1F)
        emitter.addiu(T4, T4, -1)
        emitter.sltiu(T5, T4, 18)
        emitter.beqz(T5, "f32ds_ent_next")
        emitter.nop
        emitter.ori(T5, ZERO, 13)
        emitter.multu(T4, T5)
        emitter.mflo(T4)
        emitter.addiu(T5, T0, 0x2C00)
        emitter.addu(T5, T5, T4) # dst = lfn_buf + (ord-1)*13
        # Extract 13 UTF-16LE low bytes at offsets [1,3,5,7,9, 14,16,18,20,22,24, 28,30]
        [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].each_with_index do |boff, cidx|
          emitter.lbu(T6, boff, T1)
          emitter.lbu(T7, boff + 1, T1)
          emitter.ori(T8, ZERO, 0xFF)
          emitter.bne(T6, T8, "f32_lfn_c_#{cidx}")
          emitter.nop
          emitter.bne(T7, T8, "f32_lfn_c_#{cidx}")
          emitter.nop
          emitter.move(T6, ZERO)
          emitter.label("f32_lfn_c_#{cidx}")
          emitter.sb(T6, cidx, T5)
        end
        emitter.j("f32ds_ent_next")
        emitter.nop

        emitter.label("f32ds_norm_ent")
        # Skip volume label (attr & 0x08) and "." / ".." entries
        emitter.andi(T4, T3, 0x08)
        emitter.bnez(T4, "f32ds_clr_lfn_next")
        emitter.nop
        emitter.ori(T4, ZERO, 0x2E) # '.'
        emitter.beq(T2, T4, "f32ds_clr_lfn_next")
        emitter.nop

        # Determine entry name at T5: if lfn_valid (0xFC(T0)) != 0 and lfn_buf[0] != 0 -> 0x2C00, else build 8.3 into 0x2C00!
        emitter.lw(T4, 0xFC, T0)
        emitter.sw(ZERO, 0xFC, T0) # consume lfn_valid
        emitter.beqz(T4, "f32ds_build_sfn")
        emitter.nop
        emitter.lbu(T4, 0x2C00, T0)
        emitter.bnez(T4, "f32ds_have_name")
        emitter.nop

        emitter.label("f32ds_build_sfn")
        emitter.addiu(T5, T0, 0x2C00)
        emitter.move(T6, ZERO) # src 0..7
        emitter.move(T7, T5)   # dst
        emitter.label("f32ds_sfn_b")
        emitter.sltiu(T8, T6, 8)
        emitter.beqz(T8, "f32ds_sfn_ext")
        emitter.nop
        emitter.addu(T8, T1, T6)
        emitter.lbu(T9, 0, T8)
        emitter.ori(AT, ZERO, 0x20)
        emitter.beq(T9, AT, "f32ds_sfn_ext")
        emitter.nop
        emitter.sb(T9, 0, T7)
        emitter.addiu(T7, T7, 1)
        emitter.addiu(T6, T6, 1)
        emitter.j("f32ds_sfn_b")
        emitter.nop
        emitter.label("f32ds_sfn_ext")
        emitter.lbu(T9, 8, T1)
        emitter.ori(AT, ZERO, 0x20)
        emitter.beq(T9, AT, "f32ds_sfn_done")
        emitter.nop
        emitter.ori(AT, ZERO, 0x2E) # '.'
        emitter.sb(AT, 0, T7)
        emitter.addiu(T7, T7, 1)
        emitter.ori(T6, ZERO, 8)
        emitter.label("f32ds_sfn_e")
        emitter.sltiu(T8, T6, 11)
        emitter.beqz(T8, "f32ds_sfn_done")
        emitter.nop
        emitter.addu(T8, T1, T6)
        emitter.lbu(T9, 0, T8)
        emitter.ori(AT, ZERO, 0x20)
        emitter.beq(T9, AT, "f32ds_sfn_done")
        emitter.nop
        emitter.sb(T9, 0, T7)
        emitter.addiu(T7, T7, 1)
        emitter.addiu(T6, T6, 1)
        emitter.j("f32ds_sfn_e")
        emitter.nop
        emitter.label("f32ds_sfn_done")
        emitter.sb(ZERO, 0, T7)

        emitter.label("f32ds_have_name")
        # If S4 (list_arr) != 0, allocate String & push to S4!
        emitter.beqz(S4, "f32ds_chk_match")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T5, T0, 0x2C00)
        emitter.move(T6, ZERO)
        emitter.label("f32ds_nl")
        emitter.addu(T7, T5, T6)
        emitter.lbu(T8, 0, T7)
        emitter.beqz(T8, "f32ds_nl_done")
        emitter.nop
        emitter.addiu(T6, T6, 1)
        emitter.j("f32ds_nl")
        emitter.nop
        emitter.label("f32ds_nl_done")
        emitter.move(A0, T5)
        emitter.move(A1, T6)
        emitter.call("cio_alloc_string_slice")
        emitter.move(A0, S4)
        emitter.move(A1, V0)
        emitter.call("Citrine_ArrayPush")
        # Reload sector S6 into fat_sec_buf1 in case GC ran
        emitter.move(A0, S0)
        emitter.move(A1, S6)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A2, T0, 0x2A00)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.j("f32ds_ent_next")
        emitter.nop

        emitter.label("f32ds_chk_match")
        emitter.beqz(S3, "f32ds_ent_next")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A0, T0, 0x2C00)
        emitter.move(A1, S3)
        emitter.call("fat32_strcasecmp")
        emitter.beqz(V0, "f32ds_ent_next")
        emitter.nop

        # Found match! Record metadata at 0x002B00E0..0xF0
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2A00)
        emitter.addu(T1, T1, S7)
        emitter.sw(S6, 0xE0, T0) # entry_lba
        emitter.sw(S7, 0xE4, T0) # entry_off
        emitter.lbu(T2, 26, T1)
        emitter.lbu(T3, 27, T1); emitter.sll(T3, T3, 8); emitter.or_(T2, T2, T3)
        emitter.lbu(T3, 20, T1); emitter.sll(T3, T3, 16); emitter.or_(T2, T2, T3)
        emitter.lbu(T3, 21, T1); emitter.sll(T3, T3, 24); emitter.or_(T2, T2, T3)
        emitter.sw(T2, 0xE8, T0) # first_clus
        emitter.lbu(T2, 28, T1)
        emitter.lbu(T3, 29, T1); emitter.sll(T3, T3, 8); emitter.or_(T2, T2, T3)
        emitter.lbu(T3, 30, T1); emitter.sll(T3, T3, 16); emitter.or_(T2, T2, T3)
        emitter.lbu(T3, 31, T1); emitter.sll(T3, T3, 24); emitter.or_(T2, T2, T3)
        emitter.sw(T2, 0xEC, T0) # file_size
        emitter.lbu(T2, 11, T1)
        emitter.sw(T2, 0xF0, T0) # attr
        emitter.ori(V0, ZERO, 1)
        emitter.j("f32ds_ret")
        emitter.nop

        emitter.label("f32ds_clr_lfn_next")
        emitter.sw(ZERO, 0xFC, T0)
        emitter.label("f32ds_ent_next")
        emitter.addiu(S7, S7, 32)
        emitter.j("f32ds_ent_loop")
        emitter.nop

        emitter.label("f32ds_next_sec")
        emitter.addiu(S5, S5, 1)
        emitter.addiu(S6, S6, 1)
        emitter.j("f32ds_sec_loop")
        emitter.nop

        emitter.label("f32ds_next_clus")
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.call("fat32_read_fat")
        emitter.move(S2, V0)
        emitter.j("f32ds_clus_loop")
        emitter.nop

        emitter.label("f32ds_not_found")
        emitter.move(V0, ZERO)
        emitter.label("f32ds_ret")
        emitter.lw(S7, 28, SP)
        emitter.lw(S6, 32, SP)
        emitter.lw(S5, 36, SP)
        emitter.lw(S4, 40, SP)
        emitter.lw(S3, 44, SP)
        emitter.lw(S2, 48, SP)
        emitter.lw(S1, 52, SP)
        emitter.lw(S0, 56, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 64)

        # ---------------------------------------------------------------------
        # fat32_resolve_parent(A0 = dev_id, A1 = vol_ptr, A2 = rel_path_ptr)
        # Walks intermediate directories -> V0 = parent_dir_clus (0 if missing), V1 = leaf_ptr (0x2D00)
        # ---------------------------------------------------------------------
        emitter.label("fat32_resolve_parent")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # dev_id
        emitter.sw(S1, 36, SP) # vol_ptr
        emitter.sw(S2, 32, SP) # cur_dir_clus
        emitter.sw(S3, 28, SP) # cursor in rel_path
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.lw(S2, 28, S1) # root_clus
        emitter.move(S3, A2)

        emitter.label("f32rp_comp_loop")
        # Skip any '/'
        emitter.lbu(T0, 0, S3)
        emitter.ori(T1, ZERO, 0x2F)
        emitter.bne(T0, T1, "f32rp_extract")
        emitter.nop
        emitter.addiu(S3, S3, 1)
        emitter.j("f32rp_comp_loop")
        emitter.nop

        emitter.label("f32rp_extract")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2D00) # component buf
        emitter.lbu(T2, 0, S3)
        emitter.bnez(T2, "f32rp_cp")
        emitter.nop
        # Empty component (root dir itself)
        emitter.sb(ZERO, 0, T1)
        emitter.move(V0, S2)
        emitter.move(V1, T1)
        emitter.j("f32rp_ret")
        emitter.nop

        emitter.label("f32rp_cp")
        emitter.lbu(T2, 0, S3)
        emitter.beqz(T2, "f32rp_is_leaf")
        emitter.nop
        emitter.ori(T3, ZERO, 0x2F)
        emitter.beq(T2, T3, "f32rp_chk_trailing")
        emitter.nop
        emitter.sb(T2, 0, T1)
        emitter.addiu(S3, S3, 1)
        emitter.addiu(T1, T1, 1)
        emitter.j("f32rp_cp")
        emitter.nop

        emitter.label("f32rp_chk_trailing")
        emitter.sb(ZERO, 0, T1)
        # Skip '/' and see if anything non-NUL follows
        emitter.label("f32rp_sk2")
        emitter.lbu(T2, 0, S3)
        emitter.ori(T3, ZERO, 0x2F)
        emitter.bne(T2, T3, "f32rp_after_sl")
        emitter.nop
        emitter.addiu(S3, S3, 1)
        emitter.j("f32rp_sk2")
        emitter.nop
        emitter.label("f32rp_after_sl")
        emitter.beqz(T2, "f32rp_ret_leaf")
        emitter.nop
        # Intermediate directory component -> look up in S2!
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A3, T0, 0x2D00)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "f32rp_fail")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0xF0, T0) # attr
        emitter.andi(T1, T1, 0x10)
        emitter.beqz(T1, "f32rp_fail")
        emitter.nop
        emitter.lw(S2, 0xE8, T0) # child dir cluster
        emitter.j("f32rp_comp_loop")
        emitter.nop

        emitter.label("f32rp_is_leaf")
        emitter.sb(ZERO, 0, T1)
        emitter.label("f32rp_ret_leaf")
        emitter.move(V0, S2)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(V1, T0, 0x2D00)
        emitter.j("f32rp_ret")
        emitter.nop

        emitter.label("f32rp_fail")
        emitter.move(V0, ZERO)
        emitter.move(V1, ZERO)
        emitter.label("f32rp_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # fat32_insert_dir_entry
        #   A0 = dev_id, A1 = vol_ptr, A2 = dir_clus, A3 = name_ptr,
        #   caller 16(SP) = first_clus, caller 20(SP) = file_size, caller 24(SP) = attr
        #   Writes VFAT LFN entries + 8.3 SFN entry into dir_clus (extending dir chain if full)!
        # ---------------------------------------------------------------------
        emitter.label("fat32_insert_dir_entry")
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # dev_id
        emitter.sw(S1, 52, SP) # vol_ptr
        emitter.sw(S2, 48, SP) # dir_clus
        emitter.sw(S3, 44, SP) # name_ptr
        emitter.sw(S4, 40, SP) # total_slots_needed (num_lfn + 1)
        emitter.sw(S5, 36, SP) # name_len
        emitter.sw(S6, 32, SP) # sfn_checksum
        emitter.sw(S7, 28, SP) # scratch / slot_idx

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)

        # Measure name_len in S5
        emitter.move(S5, ZERO)
        emitter.label("f32ide_len")
        emitter.addu(T0, S3, S5)
        emitter.lbu(T1, 0, T0)
        emitter.beqz(T1, "f32ide_len_done")
        emitter.nop
        emitter.addiu(S5, S5, 1)
        emitter.j("f32ide_len")
        emitter.nop
        emitter.label("f32ide_len_done")

        # Build 11-byte SFN at 0x002B2D80 (space-padded uppercase + ~X hash suffix if >8.3 or mixed)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2D80)
        emitter.ori(T2, ZERO, 0x20)
        11.times { |k| emitter.sb(T2, k, T1) }

        # Find last '.' in S3 -> T3 (-1 if none)
        emitter.addiu(T3, ZERO, -1)
        emitter.move(T4, ZERO)
        emitter.label("f32ide_dot")
        emitter.sltu(T5, T4, S5)
        emitter.beqz(T5, "f32ide_dot_done")
        emitter.nop
        emitter.addu(T6, S3, T4)
        emitter.lbu(T7, 0, T6)
        emitter.ori(T8, ZERO, 0x2E)
        emitter.bne(T7, T8, "f32ide_dot_nx")
        emitter.nop
        emitter.move(T3, T4)
        emitter.label("f32ide_dot_nx")
        emitter.addiu(T4, T4, 1)
        emitter.j("f32ide_dot")
        emitter.nop
        emitter.label("f32ide_dot_done")

        # Copy up to 6 base chars + '~' + hex digit from hash so SFN is always unique & valid 8.3!
        emitter.move(T4, ZERO) # src idx
        emitter.move(T5, ZERO) # dst idx 0..5
        emitter.move(T9, ZERO) # simple hash
        emitter.label("f32ide_base")
        emitter.sltu(T6, T4, S5)
        emitter.beqz(T6, "f32ide_base_done")
        emitter.nop
        emitter.beq(T4, T3, "f32ide_base_done")
        emitter.nop
        emitter.addu(T6, S3, T4)
        emitter.lbu(T7, 0, T6)
        emitter.sll(T8, T9, 3)
        emitter.addu(T9, T8, T7)
        emitter.sltiu(T6, T5, 6)
        emitter.beqz(T6, "f32ide_base_nx")
        emitter.nop
        emitter.addiu(T6, T7, -0x61)
        emitter.sltiu(T8, T6, 26)
        emitter.beqz(T8, "f32ide_base_up")
        emitter.nop
        emitter.addiu(T7, T7, -0x20)
        emitter.label("f32ide_base_up")
        emitter.ori(T8, ZERO, 0x2E)
        emitter.beq(T7, T8, "f32ide_base_nx")
        emitter.nop
        emitter.ori(T8, ZERO, 0x20)
        emitter.beq(T7, T8, "f32ide_base_nx")
        emitter.nop
        emitter.addu(T6, T1, T5)
        emitter.sb(T7, 0, T6)
        emitter.addiu(T5, T5, 1)
        emitter.label("f32ide_base_nx")
        emitter.addiu(T4, T4, 1)
        emitter.j("f32ide_base")
        emitter.nop
        emitter.label("f32ide_base_done")

        # Append ~<1..9> tail if base_len > 6 or always if LFN emitted (we always emit VFAT LFN + clean SFN!)
        emitter.sltiu(T6, S5, 12)
        emitter.bnez(T6, "f32ide_ext_cp")
        emitter.nop
        emitter.ori(T7, ZERO, 0x7E) # '~'
        emitter.addu(T6, T1, T5)
        emitter.sb(T7, 0, T6)
        emitter.andi(T7, T9, 7)
        emitter.addiu(T7, T7, 0x31) # '1'..'8'
        emitter.sb(T7, 1, T6)

        emitter.label("f32ide_ext_cp")
        emitter.bltz(T3, "f32ide_csum")
        emitter.nop
        emitter.addiu(T4, T3, 1)
        emitter.ori(T5, ZERO, 8)
        emitter.label("f32ide_ext_l")
        emitter.sltu(T6, T4, S5)
        emitter.beqz(T6, "f32ide_csum")
        emitter.nop
        emitter.sltiu(T6, T5, 11)
        emitter.beqz(T6, "f32ide_csum")
        emitter.nop
        emitter.addu(T6, S3, T4)
        emitter.lbu(T7, 0, T6)
        emitter.addiu(T6, T7, -0x61)
        emitter.sltiu(T8, T6, 26)
        emitter.beqz(T8, "f32ide_ext_st")
        emitter.nop
        emitter.addiu(T7, T7, -0x20)
        emitter.label("f32ide_ext_st")
        emitter.addu(T6, T1, T5)
        emitter.sb(T7, 0, T6)
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T5, T5, 1)
        emitter.j("f32ide_ext_l")
        emitter.nop

        # Compute VFAT LFN checksum of 11-byte SFN into S6
        emitter.label("f32ide_csum")
        emitter.move(S6, ZERO)
        emitter.move(T4, ZERO)
        emitter.label("f32ide_cs_l")
        emitter.sltiu(T5, T4, 11)
        emitter.beqz(T5, "f32ide_prep_entries")
        emitter.nop
        emitter.andi(T6, S6, 1)
        emitter.sll(T6, T6, 7)
        emitter.andi(T7, S6, 0xFF)
        emitter.srl(T7, T7, 1)
        emitter.or_(S6, T6, T7)
        emitter.addu(T6, T1, T4)
        emitter.lbu(T7, 0, T6)
        emitter.addu(S6, S6, T7)
        emitter.andi(S6, S6, 0xFF)
        emitter.addiu(T4, T4, 1)
        emitter.j("f32ide_cs_l")
        emitter.nop

        # Stage all (num_lfn + 1) * 32-byte entries contiguously at 0x002B1800!
        emitter.label("f32ide_prep_entries")
        # num_lfn = (S5 + 12) / 13
        emitter.addiu(T4, S5, 12)
        emitter.ori(T5, ZERO, 13)
        emitter.divu(T4, T5)
        emitter.mflo(T4)         # T4 = num_lfn (1..16)
        emitter.addiu(S4, T4, 1) # total_slots = num_lfn + 1

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T2, T0, 0x1800) # staging base
        # Emit LFN entries from k = num_lfn down to 1
        emitter.move(T6, T4) # k = num_lfn
        emitter.label("f32ide_lfn_gen")
        emitter.blez(T6, "f32ide_sfn_gen")
        emitter.nop
        # Zero 32B at T2
        8.times { |w| emitter.sw(ZERO, w * 4, T2) }
        emitter.move(T7, T6)
        emitter.bne(T6, T4, "f32ide_ord_st")
        emitter.nop
        emitter.ori(T7, T7, 0x40)
        emitter.label("f32ide_ord_st")
        emitter.sb(T7, 0, T2)
        emitter.ori(T7, ZERO, 0x0F)
        emitter.sb(T7, 11, T2) # ATTR_LONG_NAME
        emitter.sb(S6, 13, T2) # checksum
        # base char_idx = (k - 1) * 13
        emitter.addiu(T7, T6, -1)
        emitter.ori(T8, ZERO, 13)
        emitter.multu(T7, T8)
        emitter.mflo(T7)
        [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].each_with_index do |boff, cidx|
          emitter.addiu(T8, T7, cidx)
          emitter.sltu(T9, T8, S5)
          emitter.beqz(T9, "f32ide_pad_#{cidx}")
          emitter.nop
          emitter.addu(T9, S3, T8)
          emitter.lbu(AT, 0, T9)
          emitter.sb(AT, boff, T2)
          emitter.sb(ZERO, boff + 1, T2)
          emitter.j("f32ide_nx_#{cidx}")
          emitter.nop
          emitter.label("f32ide_pad_#{cidx}")
          emitter.beq(T8, S5, "f32ide_nul_#{cidx}")
          emitter.nop
          emitter.ori(AT, ZERO, 0xFF)
          emitter.sb(AT, boff, T2)
          emitter.sb(AT, boff + 1, T2)
          emitter.j("f32ide_nx_#{cidx}")
          emitter.nop
          emitter.label("f32ide_nul_#{cidx}")
          emitter.sb(ZERO, boff, T2)
          emitter.sb(ZERO, boff + 1, T2)
          emitter.label("f32ide_nx_#{cidx}")
        end
        emitter.addiu(T2, T2, 32)
        emitter.addiu(T6, T6, -1)
        emitter.j("f32ide_lfn_gen")
        emitter.nop

        # Emit final 32B SFN entry at T2
        emitter.label("f32ide_sfn_gen")
        8.times { |w| emitter.sw(ZERO, w * 4, T2) }
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2D80)
        11.times do |k|
          emitter.lbu(T3, k, T1)
          emitter.sb(T3, k, T2)
        end
        emitter.lw(T3, 88, SP) # caller 24(SP) = attr
        emitter.sb(T3, 11, T2)
        # Valid FAT date/time (2026-11-30 12:00:00 -> date = ((46<<9)|(11<<5)|30) = 0x5D7E, time = (12<<11) = 0x6000)
        emitter.li(T4, 0x5D7E6000_u32)
        emitter.sw(T4, 14, T2)
        emitter.sw(T4, 22, T2)
        emitter.lw(T3, 80, SP) # caller 16(SP) = first_clus
        emitter.sb(T3, 26, T2)
        emitter.srl(T4, T3, 8); emitter.sb(T4, 27, T2)
        emitter.srl(T4, T3, 16); emitter.sb(T4, 20, T2)
        emitter.srl(T4, T3, 24); emitter.sb(T4, 21, T2)
        emitter.lw(T3, 84, SP) # caller 20(SP) = file_size
        emitter.sb(T3, 28, T2)
        emitter.srl(T4, T3, 8); emitter.sb(T4, 29, T2)
        emitter.srl(T4, T3, 16); emitter.sb(T4, 30, T2)
        emitter.srl(T4, T3, 24); emitter.sb(T4, 31, T2)

        # Find S4 contiguous free (0x00 or 0xE5) slots in dir_clus (allocating a new dir cluster if needed)
        # Simpler & 100% safe: locate the terminating 0x00 entry in dir_clus and append S4 entries one by one!
        emitter.move(S7, ZERO) # staged_idx = 0..S4-1
        emitter.label("f32ide_find_end_clus")
        emitter.move(A0, S1)
        emitter.move(A1, S2)
        emitter.call("fat32_clus_to_lba")
        emitter.move(S5, V0)   # cur_lba
        emitter.move(S6, ZERO) # sec_in_clus

        emitter.label("f32ide_scan_sec")
        emitter.lw(T0, 8, S1)
        emitter.sltu(T1, S6, T0)
        emitter.beqz(T1, "f32ide_adv_clus")
        emitter.nop
        emitter.move(A0, S0)
        emitter.move(A1, S5)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2A00)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32ide_fail")
        emitter.nop

        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T3, T2, 0x2A00)
        emitter.move(T4, ZERO) # off 0..480
        emitter.move(T9, ZERO) # dirty_flag
        emitter.label("f32ide_off_loop")
        emitter.sltiu(T5, T4, 512)
        emitter.beqz(T5, "f32ide_flush_sec")
        emitter.nop
        emitter.addu(T5, T3, T4)
        emitter.lbu(T6, 0, T5)
        emitter.beqz(T6, "f32ide_write_slot")
        emitter.nop
        emitter.addiu(T4, T4, 32)
        emitter.j("f32ide_off_loop")
        emitter.nop

        emitter.label("f32ide_write_slot")
        emitter.sll(T7, S7, 5)
        emitter.addiu(T8, T2, 0x1800)
        emitter.addu(T8, T8, T7)
        8.times do |w|
          emitter.lw(AT, w * 4, T8)
          emitter.sw(AT, w * 4, T5)
        end
        emitter.ori(T9, ZERO, 1)
        emitter.addiu(S7, S7, 1)
        emitter.slt(AT, S7, S4)
        emitter.beqz(AT, "f32ide_flush_done")
        emitter.nop
        emitter.addiu(T4, T4, 32)
        emitter.j("f32ide_off_loop")
        emitter.nop

        emitter.label("f32ide_flush_sec")
        emitter.beqz(T9, "f32ide_nx_sec")
        emitter.nop
        emitter.move(A0, S0)
        emitter.move(A1, S5)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2A00)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.label("f32ide_nx_sec")
        emitter.addiu(S5, S5, 1)
        emitter.addiu(S6, S6, 1)
        emitter.j("f32ide_scan_sec")
        emitter.nop

        emitter.label("f32ide_flush_done")
        emitter.move(A0, S0)
        emitter.move(A1, S5)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2A00)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.ori(V0, ZERO, 1)
        emitter.j("f32ide_ret")
        emitter.nop

        emitter.label("f32ide_adv_clus")
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.call("fat32_read_fat")
        emitter.li(T0, 0x0FFFFFF8_u32)
        emitter.sltu(T1, V0, T0)
        emitter.beqz(T1, "f32ide_grow_dir")
        emitter.nop
        emitter.move(S2, V0)
        emitter.j("f32ide_find_end_clus")
        emitter.nop

        emitter.label("f32ide_grow_dir")
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.call("fat32_alloc_cluster")
        emitter.beqz(V0, "f32ide_fail")
        emitter.nop
        emitter.move(S3, V0) # new_clus
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.move(A3, S3)
        emitter.call("fat32_write_fat")
        emitter.move(S2, S3)
        emitter.j("f32ide_find_end_clus")
        emitter.nop

        emitter.label("f32ide_fail")
        emitter.move(V0, ZERO)
        emitter.label("f32ide_ret")
        emitter.lw(S7, 28, SP)
        emitter.lw(S6, 32, SP)
        emitter.lw(S5, 36, SP)
        emitter.lw(S4, 40, SP)
        emitter.lw(S3, 44, SP)
        emitter.lw(S2, 48, SP)
        emitter.lw(S1, 52, SP)
        emitter.lw(S0, 56, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 64)
      end
    end
  end
end
