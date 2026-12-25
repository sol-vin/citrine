require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: Memory Card (mc0:), Optical Disc (cdrom0:), and HostFS (host:)" do
  it "formats a blank 8 MB Memory Card, writes Sony PS2D icon.sys + save data, and reads/writes cdrom0: and host:" do
    mc_path = File.join(Dir.tempdir, "citrine_mc0_spec_#{Process.pid}_#{Random.rand(1000..9999)}.ps2")
    host_probe_name = "tmp_hostfs_probe_#{Process.pid}_#{Random.rand(1000..9999)}.txt"
    host_probe_full = File.expand_path(host_probe_name)

    # Create a blank unformatted 8 MB PS2 Memory Card image (16,384 pages x 528 bytes with ECC = 8,650,752 bytes of 0xFF)
    File.open(mc_path, "wb") do |f|
      chunk = Bytes.new(65536, 0xFF_u8)
      (8_650_752 // 65536).times { f.write(chunk) }
    end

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
end
