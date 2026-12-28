module Citrine
  module ISO
    # Builds ECMA-167 r3 / OSTA UDF 1.02 Bridge filesystem structures matching
    # Sony CDVDGEN / PlayStation 2 DVD-ROM (`rom0:CDVDMAN` + PCSX2 `ISOTYPE_DVD`) layout:
    #
    #   LBA 0..15     : System Area (32 KB)
    #   LBA 16        : ISO9660 Primary Volume Descriptor (unpadded root entrySize, 4x Path Tables)
    #   LBA 17        : ISO9660 Volume Descriptor Set Terminator
    #   LBA 18..20    : ECMA-167 Extended Area Descriptors (BEA01, NSR02, TEA01)
    #   LBA 21..31    : Reserved zero sectors
    #   LBA 32..47    : UDF 1.02 Main Volume Descriptor Sequence (PVD, IUVD, PD, LVD, USD, TD + 10 zero)
    #   LBA 48..63    : UDF 1.02 Reserve Volume Descriptor Sequence
    #   LBA 64..65    : UDF Logical Volume Integrity Descriptor (LVID, TD)
    #   LBA 66..255   : Reserved zero sectors
    #   LBA 256       : Main Anchor Volume Descriptor Pointer (AVDP)
    #   LBA 257..     : ISO9660 Path Tables (L1, L2, M1, M2) + ISO9660 Directory Extents (with 14B XA)
    #   partitionStart: UDF File Set Descriptor (2 sectors: FSD + TD)
    #                   UDF File Identifier Descriptors (FIDs per BFS directory)
    #                   UDF Information Control Blocks (1 sector FE per directory + file)
    #                   Physical File Data Extents
    #   layerLen - 1  : Backup Anchor Volume Descriptor Pointer (AVDP), padded to 16-sector ECC block
    module UdfBridgeBuilder
      SECTOR_SIZE = 2048

      LBA_ISO_PVD    =  16_u32
      LBA_ISO_TERM   =  17_u32
      LBA_UDF_BRIDGE =  18_u32
      LBA_UDF_MAIN   =  32_u32
      LBA_UDF_RSRV   =  48_u32
      LBA_LVID       =  64_u32
      LBA_LVID_TERM  =  65_u32
      LBA_ANCHOR     = 256_u32
      LBA_PT_START   = 257_u32

      TAG_IDENT_PVD  = 0x0001_u16
      TAG_IDENT_AVDP = 0x0002_u16
      TAG_IDENT_IUVD = 0x0004_u16
      TAG_IDENT_PD   = 0x0005_u16
      TAG_IDENT_LVD  = 0x0006_u16
      TAG_IDENT_USD  = 0x0007_u16
      TAG_IDENT_TD   = 0x0008_u16
      TAG_IDENT_LVID = 0x0009_u16

      TAG_IDENT_FSD  = 0x0100_u16
      TAG_IDENT_FID  = 0x0101_u16
      TAG_IDENT_FE   = 0x0105_u16
      TAG_IDENT_EAHD = 0x0106_u16

      UDF_REV_102        =       0x0102_u16
      GENERATOR          = "DVD-ROM GENERATOR"
      # ECMA-167 §14.14.1.1: bits 30..31 of short_ad.extLength encode ExtentType (00 = recorded & allocated),
      # so each extent must stay < 2^30 bytes and be 2,048B logical-block aligned (524,287 * 2,048 = 1,073,739,776 B).
      MAX_SHORT_AD_BYTES = 0x3FFF_F800_u64

      CRC_TABLE = StaticArray[
        0x0000_u16, 0x1021_u16, 0x2042_u16, 0x3063_u16, 0x4084_u16, 0x50a5_u16, 0x60c6_u16, 0x70e7_u16,
        0x8108_u16, 0x9129_u16, 0xa14a_u16, 0xb16b_u16, 0xc18c_u16, 0xd1ad_u16, 0xe1ce_u16, 0xf1ef_u16,
        0x1231_u16, 0x0210_u16, 0x3273_u16, 0x2252_u16, 0x52b5_u16, 0x4294_u16, 0x72f7_u16, 0x62d6_u16,
        0x9339_u16, 0x8318_u16, 0xb37b_u16, 0xa35a_u16, 0xd3bd_u16, 0xc39c_u16, 0xf3ff_u16, 0xe3de_u16,
        0x2462_u16, 0x3443_u16, 0x0420_u16, 0x1401_u16, 0x64e6_u16, 0x74c7_u16, 0x44a4_u16, 0x5485_u16,
        0xa56a_u16, 0xb54b_u16, 0x8528_u16, 0x9509_u16, 0xe5ee_u16, 0xf5cf_u16, 0xc5ac_u16, 0xd58d_u16,
        0x3653_u16, 0x2672_u16, 0x1611_u16, 0x0630_u16, 0x76d7_u16, 0x66f6_u16, 0x5695_u16, 0x46b4_u16,
        0xb75b_u16, 0xa77a_u16, 0x9719_u16, 0x8738_u16, 0xf7df_u16, 0xe7fe_u16, 0xd79d_u16, 0xc7bc_u16,
        0x48c4_u16, 0x58e5_u16, 0x6886_u16, 0x78a7_u16, 0x0840_u16, 0x1861_u16, 0x2802_u16, 0x3823_u16,
        0xc9cc_u16, 0xd9ed_u16, 0xe98e_u16, 0xf9af_u16, 0x8948_u16, 0x9969_u16, 0xa90a_u16, 0xb92b_u16,
        0x5af5_u16, 0x4ad4_u16, 0x7ab7_u16, 0x6a96_u16, 0x1a71_u16, 0x0a50_u16, 0x3a33_u16, 0x2a12_u16,
        0xdbfd_u16, 0xcbdc_u16, 0xfbbf_u16, 0xeb9e_u16, 0x9b79_u16, 0x8b58_u16, 0xbb3b_u16, 0xab1a_u16,
        0x6ca6_u16, 0x7c87_u16, 0x4ce4_u16, 0x5cc5_u16, 0x2c22_u16, 0x3c03_u16, 0x0c60_u16, 0x1c41_u16,
        0xedae_u16, 0xfd8f_u16, 0xcdec_u16, 0xddcd_u16, 0xad2a_u16, 0xbd0b_u16, 0x8d68_u16, 0x9d49_u16,
        0x7e97_u16, 0x6eb6_u16, 0x5ed5_u16, 0x4ef4_u16, 0x3e13_u16, 0x2e32_u16, 0x1e51_u16, 0x0e70_u16,
        0xff9f_u16, 0xefbe_u16, 0xdfdd_u16, 0xcffc_u16, 0xbf1b_u16, 0xaf3a_u16, 0x9f59_u16, 0x8f78_u16,
        0x9188_u16, 0x81a9_u16, 0xb1ca_u16, 0xa1eb_u16, 0xd10c_u16, 0xc12d_u16, 0xf14e_u16, 0xe16f_u16,
        0x1080_u16, 0x00a1_u16, 0x30c2_u16, 0x20e3_u16, 0x5004_u16, 0x4025_u16, 0x7046_u16, 0x6067_u16,
        0x83b9_u16, 0x9398_u16, 0xa3fb_u16, 0xb3da_u16, 0xc33d_u16, 0xd31c_u16, 0xe37f_u16, 0xf35e_u16,
        0x02b1_u16, 0x1290_u16, 0x22f3_u16, 0x32d2_u16, 0x4235_u16, 0x5214_u16, 0x6277_u16, 0x7256_u16,
        0xb5ea_u16, 0xa5cb_u16, 0x95a8_u16, 0x8589_u16, 0xf56e_u16, 0xe54f_u16, 0xd52c_u16, 0xc50d_u16,
        0x34e2_u16, 0x24c3_u16, 0x14a0_u16, 0x0481_u16, 0x7466_u16, 0x6447_u16, 0x5424_u16, 0x4405_u16,
        0xa7db_u16, 0xb7fa_u16, 0x8799_u16, 0x97b8_u16, 0xe75f_u16, 0xf77e_u16, 0xc71d_u16, 0xd73c_u16,
        0x26d3_u16, 0x36f2_u16, 0x0691_u16, 0x16b0_u16, 0x6657_u16, 0x7676_u16, 0x4615_u16, 0x5634_u16,
        0xd94c_u16, 0xc96d_u16, 0xf90e_u16, 0xe92f_u16, 0x99c8_u16, 0x89e9_u16, 0xb98a_u16, 0xa9ab_u16,
        0x5844_u16, 0x4865_u16, 0x7806_u16, 0x6827_u16, 0x18c0_u16, 0x08e1_u16, 0x3882_u16, 0x28a3_u16,
        0xcb7d_u16, 0xdb5c_u16, 0xeb3f_u16, 0xfb1e_u16, 0x8bf9_u16, 0x9bd8_u16, 0xabbb_u16, 0xbb9a_u16,
        0x4a75_u16, 0x5a54_u16, 0x6a37_u16, 0x7a16_u16, 0x0af1_u16, 0x1ad0_u16, 0x2ab3_u16, 0x3a92_u16,
        0xfd2e_u16, 0xed0f_u16, 0xdd6c_u16, 0xcd4d_u16, 0xbdaa_u16, 0xad8b_u16, 0x9de8_u16, 0x8dc9_u16,
        0x7c26_u16, 0x6c07_u16, 0x5c64_u16, 0x4c45_u16, 0x3ca2_u16, 0x2c83_u16, 0x1ce0_u16, 0x0cc1_u16,
        0xef1f_u16, 0xff3e_u16, 0xcf5d_u16, 0xdf7c_u16, 0xaf9b_u16, 0xbfba_u16, 0x8fd9_u16, 0x9ff8_u16,
        0x6e17_u16, 0x7e36_u16, 0x4e55_u16, 0x5e74_u16, 0x2e93_u16, 0x3eb2_u16, 0x0ed1_u16, 0x1ef0_u16,
      ]

      def self.crc16(bytes : Bytes) : UInt16
        crc = 0_u16
        bytes.each do |b|
          idx = (((crc >> 8) ^ b.to_u16) & 0xFF_u16).to_i
          crc = CRC_TABLE[idx] ^ ((crc & 0xFF_u16) << 8)
        end
        crc
      end

      def self.align4(n : Int32) : Int32
        (n + 3) & ~3
      end

      def self.align16_u32(n : UInt32) : UInt32
        (n + 15_u32) & ~15_u32
      end

      def self.put_u16_le(buf : Bytes, off : Int32, val : UInt16) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[off, 2])
      end

      def self.put_u32_le(buf : Bytes, off : Int32, val : UInt32) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[off, 4])
      end

      def self.put_u64_le(buf : Bytes, off : Int32, val : UInt64) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[off, 8])
      end

      def self.put_ascii(buf : Bytes, off : Int32, max_len : Int32, text : String, pad_byte : UInt8 = 0_u8) : Nil
        max_len.times { |i| buf[off + i] = pad_byte }
        src = text.to_slice
        n = Math.min(src.size, max_len)
        buf[off, n].copy_from(src[0, n]) if n > 0
      end

      # Writes OSTA CS0 8-bit `dstring` of fixed field length `field_len` (last byte = total byte length including 0x08 prefix, or 0 if empty).
      def self.put_dstring(buf : Bytes, off : Int32, field_len : Int32, text : String?) : Nil
        field_len.times { |i| buf[off + i] = 0_u8 }
        buf[off] = 0x08_u8
        if text && !text.empty?
          src = text.to_slice
          n = Math.min(src.size, field_len - 2)
          buf[off + 1, n].copy_from(src[0, n]) if n > 0
          buf[off + field_len - 1] = (1 + n).to_u8
        else
          buf[off + field_len - 1] = 1_u8
        end
      end

      def self.put_charspec_cs0(buf : Bytes, off : Int32) : Nil
        64.times { |i| buf[off + i] = 0_u8 }
        buf[off] = 0_u8 # CHARSPEC_TYPE_CS0
        put_ascii(buf, off + 1, 63, "OSTA Compressed Unicode")
      end

      # Writes 12-byte ECMA-167 timestamp (2026-10-01 12:00:00 Local Time).
      def self.put_timestamp(buf : Bytes, off : Int32) : Nil
        12.times { |i| buf[off + i] = 0_u8 }
        put_u16_le(buf, off + 0, 0x1000_u16) # TIMESTAMP_TYPE_LOCAL, offset 0
        put_u16_le(buf, off + 2, 2026_u16)
        buf[off + 4] = 10_u8 # October
        buf[off + 5] = 1_u8  # 1st
        buf[off + 6] = 12_u8 # 12:00:00
        buf[off + 7] = 0_u8
        buf[off + 8] = 0_u8
      end

      # Finalizes 16-byte ECMA-167 descriptor `tag` at `buf[0, 16]` with CRC over `buf[16, crc_len]`.
      def self.set_tag(buf : Bytes, tag_ident : UInt16, tag_location : UInt32, crc_len : Int32) : Nil
        16.times { |i| buf[i] = 0_u8 }
        put_u16_le(buf, 0, tag_ident)
        put_u16_le(buf, 2, 2_u16) # descVersion = 2
        put_u16_le(buf, 8, crc16(buf[16, crc_len]))
        put_u16_le(buf, 10, crc_len.to_u16)
        put_u32_le(buf, 12, tag_location)

        sum = 0_u32
        16.times do |i|
          next if i == 4
          sum &+= buf[i].to_u32
        end
        buf[4] = (sum & 0xFF_u32).to_u8
      end

      # Calculates UDF File Identifier Descriptor stream byte length for a directory having `child_names` (without `;1`).
      def self.calculate_fid_byte_length(child_names : Array(String)) : UInt32
        # Parent FID: 38 bytes aligned to 4 = 40 bytes
        total = align4(38)
        child_names.each do |name|
          # 38-byte header + 1-byte compression ID (0x10) + UTF-16BE bytes (2 * ASCII chars)
          total += align4(38 + 1 + name.bytesize * 2)
        end
        total.to_u32
      end

      # Writes 3 sectors (LBA 18..20): `BEA01`, `NSR02`, `TEA01`.
      def self.write_extended_descriptors(io : IO) : Nil
        ["BEA01", "NSR02", "TEA01"].each do |ident|
          sec = Bytes.new(SECTOR_SIZE, 0_u8)
          sec[0] = 0_u8
          put_ascii(sec, 1, 5, ident)
          sec[6] = 1_u8
          io.write(sec)
        end
      end

      def self.write_zero_sectors(io : IO, count : Int32) : Nil
        return if count <= 0
        zero = Bytes.new(SECTOR_SIZE, 0_u8)
        count.times { io.write(zero) }
      end

      # Writes Sony CDVDGEN-compatible 128-byte `volSetIdent` dstring.
      private def self.put_cdvdgen_vol_set_ident(buf : Bytes, off : Int32, vol_set : String) : Nil
        128.times { |i| buf[off + i] = 0_u8 }
        buf[off] = 0x08_u8
        # MS-DOS date/time for 2026-10-01 12:00:00 -> deterministic 8-char header + "SCEI    "
        dos_year = (126_u32 - 80_u32) & 0x7F_u32
        dos_date = (dos_year << 9) | (10_u32 << 5) | 1_u32
        dos_time = (12_u32 << 11)
        dos_dt = (dos_date << 16) | dos_time
        8.times do |i|
          nib = ((dos_dt >> (i * 4)) & 0xF_u32).to_u8
          buf[off + 1 + i] = (0x30_u8 &+ nib)
        end
        put_ascii(buf, off + 9, 40, "SCEI", 0x20_u8)
        put_ascii(buf, off + 17, 32, vol_set, 0x20_u8)
        buf[off + 127] = 49_u8
      end

      # Writes 16-sector UDF Volume Descriptor Sequence (at LBA 32..47 or LBA 48..63).
      def self.write_udf_vds(
        io : IO,
        base_lba : UInt32,
        partition_start_lba : UInt32,
        partition_size : UInt32,
        vol_id : String = "CITRINE_PS2",
        vol_set : String = "CITRINE_VOLUME_SET",
      ) : Nil
        # 1. Sector +0: Primary Volume Descriptor (TAG_IDENT_PVD)
        pvd = Bytes.new(SECTOR_SIZE, 0_u8)
        put_u32_le(pvd, 16, 0_u32) # volDescSeqNum
        put_u32_le(pvd, 20, 0_u32) # primaryVolDescNum
        put_dstring(pvd, 24, 32, vol_id)
        put_u16_le(pvd, 56, 1_u16) # volSeqNum
        put_u16_le(pvd, 58, 1_u16) # maxVolSeqNum
        put_u16_le(pvd, 60, 2_u16) # interchangeLvl
        put_u16_le(pvd, 62, 2_u16) # maxInterchangeLvl
        put_u32_le(pvd, 64, 1_u32) # charSetList
        put_u32_le(pvd, 68, 1_u32) # maxCharSetList
        put_cdvdgen_vol_set_ident(pvd, 72, vol_set)
        put_charspec_cs0(pvd, 200)
        put_charspec_cs0(pvd, 264)
        put_ascii(pvd, 344 + 1, 23, "PLAYSTATION", 0x20_u8) # appIdent
        put_timestamp(pvd, 376)
        put_ascii(pvd, 388 + 1, 23, GENERATOR) # impIdent
        set_tag(pvd, TAG_IDENT_PVD, base_lba, SECTOR_SIZE - 16)
        io.write(pvd)

        # 2. Sector +1: Implementation Use Volume Descriptor (TAG_IDENT_IUVD)
        iuvd = Bytes.new(SECTOR_SIZE, 0_u8)
        put_u32_le(iuvd, 16, 1_u32) # volDescSeqNum = 1
        put_ascii(iuvd, 20 + 1, 23, "*UDF LV Info")
        put_u16_le(iuvd, 20 + 24, UDF_REV_102)
        put_charspec_cs0(iuvd, 52)
        put_dstring(iuvd, 116, 128, vol_id)
        put_dstring(iuvd, 244, 36, nil)
        put_dstring(iuvd, 280, 36, nil)
        put_dstring(iuvd, 316, 36, nil)
        put_ascii(iuvd, 352 + 1, 23, GENERATOR)
        set_tag(iuvd, TAG_IDENT_IUVD, base_lba + 1_u32, SECTOR_SIZE - 16)
        io.write(iuvd)

        # 3. Sector +2: Partition Descriptor (TAG_IDENT_PD)
        pd = Bytes.new(SECTOR_SIZE, 0_u8)
        put_u32_le(pd, 16, 2_u32) # volDescSeqNum = 2
        put_u16_le(pd, 20, 1_u16) # PD_PARTITION_FLAGS_ALLOC
        put_u16_le(pd, 22, 0_u16) # partitionNumber = 0
        pd[24] = 0x02_u8          # ENTITYID_FLAGS_PROTECTED
        put_ascii(pd, 25, 23, "+NSR02")
        put_u32_le(pd, 184, 1_u32) # PD_ACCESS_TYPE_READ_ONLY
        put_u32_le(pd, 188, partition_start_lba)
        put_u32_le(pd, 192, partition_size)
        put_ascii(pd, 196 + 1, 23, GENERATOR)
        set_tag(pd, TAG_IDENT_PD, base_lba + 2_u32, SECTOR_SIZE - 16)
        io.write(pd)

        # 4. Sector +3: Logical Volume Descriptor (TAG_IDENT_LVD)
        lvd = Bytes.new(SECTOR_SIZE, 0_u8)
        put_u32_le(lvd, 16, 3_u32) # volDescSeqNum = 3
        put_charspec_cs0(lvd, 20)
        put_dstring(lvd, 84, 128, vol_id)
        put_u32_le(lvd, 212, SECTOR_SIZE.to_u32)
        put_ascii(lvd, 216 + 1, 23, "*OSTA UDF Compliant")
        put_u16_le(lvd, 216 + 24, UDF_REV_102)
        lvd[216 + 26] = 0x03_u8       # HARD_WRITE_PROTECT | SOFT_WRITE_PROTECT
        put_u32_le(lvd, 248, 4096_u32) # FSD + TD = 2 sectors (4096 bytes) at logicalBlockNum 0
        put_u32_le(lvd, 252, 0_u32)
        put_u16_le(lvd, 256, 0_u16)
        put_u32_le(lvd, 264, 6_u32) # sizeof(genericPartitionMap1) = 6
        put_u32_le(lvd, 268, 1_u32) # numPartitionMaps = 1
        put_ascii(lvd, 272 + 1, 23, GENERATOR)
        put_u32_le(lvd, 432, 4096_u32) # LVID + TD = 2 sectors (4096 bytes)
        put_u32_le(lvd, 436, LBA_LVID)
        lvd[440] = 1_u8             # GP_PARTITION_MAP_TYPE_1
        lvd[441] = 6_u8             # partitionMapLength = 6
        put_u16_le(lvd, 442, 1_u16) # volSeqNum = 1
        put_u16_le(lvd, 444, 0_u16) # partitionNum = 0
        set_tag(lvd, TAG_IDENT_LVD, base_lba + 3_u32, SECTOR_SIZE - 16)
        io.write(lvd)

        # 5. Sector +4: Unallocated Space Descriptor (TAG_IDENT_USD)
        usd = Bytes.new(SECTOR_SIZE, 0_u8)
        put_u32_le(usd, 16, 4_u32) # volDescSeqNum = 4
        set_tag(usd, TAG_IDENT_USD, base_lba + 4_u32, SECTOR_SIZE - 16)
        io.write(usd)

        # 6. Sector +5: Terminating Descriptor (TAG_IDENT_TD)
        td = Bytes.new(SECTOR_SIZE, 0_u8)
        set_tag(td, TAG_IDENT_TD, base_lba + 5_u32, SECTOR_SIZE - 16)
        io.write(td)

        # 7. Sectors +6..+15: 10 trailing zero sectors
        write_zero_sectors(io, 10)
      end

      # Writes 2 sectors (LBA 64..65): Logical Volume Integrity Descriptor + Terminating Descriptor.
      def self.write_lvid(io : IO, partition_size : UInt32, num_files : UInt32, num_dirs_with_root : UInt32) : Nil
        lvid = Bytes.new(SECTOR_SIZE, 0_u8)
        put_timestamp(lvid, 16)
        put_u32_le(lvid, 28, 1_u32) # LVID_INTEGRITY_TYPE_CLOSE
        put_u64_le(lvid, 40, 0x0000_0000_FFFF_FFFF_u64)
        put_u32_le(lvid, 72, 1_u32)  # numOfPartitions = 1
        put_u32_le(lvid, 76, 48_u32) # AlignTo<4>(sizeof(logicalVolIntegrityDescImpUse))
        put_u32_le(lvid, 80, 0_u32)  # freeSpaceTable = 0
        put_u32_le(lvid, 84, partition_size)
        put_ascii(lvid, 88 + 1, 23, GENERATOR)
        put_u32_le(lvid, 120, num_files)
        put_u32_le(lvid, 124, num_dirs_with_root)
        put_u16_le(lvid, 128, UDF_REV_102)
        put_u16_le(lvid, 130, UDF_REV_102)
        put_u16_le(lvid, 132, UDF_REV_102)
        set_tag(lvid, TAG_IDENT_LVID, LBA_LVID, SECTOR_SIZE - 16)
        io.write(lvid)

        td = Bytes.new(SECTOR_SIZE, 0_u8)
        set_tag(td, TAG_IDENT_TD, LBA_LVID_TERM, SECTOR_SIZE - 16)
        io.write(td)
      end

      # Writes 1-sector Anchor Volume Descriptor Pointer (at LBA 256 and at `partition_end_lba`).
      def self.write_avdp(io : IO, lba : UInt32) : Nil
        avdp = Bytes.new(SECTOR_SIZE, 0_u8)
        put_u32_le(avdp, 16, 32_768_u32) # 16 sectors * 2048
        put_u32_le(avdp, 20, LBA_UDF_MAIN)
        put_u32_le(avdp, 24, 32_768_u32)
        put_u32_le(avdp, 28, LBA_UDF_RSRV)
        set_tag(avdp, TAG_IDENT_AVDP, lba, SECTOR_SIZE - 16)
        io.write(avdp)
      end

      # Writes 2 sectors at `partition_start_lba`: File Set Descriptor + Terminating Descriptor.
      def self.write_fsd(
        io : IO,
        partition_start_lba : UInt32,
        root_icb_lba : UInt32,
        root_icb_byte_len : UInt32,
        vol_id : String = "CITRINE_PS2",
      ) : Nil
        fsd = Bytes.new(SECTOR_SIZE, 0_u8)
        put_timestamp(fsd, 16)
        put_u16_le(fsd, 28, 3_u16) # UDF_FSD_INTERCHANGE_LVL
        put_u16_le(fsd, 30, 3_u16)
        put_u32_le(fsd, 32, 1_u32)
        put_u32_le(fsd, 36, 1_u32)
        put_charspec_cs0(fsd, 48)
        put_dstring(fsd, 112, 128, vol_id)
        put_charspec_cs0(fsd, 240)
        put_dstring(fsd, 304, 32, "PLAYSTATION2 DVD-ROM FILE SET")
        put_u32_le(fsd, 400, root_icb_byte_len)
        put_u32_le(fsd, 404, root_icb_lba - partition_start_lba)
        put_u16_le(fsd, 408, 0_u16)
        put_ascii(fsd, 416 + 1, 23, "*OSTA UDF Compliant")
        put_u16_le(fsd, 416 + 24, UDF_REV_102)
        fsd[416 + 26] = 0x03_u8
        set_tag(fsd, TAG_IDENT_FSD, 0_u32, SECTOR_SIZE - 16)
        io.write(fsd)

        td = Bytes.new(SECTOR_SIZE, 0_u8)
        set_tag(td, TAG_IDENT_TD, partition_start_lba + 1_u32, SECTOR_SIZE - 16)
        io.write(td)
      end

      record FidChildSpec,
        name : String, # Uppercase name WITHOUT `;1`
        is_dir : Bool,
        icb_lba : UInt32,
        icb_byte_len : UInt32

      # Writes sector-padded File Identifier Descriptor extent for one directory.
      def self.write_directory_fids(
        io : IO,
        dir_fid_lba : UInt32,
        dir_fid_byte_len : UInt32,
        partition_start_lba : UInt32,
        parent_icb_lba : UInt32,
        parent_icb_byte_len : UInt32,
        children : Array(FidChildSpec),
      ) : Nil
        sectors = PakBuilder.sectors_for_bytes(dir_fid_byte_len.to_u64).to_i
        total_bytes = sectors * SECTOR_SIZE
        fid_buf = Bytes.new(total_bytes, 0_u8)
        pos = 0
        cur_lba = dir_fid_lba

        # 1. Parent directory FID (`..`)
        parent_len = align4(38)
        rec = Bytes.new(parent_len, 0_u8)
        put_u16_le(rec, 16, 1_u16)                               # fileVersionNum = 1
        rec[18] = 0x0A_u8                                        # FID_FILE_CHAR_DIRECTORY | FID_FILE_CHAR_PARENT
        rec[19] = 0_u8                                           # lengthFileIdent = 0
        put_u32_le(rec, 20, parent_icb_byte_len)                 # icb.extLength
        put_u32_le(rec, 24, parent_icb_lba - partition_start_lba)# icb.extLocation.logicalBlockNum
        put_u16_le(rec, 28, 0_u16)
        set_tag(rec, TAG_IDENT_FID, cur_lba - partition_start_lba, parent_len - 16)
        space = SECTOR_SIZE - (pos % SECTOR_SIZE)
        cur_lba += 1_u32 if space <= parent_len
        fid_buf[pos, parent_len].copy_from(rec)
        pos += parent_len

        # 2. Child file & directory FIDs
        children.each do |child|
          id_bytes_len = 1 + child.name.bytesize * 2
          entry_len = align4(38 + id_bytes_len)
          crec = Bytes.new(entry_len, 0_u8)
          put_u16_le(crec, 16, 1_u16)
          crec[18] = child.is_dir ? 0x02_u8 : 0x00_u8
          crec[19] = id_bytes_len.to_u8
          put_u32_le(crec, 20, child.icb_byte_len)
          put_u32_le(crec, 24, child.icb_lba - partition_start_lba)
          put_u16_le(crec, 28, 0_u16)
          crec[38] = 0x10_u8 # COMPRESSION_ID_ALGORITHM_16BIT (UTF-16BE)
          name_slice = child.name.to_slice
          name_slice.each_with_index do |ch, ci|
            crec[39 + ci * 2] = 0_u8
            crec[39 + ci * 2 + 1] = ch
          end
          set_tag(crec, TAG_IDENT_FID, cur_lba - partition_start_lba, entry_len - 16)
          cspace = SECTOR_SIZE - (pos % SECTOR_SIZE)
          cur_lba += 1_u32 if cspace <= entry_len
          fid_buf[pos, entry_len].copy_from(crec)
          pos += entry_len
        end

        io.write(fid_buf)
      end

      # Computes exact unpadded `fileEntry` byte length (`308 + 8 * num_short_ads`) for an ICB.
      def self.compute_icb_byte_length(data_byte_size : UInt64) : UInt32
        num_ads = if data_byte_size == 0_u64
                    1_u32
                  else
                    ((data_byte_size + MAX_SHORT_AD_BYTES - 1_u64) // MAX_SHORT_AD_BYTES).to_u32
                  end
        308_u32 + num_ads * 8_u32
      end

      # Writes 1-sector Information Control Block (`TAG_IDENT_FE`) for a directory or regular file.
      def self.write_file_entry_icb(
        io : IO,
        icb_lba : UInt32,
        partition_start_lba : UInt32,
        data_lba : UInt32,
        data_byte_size : UInt64,
        is_dir : Bool,
        file_link_count : UInt16,
        unique_id : UInt64,
      ) : Nil
        sec = Bytes.new(SECTOR_SIZE, 0_u8)

        # icbTag at 16..35
        put_u16_le(sec, 16 + 4, 4_u16)                     # ICBTAG_STRATEGY_TYPE_4
        put_u16_le(sec, 16 + 8, 1_u16)                     # numEntries = 1
        sec[16 + 11] = is_dir ? 4_u8 : 5_u8                # DIRECTORY (4) or REGULAR (5)
        put_u16_le(sec, 16 + 18, 0x0630_u16)               # NONRELOCATABLE | ARCHIVE | CONTIGUOUS | SYSTEM

        put_u32_le(sec, 36, 0xFFFF_FFFF_u32)               # uid
        put_u32_le(sec, 40, 0xFFFF_FFFF_u32)               # gid
        put_u32_le(sec, 44, 0x0000_14A5_u32)               # r-xr-xr-x permissions
        put_u16_le(sec, 48, file_link_count)
        put_u64_le(sec, 56, data_byte_size)                # informationLength
        blocks_rec = data_byte_size > 0_u64 ? PakBuilder.sectors_for_bytes(data_byte_size).to_u64 : 0_u64
        put_u64_le(sec, 64, blocks_rec)                    # logicalBlocksRecorded
        put_timestamp(sec, 72)                             # accessTime
        put_timestamp(sec, 84)                             # modificationTime
        put_timestamp(sec, 96)                             # attrTime
        put_u32_le(sec, 108, 1_u32)                        # checkpoint = 1
        put_ascii(sec, 128 + 1, 23, GENERATOR)             # impIdent
        put_u64_le(sec, 160, unique_id)                    # uniqueID
        put_u32_le(sec, 168, 132_u32)                      # lengthExtendedAttr = 132

        # Extended Attribute Header Descriptor at 176..199 (24 bytes)
        eahd = sec[176, 24]
        put_u32_le(eahd, 16, 24_u32)                       # impAttrLocation
        put_u32_le(eahd, 20, 132_u32)                      # appAttrLocation
        set_tag(eahd, TAG_IDENT_EAHD, icb_lba - partition_start_lba, 24 - 16)

        # ImpUseExtAttr #1 (*UDF FreeEASpace) at 200..251 (48 + 4 = 52 bytes)
        put_u32_le(sec, 200, 2048_u32)                     # EXTATTR_IMP_USE
        sec[204] = 1_u8                                    # EXTATTR_SUBTYPE
        put_u32_le(sec, 208, 52_u32)                       # attrLength
        put_u32_le(sec, 212, 4_u32)                        # impUseLength
        put_ascii(sec, 216 + 1, 23, "*UDF FreeEASpace")
        put_u16_le(sec, 216 + 24, UDF_REV_102)
        csum1 = 0_u16
        48.times { |i| csum1 &+= sec[200 + i].to_u16 }
        put_u16_le(sec, 248, csum1)

        # ImpUseExtAttr #2 (*UDF DVD CGMS Info) at 252..307 (48 + 8 = 56 bytes)
        put_u32_le(sec, 252, 2048_u32)
        sec[256] = 1_u8
        put_u32_le(sec, 260, 56_u32)
        put_u32_le(sec, 264, 8_u32)
        put_ascii(sec, 268 + 1, 23, "*UDF DVD CGMS Info")
        put_u16_le(sec, 268 + 24, UDF_REV_102)
        csum2 = 0_u16
        48.times { |i| csum2 &+= sec[252 + i].to_u16 }
        put_u16_le(sec, 300, csum2)

        # Short Allocation Descriptors at 308..
        ad_off = 308
        rem = data_byte_size
        cur_pos = data_lba >= partition_start_lba ? (data_lba - partition_start_lba) : 0_u32
        loop do
          chunk = rem > MAX_SHORT_AD_BYTES ? MAX_SHORT_AD_BYTES.to_u32 : rem.to_u32
          put_u32_le(sec, ad_off, chunk)
          put_u32_le(sec, ad_off + 4, cur_pos)
          ad_off += 8
          rem -= chunk.to_u64
          break if rem == 0_u64
          cur_pos += PakBuilder.sectors_for_bytes(chunk.to_u64)
        end

        alloc_len = (ad_off - 308).to_u32
        put_u32_le(sec, 172, alloc_len)
        fe_len = 308 + alloc_len.to_i
        set_tag(sec, TAG_IDENT_FE, icb_lba - partition_start_lba, fe_len - 16)

        io.write(sec)
      end
    end
  end
end
