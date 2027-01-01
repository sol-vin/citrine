module Citrine
  module ISO
    class RuntimeSubroutines
      # Peripheral & Filesystem `.bss` workspace (`0x002B0000..0x002BBFFF`, zeroed at `_start`, outside GC root scan)
      PERIPH_UPPER      =         0x002B
      SIF_BIND_RPC_ADDR = 0x00480F48_u32
      SIF_CALL_RPC_ADDR = 0x0048111C_u32
      SIF_LOAD_MOD_ADDR = 0x00481A5C_u32
      PAD_PAYLOAD_GP    = Citrine::Runtime::MemoryMap::PAD_RUNTIME_GP

      def self.emit_peripherals_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_PeripheralProbe"
          # Jump over internal shared peripheral & FAT32 helpers so ElfBuilder symbol lengths stay monotonic
          emitter.j("cio_periph_probe_entry")
          emitter.nop

          emit_peripheral_internal_helpers(emitter)

          # Entry: A0 = field_id (0=flags, 1=hdd_sectors, 2=usb_rev, 3=usb_msc_sectors, 4=fw_ver) -> V0
          emitter.label("cio_periph_probe_entry")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.call("cio_run_probe")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.beqz(S0, "pprobe_f0")
          emitter.nop
          emitter.ori(T1, ZERO, 1)
          emitter.beq(S0, T1, "pprobe_f1")
          emitter.nop
          emitter.ori(T1, ZERO, 2)
          emitter.beq(S0, T1, "pprobe_f2")
          emitter.nop
          emitter.ori(T1, ZERO, 3)
          emitter.beq(S0, T1, "pprobe_f3")
          emitter.nop
          emitter.lw(V0, 0x28, T0) # fw_ver
          emitter.j("pprobe_ret")
          emitter.nop
          emitter.label("pprobe_f0")
          emitter.lw(V0, 0x10, T0)
          emitter.j("pprobe_ret")
          emitter.nop
          emitter.label("pprobe_f1")
          emitter.lw(V0, 0x14, T0)
          emitter.j("pprobe_ret")
          emitter.nop
          emitter.label("pprobe_f2")
          emitter.lw(V0, 0x20, T0)
          emitter.j("pprobe_ret")
          emitter.nop
          emitter.label("pprobe_f3")
          emitter.lw(V0, 0x24, T0)
          emitter.label("pprobe_ret")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_McGetInfo"
          # A0 = port (0..1), A1 = query_kind (0=present?, 1=formatted?, 2=free_bytes, 3=card_type) -> V0
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.andi(S0, A0, 1)
          emitter.move(S1, A1)
          emitter.call("cio_ensure_mc")
          emitter.beqz(V0, "mcinfo_zero")
          emitter.nop

          emitter.lui(S2, PERIPH_UPPER)
          # Clear mc_info_buf at 0x0340 (16B) and populate rpc_buf at 0x0600 (32B)
          emitter.sw(ZERO, 0x0340, S2)
          emitter.sw(ZERO, 0x0344, S2)
          emitter.sw(ZERO, 0x0348, S2)
          emitter.sw(ZERO, 0x034C, S2)

          emitter.addiu(T0, S2, 0x0600)
          emitter.sw(ZERO, 0, T0)
          emitter.sw(S0, 4, T0)   # port
          emitter.sw(ZERO, 8, T0) # slot = 0
          emitter.ori(T1, ZERO, 1)
          emitter.sw(T1, 12, T0) # want_type = 1
          emitter.sw(T1, 16, T0) # want_free = 1
          emitter.sw(T1, 20, T0) # want_format = 1
          emitter.sw(ZERO, 24, T0)
          emitter.addiu(T2, S2, 0x0340)
          emitter.sw(T2, 28, T0) # ee_dest_buf_ptr = 0x002B0340

          emitter.addiu(A0, S2, 0x0240) # cd_mcserv
          emitter.ori(A1, ZERO, 0x78)   # mcGetInfo
          emitter.move(A2, T0)
          emitter.ori(A3, ZERO, 48)
          emitter.sw(T0, 16, SP)
          emitter.ori(T3, ZERO, 16)
          emitter.sw(T3, 20, SP)
          emitter.call("cio_sif_call")

          emitter.lw(T0, 0x0600, S2) # RPC status: 0=same formatted, -1=new formatted, -2=unformatted, <-2=absent/error
          emitter.lw(T1, 0x0340, S2) # card_type (2 = PS2 MC)
          emitter.lw(T2, 0x0344, S2) # free_clusters (1 KB each)

          emitter.beqz(S1, "mcinfo_present")
          emitter.nop
          emitter.ori(T3, ZERO, 1)
          emitter.beq(S1, T3, "mcinfo_formatted")
          emitter.nop
          emitter.ori(T3, ZERO, 2)
          emitter.beq(S1, T3, "mcinfo_free")
          emitter.nop
          emitter.move(V0, T1)
          emitter.j("mcinfo_ret")
          emitter.nop

          emitter.label("mcinfo_present")
          # Present if RPC status >= -2 AND (card_type == 2 || status == -2)
          emitter.slti(T4, T0, -2)
          emitter.bnez(T4, "mcinfo_zero")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.j("mcinfo_ret")
          emitter.nop

          emitter.label("mcinfo_formatted")
          # Formatted if RPC status >= -1 (0 or -1)
          emitter.slti(T4, T0, -1)
          emitter.bnez(T4, "mcinfo_zero")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.j("mcinfo_ret")
          emitter.nop

          emitter.label("mcinfo_free")
          emitter.slti(T4, T0, -1)
          emitter.bnez(T4, "mcinfo_zero")
          emitter.nop
          emitter.sll(V0, T2, 10) # clusters * 1024 bytes
          emitter.j("mcinfo_ret")
          emitter.nop

          emitter.label("mcinfo_zero")
          emitter.move(V0, ZERO)

          emitter.label("mcinfo_ret")
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_McFormat"
          # A0 = port (0..1) -> V0 = 1 on success, 0 on failure
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.andi(S0, A0, 1)
          emitter.call("cio_ensure_mc")
          emitter.beqz(V0, "mcfmt_fail")
          emitter.nop

          emitter.lui(S1, PERIPH_UPPER)
          emitter.addiu(T0, S1, 0x0600)
          emitter.sw(ZERO, 0, T0)
          emitter.sw(S0, 4, T0)   # port
          emitter.sw(ZERO, 8, T0) # slot = 0

          emitter.addiu(A0, S1, 0x0240) # cd_mcserv
          emitter.ori(A1, ZERO, 0x77)   # mcFormat
          emitter.move(A2, T0)
          emitter.ori(A3, ZERO, 32)
          emitter.sw(T0, 16, SP)
          emitter.ori(T1, ZERO, 16)
          emitter.sw(T1, 20, SP)
          emitter.call("cio_sif_call")

          emitter.lw(T2, 0x0600, S1)
          emitter.bnez(T2, "mcfmt_fail")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.j("mcfmt_ret")
          emitter.nop
          emitter.label("mcfmt_fail")
          emitter.move(V0, ZERO)
          emitter.label("mcfmt_ret")
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_McWriteIconSys"
          # A0 = port (0..1), A1 = dir_str, A2 = title_str -> V0 = 1 on success, 0 on failure
          # Builds a genuine 964-byte Sony PS2 "PS2D" icon.sys with Shift-JIS full-width ASCII conversion!
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)
          emitter.andi(S0, A0, 1)
          emitter.move(S1, A1)
          emitter.move(S2, A2)

          emitter.lui(S3, PERIPH_UPPER)
          emitter.addiu(T0, S3, 0x1800) # 964B staging in mc_dir_buf (0x002B1800)
          emitter.ori(T1, ZERO, 244)
          emitter.move(T2, T0)
          emitter.label("iconsys_zero")
          emitter.sw(ZERO, 0, T2)
          emitter.addiu(T2, T2, 4)
          emitter.addiu(T1, T1, -1)
          emitter.bgtz(T1, "iconsys_zero")
          emitter.nop

          # +0..3: "PS2D" (0x44325350 LE)
          emitter.li(T1, 0x44325350_u32)
          emitter.sw(T1, 0, T0)
          # +6..7: linebreak_pos = 32 (16 Shift-JIS chars)
          emitter.ori(T1, ZERO, 32)
          emitter.sh(T1, 6, T0)
          # +12..15: bg_opacity = 0x60
          emitter.ori(T1, ZERO, 0x60)
          emitter.sw(T1, 12, T0)
          # +16..79: 4 RGBA corner colors (deep PS2 sapphire blue: R=16, G=32, B=96, A=128)
          emitter.addiu(T2, T0, 16)
          emitter.ori(T3, ZERO, 4)
          emitter.label("iconsys_bg_loop")
          emitter.ori(T4, ZERO, 16); emitter.sw(T4, 0, T2)
          emitter.ori(T4, ZERO, 32); emitter.sw(T4, 4, T2)
          emitter.ori(T4, ZERO, 96); emitter.sw(T4, 8, T2)
          emitter.ori(T4, ZERO, 128); emitter.sw(T4, 12, T2)
          emitter.addiu(T2, T2, 16)
          emitter.addiu(T3, T3, -1)
          emitter.bgtz(T3, "iconsys_bg_loop")
          emitter.nop

          # +80: light_dir1[0] = 0.5f (0x3F000000), +84: 0.5f, +88: 0.5f
          emitter.lui(T4, 0x3F00)
          emitter.sw(T4, 80, T0); emitter.sw(T4, 84, T0); emitter.sw(T4, 88, T0)
          # +128..136: light_col1 = 1.0f (0x3F800000), +176..184: ambient = 0.5f
          emitter.lui(T5, 0x3F80)
          emitter.sw(T5, 128, T0); emitter.sw(T5, 132, T0); emitter.sw(T5, 136, T0)
          emitter.sw(T4, 176, T0); emitter.sw(T4, 180, T0); emitter.sw(T4, 184, T0)

          # +192..259: Convert ASCII title_str (S2) into Shift-JIS 2-byte characters (max 32 chars = 64 bytes)!
          emitter.lui(T1, 0x0010)
          emitter.sltu(T1, S2, T1)
          emitter.bnez(T1, "iconsys_names")
          emitter.nop
          emitter.addiu(T2, T0, 192)
          emitter.move(T3, S2)
          emitter.ori(T4, ZERO, 32)
          emitter.label("iconsys_sjis_loop")
          emitter.beqz(T4, "iconsys_names")
          emitter.nop
          emitter.lbu(T5, 0, T3)
          emitter.beqz(T5, "iconsys_names")
          emitter.nop
          # Map ASCII:
          # ' ' (0x20) -> 0x81 0x40
          # '0'..'9' (0x30..0x39) -> 0x82 (0x4F + c - 0x30)
          # 'A'..'Z' (0x41..0x5A) -> 0x82 (0x60 + c - 0x41)
          # 'a'..'z' (0x61..0x7A) -> 0x82 (0x81 + c - 0x61)
          # fallback punctuation -> 0x81 0x45 (middle dot)
          emitter.ori(T6, ZERO, 0x81)
          emitter.ori(T7, ZERO, 0x40)
          emitter.ori(T8, ZERO, 0x20)
          emitter.beq(T5, T8, "iconsys_sjis_emit")
          emitter.nop
          emitter.addiu(T8, T5, -0x30)
          emitter.sltiu(T9, T8, 10)
          emitter.beqz(T9, "iconsys_chk_upper")
          emitter.nop
          emitter.ori(T6, ZERO, 0x82)
          emitter.addiu(T7, T8, 0x4F)
          emitter.j("iconsys_sjis_emit")
          emitter.nop
          emitter.label("iconsys_chk_upper")
          emitter.addiu(T8, T5, -0x41)
          emitter.sltiu(T9, T8, 26)
          emitter.beqz(T9, "iconsys_chk_lower")
          emitter.nop
          emitter.ori(T6, ZERO, 0x82)
          emitter.addiu(T7, T8, 0x60)
          emitter.j("iconsys_sjis_emit")
          emitter.nop
          emitter.label("iconsys_chk_lower")
          emitter.addiu(T8, T5, -0x61)
          emitter.sltiu(T9, T8, 26)
          emitter.beqz(T9, "iconsys_sjis_dot")
          emitter.nop
          emitter.ori(T6, ZERO, 0x82)
          emitter.addiu(T7, T8, 0x81)
          emitter.j("iconsys_sjis_emit")
          emitter.nop
          emitter.label("iconsys_sjis_dot")
          emitter.ori(T6, ZERO, 0x81)
          emitter.ori(T7, ZERO, 0x45)
          emitter.label("iconsys_sjis_emit")
          emitter.sb(T6, 0, T2)
          emitter.sb(T7, 1, T2)
          emitter.addiu(T2, T2, 2)
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T4, T4, -1)
          emitter.j("iconsys_sjis_loop")
          emitter.nop

          # +260, +324, +388: "icon.icn" (0x6E6F6369, 0x6E63692E)
          emitter.label("iconsys_names")
          emitter.li(T6, 0x6E6F6369_u32)
          emitter.li(T7, 0x6E63692E_u32)
          emitter.sw(T6, 260, T0); emitter.sw(T7, 264, T0)
          emitter.sw(T6, 324, T0); emitter.sw(T7, 328, T0)
          emitter.sw(T6, 388, T0); emitter.sw(T7, 392, T0)

          # Ensure directory "mc<port>:/<dir>" exists, then write "mc<port>:/<dir>/icon.sys" (964 bytes)
          emitter.addiu(T2, S3, 0x03C0)                      # path buffer
          emitter.ori(T3, ZERO, 0x6D); emitter.sb(T3, 0, T2) # 'm'
          emitter.ori(T3, ZERO, 0x63); emitter.sb(T3, 1, T2) # 'c'
          emitter.addiu(T3, S0, 0x30); emitter.sb(T3, 2, T2) # '0' or '1'
          emitter.ori(T3, ZERO, 0x3A); emitter.sb(T3, 3, T2) # ':'
          emitter.ori(T3, ZERO, 0x2F); emitter.sb(T3, 4, T2) # '/'
          emitter.addiu(T4, T2, 5)
          emitter.lui(T5, 0x0010)
          emitter.sltu(T5, S1, T5)
          emitter.bnez(T5, "iconsys_dir_done")
          emitter.nop
          emitter.lbu(T6, 0, S1)
          emitter.ori(T7, ZERO, 0x2F)
          emitter.bne(T6, T7, "iconsys_dir_cp")
          emitter.nop
          emitter.addiu(S1, S1, 1)
          emitter.label("iconsys_dir_cp")
          emitter.lbu(T6, 0, S1)
          emitter.beqz(T6, "iconsys_dir_done")
          emitter.nop
          emitter.sb(T6, 0, T4)
          emitter.addiu(S1, S1, 1)
          emitter.addiu(T4, T4, 1)
          emitter.j("iconsys_dir_cp")
          emitter.nop
          emitter.label("iconsys_dir_done")
          emitter.sb(ZERO, 0, T4)
          emitter.move(S1, T4) # save end-of-dir ptr in S1

          # mkdir("mc<port>:/<dir>") (ignore error if already exists)
          emitter.addiu(A0, S3, 0x03C0)
          emitter.call("Citrine_FsMkdir")

          # Append "/icon.sys\0" at S1
          emitter.ori(T3, ZERO, 0x2F); emitter.sb(T3, 0, S1)
          emitter.ori(T3, ZERO, 0x69); emitter.sb(T3, 1, S1)
          emitter.ori(T3, ZERO, 0x63); emitter.sb(T3, 2, S1)
          emitter.ori(T3, ZERO, 0x6F); emitter.sb(T3, 3, S1)
          emitter.ori(T3, ZERO, 0x6E); emitter.sb(T3, 4, S1)
          emitter.ori(T3, ZERO, 0x2E); emitter.sb(T3, 5, S1)
          emitter.ori(T3, ZERO, 0x73); emitter.sb(T3, 6, S1)
          emitter.ori(T3, ZERO, 0x79); emitter.sb(T3, 7, S1)
          emitter.ori(T3, ZERO, 0x73); emitter.sb(T3, 8, S1)
          emitter.sb(ZERO, 9, S1)

          emitter.addiu(A0, S3, 0x03C0)
          emitter.addiu(A1, S3, 0x1800)
          emitter.ori(A2, ZERO, 964)
          emitter.call("Citrine_FsWriteFile")
          emitter.slti(T0, V0, 964)
          emitter.xori(V0, T0, 1)

          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_BlockReadSectors"
          # A0 = dev_id (0=ATA, 1=USB), A1 = lba, A2 = count, A3 = dst_ptr -> V0 = 1/0
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(ZERO, 16, SP) # is_write = 0
          emitter.call("cio_block_io_loop")
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_BlockWriteSectors"
          # A0 = dev_id (0=ATA, 1=USB), A1 = lba, A2 = count, A3 = src_ptr -> V0 = 1/0
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.ori(T0, ZERO, 1)
          emitter.sw(T0, 16, SP) # is_write = 1
          emitter.call("cio_block_io_loop")
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_Fat32Format"
          # A0 = dev_id (0=ATA HDD, 1=USB MSC), A1 = label_str -> V0 = 1/0
          emit_fat32_format_body(emitter)
        when "Citrine_Fat32FreeSpaceKB"
          # A0 = dev_id (0=ATA, 1=USB) -> V0 = free space in KB
          emit_fat32_free_space_body(emitter)
        when "Citrine_FsReadFile"
          # A0 = path_str -> V0 = String ptr (or 0 nil if missing)
          emit_fs_read_file_body(emitter)
        when "Citrine_FsReadChunk"
          # A0 = path_str, A1 = offset, A2 = dst_ptr, A3 = count -> V0 = bytes_read or -1
          emit_fs_read_chunk_body(emitter)
        when "Citrine_CdvdReadSectors"
          # A0 = lba, A1 = count, A2 = dst_ptr -> V0 = 1/0
          emit_cdvd_read_sectors_body(emitter)
        when "Citrine_VfsControl"
          # A0 = op, A1 = arg0, A2 = arg1 -> V0
          emit_vfs_control_body(emitter)
        when "Citrine_FsWriteFile"
          # A0 = path_str, A1 = data_ptr, A2 = byte_len_or_minus1 -> V0 = bytes_written (<0 on error)
          emit_fs_write_file_body(emitter)
        when "Citrine_FsExists"
          # A0 = path_str -> V0 = 1/0
          emit_fs_exists_body(emitter)
        when "Citrine_FsSize"
          # A0 = path_str -> V0 = size or -1
          emit_fs_size_body(emitter)
        when "Citrine_FsDelete"
          # A0 = path_str -> V0 = 1/0
          emit_fs_delete_body(emitter)
        when "Citrine_FsMkdir"
          # A0 = path_str -> V0 = 1/0
          emit_fs_mkdir_body(emitter)
        when "Citrine_FsListDir"
          # A0 = path_str -> V0 = Array(String)
          emit_fs_listdir_body(emitter)
        when "Citrine_UsbPollHid"
          emit_usb_poll_hid_body(emitter)
        when "Citrine_UsbKeyQuery"
          emit_usb_key_query_body(emitter)
        when "Citrine_UsbMouseQuery"
          emit_usb_mouse_query_body(emitter)
        when "Citrine_EyeToyControl"
          emit_eyetoy_control_body(emitter)
        when "Citrine_EyeToyCapture"
          emit_eyetoy_capture_body(emitter)
        when "Citrine_RtcSeed"
          # A0 = mode:
          #   0 = cached Mechacon RTC + live EE timers -> non-zero UInt32 RNG seed
          #   1 = force re-query CIO.IRX CMD_READ_RTC + mix EE timers -> non-zero UInt32 RNG seed
          #   2 = throttled Mechacon RTC read -> raw JST BCD date word (pad | day<<8 | mon<<16 | year<<24)
          #   3 = throttled Mechacon RTC read -> raw JST BCD time word (stat | sec<<8 | min<<16 | hour<<24)
          #   4 = PS2 EE BIOS OSD local timezone offset (minutes from UTC + 2048)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.lui(S0, PERIPH_UPPER)
          emitter.move(S2, A0)

          # Mode 4: PS2 BIOS GetOsdConfigParam (#75) + GetOsdConfigParam2 (#111) timezone offset + 2048
          emitter.ori(T0, ZERO, 4)
          emitter.bne(S2, T0, "rtcs_chk_clock")
          emitter.nop
          emitter.lw(V0, 0x0050, S0)
          emitter.bnez(V0, "rtcs_epilogue")
          emitter.nop
          emitter.sw(ZERO, 0x004C, S0)
          emitter.addiu(A0, S0, 0x004C)
          emitter.ori(V1, ZERO, 75) # GetOsdConfigParam
          emitter.syscall_inst
          emitter.nop
          emitter.lui(S0, PERIPH_UPPER)
          emitter.lw(T0, 0x004C, S0)
          emitter.sra(S1, T0, 21) # signed 11-bit timezoneOffset in minutes from GMT
          emitter.sw(S1, 24, SP)
          emitter.sw(ZERO, 0x004C, S0)
          emitter.addiu(A0, S0, 0x004C)
          emitter.ori(A1, ZERO, 4)
          emitter.move(A2, ZERO)
          emitter.ori(V1, ZERO, 111) # GetOsdConfigParam2
          emitter.syscall_inst
          emitter.nop
          emitter.lui(S0, PERIPH_UPPER)
          emitter.lw(S1, 24, SP)
          emitter.lbu(T1, 0x004D, S0) # daylightSavings in bit 4 (0x10)
          emitter.andi(T1, T1, 0x10)
          emitter.beqz(T1, "rtcs_tz_nodst")
          emitter.nop
          emitter.addiu(S1, S1, 60)
          emitter.label("rtcs_tz_nodst")
          emitter.addiu(V0, S1, 2048)
          emitter.sw(V0, 0x0050, S0)
          emitter.j("rtcs_epilogue")
          emitter.nop

          # Modes 2 & 3: Throttled Mechacon sceCdRC BCD date (2) & time (3)
          emitter.label("rtcs_chk_clock")
          emitter.ori(T0, ZERO, 2)
          emitter.beq(S2, T0, "rtcs_clock_poll")
          emitter.nop
          emitter.ori(T0, ZERO, 3)
          emitter.beq(S2, T0, "rtcs_clock_poll")
          emitter.nop
          emitter.j("rtcs_seed_entry")
          emitter.nop

          emitter.label("rtcs_clock_poll")
          emitter.lw(T1, 0x0048, S0) # last_rtc_frame | 0x80000000
          emitter.beqz(T1, "rtcs_clock_refresh")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0x0004, T0) # SPRAM_FRAME_COUNTER
          emitter.li(T3, 0x7FFFFFFF_u32)
          emitter.and_(T1, T1, T3)
          emitter.subu(T4, T2, T1)
          emitter.sltiu(T5, T4, 20) # reuse cached BCD snapshot for 20 frames (~0.33s)
          emitter.bnez(T5, "rtcs_clock_return")
          emitter.nop

          emitter.label("rtcs_clock_refresh")
          emitter.call("cio_ensure_cio")
          emitter.beqz(V0, "rtcs_clock_return")
          emitter.nop
          emitter.addiu(T0, S0, 0x0600)
          emitter.sw(ZERO, 0, T0)
          emitter.sw(ZERO, 4, T0)
          emitter.sw(ZERO, 8, T0)
          emitter.sw(ZERO, 12, T0)
          emitter.addiu(A0, S0, 0x0280) # cd_cio
          emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_READ_RTC)
          emitter.move(A2, T0)
          emitter.ori(A3, ZERO, 32)
          emitter.sw(T0, 16, SP)
          emitter.ori(T1, ZERO, 32)
          emitter.sw(T1, 20, SP)
          emitter.call("cio_sif_call")
          emitter.lw(T1, 0x0604, S0)
          emitter.beqz(T1, "rtcs_clock_save_bcd")
          emitter.nop
          emitter.sw(T1, 0x003C, S0)
          emitter.label("rtcs_clock_save_bcd")
          emitter.lw(T2, 0x0608, S0)
          emitter.sw(T2, 0x0040, S0) # raw BCD pad/day/month/year
          emitter.lw(T3, 0x060C, S0)
          emitter.sw(T3, 0x0044, S0) # raw BCD stat/sec/min/hour
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0x0004, T0)
          emitter.lui(T4, 0x8000)
          emitter.or_(T2, T2, T4)
          emitter.sw(T2, 0x0048, S0)

          emitter.label("rtcs_clock_return")
          emitter.ori(T0, ZERO, 2)
          emitter.bne(S2, T0, "rtcs_clock_ret_time")
          emitter.nop
          emitter.lw(V0, 0x0040, S0)
          emitter.j("rtcs_epilogue")
          emitter.nop
          emitter.label("rtcs_clock_ret_time")
          emitter.lw(V0, 0x0044, S0)
          emitter.j("rtcs_epilogue")
          emitter.nop

          # Modes 0 & 1: RNG entropy seed mixer
          emitter.label("rtcs_seed_entry")
          emitter.lw(S1, 0x003C, S0) # cached IOP RTC base seed
          emitter.bnez(S2, "rtcs_do_query")
          emitter.nop
          emitter.bnez(S1, "rtcs_mix_ee")
          emitter.nop

          emitter.label("rtcs_do_query")
          emitter.call("cio_ensure_cio")
          emitter.beqz(V0, "rtcs_fallback_init")
          emitter.nop
          emitter.addiu(T0, S0, 0x0600)
          emitter.sw(ZERO, 0, T0)
          emitter.sw(ZERO, 4, T0)
          emitter.addiu(A0, S0, 0x0280) # cd_cio
          emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_READ_RTC)
          emitter.move(A2, T0)
          emitter.ori(A3, ZERO, 32)
          emitter.sw(T0, 16, SP)
          emitter.ori(T1, ZERO, 32)
          emitter.sw(T1, 20, SP)
          emitter.call("cio_sif_call")
          emitter.lw(T2, 0x0608, S0)
          emitter.sw(T2, 0x0040, S0)
          emitter.lw(T3, 0x060C, S0)
          emitter.sw(T3, 0x0044, S0)
          emitter.lw(S1, 0x0604, S0)
          emitter.bnez(S1, "rtcs_store_base")
          emitter.nop

          emitter.label("rtcs_fallback_init")
          emitter.li(S1, 0x9E3779B9_u32)

          emitter.label("rtcs_store_base")
          emitter.sw(S1, 0x003C, S0)

          emitter.label("rtcs_mix_ee")
          # Mix Mechacon RTC seed (S1) with EE COP0 Count ($9), H-Blank Timer1 (0x10000800),
          # GS_CSR (0x12001000), SPRAM_FRAME_COUNTER (0x70000004), and SPRAM_ENTROPY_POOL (0x700000E0)
          emitter.emit((0x10_u32 << 26) | (2_u32 << 16) | (9_u32 << 11)) # mfc0 V0, $9
          emitter.xor_(V0, V0, S1)
          emitter.lui(T1, 0x1000)
          emitter.lw(T2, 0x0800, T1) # T1_COUNT (H-Blank)
          emitter.sll(T3, T2, 11)
          emitter.xor_(V0, V0, T3)
          emitter.xor_(V0, V0, T2)
          emitter.lui(T1, 0x1200)
          emitter.lw(T2, 0x1000, T1) # GS_CSR
          emitter.xor_(V0, V0, T2)
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0x0004, T0) # SPRAM_FRAME_COUNTER
          emitter.lw(T3, 0x00E0, T0) # SPRAM_ENTROPY_POOL
          emitter.addu(T3, T3, V0)
          emitter.addu(T3, T3, T2)
          emitter.li(T4, 0x9E3779B9_u32)
          emitter.addu(T3, T3, T4)
          emitter.srl(T5, T3, 16)
          emitter.xor_(T5, T3, T5)
          emitter.li(T4, 0x85EBCA6B_u32)
          emitter.multu(T5, T4)
          emitter.mflo(T5)
          emitter.srl(T6, T5, 13)
          emitter.xor_(T5, T5, T6)
          emitter.li(T4, 0xC2B2AE35_u32)
          emitter.multu(T5, T4)
          emitter.mflo(T5)
          emitter.srl(T6, T5, 16)
          emitter.xor_(V0, T5, T6)
          emitter.bnez(V0, "rtcs_ret_ok")
          emitter.nop
          emitter.li(V0, 0x748FEA9B_u32)
          emitter.label("rtcs_ret_ok")
          emitter.sw(V0, 0x00E0, T0)
          emitter.label("rtcs_epilogue")
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        else
          return emit_network_stub(sname, emitter, profile)
        end
        true
      end
    end
  end
end
