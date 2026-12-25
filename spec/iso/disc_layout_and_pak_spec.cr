require "../spec_helper"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/iso/pak_builder"
require "../../src/citrine/iso/disc_layout_planner"

describe "CPA1 .PAK Archives, Side-by-Side LBA Co-Location, & GTA-Style Zone Duplication" do
  it "packs sector-aligned CPA1 .PAK archives and round-trips entries with FNV-1a path hashes" do
    raw_items = [
      {"textures/hero.cbt", Bytes.new(3000) { |i| (i & 0xFF).to_u8 }, 0_u16},
      {"models/crate.cbm", "CBM2_MOCK_PAYLOAD_12345".to_slice, 0_u16},
      {"sfx/jump.vag", Bytes.new(512, 0x5A_u8), 0_u16},
    ]

    arch = Citrine::ISO::PakBuilder.build(raw_items, name: "ASSETS.PAK", zone_id: 0_u16)
    String.new(arch.bytes[0, 4]).should eq("CPA1")
    (arch.bytes.size % 2048).should eq(0)
    arch.entries.size.should eq(3)

    decoded = Citrine::ISO::PakBuilder.read(arch.bytes)
    decoded.size.should eq(3)

    decoded.each do |ent|
      orig = raw_items.find { |r| r[0] == ent.logical_path }.not_nil!
      ent.byte_size.should eq(orig[1].size.to_u32)
      ent.data.should eq(orig[1])
      ent.path_hash.should eq(Citrine::ISO::PakBuilder.hash_path(orig[0]))
      # Verify payload starts on an exact 2048B sector inside the PAK!
      sec_slice = arch.bytes[ent.offset_sector.to_i * 2048, ent.byte_size.to_i]
      sec_slice.should eq(orig[1])
    end
  end

  it "packs default ASSETS.PAK, enforces zero-gap side_by_side LBAs, and duplicates GTA-style shared assets across zones" do
    temp_iso = File.join(Dir.tempdir, "citrine_gta_layout_#{Process.pid}_#{Random.rand(1000..9999)}.iso")

    begin
      Citrine::ISO::DiscManifest.reset!
      src = <<-CR
        boot_screen false
        Citrine.disc_layout do
          pack_by_default true
          zone :downtown, pack: "DOWNTOWN.PAK" do
            place "downtown/**"
            replicate "shared/**"
            side_by_side "DOWNTOWN.PAK", "music/downtown_radio.cas"
          end
          zone :industrial, pack: "INDUSTRI.PAK" do
            place "industrial/**"
            replicate "shared/**"
          end
          zone :docks, pack: "DOCKS.PAK" do
            place "docks/**"
            replicate "shared/**"
            side_by_side "DOCKS.PAK", "music/docks_radio.cas"
          end
          loose "music/**", "config/**"
        end
        puts "layout_ok"
      CR

      parser = Citrine::DslParser.new("gta_layout.cr")
      prog = parser.parse(src)
      compiler = Citrine::BytecodeCompiler.new("gta_layout.cr")
      cbc = compiler.compile(prog)

      shared_hydrant = Bytes.new(4096) { |i| ((i * 7 + 13) & 0xFF).to_u8 }
      extra = {
        "downtown/tower.cbm"       => Bytes.new(6000, 0x11_u8),
        "industrial/factory.cbm"   => Bytes.new(8000, 0x22_u8),
        "docks/crane.cbm"          => Bytes.new(7000, 0x33_u8),
        "shared/hydrant.cbm"       => shared_hydrant,
        "ui/hud_logo.cbt"          => Bytes.new(2500, 0x44_u8),
        "music/downtown_radio.cas" => Bytes.new(8192, 0xAA_u8),
        "music/docks_radio.cas"    => Bytes.new(8192, 0xBB_u8),
        "config/game.ini"          => "FPS=60\n".to_slice,
      }

      Citrine::IsoBuilder.build(temp_iso, cbc, extra_files: extra, boot_screen: false, pack_extra: true)
      rep = Citrine::IsoBuilder.last_layout_report.not_nil!

      # 1. Verify zone PAKs + default ASSETS.PAK + loose files were planned
      downtown_pak = rep.items.find { |i| i.iso_path == "DOWNTOWN.PAK" }.not_nil!
      industri_pak = rep.items.find { |i| i.iso_path == "INDUSTRI.PAK" }.not_nil!
      docks_pak = rep.items.find { |i| i.iso_path == "DOCKS.PAK" }.not_nil!
      assets_pak = rep.items.find { |i| i.iso_path == "ASSETS.PAK" }.not_nil!
      dt_radio = rep.items.find { |i| i.iso_path.upcase == "MUSIC/DOWNTOWN_RADIO.CAS" }.not_nil!
      dk_radio = rep.items.find { |i| i.iso_path.upcase == "MUSIC/DOCKS_RADIO.CAS" }.not_nil!
      cfg_item = rep.items.find { |i| i.iso_path.upcase == "CONFIG/GAME.INI" }.not_nil!

      # Unzoned `ui/hud_logo.cbt` was packed into ASSETS.PAK automatically (`pack_by_default`)
      assets_pak.pak_archive.not_nil!.entries.any? { |e| e.logical_path == "ui/hud_logo.cbt" }.should be_true
      cfg_item.pak_archive.should be_nil

      # 2. Verify ZERO-GAP `side_by_side` physical LBA co-location!
      dt_radio.start_lba.should eq(downtown_pak.start_lba + downtown_pak.sector_count)
      dk_radio.start_lba.should eq(docks_pak.start_lba + docks_pak.sector_count)

      # 3. Verify GTA-style `shared/hydrant.cbm` has 3 distinct physical LBA replicas in DISC.TOC!
      hydrant_hash = Citrine::ISO::PakBuilder.hash_path("shared/hydrant.cbm")
      replicas = rep.toc_entries.select { |e| e.path_hash == hydrant_hash || e.alt_hash == hydrant_hash }
      replicas.size.should eq(3)
      replicas.map(&.disc_lba).uniq.size.should eq(3)

      # Each replica sits physically inside its respective zone's .PAK extent on the DVD!
      dt_rep = replicas.find { |r| r.zone_id == downtown_pak.zone_id }.not_nil!
      in_rep = replicas.find { |r| r.zone_id == industri_pak.zone_id }.not_nil!
      dk_rep = replicas.find { |r| r.zone_id == docks_pak.zone_id }.not_nil!

      (dt_rep.disc_lba >= downtown_pak.start_lba && dt_rep.disc_lba <= downtown_pak.end_lba).should be_true
      (in_rep.disc_lba >= industri_pak.start_lba && in_rep.disc_lba <= industri_pak.end_lba).should be_true
      (dk_rep.disc_lba >= docks_pak.start_lba && dk_rep.disc_lba <= docks_pak.end_lba).should be_true

      # Verify all 3 physical LBA replicas on the actual ISO contain identical `shared_hydrant` bytes!
      iso_bytes = File.read(temp_iso).to_slice
      [dt_rep, in_rep, dk_rep].each do |r|
        iso_bytes[r.disc_lba.to_i * 2048, shared_hydrant.size].should eq(shared_hydrant)
      end

      # 4. Verify LayoutReport#format_map renders human-readable LBA table + DVD budget stats
      map_text = rep.format_map
      map_text.should contain("DOWNTOWN.PAK")
      map_text.should contain("DOCKS.PAK")
      map_text.should contain("GTA Replicas:")
    ensure
      File.delete(temp_iso) if File.exists?(temp_iso)
    end
  end
end
