require "io/memory"

module Citrine
  module ISO
    # Builds and inspects 2,048-byte sector-aligned Citrine Pack Archives (`CPA1` / `.PAK`)
    # and the boot-time Master Disc Table of Contents (`DTOC` / `DISC.TOC`) supporting
    # O(1) FNV-1a lookups and GTA-style multi-zone physical LBA replicas.
    module PakBuilder
      SECTOR_SIZE = 2048
      CPA_MAGIC   = "CPA1"
      DTOC_MAGIC  = "DTOC"

      FLAG_REPLICA = 0x0001_u16
      FLAG_PACKED  = 0x0002_u16
      FLAG_STREAM  = 0x0004_u16

      KIND_RAW  = 0_u8
      KIND_CBT  = 1_u8
      KIND_CBM  = 2_u8
      KIND_VAG  = 3_u8
      KIND_CAS  = 4_u8
      KIND_CBF  = 5_u8
      KIND_CVF  = 6_u8
      KIND_TEXT = 7_u8
      KIND_OVL  = 8_u8
      KIND_CCOL = 9_u8

      record PakEntry,
        logical_path : String,
        path_hash : UInt32,
        data : Bytes,
        offset_sector : UInt32,
        byte_size : UInt32,
        flags : UInt16,
        asset_kind : UInt8

      record PakArchive,
        name : String,
        zone_id : UInt16,
        bytes : Bytes,
        entries : Array(PakEntry),
        toc_sectors : UInt32,
        data_start_sector : UInt32,
        total_sectors : UInt32

      record DiscTocEntry,
        logical_path : String,
        path_hash : UInt32,
        alt_hash : UInt32,
        disc_lba : UInt32,
        byte_size : UInt32,
        zone_id : UInt16,
        flags : UInt16,
        asset_kind : UInt8

      # Normalizes virtual asset paths identically to the PS2 MIPS runtime:
      # - Converts `\` to `/`
      # - Strips device prefixes (`cdrom0:`, `pak:`, `vfs:`, `host:`)
      # - Strips leading `./` or `/` and trailing `;1`
      # - Lowercases ASCII `'A'..'Z'`
      def self.normalize_path(raw : String) : String
        s = raw.gsub('\\', '/').strip
        if colon_idx = s.index(':')
          prefix = s[0...colon_idx].downcase
          if ["cdrom0", "cdrom", "pak", "vfs", "host"].includes?(prefix)
            s = s[(colon_idx + 1)..-1]
          end
        end
        while s.starts_with?("./")
          s = s[2..-1]
        end
        while s.starts_with?("/")
          s = s[1..-1]
        end
        if semi = s.index(';')
          s = s[0...semi]
        end
        String.build(s.bytesize) do |io|
          s.each_byte do |b|
            if b >= 0x41_u8 && b <= 0x5A_u8
              io.write_byte(b + 32_u8)
            else
              io.write_byte(b)
            end
          end
        end
      end

      # Strips optional leading `assets/` prefix so both `"assets/foo.cbt"` and `"foo.cbt"` resolve cleanly.
      def self.strip_assets_prefix(norm_path : String) : String
        if norm_path.starts_with?("assets/") && norm_path.bytesize > 7
          norm_path[7..-1]
        else
          norm_path
        end
      end

      # Standard 32-bit FNV-1a hash over normalized path bytes.
      def self.fnv1a_32(norm_path : String) : UInt32
        h = 0x811C9DC5_u32
        norm_path.each_byte do |b|
          h = (h ^ b.to_u32) &* 0x01000193_u32
        end
        h
      end

      def self.hash_path(raw_path : String) : UInt32
        fnv1a_32(normalize_path(raw_path))
      end

      def self.detect_asset_kind(path : String) : UInt8
        clean = normalize_path(path)
        case File.extname(clean)
        when ".cbt"                                   then KIND_CBT
        when ".cbm", ".mesh"                          then KIND_CBM
        when ".vag"                                   then KIND_VAG
        when ".cas"                                   then KIND_CAS
        when ".cbf", ".fnt"                           then KIND_CBF
        when ".cvf", ".pss", ".mpg"                   then KIND_CVF
        when ".json", ".yml", ".yaml", ".txt", ".cfg" then KIND_TEXT
        when ".ovl"                                   then KIND_OVL
        when ".ccol"                                  then KIND_CCOL
        else                                               KIND_RAW
        end
      end

      def self.sectors_for_bytes(size : Int) : UInt32
        return 1_u32 if size <= 0
        ((size.to_u64 + SECTOR_SIZE - 1) // SECTOR_SIZE).to_u32
      end

      # Builds a 2,048-byte sector-aligned `CPA1` `.PAK` archive.
      # Each input tuple is `{logical_path, data, flags}`.
      def self.build(
        raw_items : Array(Tuple(String, Bytes, UInt16)),
        name : String = "ASSETS.PAK",
        zone_id : UInt16 = 0_u16,
      ) : PakArchive
        entry_count = raw_items.size.to_u32
        header_and_toc_bytes = 32_u64 + (entry_count.to_u64 * 64_u64)
        toc_sectors = ((header_and_toc_bytes + SECTOR_SIZE - 1) // SECTOR_SIZE).to_u32
        toc_sectors = 1_u32 if toc_sectors == 0_u32
        data_start_sector = toc_sectors

        cur_sector = data_start_sector
        entries = Array(PakEntry).new(raw_items.size)

        raw_items.each do |(lpath, data, flags)|
          norm = strip_assets_prefix(normalize_path(lpath))
          kind = detect_asset_kind(norm)
          eff_flags = flags | FLAG_PACKED
          eff_flags |= FLAG_STREAM if kind == KIND_CAS || kind == KIND_CVF
          entries << PakEntry.new(
            logical_path: norm,
            path_hash: fnv1a_32(norm),
            data: data,
            offset_sector: cur_sector,
            byte_size: data.size.to_u32,
            flags: eff_flags,
            asset_kind: kind
          )
          cur_sector += sectors_for_bytes(data.size)
        end

        total_sectors = cur_sector
        total_bytes_64 = total_sectors.to_i64 * SECTOR_SIZE
        if total_bytes_64 > 1_950_000_000_i64
          raise ArgumentError.new("PAK archive '#{name}' exceeds 1.95 GB single-PAK memory limit (#{total_bytes_64} bytes); shard across multiple DiscZoneSpec PAKs or use loose disc extents")
        end
        io = IO::Memory.new(total_bytes_64.to_i)

        # 1. CPA1 Header (32 bytes)
        io.write(CPA_MAGIC.to_slice)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian) # version = 1
        io.write_bytes(zone_id, IO::ByteFormat::LittleEndian)
        io.write_bytes(entry_count, IO::ByteFormat::LittleEndian)
        io.write_bytes(toc_sectors, IO::ByteFormat::LittleEndian)
        io.write_bytes(data_start_sector, IO::ByteFormat::LittleEndian)
        io.write_bytes(total_sectors, IO::ByteFormat::LittleEndian)
        io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)

        # 2. TOC Entries (64 bytes each)
        entries.each do |e|
          io.write_bytes(e.path_hash, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.offset_sector, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.byte_size, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.flags, IO::ByteFormat::LittleEndian)
          io.write_byte(e.asset_kind)

          name_slice = e.logical_path.to_slice
          stored_slice = name_slice.size > 47 ? name_slice[(name_slice.size - 47)..-1] : name_slice
          io.write_byte(stored_slice.size.to_u8)
          io.write(stored_slice)
          (48 - stored_slice.size).times { io.write_byte(0_u8) }
        end

        # Pad TOC to `data_start_sector * 2048`
        target_data_pos = (data_start_sector.to_i64 * SECTOR_SIZE).to_i
        while io.pos < target_data_pos
          io.write_byte(0_u8)
        end

        # 3. 2,048-byte sector-aligned asset payloads
        entries.each do |e|
          io.write(e.data)
          rem = e.data.size % SECTOR_SIZE
          if rem != 0 || e.data.empty?
            pad = e.data.empty? ? SECTOR_SIZE : (SECTOR_SIZE - rem)
            pad.times { io.write_byte(0_u8) }
          end
        end

        PakArchive.new(
          name: name,
          zone_id: zone_id,
          bytes: io.to_slice,
          entries: entries,
          toc_sectors: toc_sectors,
          data_start_sector: data_start_sector,
          total_sectors: total_sectors
        )
      end

      # Parses a `CPA1` binary image back into `PakEntry` slices for inspection and host specs.
      def self.read(pak_bytes : Bytes) : Array(PakEntry)
        raise ArgumentError.new("PAK too small (#{pak_bytes.size} bytes)") if pak_bytes.size < 32
        io = IO::Memory.new(pak_bytes)
        magic = io.read_string(4)
        raise ArgumentError.new("Invalid PAK magic: #{magic.inspect}") unless magic == CPA_MAGIC

        _ver = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        _zone_id = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        entry_count = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _toc_secs = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _data_sec = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _tot_secs = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _reserved = io.read_bytes(UInt64, IO::ByteFormat::LittleEndian)

        entries = Array(PakEntry).new(entry_count.to_i)
        entry_count.times do
          phash = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          off_sec = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          bsize = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          flags = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
          kind = io.read_byte || 0_u8
          nlen = (io.read_byte || 0_u8).to_i.clamp(0, 47)
          nbuf = Bytes.new(48)
          io.read_fully(nbuf)
          lname = String.new(nbuf[0, nlen])

          byte_off = off_sec.to_i64 * SECTOR_SIZE
          payload = if byte_off >= 0 && byte_off + bsize.to_i64 <= pak_bytes.size.to_i64
                      pak_bytes[byte_off.to_i, bsize.to_i]
                    else
                      Bytes.empty
                    end

          entries << PakEntry.new(
            logical_path: lname,
            path_hash: phash,
            data: payload,
            offset_sector: off_sec,
            byte_size: bsize,
            flags: flags,
            asset_kind: kind
          )
        end
        entries
      end

      # Encodes the boot-time `DISC.TOC` (`DTOC` v1) mapping every logical path and
      # GTA-style zone replica directly to its physical 2,048-byte ISO LBA.
      #
      # Header (16 bytes):
      #   0..3  : "DTOC"
      #   4..5  : version = 1 (UInt16)
      #   6..7  : zone_count  (UInt16)
      #   8..11 : entry_count (UInt32)
      #  12..15 : reserved = 0
      #
      # Entry (64 bytes):
      #   0..3  : path_hash   (UInt32, FNV-1a of stripped normalized path e.g. "textures/hero.cbt")
      #   4..7  : alt_hash    (UInt32, FNV-1a of "assets/" + path or full ISO path)
      #   8..11 : disc_lba    (UInt32, exact 2048B physical sector on ISO9660)
      #  12..15 : byte_size   (UInt32)
      #  16..17 : zone_id     (UInt16)
      #  18..19 : flags       (UInt16)
      #  20     : asset_kind  (UInt8)
      #  21     : name_len    (UInt8, <= 41)
      #  22..63 : name        (UInt8[42], null-terminated)
      def self.encode_disc_toc(entries : Array(DiscTocEntry), zone_count : UInt16 = 1_u16) : Bytes
        raw_len = 16 + entries.size * 64
        padded_len = ((raw_len + SECTOR_SIZE - 1) // SECTOR_SIZE) * SECTOR_SIZE
        padded_len = SECTOR_SIZE if padded_len == 0

        io = IO::Memory.new(padded_len)
        io.write(DTOC_MAGIC.to_slice)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(zone_count, IO::ByteFormat::LittleEndian)
        io.write_bytes(entries.size.to_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)

        entries.each do |e|
          io.write_bytes(e.path_hash, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.alt_hash, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.disc_lba, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.byte_size, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.zone_id, IO::ByteFormat::LittleEndian)
          io.write_bytes(e.flags, IO::ByteFormat::LittleEndian)
          io.write_byte(e.asset_kind)

          ns = e.logical_path.to_slice
          stored = ns.size > 41 ? ns[(ns.size - 41)..-1] : ns
          io.write_byte(stored.size.to_u8)
          io.write(stored)
          (42 - stored.size).times { io.write_byte(0_u8) }
        end

        while io.pos < padded_len
          io.write_byte(0_u8)
        end
        io.to_slice
      end

      def self.decode_disc_toc(bytes : Bytes) : Array(DiscTocEntry)
        return [] of DiscTocEntry if bytes.size < 16
        io = IO::Memory.new(bytes)
        magic = io.read_string(4)
        raise ArgumentError.new("Invalid DISC.TOC magic: #{magic.inspect}") unless magic == DTOC_MAGIC
        _ver = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        _zc = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
        count = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        _res = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)

        out = Array(DiscTocEntry).new(count.to_i)
        count.times do
          break if io.pos + 64 > bytes.size
          ph = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          ah = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          lba = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          sz = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          zid = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
          fl = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
          kind = io.read_byte || 0_u8
          nlen = (io.read_byte || 0_u8).to_i.clamp(0, 41)
          nbuf = Bytes.new(42)
          io.read_fully(nbuf)
          out << DiscTocEntry.new(
            logical_path: String.new(nbuf[0, nlen]),
            path_hash: ph,
            alt_hash: ah,
            disc_lba: lba,
            byte_size: sz,
            zone_id: zid,
            flags: fl,
            asset_kind: kind
          )
        end
        out
      end
    end
  end
end
