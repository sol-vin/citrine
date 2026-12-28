require "../spec_helper"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/iso/iso_builder"

describe "PS2 DVD-ROM ISO9660 + UDF 1.02 Bridge Layout" do
  it "emits valid Sony PS2 DVD UDF 1.02 Bridge descriptors, AVDP anchors, CRC-16 tags, and 16-sector ECC alignment" do
    Citrine::ISO::DiscManifest.reset!
    parser = Citrine::DslParser.new("udf_spec.cr")
    prog = parser.parse(%(
      require "citrine"
      puts "DVD UDF Bridge Spec"
    ))
    compiler = Citrine::BytecodeCompiler.new("udf_spec.cr")
    cbc = compiler.compile(prog)

    tmp_iso = File.join(Dir.tempdir, "citrine_udf_dvd_spec_#{Process.pid}.iso")
    begin
      Citrine::IsoBuilder.build(
        tmp_iso,
        cbc,
        extra_files: {
          "albums/a000/cover.cbt" => Bytes.new(4096, 0xAA_u8),
          "albums/a000/t000.cas"  => Bytes.new(2048 + 16384, 0x55_u8),
        },
        boot_screen: false,
        dvd_udf: true
      )

      iso_bytes = File.read(tmp_iso).to_slice
      (iso_bytes.size % 2048).should eq(0)
      total_sectors = (iso_bytes.size // 2048).to_u32

      # Must be 16-sector DVD ECC block aligned
      (total_sectors % 16_u32).should eq(0_u32)

      # LBA 16: ISO9660 PVD with unpadded root directory record length (!= 2048 so PCSX2 detects ISOTYPE_DVD)
      pvd = iso_bytes[16 * 2048, 2048]
      String.new(pvd[1, 5]).should eq("CD001")
      root_rec_len_le = IO::ByteFormat::LittleEndian.decode(UInt32, pvd[166, 4])
      root_rec_len_le.should be > 0_u32
      root_rec_len_le.should_not eq(2048_u32)

      # LBA 18..20: BEA01, NSR02, TEA01
      String.new(iso_bytes[18 * 2048 + 1, 5]).should eq("BEA01")
      String.new(iso_bytes[19 * 2048 + 1, 5]).should eq("NSR02")
      String.new(iso_bytes[20 * 2048 + 1, 5]).should eq("TEA01")

      # LBA 32..37: Main UDF VDS tags (PVD=1, IUVD=4, PD=5, LVD=6, USD=7, TD=8)
      expected_vds_tags = {32 => 1_u16, 33 => 4_u16, 34 => 5_u16, 35 => 6_u16, 36 => 7_u16, 37 => 8_u16}
      expected_vds_tags.each do |lba, tag_id|
        sec = iso_bytes[lba * 2048, 2048]
        IO::ByteFormat::LittleEndian.decode(UInt16, sec[0, 2]).should eq(tag_id)
        IO::ByteFormat::LittleEndian.decode(UInt32, sec[12, 4]).should eq(lba.to_u32)
        crc_len = IO::ByteFormat::LittleEndian.decode(UInt16, sec[10, 2]).to_i
        expected_crc = Citrine::ISO::UdfBridgeBuilder.crc16(sec[16, crc_len])
        IO::ByteFormat::LittleEndian.decode(UInt16, sec[8, 2]).should eq(expected_crc)
      end

      # LBA 256 & total_sectors - 1: Main & Backup Anchor Volume Descriptor Pointers (TAG_IDENT_AVDP = 2)
      [256_u32, total_sectors - 1_u32].each do |avdp_lba|
        avdp = iso_bytes[avdp_lba.to_i * 2048, 2048]
        IO::ByteFormat::LittleEndian.decode(UInt16, avdp[0, 2]).should eq(2_u16)
        IO::ByteFormat::LittleEndian.decode(UInt32, avdp[12, 4]).should eq(avdp_lba)
        IO::ByteFormat::LittleEndian.decode(UInt32, avdp[20, 4]).should eq(32_u32)
        IO::ByteFormat::LittleEndian.decode(UInt32, avdp[28, 4]).should eq(48_u32)
      end
    ensure
      File.delete(tmp_iso) if File.exists?(tmp_iso)
      Citrine::ISO::DiscManifest.reset!
    end
  end

  it "splits multi-gigabyte (3.8 GiB) UDF 1.02 File Entry short_ad extents below 2^30 bytes with ExtentType=00" do
    huge_size = 3_850_000_384_u64 # ~3.585 GiB (sector-aligned)
    icb_len = Citrine::ISO::UdfBridgeBuilder.compute_icb_byte_length(huge_size)
    icb_len.should eq(308_u32 + 4_u32 * 8_u32)

    io = IO::Memory.new(2048)
    Citrine::ISO::UdfBridgeBuilder.write_file_entry_icb(
      io,
      icb_lba: 310_u32,
      partition_start_lba: 300_u32,
      data_lba: 320_u32,
      data_byte_size: huge_size,
      is_dir: false,
      file_link_count: 1_u16,
      unique_id: 17_u64
    )
    sec = io.to_slice
    sec.size.should eq(2048)
    IO::ByteFormat::LittleEndian.decode(UInt16, sec[0, 2]).should eq(Citrine::ISO::UdfBridgeBuilder::TAG_IDENT_FE)
    IO::ByteFormat::LittleEndian.decode(UInt64, sec[56, 8]).should eq(huge_size)
    alloc_len = IO::ByteFormat::LittleEndian.decode(UInt32, sec[172, 4])
    alloc_len.should eq(32_u32)

    sum_bytes = 0_u64
    expected_pos = 20_u32 # 320 - 300
    4.times do |i|
      ad_off = 308 + i * 8
      ext_len = IO::ByteFormat::LittleEndian.decode(UInt32, sec[ad_off, 4])
      ext_pos = IO::ByteFormat::LittleEndian.decode(UInt32, sec[ad_off + 4, 4])
      # Bits 30..31 MUST be 00 (allocated & recorded), and non-final chunks must be 2,048B-aligned
      (ext_len >> 30).should eq(0_u32)
      (ext_len % 2048_u32).should eq(0_u32) if i < 3
      ext_pos.should eq(expected_pos)
      sum_bytes += ext_len.to_u64
      expected_pos += Citrine::ISO::PakBuilder.sectors_for_bytes(ext_len.to_u64)
    end
    sum_bytes.should eq(huge_size)
  end
end
