require "../spec_helper"
require "../../src/citrine/iso/iso_builder"
require "../../src/citrine/iso/pak_builder"

describe "ECMA-119 Multi-Sector Hierarchical ISO9660 & Dynamic Path Tables" do
  it "builds a valid multi-sector hierarchical ISO9660 image with 260+ nested files and zero sector straddling" do
    temp_iso = File.join(Dir.tempdir, "citrine_multisec_iso_#{Process.pid}_#{Random.rand(1000..9999)}.iso")

    begin
      Citrine::ISO::DiscManifest.reset!
      parser = Citrine::DslParser.new("multisec.cr")
      prog = parser.parse("boot_screen false\nputs \"ok\"")
      compiler = Citrine::BytecodeCompiler.new("multisec.cr")
      cbc = compiler.compile(prog)

      extra = Hash(String, Bytes).new
      subdirs = ["levels/downtown", "levels/docks", "textures/ui/icons", "audio/sfx/weapons"]
      264.times do |i|
        dir = subdirs[i % subdirs.size]
        rel = "#{dir}/item_#{sprintf("%03d", i)}.dat"
        payload = "PAYLOAD_#{i}_#{"X" * ((i % 7) * 19 + 11)}".to_slice
        extra[rel] = payload
      end

      Citrine::IsoBuilder.build(temp_iso, cbc, extra_files: extra, boot_screen: false, pack_extra: false)
      File.exists?(temp_iso).should be_true

      iso_bytes = File.read(temp_iso).to_slice
      (iso_bytes.size % 2048).should eq(0)

      # 1. Verify Primary Volume Descriptor at Sector 16 (offset 32768)
      pvd_off = 16 * 2048
      iso_bytes[pvd_off].should eq(1_u8)
      String.new(iso_bytes[pvd_off + 1, 5]).should eq("CD001")

      # Path Table size & Type-L / Type-M locations in PVD
      pt_size = IO::Memory.new(iso_bytes[pvd_off + 132, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      type_l_lba = IO::Memory.new(iso_bytes[pvd_off + 140, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      type_m_lba = IO::Memory.new(iso_bytes[pvd_off + 148, 4]).read_bytes(UInt32, IO::ByteFormat::BigEndian)
      pt_size.should be > 10_u32
      type_l_lba.should eq(18_u32)
      type_m_lba.should be > type_l_lba

      # Parse Type-L Path Table and verify all nested directories exist
      pt_names = [] of String
      pt_io = IO::Memory.new(iso_bytes[type_l_lba.to_i * 2048, pt_size.to_i])
      while pt_io.pos < pt_size.to_i
        len_di = pt_io.read_byte || break
        break if len_di == 0
        _ear = pt_io.read_byte
        dir_lba = pt_io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _parent_idx = pt_io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        name_slice = Bytes.new(len_di)
        pt_io.read_fully(name_slice)
        pt_io.read_byte if len_di.odd?
        pt_names << (name_slice[0] == 0_u8 ? "/" : String.new(name_slice))

        # Verify directory extent never has a record straddling a 2,048B sector boundary!
        # Read self-entry (`.` record at offset 0 of dir_lba) to get directory byte length:
        self_rec_off = dir_lba.to_i * 2048
        dir_data_len = IO::Memory.new(iso_bytes[self_rec_off + 10, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        (dir_data_len % 2048).should eq(0_u32)

        num_dir_secs = (dir_data_len // 2048).to_i
        num_dir_secs.times do |sec_i|
          sec_base = (dir_lba.to_i + sec_i) * 2048
          cursor = 0
          while cursor < 2048
            rec_len = iso_bytes[sec_base + cursor].to_i
            break if rec_len == 0
            (cursor + rec_len).should be <= 2048
            cursor += rec_len
          end
        end
      end

      pt_names.should contain("LEVELS")
      pt_names.should contain("DOWNTOWN")
      pt_names.should contain("DOCKS")
      pt_names.should contain("TEXTURES")
      pt_names.should contain("ICONS")
      pt_names.should contain("WEAPONS")

      # 2. Verify DISC.TOC (`DTOC`) indexes all 264 nested files at their exact ISO LBAs!
      rep = Citrine::IsoBuilder.last_layout_report.not_nil!
      dtoc_item = rep.items.find { |it| it.iso_path == "DISC.TOC" }.not_nil!
      dtoc_slice = iso_bytes[dtoc_item.start_lba.to_i * 2048, dtoc_item.data.size]
      toc_entries = Citrine::ISO::PakBuilder.decode_disc_toc(dtoc_slice)
      toc_entries.size.should be >= 264

      # Spot-check payloads directly from the raw ISO image using LBA from DISC.TOC
      [0, 57, 129, 263].each do |i|
        dir = subdirs[i % subdirs.size]
        rel = "#{dir}/item_#{sprintf("%03d", i)}.dat"
        expected = extra[rel]
        h = Citrine::ISO::PakBuilder.hash_path(rel)
        te = toc_entries.find { |e| e.path_hash == h || e.alt_hash == h }.not_nil!
        te.byte_size.should eq(expected.size.to_u32)
        actual = iso_bytes[te.disc_lba.to_i * 2048, expected.size]
        actual.should eq(expected)
      end
    ensure
      File.delete(temp_iso) if File.exists?(temp_iso)
    end
  end
end
