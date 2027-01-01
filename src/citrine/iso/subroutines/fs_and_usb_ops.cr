module Citrine
  module ISO
    class RuntimeSubroutines
      # -----------------------------------------------------------------------
      # Citrine_Fat32Format(A0 = dev_id 0..1, A1 = label_str -> V0 = 1/0)
      # Formats block device with Standard MBR (Type 0x0C FAT32 LBA at LBA 64) +
      # Standard Microsoft/Linux FAT32 VBR, FSInfo, Backup VBR, FAT1, FAT2, Root Dir!
      # -----------------------------------------------------------------------
      private def self.emit_fat32_format_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # dev_id
        emitter.sw(S1, 52, SP) # label_str
        emitter.sw(S2, 48, SP) # total_sectors
        emitter.sw(S3, 44, SP) # part_sectors
        emitter.sw(S4, 40, SP) # sec_per_fat
        emitter.sw(S5, 36, SP) # sec_per_clus
        emitter.sw(S6, 32, SP) # cur_lba
        emitter.sw(S7, 28, SP) # count

        emitter.andi(S0, A0, 1)
        emitter.move(S1, A1)
        emitter.call("cio_run_probe")

        emitter.lui(T0, PERIPH_UPPER)
        # Clear cached mount flag for S0
        emitter.sll(T1, S0, 5)
        emitter.addiu(T1, T1, 0x0060)
        emitter.addu(T1, T0, T1)
        emitter.sw(ZERO, 0, T1)

        emitter.bnez(S0, "f32fmt_usb_sz")
        emitter.nop
        emitter.lw(S2, 0x14, T0) # hdd_total_sectors
        emitter.j("f32fmt_chk_sz")
        emitter.nop
        emitter.label("f32fmt_usb_sz")
        emitter.lw(S2, 0x24, T0) # usb_msc_total_sectors

        emitter.label("f32fmt_chk_sz")
        emitter.sltiu(T2, S2, 1024) # require >= 512 KB
        emitter.bnez(T2, "f32fmt_fail")
        emitter.nop

        # part_lba = 64, part_sectors = total_sectors - 64
        emitter.addiu(S3, S2, -64)
        # Choose sec_per_clus: 8 if part_sectors >= 262144 (128 MB), else 1 (maximizes cluster count on compact images!)
        emitter.li(T2, 262_144)
        emitter.sltu(T3, S3, T2)
        emitter.bnez(T3, "f32fmt_spc1")
        emitter.nop
        emitter.ori(S5, ZERO, 8)
        emitter.j("f32fmt_calc_fat")
        emitter.nop
        emitter.label("f32fmt_spc1")
        emitter.ori(S5, ZERO, 1)

        emitter.label("f32fmt_calc_fat")
        # approx_clusters = S3 / S5; sec_per_fat = ((approx_clusters + 2) * 4 + 511) / 512 = (approx_clusters + 129) >> 7
        emitter.divu(S3, S5)
        emitter.mflo(T2)
        emitter.addiu(T2, T2, 129)
        emitter.srl(S4, T2, 7)
        emitter.sltiu(T3, S4, 8)
        emitter.beqz(T3, "f32fmt_spf_ok")
        emitter.nop
        emitter.ori(S4, ZERO, 8)
        emitter.label("f32fmt_spf_ok")

        # 1) Build & write Standard MBR at LBA 0 using fat_sec_buf0 (0x2800)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2800)
        emitter.ori(T2, ZERO, 128)
        emitter.move(T3, T1)
        emitter.label("f32fmt_zmbr")
        emitter.sw(ZERO, 0, T3); emitter.addiu(T3, T3, 4); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "f32fmt_zmbr"); emitter.nop

        emitter.li(T2, 0xC1725053_u32)
        emitter.sw(T2, 0x1B8, T1) # Disk signature
        emitter.addiu(T3, T1, 0x1BE)
        emitter.ori(T4, ZERO, 0x80); emitter.sb(T4, 0, T3) # active
        emitter.ori(T4, ZERO, 0x02); emitter.sb(T4, 2, T3)
        emitter.ori(T4, ZERO, 0x0C); emitter.sb(T4, 4, T3) # Partition Type 0x0C = FAT32 LBA!
        emitter.ori(T4, ZERO, 0xFE); emitter.sb(T4, 5, T3)
        emitter.ori(T4, ZERO, 0xFF); emitter.sb(T4, 6, T3); emitter.sb(T4, 7, T3)
        emitter.ori(T4, ZERO, 64)
        emitter.sb(T4, 8, T3) # start_lba = 64 (LE32)
        emitter.sb(S3, 12, T3)
        emitter.srl(T4, S3, 8); emitter.sb(T4, 13, T3)
        emitter.srl(T4, S3, 16); emitter.sb(T4, 14, T3)
        emitter.srl(T4, S3, 24); emitter.sb(T4, 15, T3)
        emitter.ori(T4, ZERO, 0x55); emitter.sb(T4, 510, T1)
        emitter.ori(T4, ZERO, 0xAA); emitter.sb(T4, 511, T1)

        emitter.move(A0, S0)
        emitter.move(A1, ZERO)
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32fmt_fail")
        emitter.nop

        # 2) Build & write FAT32 Volume Boot Record (BPB) at LBA 64 and Backup at LBA 70
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2800)
        emitter.ori(T2, ZERO, 128)
        emitter.move(T3, T1)
        emitter.label("f32fmt_zvbr")
        emitter.sw(ZERO, 0, T3); emitter.addiu(T3, T3, 4); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "f32fmt_zvbr"); emitter.nop

        emitter.ori(T2, ZERO, 0xEB); emitter.sb(T2, 0, T1)
        emitter.ori(T2, ZERO, 0x58); emitter.sb(T2, 1, T1)
        emitter.ori(T2, ZERO, 0x90); emitter.sb(T2, 2, T1)
        # OEM "MSWIN4.1"
        "MSWIN4.1".bytes.each_with_index do |b, idx|
          emitter.ori(T2, ZERO, b.to_i32)
          emitter.sb(T2, 3 + idx, T1)
        end
        emitter.ori(T2, ZERO, 0x02); emitter.sb(T2, 12, T1) # BytsPerSec = 512 (0x0200)
        emitter.sb(S5, 13, T1)                              # SecPerClus
        emitter.ori(T2, ZERO, 32); emitter.sb(T2, 14, T1)   # RsvdSecCnt = 32
        emitter.ori(T2, ZERO, 2); emitter.sb(T2, 16, T1)    # NumFATs = 2
        emitter.ori(T2, ZERO, 0xF8); emitter.sb(T2, 21, T1) # Media = 0xF8
        emitter.ori(T2, ZERO, 63); emitter.sb(T2, 24, T1)   # SecPerTrk = 63
        emitter.ori(T2, ZERO, 255); emitter.sb(T2, 26, T1)  # NumHeads = 255
        emitter.ori(T2, ZERO, 64); emitter.sb(T2, 28, T1)   # HiddSec = 64
        emitter.sw(S3, 32, T1)                              # TotSec32 (aligned +32!)
        emitter.sw(S4, 36, T1)                              # FATSz32 (aligned +36!)
        emitter.ori(T2, ZERO, 2); emitter.sw(T2, 44, T1)    # RootClus = 2 (aligned +44!)
        emitter.ori(T2, ZERO, 1); emitter.sh(T2, 48, T1)    # FSInfo = 1
        emitter.ori(T2, ZERO, 6); emitter.sh(T2, 50, T1)    # BkBootSec = 6
        emitter.ori(T2, ZERO, 0x80); emitter.sb(T2, 64, T1)
        emitter.ori(T2, ZERO, 0x29); emitter.sb(T2, 66, T1)
        emitter.ori(T2, ZERO, 0x32); emitter.sb(T2, 67, T1)
        emitter.ori(T2, ZERO, 0x72); emitter.sb(T2, 69, T1)
        emitter.ori(T2, ZERO, 0xC1); emitter.sb(T2, 70, T1)

        # Volume Label (+71..81, 11 space-padded chars)
        emitter.ori(T2, ZERO, 0x20)
        11.times { |k| emitter.sb(T2, 71 + k, T1) }
        emitter.lui(T3, 0x0010)
        emitter.sltu(T3, S1, T3)
        emitter.bnez(T3, "f32fmt_def_lbl")
        emitter.nop
        emitter.lbu(T3, 0, S1)
        emitter.beqz(T3, "f32fmt_def_lbl")
        emitter.nop
        emitter.move(T4, ZERO)
        emitter.label("f32fmt_lbl_cp")
        emitter.sltiu(T5, T4, 11)
        emitter.beqz(T5, "f32fmt_fstype")
        emitter.nop
        emitter.addu(T5, S1, T4)
        emitter.lbu(T6, 0, T5)
        emitter.beqz(T6, "f32fmt_fstype")
        emitter.nop
        emitter.addiu(T5, T6, -0x61)
        emitter.sltiu(T7, T5, 26)
        emitter.beqz(T7, "f32fmt_lbl_st")
        emitter.nop
        emitter.addiu(T6, T6, -0x20)
        emitter.label("f32fmt_lbl_st")
        emitter.addu(T5, T1, T4)
        emitter.sb(T6, 71, T5)
        emitter.addiu(T4, T4, 1)
        emitter.j("f32fmt_lbl_cp")
        emitter.nop

        emitter.label("f32fmt_def_lbl")
        "CITRINE".bytes.each_with_index do |b, idx|
          emitter.ori(T2, ZERO, b.to_i32)
          emitter.sb(T2, 71 + idx, T1)
        end

        emitter.label("f32fmt_fstype")
        "FAT32   ".bytes.each_with_index do |b, idx|
          emitter.ori(T2, ZERO, b.to_i32)
          emitter.sb(T2, 82 + idx, T1)
        end
        emitter.ori(T2, ZERO, 0x55); emitter.sb(T2, 510, T1)
        emitter.ori(T2, ZERO, 0xAA); emitter.sb(T2, 511, T1)

        emitter.move(A0, S0); emitter.ori(A1, ZERO, 64); emitter.move(A2, T1); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2800)
        emitter.move(A0, S0); emitter.ori(A1, ZERO, 70); emitter.move(A2, T1); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")

        # 3) Build & write FSInfo at LBA 65 and LBA 71
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2800)
        emitter.ori(T2, ZERO, 128); emitter.move(T3, T1)
        emitter.label("f32fmt_zfsi")
        emitter.sw(ZERO, 0, T3); emitter.addiu(T3, T3, 4); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "f32fmt_zfsi"); emitter.nop
        emitter.li(T2, 0x41615252_u32); emitter.sw(T2, 0, T1)
        emitter.li(T2, 0x61417272_u32); emitter.sw(T2, 484, T1)
        emitter.addiu(T2, ZERO, -1); emitter.sw(T2, 488, T1) # free_count unknown/auto
        emitter.ori(T2, ZERO, 3); emitter.sw(T2, 492, T1)    # nxt_free = 3
        emitter.ori(T2, ZERO, 0x55); emitter.sb(T2, 510, T1)
        emitter.ori(T2, ZERO, 0xAA); emitter.sb(T2, 511, T1)
        emitter.move(A0, S0); emitter.ori(A1, ZERO, 65); emitter.move(A2, T1); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2800)
        emitter.move(A0, S0); emitter.ori(A1, ZERO, 71); emitter.move(A2, T1); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")

        # 4) Zero FAT1 + FAT2 + Root Cluster 2 (LBA 96 .. 96 + 2*S4 + S5 - 1)
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2800)
        emitter.ori(T2, ZERO, 128); emitter.move(T3, T1)
        emitter.label("f32fmt_zfat")
        emitter.sw(ZERO, 0, T3); emitter.addiu(T3, T3, 4); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "f32fmt_zfat"); emitter.nop

        emitter.ori(S6, ZERO, 96) # fat1_lba = 64 + 32
        emitter.sll(S7, S4, 1)    # 2 * sec_per_fat
        emitter.addu(S7, S7, S5)  # + root cluster sectors
        emitter.label("f32fmt_zloop")
        emitter.blez(S7, "f32fmt_fat0")
        emitter.nop
        emitter.move(A0, S0); emitter.move(A1, S6)
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(A2, T0, 0x2800)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.addiu(S6, S6, 1)
        emitter.addiu(S7, S7, -1)
        emitter.j("f32fmt_zloop")
        emitter.nop

        # 5) Write FAT[0]=0x0FFFFFF8, FAT[1]=0x0FFFFFFF, FAT[2]=0x0FFFFFFF at LBA 96 and LBA 96 + S4
        emitter.label("f32fmt_fat0")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2800)
        emitter.li(T2, 0x0FFFFFF8_u32); emitter.sw(T2, 0, T1)
        emitter.li(T2, 0x0FFFFFFF_u32); emitter.sw(T2, 4, T1); emitter.sw(T2, 8, T1)
        emitter.move(A0, S0); emitter.ori(A1, ZERO, 96); emitter.move(A2, T1); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2800)
        emitter.addiu(A1, S4, 96)
        emitter.move(A0, S0); emitter.move(A2, T1); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")

        # Mount newly formatted volume to verify!
        emitter.move(A0, S0)
        emitter.call("fat32_mount")
        emitter.beqz(V0, "f32fmt_fail")
        emitter.nop
        emitter.ori(V0, ZERO, 1)
        emitter.j("f32fmt_ret")
        emitter.nop

        emitter.label("f32fmt_fail")
        emitter.move(V0, ZERO)
        emitter.label("f32fmt_ret")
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

      # -----------------------------------------------------------------------
      # Citrine_Fat32FreeSpaceKB(A0 = dev_id 0..1 -> V0 = free_kb)
      # Scans FAT1 up to data_clusters + 2 and multiplies free clusters by (sec_per_clus / 2) KB!
      # -----------------------------------------------------------------------
      private def self.emit_fat32_free_space_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # dev_id
        emitter.sw(S1, 36, SP) # vol_ptr
        emitter.sw(S2, 32, SP) # max_clus
        emitter.sw(S3, 28, SP) # sec_idx
        emitter.sw(S4, 24, SP) # free_cnt

        emitter.andi(S0, A0, 1)
        emitter.move(A0, S0)
        emitter.call("fat32_mount")
        emitter.beqz(V0, "f32fs_zero")
        emitter.nop
        emitter.move(S1, V0)

        emitter.lui(T0, PERIPH_UPPER)
        emitter.sll(T1, S0, 2)
        emitter.addu(T0, T0, T1)
        emitter.lw(T2, 0xC0, T0) # tot_sec_32
        emitter.lw(T3, 4, S1)    # part_lba
        emitter.lw(T4, 24, S1)   # data_lba
        emitter.subu(T4, T4, T3) # overhead_sec
        emitter.subu(T2, T2, T4) # data_sectors
        emitter.lw(T5, 8, S1)    # sec_per_clus
        emitter.divu(T2, T5)
        emitter.mflo(S2)
        emitter.addiu(S2, S2, 2) # max_clus_excl

        emitter.move(S3, ZERO)
        emitter.move(S4, ZERO)
        emitter.label("f32fs_sec")
        emitter.lw(T0, 20, S1) # sec_per_fat
        emitter.sltu(T1, S3, T0)
        emitter.beqz(T1, "f32fs_calc")
        emitter.nop
        emitter.sll(T1, S3, 7)
        emitter.sltu(T2, T1, S2)
        emitter.beqz(T2, "f32fs_calc")
        emitter.nop

        emitter.lw(T1, 12, S1)
        emitter.addu(A1, T1, S3)
        emitter.move(A0, S0)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2800)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "f32fs_calc")
        emitter.nop

        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T3, T2, 0x2800)
        emitter.move(T4, ZERO)
        emitter.label("f32fs_ent")
        emitter.sltiu(T5, T4, 128)
        emitter.beqz(T5, "f32fs_nx_sec")
        emitter.nop
        emitter.sll(T5, S3, 7)
        emitter.addu(T5, T5, T4)
        emitter.sltiu(T6, T5, 2)
        emitter.bnez(T6, "f32fs_nx_ent")
        emitter.nop
        emitter.sltu(T6, T5, S2)
        emitter.beqz(T6, "f32fs_calc")
        emitter.nop
        emitter.sll(T6, T4, 2)
        emitter.addu(T6, T3, T6)
        emitter.lw(T7, 0, T6)
        emitter.li(T8, 0x0FFFFFFF_u32)
        emitter.and_(T7, T7, T8)
        emitter.bnez(T7, "f32fs_nx_ent")
        emitter.nop
        emitter.addiu(S4, S4, 1)
        emitter.label("f32fs_nx_ent")
        emitter.addiu(T4, T4, 1)
        emitter.j("f32fs_ent")
        emitter.nop
        emitter.label("f32fs_nx_sec")
        emitter.addiu(S3, S3, 1)
        emitter.j("f32fs_sec")
        emitter.nop

        emitter.label("f32fs_calc")
        # free_sectors = S4 * sec_per_clus; free_kb = free_sectors >> 1
        emitter.lw(T0, 8, S1)
        emitter.multu(S4, T0)
        emitter.mflo(V0)
        emitter.srl(V0, V0, 1)
        emitter.j("f32fs_ret")
        emitter.nop
        emitter.label("f32fs_zero")
        emitter.move(V0, ZERO)
        emitter.label("f32fs_ret")
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      # -----------------------------------------------------------------------
      # Citrine_FsReadFile(A0 = path_str -> V0 = String ptr or 0 if not found)
      # Supports HDD install cache, DISC.TOC / .PAK optical extents (unbounded),
      # unbounded FILEIO (cdrom0:/host:/mc0:/mc1:), and unbounded FAT32 (hdd0:/mass:).
      # -----------------------------------------------------------------------
      private def self.emit_fs_read_file_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # kind / dev_id
        emitter.sw(S1, 52, SP) # norm_ptr / vol_ptr
        emitter.sw(S2, 48, SP) # fd / cur_clus
        emitter.sw(S3, 44, SP) # total_read / sec_in_clus
        emitter.sw(S4, 40, SP) # file_size / rem_bytes
        emitter.sw(S5, 36, SP) # disc_lba / cur_lba
        emitter.sw(S6, 32, SP) # dst_ptr
        emitter.sw(S7, 28, SP) # raw_path_str

        emitter.move(S7, A0)

        # 0. Transparent HDD install cache check (bare relative paths when enabled)
        emitter.call("cio_try_hdd_cache")
        emitter.beqz(V0, "fsrd_chk_vfs")
        emitter.nop
        emitter.move(S7, V0)
        emitter.j("fsrd_classify")
        emitter.nop

        # 1. Fast O(1) VFS / .PAK / DISC.TOC optical lookup (with GTA nearest-LBA replica selection!)
        emitter.label("fsrd_chk_vfs")
        emitter.move(A0, S7)
        emitter.call("cio_vfs_resolve")
        emitter.beqz(V0, "fsrd_classify")
        emitter.nop
        emitter.move(S5, V0) # disc_lba
        emitter.move(S4, V1) # byte_size

        emitter.addiu(A0, S4, 1)
        emitter.call("Citrine_StringAlloc")
        emitter.move(S6, V0)
        emitter.addu(T0, S6, S4)
        emitter.sb(ZERO, 0, T0)
        emitter.blez(S4, "fsrd_vfs_done")
        emitter.nop

        emitter.move(A0, S5)
        emitter.move(A1, ZERO)
        emitter.move(A2, S6)
        emitter.move(A3, S4)
        emitter.call("cio_cdvd_read_bytes")

        emitter.label("fsrd_vfs_done")
        emitter.move(V0, S6)
        emitter.j("fsrd_ret")
        emitter.nop

        # 2. Standard Path Router (FILEIO / MC / FAT32)
        emitter.label("fsrd_classify")
        emitter.move(A0, S7)
        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fsrd_fail")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)

        emitter.sltiu(T0, S0, 3)
        emitter.beqz(T0, "fsrd_fat32")
        emitter.nop

        # --- Unbounded FILEIO Read (cdrom0:, host:, mc0:, mc1:) ---
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.ori(T2, ZERO, 1) # O_RDONLY
        emitter.sw(T2, 0, T1)
        emitter.addiu(T3, T1, 4)
        emitter.move(T4, S1)
        emitter.label("fsrd_fio_cp")
        emitter.lbu(T5, 0, T4)
        emitter.sb(T5, 0, T3)
        emitter.beqz(T5, "fsrd_fio_open")
        emitter.nop
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T3, T3, 1)
        emitter.j("fsrd_fio_cp")
        emitter.nop

        emitter.label("fsrd_fio_open")
        emitter.addiu(A0, T0, 0x0200) # cd_fileio
        emitter.move(A1, ZERO)        # fno 0 = fioOpen
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP)
        emitter.ori(T2, ZERO, 16)
        emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S2, 0x0600, T0) # fd
        emitter.bltz(S2, "fsrd_fail")
        emitter.nop

        # Measure exact file size via fioLseek(fd, 0, SEEK_END = 2) + rewind fioLseek(fd, 0, SEEK_SET = 0)
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S2, 0, T1); emitter.sw(ZERO, 4, T1); emitter.ori(T2, ZERO, 2); emitter.sw(T2, 8, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 4); emitter.move(A2, T1); emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP); emitter.ori(T2, ZERO, 16); emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S4, 0x0600, T0) # S4 = file_size

        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S2, 0, T1); emitter.sw(ZERO, 4, T1); emitter.sw(ZERO, 8, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 4); emitter.move(A2, T1); emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP); emitter.ori(T2, ZERO, 16); emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")

        emitter.bgez(S4, "fsrd_fio_sz_ok")
        emitter.nop
        emitter.li(S4, 16_384) # fallback cap if stream is non-seekable
        emitter.label("fsrd_fio_sz_ok")

        # Allocate 16B-aligned String of S4 + 1 bytes directly on EE heap!
        emitter.addiu(A0, S4, 1)
        emitter.call("Citrine_StringAlloc")
        emitter.move(S6, V0)
        emitter.addu(T0, S6, S4)
        emitter.sb(ZERO, 0, T0)

        emitter.move(S3, ZERO) # total_read = 0
        emitter.label("fsrd_fio_chunk")
        emitter.sltu(T1, S3, S4)
        emitter.beqz(T1, "fsrd_fio_done")
        emitter.nop

        emitter.subu(T4, S4, S3)
        emitter.sltiu(T5, T4, 4096)
        emitter.bnez(T5, "fsrd_fio_req_ok")
        emitter.nop
        emitter.ori(T4, ZERO, 4096)
        emitter.label("fsrd_fio_req_ok")

        emitter.lui(T0, PERIPH_UPPER)
        # Zero fio_align_buf (64B at 0x0300)
        emitter.addiu(T2, T0, 0x0300)
        16.times { |w| emitter.sw(ZERO, w * 4, T2) }

        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S2, 0, T1) # fd
        emitter.addu(T3, S6, S3)
        emitter.sw(T3, 4, T1)  # ee_dst_buf (S6 is 16B aligned and S3 advances by 4096!)
        emitter.sw(T4, 8, T1)  # read chunk
        emitter.sw(T2, 12, T1) # fio_align_buf

        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 2) # fno 2 = fioRead
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP)
        emitter.ori(T5, ZERO, 16)
        emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")

        # Apply unaligned head (size1/dest1/buf1 at 0x0300/0x0308/0x0310) & tail (size2/dest2/buf2 at 0x0304/0x030C/0x0320)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T2, 0x0300, T0) # head_len (used by rom0:FILEIO whenever total read < 16 bytes!)
        emitter.blez(T2, "fsrd_fio_chk_tail")
        emitter.nop
        emitter.lw(T3, 0x0308, T0)    # head_dst_ee_ptr
        emitter.addiu(T4, T0, 0x0310) # align + 16 = head bytes!
        emitter.label("fsrd_fio_head_cp")
        emitter.lbu(T5, 0, T4)
        emitter.sb(T5, 0, T3)
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fsrd_fio_head_cp")
        emitter.nop

        emitter.label("fsrd_fio_chk_tail")
        emitter.lw(T2, 0x0304, T0) # tail_len
        emitter.blez(T2, "fsrd_fio_no_tail")
        emitter.nop
        emitter.lw(T3, 0x030C, T0)    # tail_dst_ee_ptr
        emitter.addiu(T4, T0, 0x0320) # align + 32 = tail bytes!
        emitter.label("fsrd_fio_tail_cp")
        emitter.lbu(T5, 0, T4)
        emitter.sb(T5, 0, T3)
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fsrd_fio_tail_cp")
        emitter.nop

        emitter.label("fsrd_fio_no_tail")
        emitter.lw(T1, 0x0600, T0) # bytes read
        emitter.blez(T1, "fsrd_fio_done")
        emitter.nop
        emitter.addu(S3, S3, T1)
        emitter.sltiu(T2, T1, 4096)
        emitter.beqz(T2, "fsrd_fio_chunk")
        emitter.nop

        emitter.label("fsrd_fio_done")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S2, 0, T1)
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 1) # fno 1 = fioClose
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 16)
        emitter.sw(T1, 16, SP)
        emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")

        emitter.addu(T0, S6, S3)
        emitter.sb(ZERO, 0, T0)
        emitter.sw(S3, -4, S6) # exact byte_len
        emitter.move(V0, S6)
        emitter.j("fsrd_ret")
        emitter.nop

        # --- FAT32 Read (hdd0:, mass:) ---
        emitter.label("fsrd_fat32")
        emitter.addiu(S0, S0, -3) # dev_id = 0 or 1
        emitter.move(A0, S0)
        emitter.call("fat32_mount")
        emitter.beqz(V0, "fsrd_fail")
        emitter.nop
        emitter.move(A1, V0)
        emitter.move(A0, S0)
        emitter.move(A2, S1)
        emitter.move(S1, V0) # vol_ptr
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fsrd_fail")
        emitter.nop
        emitter.lbu(T0, 0, V1)
        emitter.beqz(T0, "fsrd_fail")
        emitter.nop

        emitter.move(A2, V0) # parent_clus
        emitter.move(A3, V1) # leaf
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "fsrd_fail")
        emitter.nop

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0xF0, T0) # attr
        emitter.andi(T1, T1, 0x10)
        emitter.bnez(T1, "fsrd_fail") # cannot File.read a directory
        emitter.nop
        emitter.lw(S2, 0xE8, T0) # first_clus
        emitter.lw(S3, 0xEC, T0) # file_size

        # Allocate Crystal String of S3 + 1 bytes directly!
        emitter.addiu(A0, S3, 1)
        emitter.call("Citrine_StringAlloc")
        emitter.move(S6, V0) # S6 = String buffer
        emitter.addu(T0, S6, S3)
        emitter.sb(ZERO, 0, T0)
        emitter.blez(S3, "fsrd_fat_ret_str")
        emitter.nop

        emitter.move(S4, S3) # remaining bytes in S4, S6 = write cursor (save S6 base at 24(SP)!)
        emitter.sw(S6, 24, SP)

        emitter.label("fsrd_fat_clus")
        emitter.blez(S4, "fsrd_fat_done")
        emitter.nop
        emitter.sltiu(T0, S2, 2)
        emitter.bnez(T0, "fsrd_fat_done")
        emitter.nop
        emitter.li(T0, 0x0FFFFFF8_u32)
        emitter.sltu(T1, S2, T0)
        emitter.beqz(T1, "fsrd_fat_done")
        emitter.nop

        emitter.move(A0, S1)
        emitter.move(A1, S2)
        emitter.call("fat32_clus_to_lba")
        emitter.move(S5, V0)   # cur_lba
        emitter.move(S3, ZERO) # sec_in_clus

        emitter.label("fsrd_fat_sec")
        emitter.blez(S4, "fsrd_fat_done")
        emitter.nop
        emitter.lw(T0, 8, S1)
        emitter.sltu(T1, S3, T0)
        emitter.beqz(T1, "fsrd_fat_nx_clus")
        emitter.nop

        emitter.move(A0, S0)
        emitter.move(A1, S5)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2A00)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "fsrd_fat_done")
        emitter.nop

        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T3, T2, 0x2A00)
        emitter.ori(T4, ZERO, 512)
        emitter.slt(T5, S4, T4)
        emitter.beqz(T5, "fsrd_fat_cp_loop")
        emitter.nop
        emitter.move(T4, S4)
        emitter.label("fsrd_fat_cp_loop")
        emitter.blez(T4, "fsrd_fat_nx_sec")
        emitter.nop
        emitter.lbu(T6, 0, T3)
        emitter.sb(T6, 0, S6)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(S6, S6, 1)
        emitter.addiu(S4, S4, -1)
        emitter.addiu(T4, T4, -1)
        emitter.j("fsrd_fat_cp_loop")
        emitter.nop

        emitter.label("fsrd_fat_nx_sec")
        emitter.addiu(S5, S5, 1)
        emitter.addiu(S3, S3, 1)
        emitter.j("fsrd_fat_sec")
        emitter.nop

        emitter.label("fsrd_fat_nx_clus")
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.call("fat32_read_fat")
        emitter.move(S2, V0)
        emitter.j("fsrd_fat_clus")
        emitter.nop

        emitter.label("fsrd_fat_done")
        emitter.sb(ZERO, 0, S6)
        emitter.lw(V0, 24, SP)
        emitter.j("fsrd_ret")
        emitter.nop

        emitter.label("fsrd_fat_ret_str")
        emitter.move(V0, S6)
        emitter.j("fsrd_ret")
        emitter.nop

        emitter.label("fsrd_fail")
        emitter.move(V0, ZERO)
        emitter.label("fsrd_ret")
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

      # -----------------------------------------------------------------------
      # Citrine_FsWriteFile(A0 = path_str, A1 = data_ptr, A2 = byte_len_or_minus1 -> V0 = written or -1)
      # -----------------------------------------------------------------------
      private def self.emit_fs_write_file_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # kind / dev_id
        emitter.sw(S1, 52, SP) # norm_ptr / vol_ptr
        emitter.sw(S2, 48, SP) # src_ptr
        emitter.sw(S3, 44, SP) # byte_len
        emitter.sw(S4, 40, SP) # parent_clus / fd
        emitter.sw(S5, 36, SP) # first_clus
        emitter.sw(S6, 32, SP) # cur_clus / cur_lba
        emitter.sw(S7, 28, SP) # sec_idx / rem

        emitter.move(S2, A1)
        emitter.move(S3, A2)
        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, S2, T0)
        emitter.bnez(T0, "fswr_fail")
        emitter.nop

        # If byte_len < 0, detect Heap/Scratch Slice (0xF00B) or String (0xF005) header, else scan NUL!
        emitter.bgez(S3, "fswr_len_ready")
        emitter.nop
        emitter.andi(T0, S2, 0xF)
        emitter.bnez(T0, "fswr_strlen_start")
        emitter.nop
        emitter.lui(T0, 0x0040)
        emitter.sltu(T1, S2, T0)
        emitter.bnez(T1, "fswr_strlen_start")
        emitter.nop
        emitter.lui(T0, 0x0048)
        emitter.sltu(T1, S2, T0)
        emitter.bnez(T1, "fswr_chk_chunk_hdr")
        emitter.nop
        emitter.lui(T0, 0x00A0)
        emitter.sltu(T1, S2, T0)
        emitter.bnez(T1, "fswr_strlen_start")
        emitter.nop
        emitter.lui(T0, 0x01C0)
        emitter.sltu(T1, S2, T0)
        emitter.beqz(T1, "fswr_strlen_start")
        emitter.nop
        emitter.label("fswr_chk_chunk_hdr")
        emitter.lw(T0, -16, S2)
        emitter.li(T1, 0xC172A11E_u32) # MAGIC_ALIVE
        emitter.bne(T0, T1, "fswr_strlen_start")
        emitter.nop
        emitter.lw(T0, -8, S2)
        emitter.andi(T0, T0, 0xFFFF)
        emitter.ori(T1, ZERO, 0xF00B) # TypeKind::Slice
        emitter.bne(T0, T1, "fswr_chk_str_hdr")
        emitter.nop
        emitter.lw(T2, 4, S2) # count
        emitter.lw(T3, 8, S2) # stride
        emitter.mult(T2, T3)
        emitter.mflo(S3)
        emitter.lw(S2, 0, S2) # data_ptr
        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, S2, T0)
        emitter.bnez(T0, "fswr_fail")
        emitter.nop
        emitter.j("fswr_len_ready")
        emitter.nop
        emitter.label("fswr_chk_str_hdr")
        emitter.ori(T1, ZERO, 0xF005) # TypeKind::String
        emitter.bne(T0, T1, "fswr_strlen_start")
        emitter.nop
        emitter.lw(S3, -4, S2) # exact byte_len (preserves embedded NUL bytes!)
        emitter.bgez(S3, "fswr_len_ready")
        emitter.nop
        emitter.label("fswr_strlen_start")
        emitter.move(S3, ZERO)
        emitter.label("fswr_strlen")
        emitter.addu(T0, S2, S3)
        emitter.lbu(T1, 0, T0)
        emitter.beqz(T1, "fswr_len_ready")
        emitter.nop
        emitter.addiu(S3, S3, 1)
        emitter.j("fswr_strlen")
        emitter.nop

        emitter.label("fswr_len_ready")
        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)

        emitter.sltiu(T0, S0, 3)
        emitter.beqz(T0, "fswr_fat32")
        emitter.nop

        # --- FILEIO Write (host:, mc0:, mc1:) ---
        # On mc0:/mc1: (S0 == 2), pre-remove old file so rom0:MCMAN truncates cleanly,
        # and immediately call fioRmdir (fno = 8) to clean up Sony BIOS v1.60 FILEIO case 6 fallthrough!
        emitter.ori(T0, ZERO, 2)
        emitter.bne(S0, T0, "fswr_open_start")
        emitter.nop

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.move(T2, S1)
        emitter.move(T3, T1)
        emitter.label("fswr_rm_cp")
        emitter.lbu(T4, 0, T2)
        emitter.sb(T4, 0, T3)
        emitter.beqz(T4, "fswr_rm_do")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T3, T3, 1)
        emitter.j("fswr_rm_cp")
        emitter.nop
        emitter.label("fswr_rm_do")
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 6) # fioRemove
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP)
        emitter.ori(T4, ZERO, 16)
        emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.move(T2, S1)
        emitter.move(T3, T1)
        emitter.label("fswr_rmd_cp")
        emitter.lbu(T4, 0, T2)
        emitter.sb(T4, 0, T3)
        emitter.beqz(T4, "fswr_rmd_do")
        emitter.nop
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T3, T3, 1)
        emitter.j("fswr_rmd_cp")
        emitter.nop
        emitter.label("fswr_rmd_do")
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 8) # fioRmdir (cleans up BIOS v1.60 case 6->7 fallthrough)
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP)
        emitter.ori(T4, ZERO, 16)
        emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")

        # Open with O_WRONLY | O_CREAT | O_TRUNC (0x0602; for mc0: 0x0203)
        emitter.label("fswr_open_start")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.ori(T2, ZERO, 0x0203)
        emitter.ori(T3, ZERO, 2)
        emitter.beq(S0, T3, "fswr_open_fl")
        emitter.nop
        emitter.ori(T2, ZERO, 0x0602)
        emitter.label("fswr_open_fl")
        emitter.sw(T2, 0, T1)
        emitter.addiu(T3, T1, 4)
        emitter.move(T4, S1)
        emitter.label("fswr_op_cp")
        emitter.lbu(T5, 0, T4)
        emitter.sb(T5, 0, T3)
        emitter.beqz(T5, "fswr_op_do")
        emitter.nop
        emitter.addiu(T4, T4, 1)
        emitter.addiu(T3, T3, 1)
        emitter.j("fswr_op_cp")
        emitter.nop

        emitter.label("fswr_op_do")
        emitter.addiu(A0, T0, 0x0200)
        emitter.move(A1, ZERO) # fioOpen
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP)
        emitter.ori(T5, ZERO, 16)
        emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S4, 0x0600, T0) # fd
        emitter.bltz(S4, "fswr_fail")
        emitter.nop

        # Stream S3 bytes in 4096B chunks through 16B-aligned 0x002B4000
        emitter.move(S5, ZERO) # total_written = 0
        emitter.label("fswr_fio_loop")
        emitter.blez(S3, "fswr_fio_close")
        emitter.nop
        emitter.ori(S6, ZERO, 4096)
        emitter.slt(T4, S3, S6)
        emitter.beqz(T4, "fswr_stg_go")
        emitter.nop
        emitter.move(S6, S3)
        emitter.label("fswr_stg_go")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T2, T0, 0x4000)
        emitter.move(T3, S2)
        emitter.move(T4, S6)
        emitter.label("fswr_stg_cp")
        emitter.blez(T4, "fswr_stg_done")
        emitter.nop
        emitter.lbu(T5, 0, T3)
        emitter.sb(T5, 0, T2)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T4, T4, -1)
        emitter.j("fswr_stg_cp")
        emitter.nop

        emitter.label("fswr_stg_done")
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S4, 0, T1) # fd
        emitter.addiu(T2, T0, 0x4000)
        emitter.sw(T2, 4, T1)    # ee_src_buf (16B aligned)
        emitter.sw(S6, 8, T1)    # chunk size
        emitter.sw(ZERO, 12, T1) # mis = 0

        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 3) # fioWrite
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 64)
        emitter.sw(T1, 16, SP)
        emitter.ori(T5, ZERO, 16)
        emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T6, 0x0600, T0) # written in this chunk
        emitter.blez(T6, "fswr_fio_close")
        emitter.nop
        emitter.addu(S5, S5, T6)
        emitter.addu(S2, S2, T6)
        emitter.subu(S3, S3, T6)
        emitter.beq(T6, S6, "fswr_fio_loop")
        emitter.nop

        emitter.label("fswr_fio_close")

        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S4, 0, T1)
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 1) # fioClose
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 16)
        emitter.sw(T1, 16, SP)
        emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")

        emitter.move(V0, S5)
        emitter.j("fswr_ret")
        emitter.nop

        # --- FAT32 Write (hdd0:, mass:) ---
        emitter.label("fswr_fat32")
        emitter.addiu(S0, S0, -3)
        emitter.move(A0, S0)
        emitter.call("fat32_mount")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.move(A1, V0)
        emitter.move(A0, S0)
        emitter.move(A2, S1)
        emitter.move(S1, V0) # vol_ptr
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.lbu(T0, 0, V1)
        emitter.beqz(T0, "fswr_fail")
        emitter.nop
        emitter.move(S4, V0) # parent_clus

        # If file already exists in parent_clus, delete its old SFN + cluster chain first!
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S4)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A3, T0, 0x2D00)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "fswr_fat_alloc")
        emitter.nop
        # Mark old SFN 0xE5 & free chain
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S5, 0xE0, T0) # entry_lba
        emitter.lw(S6, 0xE4, T0) # entry_off
        emitter.lw(S7, 0xE8, T0) # old_clus
        emitter.move(A0, S0); emitter.move(A1, S5)
        emitter.addiu(A2, T0, 0x2A00); emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2A00); emitter.addu(T1, T1, S6)
        emitter.ori(T2, ZERO, 0xE5); emitter.sb(T2, 0, T1)
        emitter.move(A0, S0); emitter.move(A1, S5)
        emitter.addiu(A2, T0, 0x2A00); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S7)
        emitter.call("fat32_free_chain")

        # Allocate cluster chain & write data!
        emitter.label("fswr_fat_alloc")
        emitter.move(S5, ZERO) # first_clus = 0
        emitter.blez(S3, "fswr_fat_dirent")
        emitter.nop

        emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.call("fat32_alloc_cluster")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.move(S5, V0)   # first_clus
        emitter.move(S6, V0)   # cur_clus
        emitter.sw(S3, 24, SP) # save original total byte_len at 24(SP)!
        emitter.move(S7, S3)   # rem_bytes

        emitter.label("fswr_fat_clus_l")
        emitter.move(A0, S1); emitter.move(A1, S6)
        emitter.call("fat32_clus_to_lba")
        emitter.sw(V0, 20, SP)   # cur_lba at 20(SP)
        emitter.sw(ZERO, 16, SP) # sec_in_clus at 16(SP)

        emitter.label("fswr_fat_sec_l")
        emitter.blez(S7, "fswr_fat_data_done")
        emitter.nop
        emitter.lw(T0, 16, SP)
        emitter.lw(T1, 8, S1) # sec_per_clus
        emitter.sltu(T2, T0, T1)
        emitter.beqz(T2, "fswr_fat_chain_next")
        emitter.nop

        # Fill 512B sector at 0x2A00 with min(S7, 512) bytes from S2 (zero-padded)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2A00)
        emitter.ori(T2, ZERO, 128); emitter.move(T3, T1)
        emitter.label("fswr_zsec")
        emitter.sw(ZERO, 0, T3); emitter.addiu(T3, T3, 4); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fswr_zsec"); emitter.nop

        emitter.ori(T2, ZERO, 512)
        emitter.slt(T3, S7, T2)
        emitter.beqz(T3, "fswr_cp_s")
        emitter.nop
        emitter.move(T2, S7)
        emitter.label("fswr_cp_s")
        emitter.blez(T2, "fswr_wr_s")
        emitter.nop
        emitter.lbu(T4, 0, S2)
        emitter.sb(T4, 0, T1)
        emitter.addiu(S2, S2, 1)
        emitter.addiu(T1, T1, 1)
        emitter.addiu(S7, S7, -1)
        emitter.addiu(T2, T2, -1)
        emitter.j("fswr_cp_s")
        emitter.nop

        emitter.label("fswr_wr_s")
        emitter.move(A0, S0)
        emitter.lw(A1, 20, SP)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A2, T0, 0x2A00)
        emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.lw(T0, 20, SP); emitter.addiu(T0, T0, 1); emitter.sw(T0, 20, SP)
        emitter.lw(T0, 16, SP); emitter.addiu(T0, T0, 1); emitter.sw(T0, 16, SP)
        emitter.j("fswr_fat_sec_l")
        emitter.nop

        emitter.label("fswr_fat_chain_next")
        emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.call("fat32_alloc_cluster")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.move(S3, V0) # next_clus
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S6); emitter.move(A3, S3)
        emitter.call("fat32_write_fat")
        emitter.move(S6, S3)
        emitter.j("fswr_fat_clus_l")
        emitter.nop

        emitter.label("fswr_fat_data_done")
        emitter.lw(S3, 24, SP)

        emitter.label("fswr_fat_dirent")
        # Insert VFAT LFN + SFN entry (attr = 0x20 ARCHIVE) in parent_clus (S4) for leaf (0x2D00)
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.move(A2, S4)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(A3, T0, 0x2D00)
        emitter.sw(S5, 16, SP) # first_clus
        emitter.sw(S3, 20, SP) # file_size
        emitter.ori(T1, ZERO, 0x20)
        emitter.sw(T1, 24, SP) # attr = 0x20
        emitter.call("fat32_insert_dir_entry")
        emitter.beqz(V0, "fswr_fail")
        emitter.nop
        emitter.move(V0, S3)
        emitter.j("fswr_ret")
        emitter.nop

        emitter.label("fswr_fail")
        emitter.addiu(V0, ZERO, -1)
        emitter.label("fswr_ret")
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

      # -----------------------------------------------------------------------
      # Citrine_FsSize(A0 = path_str -> V0 = byte_size >= 0, or -1 if missing, -2 if dir)
      # Citrine_FsExists(A0 = path_str -> V0 = 1 if file or dir exists, 0 otherwise)
      # -----------------------------------------------------------------------
      private def self.emit_fs_size_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)

        emitter.move(S3, A0)

        # 0. Transparent HDD cache check
        emitter.call("cio_try_hdd_cache")
        emitter.beqz(V0, "fssz_chk_vfs")
        emitter.nop
        emitter.move(S3, V0)
        emitter.j("fssz_classify")
        emitter.nop

        # 1. Fast O(1) VFS / .PAK / DISC.TOC size lookup
        emitter.label("fssz_chk_vfs")
        emitter.move(A0, S3)
        emitter.call("cio_vfs_resolve")
        emitter.beqz(V0, "fssz_classify")
        emitter.nop
        emitter.move(V0, V1) # byte_size >= 0
        emitter.j("fssz_ret")
        emitter.nop

        emitter.label("fssz_classify")
        emitter.move(A0, S3)
        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fssz_no")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)

        emitter.sltiu(T0, S0, 3)
        emitter.beqz(T0, "fssz_fat")
        emitter.nop

        # Try fioOpen(O_RDONLY = 1) + fioLseek(SEEK_END = 2) + fioClose
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.ori(T2, ZERO, 1); emitter.sw(T2, 0, T1)
        emitter.addiu(T3, T1, 4); emitter.move(T4, S1)
        emitter.label("fssz_cp")
        emitter.lbu(T5, 0, T4); emitter.sb(T5, 0, T3); emitter.beqz(T5, "fssz_op"); emitter.nop
        emitter.addiu(T4, T4, 1); emitter.addiu(T3, T3, 1); emitter.j("fssz_cp"); emitter.nop

        emitter.label("fssz_op")
        emitter.addiu(A0, T0, 0x0200); emitter.move(A1, ZERO); emitter.move(A2, T1); emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T5, ZERO, 16); emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S2, 0x0600, T0)
        emitter.bltz(S2, "fssz_chk_dir")
        emitter.nop

        # fioLseek(fd, 0, 2)
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S2, 0, T1); emitter.sw(ZERO, 4, T1); emitter.ori(T2, ZERO, 2); emitter.sw(T2, 8, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 4); emitter.move(A2, T1); emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP); emitter.ori(T2, ZERO, 16); emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S1, 0x0600, T0) # file size!

        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S2, 0, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 1); emitter.move(A2, T1); emitter.ori(A3, ZERO, 16)
        emitter.sw(T1, 16, SP); emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")
        emitter.move(V0, S1)
        emitter.j("fssz_ret")
        emitter.nop

        emitter.label("fssz_chk_dir")
        # On cdrom0: ('c' = 0x63), rom0:CDVDMAN does not implement dopen and IOMAN falls back to nulldev (fd=2)!
        # Only report -2 (dir) on cdrom0: if path is root ("cdrom0:\"), otherwise return -1 (not found).
        emitter.lbu(T3, 0, S1)
        emitter.ori(T4, ZERO, 0x63) # 'c'
        emitter.bne(T3, T4, "fssz_do_dopen")
        emitter.nop
        emitter.lbu(T3, 8, S1) # byte after "cdrom0:\"
        emitter.bnez(T3, "fssz_no")
        emitter.nop
        emitter.addiu(V0, ZERO, -2)
        emitter.j("fssz_ret")
        emitter.nop

        # Try fioDopen (fno = 9) to see if path is an existing directory!
        emitter.label("fssz_do_dopen")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.move(T3, T1); emitter.move(T4, S1)
        emitter.label("fssz_dcp")
        emitter.lbu(T5, 0, T4); emitter.sb(T5, 0, T3); emitter.beqz(T5, "fssz_dop"); emitter.nop
        emitter.addiu(T4, T4, 1); emitter.addiu(T3, T3, 1); emitter.j("fssz_dcp"); emitter.nop
        emitter.label("fssz_dop")
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 9); emitter.move(A2, T1); emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T5, ZERO, 16); emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S2, 0x0600, T0)
        emitter.bltz(S2, "fssz_no")
        emitter.nop
        emitter.addiu(T1, T0, 0x0600); emitter.sw(S2, 0, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 10); emitter.move(A2, T1); emitter.ori(A3, ZERO, 16)
        emitter.sw(T1, 16, SP); emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")
        emitter.addiu(V0, ZERO, -2) # -2 = directory exists!
        emitter.j("fssz_ret")
        emitter.nop

        emitter.label("fssz_fat")
        emitter.addiu(S0, S0, -3)
        emitter.move(A0, S0); emitter.call("fat32_mount")
        emitter.beqz(V0, "fssz_no"); emitter.nop
        emitter.move(A1, V0); emitter.move(A0, S0); emitter.move(A2, S1); emitter.move(S1, V0)
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fssz_no"); emitter.nop
        emitter.lbu(T0, 0, V1)
        emitter.bnez(T0, "fssz_fat_scan")
        emitter.nop
        emitter.addiu(V0, ZERO, -2) # root dir exists!
        emitter.j("fssz_ret")
        emitter.nop
        emitter.label("fssz_fat_scan")
        emitter.move(A2, V0); emitter.move(A3, V1); emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "fssz_no"); emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0xF0, T0)
        emitter.andi(T1, T1, 0x10)
        emitter.beqz(T1, "fssz_fat_file")
        emitter.nop
        emitter.addiu(V0, ZERO, -2)
        emitter.j("fssz_ret")
        emitter.nop
        emitter.label("fssz_fat_file")
        emitter.lw(V0, 0xEC, T0)
        emitter.j("fssz_ret")
        emitter.nop

        emitter.label("fssz_no")
        emitter.addiu(V0, ZERO, -1)
        emitter.label("fssz_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      # -----------------------------------------------------------------------
      # Citrine_FsReadChunk(A0 = path_str, A1 = offset, A2 = dst_ptr, A3 = count -> V0 = bytes_read or -1)
      # Stateful / random-access streaming primitive backing File::Stream, File.read_bytes,
      # CBM2 model loading, CBT1 texture loading, VAG audio loading, and CVF1 video frame streaming!
      # -----------------------------------------------------------------------
      private def self.emit_fs_read_chunk_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -80)
        emitter.sw(RA, 76, SP)
        emitter.sw(S0, 72, SP) # raw_path / kind / dev_id
        emitter.sw(S1, 68, SP) # offset / skip_bytes / norm_ptr / vol_ptr
        emitter.sw(S2, 64, SP) # dst_ptr
        emitter.sw(S3, 60, SP) # rem_count
        emitter.sw(S4, 56, SP) # total_read
        emitter.sw(S5, 52, SP) # fd / cur_clus
        emitter.sw(S6, 48, SP) # sec_in_clus
        emitter.sw(S7, 44, SP) # byte_in_sec / cur_lba

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)
        emitter.move(S4, ZERO)

        emitter.bltz(S1, "fsrc_fail")
        emitter.nop
        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, S2, T0)
        emitter.bnez(T0, "fsrc_fail")
        emitter.nop

        emitter.bgtz(S3, "fsrc_chk_hdd")
        emitter.nop
        emitter.move(A0, S0)
        emitter.call("Citrine_FsSize")
        emitter.bltz(V0, "fsrc_fail")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.j("fsrc_ret")
        emitter.nop

        # 0. Transparent HDD cache check
        emitter.label("fsrc_chk_hdd")
        emitter.move(A0, S0)
        emitter.call("cio_try_hdd_cache")
        emitter.beqz(V0, "fsrc_chk_vfs")
        emitter.nop
        emitter.move(S0, V0)
        emitter.j("fsrc_classify")
        emitter.nop

        # 1. Fast VFS / .PAK / DISC.TOC extent read
        emitter.label("fsrc_chk_vfs")
        emitter.move(A0, S0)
        emitter.call("cio_vfs_resolve")
        emitter.beqz(V0, "fsrc_classify")
        emitter.nop
        # V0 = disc_lba, V1 = byte_size
        emitter.sltu(T0, S1, V1)
        emitter.beqz(T0, "fsrc_eof") # offset >= byte_size -> 0 bytes read
        emitter.nop
        emitter.subu(T1, V1, S1) # avail = byte_size - offset
        emitter.sltu(T2, S3, T1)
        emitter.bnez(T2, "fsrc_vfs_go")
        emitter.nop
        emitter.move(S3, T1)
        emitter.label("fsrc_vfs_go")
        emitter.move(A0, V0)
        emitter.move(A1, S1)
        emitter.move(A2, S2)
        emitter.move(A3, S3)
        emitter.call("cio_cdvd_read_bytes")
        emitter.j("fsrc_ret")
        emitter.nop

        emitter.label("fsrc_eof")
        emitter.move(V0, ZERO)
        emitter.j("fsrc_ret")
        emitter.nop

        # 2. FILEIO / MC / FAT32
        emitter.label("fsrc_classify")
        emitter.sw(S1, 36, SP) # save requested offset at 36(SP)
        emitter.move(A0, S0)
        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fsrc_fail")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)

        emitter.sltiu(T0, S0, 3)
        emitter.beqz(T0, "fsrc_fat32")
        emitter.nop

        # --- FILEIO seek + 4096B aligned staging read ---
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.ori(T2, ZERO, 1); emitter.sw(T2, 0, T1)
        emitter.addiu(T3, T1, 4); emitter.move(T4, S1)
        emitter.label("fsrc_fio_cp")
        emitter.lbu(T5, 0, T4); emitter.sb(T5, 0, T3); emitter.beqz(T5, "fsrc_fio_open"); emitter.nop
        emitter.addiu(T4, T4, 1); emitter.addiu(T3, T3, 1); emitter.j("fsrc_fio_cp"); emitter.nop

        emitter.label("fsrc_fio_open")
        emitter.addiu(A0, T0, 0x0200); emitter.move(A1, ZERO); emitter.move(A2, T1); emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T2, ZERO, 16); emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S5, 0x0600, T0) # fd
        emitter.bltz(S5, "fsrc_fail")
        emitter.nop

        emitter.lw(T6, 36, SP) # offset
        emitter.blez(T6, "fsrc_fio_loop")
        emitter.nop
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S5, 0, T1); emitter.sw(T6, 4, T1); emitter.sw(ZERO, 8, T1) # SEEK_SET = 0
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 4); emitter.move(A2, T1); emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP); emitter.ori(T2, ZERO, 16); emitter.sw(T2, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T2, 0x0600, T0)
        emitter.bltz(T2, "fsrc_fio_close")
        emitter.nop

        emitter.label("fsrc_fio_loop")
        emitter.blez(S3, "fsrc_fio_close")
        emitter.nop
        emitter.ori(S6, ZERO, 4096)
        emitter.slt(T1, S3, S6)
        emitter.beqz(T1, "fsrc_fio_do")
        emitter.nop
        emitter.move(S6, S3)
        emitter.label("fsrc_fio_do")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T2, T0, 0x0300)
        16.times { |w| emitter.sw(ZERO, w * 4, T2) }
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S5, 0, T1)
        emitter.addiu(T3, T0, 0x4000) # 16B-aligned staging buffer
        emitter.sw(T3, 4, T1)
        emitter.sw(S6, 8, T1)
        emitter.sw(T2, 12, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 2); emitter.move(A2, T1); emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP); emitter.ori(T5, ZERO, 16); emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T2, 0x0300, T0)
        emitter.blez(T2, "fsrc_fio_chk_t2")
        emitter.nop
        emitter.lw(T3, 0x0308, T0)
        emitter.addiu(T4, T0, 0x0310)
        emitter.label("fsrc_fio_hcp")
        emitter.lbu(T5, 0, T4); emitter.sb(T5, 0, T3)
        emitter.addiu(T4, T4, 1); emitter.addiu(T3, T3, 1); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fsrc_fio_hcp"); emitter.nop

        emitter.label("fsrc_fio_chk_t2")
        emitter.lw(T2, 0x0304, T0)
        emitter.blez(T2, "fsrc_fio_nt")
        emitter.nop
        emitter.lw(T3, 0x030C, T0)
        emitter.addiu(T4, T0, 0x0320)
        emitter.label("fsrc_fio_tcp")
        emitter.lbu(T5, 0, T4); emitter.sb(T5, 0, T3)
        emitter.addiu(T4, T4, 1); emitter.addiu(T3, T3, 1); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fsrc_fio_tcp"); emitter.nop

        emitter.label("fsrc_fio_nt")
        emitter.lw(T1, 0x0600, T0) # got
        emitter.blez(T1, "fsrc_fio_close")
        emitter.nop
        emitter.addiu(T3, T0, 0x4000)
        emitter.move(T2, T1)
        emitter.label("fsrc_fio_out_cp")
        emitter.lbu(T4, 0, T3)
        emitter.sb(T4, 0, S2)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(S2, S2, 1)
        emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fsrc_fio_out_cp")
        emitter.nop

        emitter.addu(S4, S4, T1)
        emitter.subu(S3, S3, T1)
        emitter.beq(T1, S6, "fsrc_fio_loop")
        emitter.nop

        emitter.label("fsrc_fio_close")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600); emitter.sw(S5, 0, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 1); emitter.move(A2, T1); emitter.ori(A3, ZERO, 16)
        emitter.sw(T1, 16, SP); emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")
        emitter.move(V0, S4)
        emitter.j("fsrc_ret")
        emitter.nop

        # --- FAT32 seek + cluster-skip + sector read ---
        emitter.label("fsrc_fat32")
        emitter.addiu(S0, S0, -3)
        emitter.move(A0, S0)
        emitter.call("fat32_mount")
        emitter.beqz(V0, "fsrc_fail")
        emitter.nop
        emitter.move(A1, V0)
        emitter.move(A0, S0)
        emitter.move(A2, S1)
        emitter.move(S1, V0) # vol_ptr
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fsrc_fail")
        emitter.nop
        emitter.lbu(T0, 0, V1)
        emitter.beqz(T0, "fsrc_fail")
        emitter.nop
        emitter.move(A2, V0); emitter.move(A3, V1); emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "fsrc_fail")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0xF0, T0)
        emitter.andi(T1, T1, 0x10)
        emitter.bnez(T1, "fsrc_fail")
        emitter.nop
        emitter.lw(S5, 0xE8, T0) # first_clus
        emitter.lw(T2, 0xEC, T0) # file_size
        emitter.lw(T3, 36, SP)   # offset
        emitter.sltu(T4, T3, T2)
        emitter.beqz(T4, "fsrc_eof")
        emitter.nop
        emitter.subu(T4, T2, T3) # avail = file_size - offset
        emitter.sltu(T5, S3, T4)
        emitter.bnez(T5, "fsrc_fat_skip_init")
        emitter.nop
        emitter.move(S3, T4)

        # Skip full clusters via FAT without reading data sectors
        emitter.label("fsrc_fat_skip_init")
        emitter.lw(S7, 36, SP) # skip_bytes
        emitter.label("fsrc_fat_skip_loop")
        emitter.lw(T0, 8, S1)  # sec_per_clus
        emitter.sll(T0, T0, 9) # clus_bytes = sec_per_clus * 512
        emitter.sltu(T1, S7, T0)
        emitter.bnez(T1, "fsrc_fat_skip_done")
        emitter.nop
        emitter.subu(S7, S7, T0)
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S5)
        emitter.call("fat32_read_fat")
        emitter.move(S5, V0)
        emitter.sltiu(T2, S5, 2)
        emitter.bnez(T2, "fsrc_eof")
        emitter.nop
        emitter.li(T2, 0x0FFFFFF8_u32)
        emitter.sltu(T3, S5, T2)
        emitter.beqz(T3, "fsrc_eof")
        emitter.nop
        emitter.j("fsrc_fat_skip_loop")
        emitter.nop

        emitter.label("fsrc_fat_skip_done")
        emitter.srl(S6, S7, 9)    # initial sec_in_clus
        emitter.andi(S7, S7, 511) # initial byte_in_sec
        emitter.sw(S7, 32, SP)    # save byte_in_sec at 32(SP)

        emitter.label("fsrc_fat_clus")
        emitter.blez(S3, "fsrc_fat_done")
        emitter.nop
        emitter.sltiu(T0, S5, 2)
        emitter.bnez(T0, "fsrc_fat_done")
        emitter.nop
        emitter.li(T0, 0x0FFFFFF8_u32)
        emitter.sltu(T1, S5, T0)
        emitter.beqz(T1, "fsrc_fat_done")
        emitter.nop

        emitter.move(A0, S1)
        emitter.move(A1, S5)
        emitter.call("fat32_clus_to_lba")
        emitter.addu(S7, V0, S6) # cur_lba = clus_lba + sec_in_clus

        emitter.label("fsrc_fat_sec")
        emitter.blez(S3, "fsrc_fat_done")
        emitter.nop
        emitter.lw(T0, 8, S1)
        emitter.sltu(T1, S6, T0)
        emitter.beqz(T1, "fsrc_fat_nx_clus")
        emitter.nop

        emitter.move(A0, S0)
        emitter.move(A1, S7)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(A2, T2, 0x2A00)
        emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.beqz(V0, "fsrc_fat_done")
        emitter.nop

        emitter.lw(T1, 32, SP) # byte_in_sec (non-zero only on very first sector)
        emitter.sw(ZERO, 32, SP)
        emitter.lui(T2, PERIPH_UPPER)
        emitter.addiu(T3, T2, 0x2A00)
        emitter.addu(T3, T3, T1)
        emitter.ori(T4, ZERO, 512)
        emitter.subu(T4, T4, T1) # avail in sector
        emitter.slt(T5, S3, T4)
        emitter.beqz(T5, "fsrc_fat_cp")
        emitter.nop
        emitter.move(T4, S3)
        emitter.label("fsrc_fat_cp")
        emitter.blez(T4, "fsrc_fat_nx_sec")
        emitter.nop
        emitter.lbu(T6, 0, T3)
        emitter.sb(T6, 0, S2)
        emitter.addiu(T3, T3, 1)
        emitter.addiu(S2, S2, 1)
        emitter.addiu(S3, S3, -1)
        emitter.addiu(S4, S4, 1)
        emitter.addiu(T4, T4, -1)
        emitter.j("fsrc_fat_cp")
        emitter.nop

        emitter.label("fsrc_fat_nx_sec")
        emitter.addiu(S7, S7, 1)
        emitter.addiu(S6, S6, 1)
        emitter.j("fsrc_fat_sec")
        emitter.nop

        emitter.label("fsrc_fat_nx_clus")
        emitter.move(S6, ZERO)
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S5)
        emitter.call("fat32_read_fat")
        emitter.move(S5, V0)
        emitter.j("fsrc_fat_clus")
        emitter.nop

        emitter.label("fsrc_fat_done")
        emitter.move(V0, S4)
        emitter.j("fsrc_ret")
        emitter.nop

        emitter.label("fsrc_fail")
        emitter.addiu(V0, ZERO, -1)
        emitter.label("fsrc_ret")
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
      end

      # -----------------------------------------------------------------------
      # Citrine_CdvdReadSectors(A0 = lba, A1 = count, A2 = dst_ptr -> V0 = 1/0)
      # -----------------------------------------------------------------------
      private def self.emit_cdvd_read_sectors_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.blez(A1, "cdrs_fail")
        emitter.nop
        emitter.sll(S0, A1, 11) # expected_bytes = count * 2048
        emitter.move(A3, S0)
        emitter.move(A1, ZERO)
        emitter.call("cio_cdvd_read_bytes")
        emitter.bne(V0, S0, "cdrs_fail")
        emitter.nop
        emitter.ori(V0, ZERO, 1)
        emitter.j("cdrs_ret")
        emitter.nop
        emitter.label("cdrs_fail")
        emitter.move(V0, ZERO)
        emitter.label("cdrs_ret")
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end

      # -----------------------------------------------------------------------
      # Citrine_VfsControl(A0 = op, A1 = arg0, A2 = arg1 -> V0)
      # ops:
      #   0: resolve_lba(path_str) -> disc_lba (or 0)
      #   1: last_optical_lba -> lba
      #   2: set_last_optical_lba(lba) -> lba
      #   3: set_active_zone(zone_id) -> zone_start_lba (positions head in zone!)
      #   4: active_zone -> zone_id
      #   5: set_host_override(0/1) -> flag
      #   6: last_resolved_size -> byte_size
      #   7: set_hdd_cache_active(0/1) -> flag
      #   8: hdd_cache_active? -> 0/1
      # -----------------------------------------------------------------------
      private def self.emit_vfs_control_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.lui(T0, PERIPH_UPPER)

        emitter.beqz(S0, "vfsc_op0")
        emitter.nop
        emitter.ori(T1, ZERO, 1); emitter.beq(S0, T1, "vfsc_op1"); emitter.nop
        emitter.ori(T1, ZERO, 2); emitter.beq(S0, T1, "vfsc_op2"); emitter.nop
        emitter.ori(T1, ZERO, 3); emitter.beq(S0, T1, "vfsc_op3"); emitter.nop
        emitter.ori(T1, ZERO, 4); emitter.beq(S0, T1, "vfsc_op4"); emitter.nop
        emitter.ori(T1, ZERO, 5); emitter.beq(S0, T1, "vfsc_op5"); emitter.nop
        emitter.ori(T1, ZERO, 6); emitter.beq(S0, T1, "vfsc_op6"); emitter.nop
        emitter.ori(T1, ZERO, 7); emitter.beq(S0, T1, "vfsc_op7"); emitter.nop
        emitter.ori(T1, ZERO, 9); emitter.beq(S0, T1, "vfsc_op9"); emitter.nop
        emitter.lw(V0, 0x0120, T0) # op 8: hdd_cache_active
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op0")
        emitter.move(A0, S1)
        emitter.call("cio_vfs_resolve")
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op1")
        emitter.lw(V0, 0x010C, T0)
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op2")
        emitter.sw(S1, 0x010C, T0)
        emitter.move(V0, S1)
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op3")
        emitter.sw(S1, 0x0110, T0) # vfs_active_zone
        emitter.blez(S1, "vfsc_op3_zero")
        emitter.nop
        emitter.call("cio_ensure_disc_toc")
        emitter.beqz(V0, "vfsc_op3_zero")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0x0104, T0) # toc_ptr
        emitter.lw(T2, 0x0108, T0) # entry_count
        emitter.addiu(T3, T1, 16)
        emitter.label("vfsc_zscan")
        emitter.blez(T2, "vfsc_op3_zero")
        emitter.nop
        emitter.lhu(T4, 16, T3) # entry.zone_id
        emitter.beq(T4, S1, "vfsc_zfound")
        emitter.nop
        emitter.addiu(T3, T3, 64)
        emitter.addiu(T2, T2, -1)
        emitter.j("vfsc_zscan")
        emitter.nop
        emitter.label("vfsc_zfound")
        emitter.lw(V0, 8, T3)      # entry.disc_lba
        emitter.sw(V0, 0x010C, T0) # position vfs_last_optical_lba at start of zone!
        emitter.j("vfsc_ret")
        emitter.nop
        emitter.label("vfsc_op3_zero")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(V0, 0x010C, T0)
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op4")
        emitter.lw(V0, 0x0110, T0)
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op5")
        emitter.sw(S1, 0x0118, T0)
        emitter.move(V0, S1)
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op6")
        emitter.lw(V0, 0x011C, T0)
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op7")
        emitter.sw(S1, 0x0120, T0)
        emitter.move(V0, S1)
        emitter.j("vfsc_ret")
        emitter.nop

        # op 9: install_to_hdd(src_path_str) -> 1 on success, 0 on failure
        emitter.label("vfsc_op9")
        # Temporarily disable HDD cache lookup while reading source from optical/host
        emitter.lw(S2, 0x0120, T0)
        emitter.sw(ZERO, 0x0120, T0)
        emitter.move(A0, S1)
        emitter.call("Citrine_FsReadFile")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.sw(S2, 0x0120, T0)
        emitter.beqz(V0, "vfsc_op9_fail")
        emitter.nop
        emitter.move(S2, V0)   # heap String payload ptr
        emitter.lw(S3, -4, S2) # exact byte_len!

        # Ensure "hdd0:/CACHE" directory exists
        emitter.addiu(T1, T0, 0x0500)
        "hdd0:/CACHE".bytes.each_with_index do |b, idx|
          emitter.ori(T2, ZERO, b.to_i32)
          emitter.sb(T2, idx, T1)
        end
        emitter.sb(ZERO, 11, T1)
        emitter.move(A0, T1)
        emitter.call("Citrine_FsMkdir")

        # Build "hdd0:/CACHE/<flat_key>" in 0x002B0500
        emitter.move(A0, S1)
        emitter.move(A1, ZERO)
        emitter.call("cio_build_hdd_cache_path")
        emitter.beqz(V0, "vfsc_op9_free_fail")
        emitter.nop

        emitter.move(A0, V0)
        emitter.move(A1, S2)
        emitter.move(A2, S3)
        emitter.call("Citrine_FsWriteFile")
        emitter.move(S3, V0)

        emitter.move(A0, S2)
        emitter.call("Citrine_PointerFree")
        emitter.bltz(S3, "vfsc_op9_fail")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.ori(V0, ZERO, 1)
        emitter.sw(V0, 0x0120, T0) # enable HDD cache automatically!
        emitter.j("vfsc_ret")
        emitter.nop

        emitter.label("vfsc_op9_free_fail")
        emitter.move(A0, S2)
        emitter.call("Citrine_PointerFree")
        emitter.label("vfsc_op9_fail")
        emitter.move(V0, ZERO)

        emitter.label("vfsc_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      private def self.emit_fs_exists_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.call("Citrine_FsSize")
        # V0 == -1 means not found; V0 >= 0 (file) or V0 == -2 (dir) means exists!
        emitter.addiu(T0, ZERO, -1)
        emitter.beq(V0, T0, "fsex_no")
        emitter.nop
        emitter.ori(V0, ZERO, 1)
        emitter.j("fsex_ret")
        emitter.nop
        emitter.label("fsex_no")
        emitter.move(V0, ZERO)
        emitter.label("fsex_ret")
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end

      # -----------------------------------------------------------------------
      # Citrine_FsDelete(A0 = path_str -> V0 = 1/0)
      # -----------------------------------------------------------------------
      private def self.emit_fs_delete_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)

        emitter.move(S3, A0) # save raw path_str
        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fsdel_fail")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)
        emitter.sltiu(T0, S0, 3)
        emitter.beqz(T0, "fsdel_fat")
        emitter.nop

        # Confirm file exists before calling fioRemove (fno=6), since BIOS v1.60 FILEIO case 6
        # falls through into case 7 (fioMkdir) and returns mkdir's 0 even if remove failed!
        emitter.move(A0, S3)
        emitter.call("Citrine_FsSize")
        emitter.bltz(V0, "fsdel_fail")
        emitter.nop
        emitter.move(A0, S3)
        emitter.call("cio_classify_path")
        emitter.move(S1, V1)

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.move(T2, S1); emitter.move(T3, T1)
        emitter.label("fsdel_cp")
        emitter.lbu(T4, 0, T2); emitter.sb(T4, 0, T3); emitter.beqz(T4, "fsdel_do"); emitter.nop
        emitter.addiu(T2, T2, 1); emitter.addiu(T3, T3, 1); emitter.j("fsdel_cp"); emitter.nop
        emitter.label("fsdel_do")
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 6) # fioRemove
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T4, ZERO, 16); emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")

        # Immediately call fioRmdir (fno = 8) to remove the empty directory created by BIOS v1.60 case 6->7 fallthrough
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.move(T2, S1); emitter.move(T3, T1)
        emitter.label("fsdel_rmd_cp")
        emitter.lbu(T4, 0, T2); emitter.sb(T4, 0, T3); emitter.beqz(T4, "fsdel_rmd_do"); emitter.nop
        emitter.addiu(T2, T2, 1); emitter.addiu(T3, T3, 1); emitter.j("fsdel_rmd_cp"); emitter.nop
        emitter.label("fsdel_rmd_do")
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 8) # fioRmdir
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T4, ZERO, 16); emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")

        emitter.ori(V0, ZERO, 1)
        emitter.j("fsdel_ret")
        emitter.nop

        emitter.label("fsdel_fat")
        emitter.addiu(S0, S0, -3)
        emitter.move(A0, S0); emitter.call("fat32_mount")
        emitter.beqz(V0, "fsdel_fail"); emitter.nop
        emitter.move(A1, V0); emitter.move(A0, S0); emitter.move(A2, S1); emitter.move(S1, V0)
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fsdel_fail"); emitter.nop
        emitter.lbu(T0, 0, V1); emitter.beqz(T0, "fsdel_fail"); emitter.nop
        emitter.move(A2, V0); emitter.move(A3, V1); emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "fsdel_fail"); emitter.nop

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S2, 0xE0, T0) # entry_lba
        emitter.lw(S3, 0xE4, T0) # entry_off
        emitter.move(A0, S0); emitter.move(A1, S2)
        emitter.addiu(A2, T0, 0x2A00); emitter.move(A3, ZERO)
        emitter.call("cio_single_sector_io")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2A00); emitter.addu(T1, T1, S3)
        emitter.ori(T2, ZERO, 0xE5); emitter.sb(T2, 0, T1)
        emitter.move(A0, S0); emitter.move(A1, S2)
        emitter.addiu(A2, T0, 0x2A00); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(A2, 0xE8, T0)
        emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.call("fat32_free_chain")
        emitter.ori(V0, ZERO, 1)
        emitter.j("fsdel_ret")
        emitter.nop

        emitter.label("fsdel_fail")
        emitter.move(V0, ZERO)
        emitter.label("fsdel_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      # -----------------------------------------------------------------------
      # Citrine_FsMkdir(A0 = path_str -> V0 = 1/0)
      # -----------------------------------------------------------------------
      private def self.emit_fs_mkdir_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.sw(S2, 32, SP)
        emitter.sw(S3, 28, SP)

        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fsmk_fail")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)
        emitter.sltiu(T0, S0, 3)
        emitter.beqz(T0, "fsmk_fat")
        emitter.nop

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.move(T2, S1); emitter.move(T3, T1)
        emitter.label("fsmk_cp")
        emitter.lbu(T4, 0, T2); emitter.sb(T4, 0, T3); emitter.beqz(T4, "fsmk_do"); emitter.nop
        emitter.addiu(T2, T2, 1); emitter.addiu(T3, T3, 1); emitter.j("fsmk_cp"); emitter.nop
        emitter.label("fsmk_do")
        emitter.addiu(A0, T0, 0x0200)
        emitter.ori(A1, ZERO, 7) # fioMkdir
        emitter.move(A2, T1)
        emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T4, ZERO, 16); emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0x0600, T0)
        emitter.bltz(T1, "fsmk_fail")
        emitter.nop
        emitter.ori(V0, ZERO, 1)
        emitter.j("fsmk_ret")
        emitter.nop

        emitter.label("fsmk_fat")
        emitter.addiu(S0, S0, -3)
        emitter.move(A0, S0); emitter.call("fat32_mount")
        emitter.beqz(V0, "fsmk_fail"); emitter.nop
        emitter.move(A1, V0); emitter.move(A0, S0); emitter.move(A2, S1); emitter.move(S1, V0)
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fsmk_fail"); emitter.nop
        emitter.lbu(T0, 0, V1); emitter.beqz(T0, "fsmk_ok"); emitter.nop
        emitter.move(S2, V0) # parent_clus

        # If directory already exists, succeed idempotently!
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S2); emitter.move(A3, V1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.bnez(V0, "fsmk_ok")
        emitter.nop

        # Allocate new directory cluster S3
        emitter.move(A0, S0); emitter.move(A1, S1)
        emitter.call("fat32_alloc_cluster")
        emitter.beqz(V0, "fsmk_fail"); emitter.nop
        emitter.move(S3, V0)

        # Initialize '.' and '..' entries in first sector of S3!
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2A00)
        emitter.ori(T2, ZERO, 128); emitter.move(T3, T1)
        emitter.label("fsmk_zsec")
        emitter.sw(ZERO, 0, T3); emitter.addiu(T3, T3, 4); emitter.addiu(T2, T2, -1)
        emitter.bgtz(T2, "fsmk_zsec"); emitter.nop

        emitter.ori(T2, ZERO, 0x20)
        11.times do |k|
          emitter.sb(T2, k, T1)
          emitter.sb(T2, 32 + k, T1)
        end
        emitter.ori(T2, ZERO, 0x2E) # '.'
        emitter.sb(T2, 0, T1)
        emitter.sb(T2, 32, T1); emitter.sb(T2, 33, T1) # '..'
        emitter.ori(T2, ZERO, 0x10)                    # ATTR_DIRECTORY
        emitter.sb(T2, 11, T1); emitter.sb(T2, 43, T1)
        emitter.sb(S3, 26, T1); emitter.srl(T3, S3, 8); emitter.sb(T3, 27, T1)
        emitter.srl(T3, S3, 16); emitter.sb(T3, 20, T1); emitter.srl(T3, S3, 24); emitter.sb(T3, 21, T1)
        # In FAT32, '..' cluster is 0 when parent is root_clus!
        emitter.lw(T4, 28, S1)
        emitter.move(T5, S2)
        emitter.bne(S2, T4, "fsmk_dotdot")
        emitter.nop
        emitter.move(T5, ZERO)
        emitter.label("fsmk_dotdot")
        emitter.sb(T5, 58, T1); emitter.srl(T3, T5, 8); emitter.sb(T3, 59, T1)
        emitter.srl(T3, T5, 16); emitter.sb(T3, 52, T1); emitter.srl(T3, T5, 24); emitter.sb(T3, 53, T1)

        emitter.move(A0, S1); emitter.move(A1, S3)
        emitter.call("fat32_clus_to_lba")
        emitter.move(A1, V0); emitter.move(A0, S0)
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(A2, T0, 0x2A00); emitter.ori(A3, ZERO, 1)
        emitter.call("cio_single_sector_io")

        # Insert directory entry in parent S2
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S2)
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(A3, T0, 0x2D00)
        emitter.sw(S3, 16, SP)
        emitter.sw(ZERO, 20, SP)
        emitter.ori(T1, ZERO, 0x10)
        emitter.sw(T1, 24, SP)
        emitter.call("fat32_insert_dir_entry")
        emitter.beqz(V0, "fsmk_fail"); emitter.nop

        emitter.label("fsmk_ok")
        emitter.ori(V0, ZERO, 1)
        emitter.j("fsmk_ret")
        emitter.nop
        emitter.label("fsmk_fail")
        emitter.move(V0, ZERO)
        emitter.label("fsmk_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      # -----------------------------------------------------------------------
      # Citrine_FsListDir(A0 = path_str -> V0 = Array(String))
      # -----------------------------------------------------------------------
      private def self.emit_fs_listdir_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # kind / dev_id
        emitter.sw(S1, 36, SP) # norm_ptr / vol_ptr
        emitter.sw(S2, 32, SP) # arr_ptr
        emitter.sw(S3, 28, SP) # idx / dfd
        emitter.sw(S4, 24, SP) # count

        # Save A0, allocate result Array(String) first
        emitter.move(S1, A0)
        emitter.ori(A0, ZERO, 16)
        emitter.call("Citrine_ArrayNew")
        emitter.move(S2, V0)

        emitter.move(A0, S1)
        emitter.call("cio_classify_path")
        emitter.beqz(V0, "fsld_ret")
        emitter.nop
        emitter.move(S0, V0)
        emitter.move(S1, V1)

        emitter.ori(T0, ZERO, 2)
        emitter.beq(S0, T0, "fsld_mc")
        emitter.nop
        emitter.ori(T0, ZERO, 1)
        emitter.beq(S0, T0, "fsld_fio")
        emitter.nop

        # --- FAT32 ListDir (hdd0:, mass:) ---
        emitter.addiu(S0, S0, -3)
        emitter.move(A0, S0); emitter.call("fat32_mount")
        emitter.beqz(V0, "fsld_ret"); emitter.nop
        emitter.move(A1, V0); emitter.move(A0, S0); emitter.move(A2, S1); emitter.move(S1, V0)
        emitter.call("fat32_resolve_parent")
        emitter.beqz(V0, "fsld_ret"); emitter.nop
        emitter.move(S3, V0) # dir_clus if leaf empty
        emitter.lbu(T0, 0, V1)
        emitter.beqz(T0, "fsld_fat_scan")
        emitter.nop
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S3); emitter.move(A3, V1)
        emitter.sw(ZERO, 16, SP)
        emitter.call("fat32_dir_scan")
        emitter.beqz(V0, "fsld_ret"); emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S3, 0xE8, T0)
        emitter.label("fsld_fat_scan")
        emitter.move(A0, S0); emitter.move(A1, S1); emitter.move(A2, S3); emitter.move(A3, ZERO)
        emitter.sw(S2, 16, SP) # list_arr = S2
        emitter.call("fat32_dir_scan")
        emitter.j("fsld_ret")
        emitter.nop

        # --- Memory Card ListDir via MCSERV mcGetDir (fno = 0x76) ---
        emitter.label("fsld_mc")
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0x5C, T0)      # mc_port
        emitter.addiu(T2, T0, 0x0600) # rpc_buf
        emitter.sw(T1, 0, T2)         # port
        emitter.sw(ZERO, 4, T2)       # slot = 0
        emitter.sw(ZERO, 8, T2)       # flags = 0 (first)
        emitter.ori(T3, ZERO, 64)
        emitter.sw(T3, 12, T2)        # max_entries = 64
        emitter.addiu(T3, T0, 0x1800) # mc_dir_buf (4096B)
        emitter.sw(T3, 16, T2)
        # Build glob pattern at T2 + 20 from S1 + 4 ("/..." -> "/*" or "/dir/*")
        emitter.addiu(T4, S1, 4)
        emitter.addiu(T5, T2, 20)
        emitter.label("fsld_mc_p")
        emitter.lbu(T6, 0, T4)
        emitter.beqz(T6, "fsld_mc_star")
        emitter.nop
        emitter.sb(T6, 0, T5)
        emitter.addiu(T4, T4, 1); emitter.addiu(T5, T5, 1)
        emitter.j("fsld_mc_p"); emitter.nop
        emitter.label("fsld_mc_star")
        emitter.lbu(T6, -1, T5)
        emitter.ori(T7, ZERO, 0x2F)
        emitter.beq(T6, T7, "fsld_mc_st2")
        emitter.nop
        emitter.sb(T7, 0, T5); emitter.addiu(T5, T5, 1)
        emitter.label("fsld_mc_st2")
        emitter.ori(T7, ZERO, 0x2A) # '*'
        emitter.sb(T7, 0, T5); emitter.sb(ZERO, 1, T5)

        emitter.addiu(A0, T0, 0x0240)
        emitter.ori(A1, ZERO, 0x76)
        emitter.move(A2, T2)
        emitter.ori(A3, ZERO, 128)
        emitter.sw(T2, 16, SP); emitter.ori(T7, ZERO, 16); emitter.sw(T7, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(S4, 0x0600, T0) # entry count
        emitter.blez(S4, "fsld_ret")
        emitter.nop
        emitter.move(S3, ZERO)
        emitter.label("fsld_mc_el")
        emitter.slt(T1, S3, S4)
        emitter.beqz(T1, "fsld_ret")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x1800)
        emitter.sll(T2, S3, 6) # * 64
        emitter.addu(T1, T1, T2)
        emitter.addiu(T1, T1, 32) # EntryName[32] at +32!
        emitter.lbu(T2, 0, T1)
        emitter.ori(T3, ZERO, 0x2E) # skip "." and ".."
        emitter.bne(T2, T3, "fsld_mc_push")
        emitter.nop
        emitter.lbu(T2, 1, T1)
        emitter.beqz(T2, "fsld_mc_nx")
        emitter.nop
        emitter.beq(T2, T3, "fsld_mc_chk2")
        emitter.nop
        emitter.j("fsld_mc_push"); emitter.nop
        emitter.label("fsld_mc_chk2")
        emitter.lbu(T2, 2, T1)
        emitter.beqz(T2, "fsld_mc_nx")
        emitter.nop
        emitter.label("fsld_mc_push")
        emitter.move(T4, ZERO)
        emitter.label("fsld_mc_nl")
        emitter.addu(T5, T1, T4); emitter.lbu(T6, 0, T5); emitter.beqz(T6, "fsld_mc_nld"); emitter.nop
        emitter.addiu(T4, T4, 1); emitter.j("fsld_mc_nl"); emitter.nop
        emitter.label("fsld_mc_nld")
        emitter.move(A0, T1); emitter.move(A1, T4)
        emitter.call("cio_alloc_string_slice")
        emitter.move(A0, S2); emitter.move(A1, V0)
        emitter.call("Citrine_ArrayPush")
        emitter.label("fsld_mc_nx")
        emitter.addiu(S3, S3, 1)
        emitter.j("fsld_mc_el")
        emitter.nop

        # --- FILEIO ListDir (host:, cdrom0:) via fioDopen(9)/fioDread(11)/fioDclose(10) ---
        emitter.label("fsld_fio")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x0600)
        emitter.move(T2, S1); emitter.move(T3, T1)
        emitter.label("fsld_fcp")
        emitter.lbu(T4, 0, T2); emitter.sb(T4, 0, T3); emitter.beqz(T4, "fsld_fdo"); emitter.nop
        emitter.addiu(T2, T2, 1); emitter.addiu(T3, T3, 1); emitter.j("fsld_fcp"); emitter.nop
        emitter.label("fsld_fdo")
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 9); emitter.move(A2, T1); emitter.ori(A3, ZERO, 512)
        emitter.sw(T1, 16, SP); emitter.ori(T4, ZERO, 16); emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER); emitter.lw(S3, 0x0600, T0)
        emitter.bltz(S3, "fsld_ret"); emitter.nop

        emitter.label("fsld_frd")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x0600)
        emitter.addiu(T2, T0, 0x1800)
        emitter.sw(S3, 0, T1); emitter.sw(T2, 4, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 11); emitter.move(A2, T1); emitter.ori(A3, ZERO, 32)
        emitter.sw(T1, 16, SP); emitter.ori(T4, ZERO, 16); emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")
        emitter.lui(T0, PERIPH_UPPER); emitter.lw(T1, 0x0600, T0)
        emitter.blez(T1, "fsld_fcls"); emitter.nop
        emitter.addiu(T2, T0, 0x1828) # dirent name at +40 (0x28)!
        emitter.lbu(T3, 0, T2); emitter.ori(T4, ZERO, 0x2E)
        emitter.bne(T3, T4, "fsld_fpush"); emitter.nop
        emitter.lbu(T3, 1, T2); emitter.beqz(T3, "fsld_frd"); emitter.nop
        emitter.beq(T3, T4, "fsld_fchk2"); emitter.nop
        emitter.j("fsld_fpush"); emitter.nop
        emitter.label("fsld_fchk2")
        emitter.lbu(T3, 2, T2); emitter.beqz(T3, "fsld_frd"); emitter.nop
        emitter.label("fsld_fpush")
        emitter.move(T4, ZERO)
        emitter.label("fsld_fnl")
        emitter.addu(T5, T2, T4); emitter.lbu(T6, 0, T5); emitter.beqz(T6, "fsld_fnld"); emitter.nop
        emitter.addiu(T4, T4, 1); emitter.j("fsld_fnl"); emitter.nop
        emitter.label("fsld_fnld")
        emitter.move(A0, T2); emitter.move(A1, T4)
        emitter.call("cio_alloc_string_slice")
        emitter.move(A0, S2); emitter.move(A1, V0)
        emitter.call("Citrine_ArrayPush")
        emitter.j("fsld_frd"); emitter.nop

        emitter.label("fsld_fcls")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x0600); emitter.sw(S3, 0, T1)
        emitter.addiu(A0, T0, 0x0200); emitter.ori(A1, ZERO, 10); emitter.move(A2, T1); emitter.ori(A3, ZERO, 16)
        emitter.sw(T1, 16, SP); emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")

        emitter.label("fsld_ret")
        emitter.move(V0, S2)
        emitter.lw(S4, 24, SP)
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      # -----------------------------------------------------------------------
      # USB 1.1 HID Keyboard & Mouse Subroutines (CMD_USB_POLL_HID = 4)
      # -----------------------------------------------------------------------
      private def self.emit_usb_poll_hid_body(emitter : MipsEmitter)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "upoll_ret")
        emitter.nop

        emitter.lui(S0, PERIPH_UPPER)
        # Initialize mouse cursor to screen center (320, 224) once
        emitter.lw(T0, 0x58, S0)
        emitter.bnez(T0, "upoll_rpc")
        emitter.nop
        emitter.ori(T0, ZERO, 1); emitter.sw(T0, 0x58, S0)
        emitter.ori(T0, ZERO, 320); emitter.sw(T0, 0x40, S0)
        emitter.ori(T0, ZERO, 224); emitter.sw(T0, 0x44, S0)

        emitter.label("upoll_rpc")
        # Shift cur_kbd -> prev_kbd, clear frame mouse deltas
        emitter.lw(T0, 0x38, S0); emitter.sw(T0, 0x30, S0)
        emitter.lw(T1, 0x3C, S0); emitter.sw(T1, 0x34, S0)
        emitter.sw(ZERO, 0x48, S0) # dx = 0
        emitter.sw(ZERO, 0x4C, S0) # dy = 0
        emitter.sw(ZERO, 0x54, S0) # wheel = 0

        emitter.addiu(T2, S0, 0x0600)
        emitter.addiu(A0, S0, 0x0280)
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_USB_POLL_HID)
        emitter.move(A2, T2)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(T2, 16, SP)
        emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lw(V0, 0x0600, S0) # bit0 = new kbd report, bit1 = new mouse report
        emitter.andi(T0, V0, 1)
        emitter.beqz(T0, "upoll_chk_ms")
        emitter.nop
        emitter.lw(T1, 0x0604, S0); emitter.sw(T1, 0x38, S0)
        emitter.lw(T2, 0x0608, S0); emitter.sw(T2, 0x3C, S0)

        emitter.label("upoll_chk_ms")
        emitter.andi(T0, V0, 2)
        emitter.beqz(T0, "upoll_ret")
        emitter.nop
        # Mouse 4B boot report at 0x060C: +0=buttons, +1=dx(s8), +2=dy(s8), +3=wheel(s8)
        emitter.lbu(T1, 0x060C, S0); emitter.sw(T1, 0x50, S0)
        emitter.lb(T2, 0x060D, S0); emitter.sw(T2, 0x48, S0)
        emitter.lb(T3, 0x060E, S0); emitter.sw(T3, 0x4C, S0)
        emitter.lb(T4, 0x060F, S0); emitter.sw(T4, 0x54, S0)
        # Accumulate & clamp cursor X (0..639) and Y (0..447)
        emitter.lw(T5, 0x40, S0); emitter.addu(T5, T5, T2)
        emitter.bgez(T5, "upoll_mx_hi"); emitter.nop; emitter.move(T5, ZERO)
        emitter.label("upoll_mx_hi")
        emitter.slti(T6, T5, 640); emitter.bnez(T6, "upoll_mx_st"); emitter.nop; emitter.ori(T5, ZERO, 639)
        emitter.label("upoll_mx_st"); emitter.sw(T5, 0x40, S0)

        emitter.lw(T5, 0x44, S0); emitter.addu(T5, T5, T3)
        emitter.bgez(T5, "upoll_my_hi"); emitter.nop; emitter.move(T5, ZERO)
        emitter.label("upoll_my_hi")
        emitter.slti(T6, T5, 448); emitter.bnez(T6, "upoll_my_st"); emitter.nop; emitter.ori(T5, ZERO, 447)
        emitter.label("upoll_my_st"); emitter.sw(T5, 0x44, S0)

        emitter.label("upoll_ret")
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      private def self.emit_usb_key_query_body(emitter : MipsEmitter)
        # A0 = scancode (HID usage 0x04..0xE7), A1 = mode (0=down?, 1=pressed?, 2=released?, 3=modifiers)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.ori(T1, ZERO, 3)
        emitter.bne(A1, T1, "ukey_scan")
        emitter.nop
        emitter.lbu(V0, 0x38, T0) # modifiers byte
        emitter.jr(RA)
        emitter.nop

        emitter.label("ukey_scan")
        # Helper check in cur report (0x38..0x3F) -> T8 (0/1), prev report (0x30..0x37) -> T9 (0/1)
        emitter.move(T8, ZERO)
        emitter.move(T9, ZERO)
        emitter.beqz(A0, "ukey_eval")
        emitter.nop
        # Modifier scancodes 0xE0..0xE7?
        emitter.addiu(T2, A0, -0xE0)
        emitter.sltiu(T3, T2, 8)
        emitter.beqz(T3, "ukey_arr")
        emitter.nop
        emitter.ori(T3, ZERO, 1)
        emitter.sllv(T3, T3, T2)
        emitter.lbu(T4, 0x38, T0); emitter.and_(T4, T4, T3); emitter.sltu(T8, ZERO, T4)
        emitter.lbu(T4, 0x30, T0); emitter.and_(T4, T4, T3); emitter.sltu(T9, ZERO, T4)
        emitter.j("ukey_eval")
        emitter.nop

        emitter.label("ukey_arr")
        6.times do |k|
          emitter.lbu(T4, 0x3A + k, T0)
          emitter.bne(T4, A0, "uk_c_#{k}"); emitter.nop; emitter.ori(T8, ZERO, 1)
          emitter.label("uk_c_#{k}")
          emitter.lbu(T4, 0x32 + k, T0)
          emitter.bne(T4, A0, "uk_p_#{k}"); emitter.nop; emitter.ori(T9, ZERO, 1)
          emitter.label("uk_p_#{k}")
        end

        emitter.label("ukey_eval")
        emitter.beqz(A1, "ukey_m0")
        emitter.nop
        emitter.ori(T1, ZERO, 1)
        emitter.beq(A1, T1, "ukey_m1")
        emitter.nop
        # mode 2 = released (!cur && prev)
        emitter.xori(T8, T8, 1)
        emitter.and_(V0, T8, T9)
        emitter.jr(RA)
        emitter.nop
        emitter.label("ukey_m0")
        emitter.move(V0, T8)
        emitter.jr(RA)
        emitter.nop
        emitter.label("ukey_m1")
        emitter.xori(T9, T9, 1)
        emitter.and_(V0, T8, T9)
        emitter.jr(RA)
        emitter.nop
      end

      private def self.emit_usb_mouse_query_body(emitter : MipsEmitter)
        # A0 = field_id (0=x, 1=y, 2=dx, 3=dy, 4=buttons, 5=wheel)
        emitter.lui(T0, PERIPH_UPPER)
        emitter.lw(T1, 0x58, T0)
        emitter.bnez(T1, "ums_inited")
        emitter.nop
        emitter.ori(T1, ZERO, 1); emitter.sw(T1, 0x58, T0)
        emitter.ori(T1, ZERO, 320); emitter.sw(T1, 0x40, T0)
        emitter.ori(T1, ZERO, 224); emitter.sw(T1, 0x44, T0)
        emitter.label("ums_inited")
        emitter.andi(T2, A0, 7)
        emitter.sll(T2, T2, 2)
        emitter.addiu(T2, T2, 0x40)
        emitter.addu(T0, T0, T2)
        emitter.lw(V0, 0, T0)
        emitter.jr(RA)
        emitter.nop
      end

      # -----------------------------------------------------------------------
      # Sony EyeToy USB Camera & Microphone Subroutines (CMD_EYETOY_CTRL = 15, CMD_EYETOY_ISO = 16)
      # -----------------------------------------------------------------------
      private def self.emit_eyetoy_control_body(emitter : MipsEmitter)
        # A0 = op:
        #   0 = present? (0/1)
        #   1 = read_reg(A1)
        #   2 = write_reg(A1, A2)
        #   3 = read_sensor_reg(A1)
        #   4 = write_sensor_reg(A1, A2)
        #   5 = set_interface(A1=iface, A2=alt) -> 1/0
        #  10 = vendor_id, 11 = product_id, 12 = width, 13 = height, 14 = led?, 15 = format_code, 16 = frame_seq
        #  17 = sensor_id (OV7648 0x1C << 8 | 0x1D = 0x7FA2)
        #  18 = last_captured_bytes (cached at 0x002B0054)
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # op
        emitter.sw(S1, 36, SP) # arg1
        emitter.sw(S2, 32, SP) # arg2
        emitter.sw(S3, 28, SP) # PERIPH_UPPER

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.lui(S3, PERIPH_UPPER)

        emitter.ori(T0, ZERO, 18)
        emitter.bne(S0, T0, "et_ctl_ens")
        emitter.nop
        emitter.lw(V0, 0x0054, S3)
        emitter.j("et_ctl_ret")
        emitter.nop

        emitter.label("et_ctl_ens")
        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "et_ctl_fail")
        emitter.nop

        emitter.ori(T0, ZERO, 17)
        emitter.beq(S0, T0, "et_ctl_sens_id")
        emitter.nop

        # Ops 10..16 send RPC op = 0 (query state), ops 0..5 send RPC op = S0 directly
        emitter.move(T1, S0)
        emitter.sltiu(T2, S0, 10)
        emitter.bnez(T2, "et_ctl_send")
        emitter.nop
        emitter.move(T1, ZERO)

        emitter.label("et_ctl_send")
        emitter.addiu(T3, S3, 0x0600)
        emitter.sw(T1, 0, T3)
        emitter.sw(S1, 4, T3)
        emitter.sw(S2, 8, T3)
        emitter.addiu(A0, S3, 0x0280)
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_EYETOY_CTRL)
        emitter.move(A2, T3)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(T3, 16, SP)
        emitter.sw(A3, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lw(V0, 0x0600, S3)
        emitter.bnez(S0, "et_ctl_chk5")
        emitter.nop
        emitter.slti(T0, V0, 1)
        emitter.xori(V0, T0, 1) # present? -> 1 if dev_addr >= 1 else 0
        emitter.j("et_ctl_ret")
        emitter.nop

        emitter.label("et_ctl_chk5")
        emitter.ori(T0, ZERO, 5)
        emitter.bne(S0, T0, "et_ctl_chk10")
        emitter.nop
        emitter.sltiu(V0, V0, 1) # set_interface -> 1 if V0 == 0 else 0
        emitter.j("et_ctl_ret")
        emitter.nop

        emitter.label("et_ctl_chk10")
        emitter.sltiu(T0, S0, 10)
        emitter.bnez(T0, "et_ctl_ret") # ops 1..4 return V0 directly
        emitter.nop

        emitter.ori(T0, ZERO, 10)
        emitter.bne(S0, T0, "et_ctl_chk11")
        emitter.nop
        emitter.lw(T1, 0x0604, S3); emitter.srl(V0, T1, 16); emitter.j("et_ctl_ret"); emitter.nop
        emitter.label("et_ctl_chk11")
        emitter.ori(T0, ZERO, 11)
        emitter.bne(S0, T0, "et_ctl_chk12")
        emitter.nop
        emitter.lw(T1, 0x0604, S3); emitter.andi(V0, T1, 0xFFFF); emitter.j("et_ctl_ret"); emitter.nop
        emitter.label("et_ctl_chk12")
        emitter.ori(T0, ZERO, 12)
        emitter.bne(S0, T0, "et_ctl_chk13")
        emitter.nop
        emitter.lw(V0, 0x0608, S3); emitter.j("et_ctl_ret"); emitter.nop
        emitter.label("et_ctl_chk13")
        emitter.ori(T0, ZERO, 13)
        emitter.bne(S0, T0, "et_ctl_chk14")
        emitter.nop
        emitter.lw(V0, 0x060C, S3); emitter.j("et_ctl_ret"); emitter.nop
        emitter.label("et_ctl_chk14")
        emitter.ori(T0, ZERO, 14)
        emitter.bne(S0, T0, "et_ctl_chk15")
        emitter.nop
        emitter.lw(T1, 0x0610, S3); emitter.andi(V0, T1, 1); emitter.j("et_ctl_ret"); emitter.nop
        emitter.label("et_ctl_chk15")
        emitter.ori(T0, ZERO, 15)
        emitter.bne(S0, T0, "et_ctl_chk16")
        emitter.nop
        emitter.lw(T1, 0x0610, S3); emitter.srl(T1, T1, 8); emitter.andi(V0, T1, 0xFF); emitter.j("et_ctl_ret"); emitter.nop
        emitter.label("et_ctl_chk16")
        emitter.lw(V0, 0x0614, S3); emitter.j("et_ctl_ret"); emitter.nop

        emitter.label("et_ctl_sens_id")
        # Read OV7648 MIDH (0x1C) & MIDL (0x1D)
        emitter.ori(A0, ZERO, 3); emitter.ori(A1, ZERO, 0x1C); emitter.move(A2, ZERO)
        emitter.call("Citrine_EyeToyControl")
        emitter.bltz(V0, "et_ctl_zero")
        emitter.nop
        emitter.andi(S1, V0, 0xFF)
        emitter.ori(A0, ZERO, 3); emitter.ori(A1, ZERO, 0x1D); emitter.move(A2, ZERO)
        emitter.call("Citrine_EyeToyControl")
        emitter.bltz(V0, "et_ctl_zero")
        emitter.nop
        emitter.andi(V0, V0, 0xFF)
        emitter.sll(S1, S1, 8)
        emitter.or_(V0, S1, V0)
        emitter.j("et_ctl_ret")
        emitter.nop

        emitter.label("et_ctl_fail")
        emitter.beqz(S0, "et_ctl_zero")
        emitter.nop
        emitter.sltiu(T0, S0, 5)
        emitter.beqz(T0, "et_ctl_zero")
        emitter.nop
        emitter.addiu(V0, ZERO, -1)
        emitter.j("et_ctl_ret")
        emitter.nop
        emitter.label("et_ctl_zero")
        emitter.move(V0, ZERO)

        emitter.label("et_ctl_ret")
        emitter.lw(S3, 28, SP)
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)
      end

      private def self.emit_eyetoy_capture_body(emitter : MipsEmitter)
        # A0 = mode (bits 0..7: 0=video frame, 1=raw packet, 2=audio mic PCM; bit 8 (0x100): allocate exact heap buffer & return ptr)
        # A1 = dst_ptr (used when bit 8 is 0)
        # A2 = max_bytes
        # Caches actual captured byte count at 0x002B0054 (queryable via Citrine_EyeToyControl(18)).
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # mode
        emitter.sw(S1, 52, SP) # dst_ptr
        emitter.sw(S2, 48, SP) # max_bytes
        emitter.sw(S3, 44, SP) # PERIPH_UPPER
        emitter.sw(S4, 40, SP) # raw_stg_ptr
        emitter.sw(S5, 36, SP) # aligned64_stg_ptr
        emitter.sw(S6, 32, SP) # actual_bytes
        emitter.sw(S7, 28, SP) # out_ptr

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.lui(S3, PERIPH_UPPER)
        emitter.sw(ZERO, 0x0054, S3)
        emitter.move(S6, ZERO)

        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "et_cap_empty")
        emitter.nop

        # Clamp max_bytes to 16..65408
        emitter.slti(T0, S2, 16)
        emitter.beqz(T0, "et_cap_min_ok")
        emitter.nop
        emitter.ori(S2, ZERO, 16)
        emitter.label("et_cap_min_ok")
        emitter.li(T0, 65408)
        emitter.sltu(T1, T0, S2)
        emitter.beq(T1, ZERO, "et_cap_max_ok")
        a_max_lbl = "et_cap_max_ok"
        emitter.nop
        emitter.move(S2, T0)
        emitter.label(a_max_lbl)

        # Allocate temporary 64B-aligned SIF1 DMA receive staging buffer on EE heap
        emitter.addiu(A0, S2, 192)
        emitter.call("Citrine_PointerMallocAtomic")
        emitter.move(S4, V0)
        emitter.addiu(T0, S4, 63)
        emitter.li(T1, 0xFFFFFFC0_u32)
        emitter.and_(S5, T0, T1)

        emitter.addiu(T2, S3, 0x0600)
        emitter.andi(T3, S0, 0xFF)
        emitter.sw(T3, 0, T2)
        emitter.sw(S2, 4, T2)

        emitter.addiu(T4, S2, 127)
        emitter.and_(T4, T4, T1) # rsize = (64 + max_bytes + 63) & ~63

        emitter.addiu(A0, S3, 0x0280)
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_EYETOY_ISO)
        emitter.move(A2, T2)
        emitter.ori(A3, ZERO, 32)
        emitter.sw(S5, 16, SP)
        emitter.sw(T4, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lw(T0, 0, S5) # status
        emitter.lw(T1, 4, S5) # actual_bytes
        emitter.bnez(T0, "et_cap_finish")
        emitter.nop
        emitter.blez(T1, "et_cap_finish")
        emitter.nop
        emitter.move(S6, T1)
        emitter.sltu(T2, S2, S6)
        emitter.beqz(T2, "et_cap_sz_ok")
        emitter.nop
        emitter.move(S6, S2)
        emitter.label("et_cap_sz_ok")
        emitter.sw(S6, 0x0054, S3)

        emitter.label("et_cap_finish")
        emitter.andi(T0, S0, 0x100)
        emitter.bnez(T0, "et_cap_alloc_out")
        emitter.nop

        # User buffer mode: copy S6 bytes into S1 (if S1 != 0 && S6 > 0), free S4, return S6
        emitter.beqz(S1, "et_cap_free_ret_cnt")
        emitter.nop
        emitter.blez(S6, "et_cap_free_ret_cnt")
        emitter.nop
        emitter.addiu(T1, S5, 0x40)
        emitter.move(T2, S1)
        emitter.move(T3, S6)
        emitter.label("et_cap_cp_usr")
        emitter.lbu(T4, 0, T1)
        emitter.sb(T4, 0, T2)
        emitter.addiu(T1, T1, 1)
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T3, T3, -1)
        emitter.bgtz(T3, "et_cap_cp_usr")
        emitter.nop

        emitter.label("et_cap_free_ret_cnt")
        emitter.move(A0, S4)
        emitter.call("Citrine_PointerFree")
        emitter.move(V0, S6)
        emitter.j("et_cap_ret")
        emitter.nop

        # Managed heap buffer mode (0x100): allocate exact max(S6, 1) atomic buffer, copy S6 bytes, free S4, return out_ptr
        emitter.label("et_cap_alloc_out")
        emitter.move(A0, S6)
        emitter.bgtz(A0, "et_cap_do_mal")
        emitter.nop
        emitter.ori(A0, ZERO, 1)
        emitter.label("et_cap_do_mal")
        emitter.call("Citrine_PointerMallocAtomic")
        emitter.move(S7, V0)
        emitter.blez(S6, "et_cap_free_ret_ptr")
        emitter.nop
        emitter.addiu(T1, S5, 0x40)
        emitter.move(T2, S7)
        emitter.move(T3, S6)
        emitter.label("et_cap_cp_heap")
        emitter.lbu(T4, 0, T1)
        emitter.sb(T4, 0, T2)
        emitter.addiu(T1, T1, 1)
        emitter.addiu(T2, T2, 1)
        emitter.addiu(T3, T3, -1)
        emitter.bgtz(T3, "et_cap_cp_heap")
        emitter.nop

        emitter.label("et_cap_free_ret_ptr")
        emitter.move(A0, S4)
        emitter.call("Citrine_PointerFree")
        emitter.move(V0, S7)
        emitter.j("et_cap_ret")
        emitter.nop

        emitter.label("et_cap_empty")
        emitter.andi(T0, S0, 0x100)
        emitter.beqz(T0, "et_cap_ret_zero")
        emitter.nop
        emitter.ori(A0, ZERO, 1)
        emitter.call("Citrine_PointerMallocAtomic")
        emitter.j("et_cap_ret")
        emitter.nop
        emitter.label("et_cap_ret_zero")
        emitter.move(V0, ZERO)

        emitter.label("et_cap_ret")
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
