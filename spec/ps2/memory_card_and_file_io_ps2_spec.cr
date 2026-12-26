require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: Memory Card (mc0:), Optical Disc (cdrom0:), and HostFS (host:)" do
  it "formats a blank 8 MB Memory Card, writes Sony PS2D icon.sys + save data, and reads/writes cdrom0: and host:" do
    mc_path = File.join(Dir.tempdir, "citrine_mc0_spec_#{Process.pid}_#{Random.rand(1000..9999)}.ps2")
    host_probe_name = "tmp_hostfs_probe_#{Process.pid}_#{Random.rand(1000..9999)}.txt"
    host_probe_full = File.expand_path(host_probe_name)

    # Create a blank unformatted 8 MB PS2 Memory Card image (16,384 pages x 528 bytes with valid spare ECC)
    Citrine::Debugger::Pcsx2Bridge.create_blank_memcard_8mb(mc_path)

    begin
      tc = Citrine::Spec::Ps2TestCase.new("memcard_cdrom_hostfs")
      tc.auto_test_harness = true
      tc.with_memcard(mc_path)
      tc.with_hostfs(true)
      tc.add_iso_file("CONFIG.INI", "TITLE=CITRINE_RPG\r\nMAX_PARTY=4\r\n")
      tc.source <<-CR
        require "citrine/io"
        require "citrine/hardware/memcard"

        # 1. Optical Disc I/O (cdrom0:) via IOP rom0:FILEIO
        Test.assert(File.exists?("cdrom0:/SYSTEM.CNF"), "cdrom_system_cnf_exists")
        sys_cnf = File.read("cdrom0:/SYSTEM.CNF")
        Test.assert(sys_cnf.includes?("CITRINE.ELF"), "cdrom_system_cnf_boot2")

        Test.assert(File.exists?("cdrom0:/CONFIG.INI"), "cdrom_custom_file_exists")
        Test.assert_equal(32, File.size("cdrom0:/CONFIG.INI"), "cdrom_custom_file_size")
        cfg_lines = File.read_lines("cdrom0:/CONFIG.INI")
        Test.assert_equal(2, cfg_lines.size, "cdrom_read_lines_count")
        Test.assert_equal("TITLE=CITRINE_RPG", cfg_lines[0], "cdrom_line_0")
        Test.assert_equal("MAX_PARTY=4", cfg_lines[1], "cdrom_line_1")
        Test.assert(!File.exists?("cdrom0:/MISSING.DAT"), "cdrom_missing_false")

        raised_on_missing = false
        begin
          File.read("cdrom0:/MISSING.DAT")
        rescue ex
          raised_on_missing = true
        end
        Test.assert(raised_on_missing, "file_read_missing_raises_exception")

        # 2. HostFS I/O (host:) via IOP rom0:FILEIO + PCSX2 HostFs
        hw = File.write("host:#{host_probe_name}", "HOSTFS_ROUNDTRIP_777")
        Test.assert_equal(20, hw, "hostfs_write_20_bytes")
        Test.assert(File.exists?("host:#{host_probe_name}"), "hostfs_exists")
        Test.assert_equal("HOSTFS_ROUNDTRIP_777", File.read("host:#{host_probe_name}"), "hostfs_read_back")

        # 3. 8 MB PS2 Memory Card (mc0:) via rom0:SIO2MAN + rom0:MCMAN + rom0:MCSERV + rom0:FILEIO
        Test.assert(MemoryCard.present?(0), "mc0_present")
        Test.assert(!MemoryCard.formatted?(0), "mc0_initially_unformatted")
        Test.assert(MemoryCard.format(0), "mc0_format_succeeds")
        Test.assert(MemoryCard.formatted?(0), "mc0_now_formatted")
        Test.assert_equal(2, MemoryCard.card_type(0), "mc0_type_ps2_8mb")
        Test.assert(MemoryCard.free_bytes(0) > 7_000_000, "mc0_free_bytes_gt_7mb")

        save_ok = MemoryCard.save("BASLUS-20999", "slot1.sav", "HERO=JAK;ORBS=2000", "Citrine Adventure", 0)
        Test.assert(save_ok, "mc0_save_bundle_ok")
        Test.assert(MemoryCard.exists?("BASLUS-20999", "icon.sys", 0), "mc0_icon_sys_created")
        Test.assert_equal(964, File.size("mc0:/BASLUS-20999/icon.sys"), "mc0_icon_sys_964_bytes")
        icon_hdr = File.read("mc0:/BASLUS-20999/icon.sys")
        Test.assert(icon_hdr.starts_with?("PS2D"), "mc0_icon_sys_ps2d_magic")

        loaded = MemoryCard.load("BASLUS-20999", "slot1.sav", 0)
        Test.assert_equal("HERO=JAK;ORBS=2000", loaded || "", "mc0_load_save_payload")

        # Overwrite save to prove MCMAN remove-before-O_CREAT truncation works cleanly!
        MemoryCard.save("BASLUS-20999", "slot1.sav", "SHORT", "Citrine Adventure", 0)
        Test.assert_equal("SHORT", MemoryCard.load("BASLUS-20999", "slot1.sav", 0) || "", "mc0_overwrite_truncates_cleanly")

        mc_files = MemoryCard.list("BASLUS-20999", 0)
        Test.assert(mc_files.includes?("icon.sys"), "mc0_list_has_icon_sys")
        Test.assert(mc_files.includes?("slot1.sav"), "mc0_list_has_slot1_sav")

        Test.assert(MemoryCard.delete("BASLUS-20999", "slot1.sav", 0), "mc0_delete_save")
        Test.assert(!MemoryCard.exists?("BASLUS-20999", "slot1.sav", 0), "mc0_save_deleted")
      CR

      res = tc.run_and_verify(timeout: 20.seconds)

      if res.pcsx2_available?
        # Verify PCSX2 HostFs genuinely wrote the file onto the host filesystem!
        File.exists?(host_probe_full).should be_true
        File.read(host_probe_full).should eq("HOSTFS_ROUNDTRIP_777")
        # Verify the 8 MB Memory Card image on disk now begins with Sony's "Sony PS2 Memory Card Format " superblock!
        mc_super = File.open(mc_path, "rb") do |f|
          b = Bytes.new(28)
          f.read_fully(b)
          String.new(b)
        end
        mc_super.should eq("Sony PS2 Memory Card Format ")
      end
    ensure
      [mc_path, host_probe_full].each do |p|
        15.times do
          break unless File.exists?(p)
          begin
            File.delete(p)
            break
          rescue
            sleep 0.05.seconds
          end
        end
      end
    end
  end

  it "persists serialized RPG profiles and binary IEEE CRC-32 saves with embedded NUL bytes across two cold PCSX2 power cycles" do
    mc_path = File.join(Dir.tempdir, "citrine_mc0_coldboot_spec_#{Process.pid}_#{Random.rand(1000..9999)}.ps2")
    Citrine::Debugger::Pcsx2Bridge.create_blank_memcard_8mb(mc_path)

    begin
      # Session 1: Format blank card, write & overwrite SaveProfile slots + binary CRC-32 save
      tc1 = Citrine::Spec::Ps2TestCase.new("mc0_coldboot_crc_s1")
      tc1.auto_test_harness = true
      tc1.with_memcard(mc_path)
      tc1.source <<-CR
        require "citrine/io"
        require "citrine/hardware/memcard"

        def crc32_bytes(buf : Bytes, len : Int32) : UInt32
          crc = 0xFFFFFFFF_u32
          i = 0
          while i < len
            crc = crc ^ buf[i].to_u32
            bit = 0
            while bit < 8
              crc = ((crc & 1_u32) != 0_u32) ? ((crc >> 1) ^ 0xEDB88320_u32) : (crc >> 1)
              bit += 1
            end
            i += 1
          end
          crc ^ 0xFFFFFFFF_u32
        end

        def profile_checksum(slot : Int32, level : Int32, gold : Int32, job : Int32, name : String) : Int32
          ((slot * 733) + (level * 97) + (gold * 13) + (job * 251) + (name.bytesize * 199)) & 0x7FFFFF
        end

        Test.assert(MemoryCard.format(0), "s1_format_mc0")

        cs1 = profile_checksum(1, 42, 99999, 1, "LYRA")
        cs2 = profile_checksum(2, 88, 543210, 3, "SERAPH") # > 0x00500000 (.rodata range regression guard!)
        Test.assert(MemoryCard.save("BASLUS-20900", "slot1.sav", "SLOT=1;NAME=VALEN;JOB=0;LVL=12;GOLD=1500;CS=25360", "Citrine Chronicles", 0), "s1_initial_save")
        Test.assert(MemoryCard.save("BASLUS-20900", "slot1.sav", "SLOT=1;NAME=LYRA;JOB=1;LVL=42;GOLD=99999;CS=\#{cs1}", "Citrine Chronicles", 0), "s1_overwrite_save")
        Test.assert(MemoryCard.save("BASLUS-20900", "slot2.sav", "SLOT=2;NAME=SERAPH;JOB=3;LVL=88;GOLD=543210;CS=\#{cs2}", "Citrine Chronicles", 0), "s1_save_high_gold_slot2")

        # Binary save containing embedded 0x00 NUL bytes + 4-byte IEEE 802.3 CRC-32 trailer
        bin = Bytes.new(68, 0_u8)
        bin[0] = 0x43_u8
        bin[1] = 0x00_u8
        bin[2] = 0x53_u8
        bin[3] = 0xFF_u8
        k = 4
        while k < 64
          bin[k] = ((k * 37) & 0xFF).to_u8
          k += 1
        end
        c32 = crc32_bytes(bin, 64)
        bin[64] = (c32 & 0xFF_u32).to_u8
        bin[65] = ((c32 >> 8) & 0xFF_u32).to_u8
        bin[66] = ((c32 >> 16) & 0xFF_u32).to_u8
        bin[67] = ((c32 >> 24) & 0xFF_u32).to_u8
        Test.assert(MemoryCard.save("BASLUS-20900", "binary.dat", bin, "Citrine Chronicles", 0), "s1_save_binary_crc32")
      CR
      tc1.run_and_verify(timeout: 20.seconds)

      # Session 2: Full PCSX2 reboot on the SAME .ps2 file — verify deserialized fields & IEEE CRC-32!
      tc2 = Citrine::Spec::Ps2TestCase.new("mc0_coldboot_crc_s2")
      tc2.auto_test_harness = true
      tc2.with_memcard(mc_path)
      tc2.source <<-CR
        require "citrine/io"
        require "citrine/hardware/memcard"

        def crc32_bytes(buf : Bytes, len : Int32) : UInt32
          crc = 0xFFFFFFFF_u32
          i = 0
          while i < len
            crc = crc ^ buf[i].to_u32
            bit = 0
            while bit < 8
              crc = ((crc & 1_u32) != 0_u32) ? ((crc >> 1) ^ 0xEDB88320_u32) : (crc >> 1)
              bit += 1
            end
            i += 1
          end
          crc ^ 0xFFFFFFFF_u32
        end

        def profile_checksum(slot : Int32, level : Int32, gold : Int32, job : Int32, name : String) : Int32
          ((slot * 733) + (level * 97) + (gold * 13) + (job * 251) + (name.bytesize * 199)) & 0x7FFFFF
        end

        def parse_dynamic(x) : Int32
          x.to_i
        end

        Test.assert(MemoryCard.present?(0), "s2_mc0_present")
        Test.assert(MemoryCard.formatted?(0), "s2_mc0_formatted")

        raw = MemoryCard.load("BASLUS-20900", "slot1.sav", 0) || ""
        fields = Hash(String, String).new
        raw.split(";").each do |kv|
          pair = kv.split("=")
          fields[pair[0]] = pair[1] if pair.size == 2
        end
        nm = fields["NAME"]? || "VALEN"
        jb = (fields["JOB"]? || "0").to_i
        lvl = (fields["LVL"]? || "1").to_i
        gld = (fields["GOLD"]? || "100").to_i
        saved_cs = parse_dynamic(fields["CS"]? || "0")
        expected_cs = profile_checksum(1, lvl, gld, jb, nm)

        Test.assert_equal("LYRA", nm, "s2_profile_name")
        Test.assert_equal(1, jb, "s2_profile_job")
        Test.assert_equal(42, lvl, "s2_profile_level")
        Test.assert_equal(99999, gld, "s2_profile_gold")
        Test.assert_equal(expected_cs, saved_cs, "s2_profile_crc_matches")

        raw2 = MemoryCard.load("BASLUS-20900", "slot2.sav", 0) || ""
        fields2 = Hash(String, String).new
        raw2.split(";").each do |kv|
          pair = kv.split("=")
          fields2[pair[0]] = pair[1] if pair.size == 2
        end
        nm2 = fields2["NAME"]? || "VALEN"
        jb2 = (fields2["JOB"]? || "0").to_i
        lvl2 = (fields2["LVL"]? || "1").to_i
        gld2 = (fields2["GOLD"]? || "100").to_i
        saved_cs2 = (fields2["CS"]? || "0").to_i
        Test.assert_equal(543210, gld2, "s2_slot2_high_gold")
        Test.assert_equal(profile_checksum(2, lvl2, gld2, jb2, nm2), saved_cs2, "s2_slot2_rodata_range_crc_matches")

        if rbin = MemoryCard.load_bytes("BASLUS-20900", "binary.dat", 0)
          Test.assert_equal(68, rbin.size, "s2_load_bytes_size_68")
          Test.assert_equal(0x00_u8, rbin[1], "s2_embedded_nul_preserved")
          stored_crc = rbin[64].to_u32 | (rbin[65].to_u32 << 8) | (rbin[66].to_u32 << 16) | (rbin[67].to_u32 << 24)
          Test.assert_equal(stored_crc, crc32_bytes(rbin, 64), "s2_binary_ieee_crc32_matches")
        else
          Test.fail("s2_load_bytes_returned_nil")
        end

        Test.assert(MemoryCard.load_bytes("BASLUS-20900", "missing.dat", 0).nil?, "s2_load_bytes_missing_nil")
      CR
      tc2.run_and_verify(timeout: 20.seconds)
    ensure
      15.times do
        break unless File.exists?(mc_path)
        begin
          File.delete(mc_path)
          break
        rescue
          sleep 0.05.seconds
        end
      end
    end
  end
end
