require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: VFS .PAK Streaming, >128 KB FileStream, GTA-Style LBA Locality, & HDD Cache" do
  it "streams >128 KB packed files, resolves nearest GTA-style zone replicas dynamically, and caches assets on FAT32 HDD" do
    hdd_path = File.join(Dir.tempdir, "citrine_vfs_hdd_#{Process.pid}_#{Random.rand(1000..9999)}.raw")

    # Create a sparse/zeroed 64 MB ATA HDD image (131,072 x 512B sectors)
    File.open(hdd_path, "wb") do |f|
      zeros = Bytes.new(65536, 0_u8)
      1024.times { f.write(zeros) }
    end

    # Build a deterministic 160 KB (163,840 bytes) binary world file (> 128 KB legacy limit!)
    huge_size = 163_840
    huge_world = Bytes.new(huge_size) { |i| ((i * 31 + (i >> 8) * 17 + 5) & 0xFF).to_u8 }
    # Stamp known magic words at offset 0 and offset 140,000 for random-seek verification
    IO::Memory.new(huge_world[0, 4]).write_bytes(0x4354524E_u32, IO::ByteFormat::LittleEndian)
    IO::Memory.new(huge_world[140_000, 4]).write_bytes(0x1337BEEF_u32, IO::ByteFormat::LittleEndian)
    IO::Memory.new(huge_world[140_004, 4]).write_bytes(42.5_f32, IO::ByteFormat::LittleEndian)

    expected_tail_sum = 0
    1024.times { |k| expected_tail_sum += huge_world[162_816 + k].to_i32 }

    begin
      tc = Citrine::Spec::Ps2TestCase.new("vfs_pak_gta_locality")
      tc.auto_test_harness = true
      tc.pack_extra = true
      tc.with_hdd_image(hdd_path)

      tc.add_iso_file("downtown/road.bin", Bytes.new(16_384, 0xD1_u8))
      tc.add_iso_file("industrial/heavy_padding.bin", Bytes.new(98_304, 0x55_u8))
      tc.add_iso_file("docks/pier.bin", Bytes.new(16_384, 0xD2_u8))
      tc.add_iso_file("shared/streetlamp.bin", "GTA_SHARED_STREETLAMP_V1".to_slice)
      tc.add_iso_file("levels/huge_world.bin", huge_world)

      tc.source <<-CR
        require "citrine/io"
        require "citrine/hardware/hdd"

        Citrine.disc_layout do
          pack_by_default true
          zone :downtown, pack: "DOWNTOWN.PAK" do
            place "downtown/**"
            replicate "shared/**"
          end
          zone :industrial, pack: "INDUSTRI.PAK" do
            place "industrial/**"
          end
          zone :docks, pack: "DOCKS.PAK" do
            place "docks/**"
            replicate "shared/**"
          end
        end

        # 1. Verify O(1) VFS size & >128 KB (160 KB) streaming via File.read_bytes and FileStream seek/read!
        Test.assert(File.exists?("levels/huge_world.bin"), "pak_huge_world_exists")
        Test.assert_equal(#{huge_size}, File.size("levels/huge_world.bin"), "pak_huge_world_size_160kb")

        all_bytes = File.read_bytes("levels/huge_world.bin")
        Test.assert_equal(#{huge_size}, all_bytes.size, "read_bytes_full_160kb")

        tail_sum = 0
        ti = 0
        while ti < 1024
          tail_sum += all_bytes[162_816 + ti].to_i32
          ti += 1
        end
        Test.assert_equal(#{expected_tail_sum}, tail_sum, "read_bytes_tail_checksum")
        GC.free(all_bytes.to_unsafe.as(Void*))

        File.open("levels/huge_world.bin") do |io|
          Test.assert_equal(0x4354524E, io.read_i32, "filestream_hdr_magic")
          io.seek(140_000)
          Test.assert_equal(140_000, io.tell, "filestream_seek_140k")
          Test.assert_equal(0x1337BEEF, io.read_i32, "filestream_140k_u32")
          fval = io.read_f32
          Test.assert(fval > 42.4_f32 && fval < 42.6_f32, "filestream_140k_f32")
        end

        # 2. Verify GTA-Style Laser-Head-Aware Replica Selection across DOWNTOWN.PAK vs DOCKS.PAK!
        z_dt = Citrine.zone_id(:downtown)
        z_dk = Citrine.zone_id(:docks)
        Test.assert(z_dt > 0 && z_dk > 0 && z_dt != z_dk, "distinct_zone_ids")

        # Stream a Downtown asset -> laser head is now physically inside DOWNTOWN.PAK
        dt_probe = Bytes.new(64)
        File.read_at("downtown/road.bin", 0, dt_probe, 64)
        Test.assert_equal(0xD1, dt_probe[0].to_i32, "downtown_road_read")
        head_in_dt = VFS.last_optical_lba
        lba_from_dt = VFS.resolve_lba("shared/streetlamp.bin")
        Test.assert(lba_from_dt > 0, "replica_lba_in_downtown_valid")

        # Stream a Docks asset -> laser head moves past 96 KB INDUSTRI.PAK into DOCKS.PAK
        dk_probe = Bytes.new(64)
        File.read_at("docks/pier.bin", 0, dk_probe, 64)
        Test.assert_equal(0xD2, dk_probe[0].to_i32, "docks_pier_read")
        head_in_dk = VFS.last_optical_lba
        lba_from_dk = VFS.resolve_lba("shared/streetlamp.bin")

        Test.assert(head_in_dk > head_in_dt, "optical_head_advanced_to_docks")
        Test.assert(lba_from_dk != lba_from_dt, "gta_replica_switched_physical_lba")
        dist_local = lba_from_dk > head_in_dk ? (lba_from_dk - head_in_dk) : (head_in_dk - lba_from_dk)
        dist_remote = lba_from_dt > head_in_dk ? (lba_from_dt - head_in_dk) : (head_in_dk - lba_from_dt)
        Test.assert(dist_local < dist_remote, "gta_replica_picks_nearest_lba")
        Test.assert_equal("GTA_SHARED_STREETLAMP_V1", File.read("shared/streetlamp.bin"), "gta_replica_payload_intact")

        # Also verify VFS.set_active_zone(:downtown) repositions the head hint back to Downtown's replica!
        VFS.set_active_zone(z_dt)
        Test.assert_equal(lba_from_dt, VFS.resolve_lba("shared/streetlamp.bin"), "active_zone_repositions_head_to_downtown")

        # 3. Verify Optional PS2 ATA HDD FAT32 Asset Install & Transparent Cache Hit (`VFS.install_to_hdd`)
        if HDD.present?
          Test.assert(HDD.format_fat32("CITRINE_CACHE"), "hdd_format_fat32")
          installed = VFS.install_to_hdd("levels/huge_world.bin")
          Test.assert(installed, "vfs_install_160kb_to_hdd")
          VFS.hdd_cache_enabled = true
          Test.assert(VFS.hdd_cache_enabled?, "vfs_hdd_cache_flag_on")

          cached_chk = Bytes.new(8)
          got_cached = File.read_at("levels/huge_world.bin", 140_000, cached_chk, 8)
          Test.assert_equal(8, got_cached, "hdd_cached_read_at_140k")
          magic_cached = cached_chk[0].to_i32 | (cached_chk[1].to_i32 << 8) | (cached_chk[2].to_i32 << 16) | (cached_chk[3].to_i32 << 24)
          Test.assert_equal(0x1337BEEF, magic_cached, "hdd_cached_payload_matches_140k")
        end
      CR

      tc.run_and_verify(timeout: 25.seconds)
    ensure
      File.delete(hdd_path) if File.exists?(hdd_path)
    end
  end
end
