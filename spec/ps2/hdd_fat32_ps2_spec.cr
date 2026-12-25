require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: DEV9 ATA Hard Disk Drive & Standard MBR/FAT32" do
  it "probes DEV9 ATA, performs raw sector I/O, formats standard MBR+FAT32, and reads/writes VFAT LFN files on PS2" do
    hdd_path = File.join(Dir.tempdir, "citrine_ps2_hdd_spec_#{Process.pid}_#{Random.rand(1000..9999)}.raw")
    # Create a blank 16 MB (32,768 sectors x 512B) raw ATA disk image
    File.open(hdd_path, "wb") do |f|
      f.truncate(16_i64 * 1024 * 1024)
    end

    begin
      tc = Citrine::Spec::Ps2TestCase.new("hdd_fat32_hardware")
      tc.auto_test_harness = true
      tc.with_hdd_image(hdd_path)
      tc.source <<-CR
        require "citrine/io"
        require "citrine/hardware/hdd"

        Test.assert(HDD.present?, "hdd_present")
        Test.assert_equal(32768, HDD.total_sectors, "hdd_total_sectors_32768")
        Test.assert_equal(16, HDD.capacity_mb, "hdd_capacity_16mb")

        # 1. Raw LBA sector write + read back before formatting
        wbuf = Bytes.new(512, 0_u8)
        wbuf[0] = 0xCA_u8
        wbuf[1] = 0xFE_u8
        wbuf[510] = 0xBE_u8
        wbuf[511] = 0xEF_u8
        Test.assert_equal(1, HDD.write_sectors(2, 1, wbuf), "hdd_raw_write_lba2")

        rbuf = Bytes.new(512, 0_u8)
        Test.assert_equal(1, HDD.read_sectors(2, 1, rbuf), "hdd_raw_read_lba2")
        Test.assert_equal(0xCA, rbuf[0].to_i, "hdd_raw_byte0")
        Test.assert_equal(0xFE, rbuf[1].to_i, "hdd_raw_byte1")
        Test.assert_equal(0xBE, rbuf[510].to_i, "hdd_raw_byte510")
        Test.assert_equal(0xEF, rbuf[511].to_i, "hdd_raw_byte511")

        # 2. Format PS2 HDD with standard PC/Linux MBR (Type 0x0C) + FAT32
        Test.assert(HDD.format_fat32("CITRINE"), "hdd_format_fat32")
        free_kb = HDD.free_space_kb
        Test.assert(free_kb > 15000, "hdd_free_space_gt_15mb")

        # 3. Directory creation, VFAT Long Filename (>8.3) read/write, listing, and deletion
        Test.assert(Dir.mkdir("hdd0:/SAVEDATA"), "hdd_mkdir_savedata")
        Test.assert(Dir.exists?("hdd0:/SAVEDATA"), "hdd_dir_exists_savedata")

        json_payload = "{\\"hero\\":\\"Ratchet\\",\\"bolts\\":99999}"
        written = File.write("hdd0:/SAVEDATA/player_profile_slot1.json", json_payload)
        Test.assert_equal(json_payload.bytesize, written, "hdd_write_lfn_json")
        Test.assert(File.exists?("hdd0:/SAVEDATA/player_profile_slot1.json"), "hdd_exists_lfn_json")
        Test.assert_equal(json_payload.bytesize, File.size("hdd0:/SAVEDATA/player_profile_slot1.json"), "hdd_size_lfn_json")
        Test.assert_equal(json_payload, File.read("hdd0:/SAVEDATA/player_profile_slot1.json"), "hdd_read_lfn_json")

        File.write("hdd0:/README.TXT", "PS2 FAT32 OK\\r\\nSECOND LINE\\r\\n")
        lines = File.read_lines("hdd0:/README.TXT")
        Test.assert_equal(2, lines.size, "hdd_readme_line_count")
        Test.assert_equal("PS2 FAT32 OK", lines[0], "hdd_readme_line0")
        Test.assert_equal("SECOND LINE", lines[1], "hdd_readme_line1")

        entries = Dir.children("hdd0:/SAVEDATA")
        Test.assert_equal(1, entries.size, "hdd_savedata_children_count")
        Test.assert_equal("player_profile_slot1.json", entries[0], "hdd_savedata_lfn_name")

        File.write("hdd0:/SAVEDATA/temp_del.bin", "DELETE_ME")
        Test.assert(File.exists?("hdd0:/SAVEDATA/temp_del.bin"), "hdd_temp_created")
        Test.assert(File.delete("hdd0:/SAVEDATA/temp_del.bin"), "hdd_temp_deleted")
        Test.assert(!File.exists?("hdd0:/SAVEDATA/temp_del.bin"), "hdd_temp_gone")
      CR

      res = tc.run_and_verify(timeout: 20.seconds)

      # Host-side verification of standard MBR + FAT32 disk structures written by PS2 IOP/EE!
      if res.pcsx2_available?
        raw = File.read(hdd_path).to_slice
        # Standard MBR signature 0x55AA at 510..511
        raw[510].should eq(0x55_u8)
        raw[511].should eq(0xAA_u8)
        # Partition 1 entry at 0x1BE: Type 0x0C (FAT32 LBA), Start LBA = 64
        raw[0x1BE + 4].should eq(0x0C_u8)
        IO::ByteFormat::LittleEndian.decode(UInt32, raw[0x1BE + 8, 4]).should eq(64_u32)
        IO::ByteFormat::LittleEndian.decode(UInt32, raw[0x1BE + 12, 4]).should eq(32768_u32 - 64_u32)

        # FAT32 Volume Boot Record at LBA 64 (byte offset 32768)
        vbr = raw[64 * 512, 512]
        String.new(vbr[3, 8]).should eq("MSWIN4.1")
        IO::ByteFormat::LittleEndian.decode(UInt16, vbr[11, 2]).should eq(512_u16)
        String.new(vbr[71, 11]).should eq("CITRINE    ")
        String.new(vbr[82, 8]).should eq("FAT32   ")
        vbr[510].should eq(0x55_u8)
        vbr[511].should eq(0xAA_u8)

        # FSInfo at LBA 65
        fsi = raw[65 * 512, 512]
        IO::ByteFormat::LittleEndian.decode(UInt32, fsi[0, 4]).should eq(0x41615252_u32)
        IO::ByteFormat::LittleEndian.decode(UInt32, fsi[484, 4]).should eq(0x61417272_u32)

        # Verify actual JSON payload bytes exist on the raw disk image
        needle = "{\"hero\":\"Ratchet\",\"bolts\":99999}"
        String.new(raw).includes?(needle).should be_true
      end
    ensure
      15.times do
        break unless File.exists?(hdd_path)
        begin
          File.delete(hdd_path)
          break
        rescue
          sleep 0.05.seconds
        end
      end
    end
  end
end
