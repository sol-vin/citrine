require "./disc_manifest"
require "./pak_builder"

module Citrine
  module ISO
    # Plans physical 2,048-byte sector placement on PlayStation 2 CD-ROM and 4.70 GB DVD-ROM media.
    # Implements:
    # - Disk-backed `PayloadSource` streaming for multi-gigabyte 4.70 GB DVD images (<100 MB host RAM)
    # - Pack-by-default (`ASSETS.PAK`) for small static `assets/**/*` while keeping `.cas`/`.cvf` streams loose unless zoned
    # - Zone-specific `.PAK` containers (`Citrine.disc_layout { zone :downtown ... }`)
    # - GTA-style physical spatial duplication (`replicate "shared/..."`) across multiple zones
    # - Zero-gap `side_by_side` physical LBA adjacency to prevent optical head seeks
    class DiscLayoutPlanner
      DVD_MAX_SECTORS = 2_295_104_u64 # 4.70 GB single-layer PS2 DVD-ROM
      CD_MAX_SECTORS  =   333_000_u64 # ~681 MB PS2 CD-ROM

      struct PayloadSource
        getter memory_bytes : Bytes?
        getter file_path : String?
        getter byte_size : UInt64

        def self.from_bytes(bytes : Bytes) : PayloadSource
          new(bytes, nil, bytes.size.to_u64)
        end

        def self.from_file(path : String) : PayloadSource
          sz = File.exists?(path) ? File.size(path).to_u64 : 0_u64
          new(nil, path, sz)
        end

        def initialize(@memory_bytes : Bytes?, @file_path : String?, @byte_size : UInt64)
        end

        def size : UInt64
          @byte_size
        end

        def empty? : Bool
          @byte_size == 0_u64
        end

        # Reads at most `max_bytes` from the start of the payload without loading large disk files into RAM.
        def read_header(max_bytes : Int32 = 64) : Bytes
          if mem = @memory_bytes
            n = ::Math.min(mem.size, max_bytes)
            return mem[0, n]
          elsif path = @file_path
            return Bytes.empty unless File.exists?(path) && @byte_size > 0_u64
            n = ::Math.min(@byte_size, max_bytes.to_u64).to_i
            buf = Bytes.new(n)
            File.open(path, "rb") do |f|
              total = 0
              while total < n
                r = f.read(buf[total, n - total])
                break if r <= 0
                total += r
              end
              return buf[0, total]
            end
          end
          Bytes.empty
        end

        # Materializes full `Bytes` in memory (intended only for `.PAK`-eligible static assets).
        def to_bytes : Bytes
          if mem = @memory_bytes
            return mem
          elsif path = @file_path
            return Bytes.empty unless File.exists?(path)
            if @byte_size > 512_u64 * 1024_u64 * 1024_u64
              raise "Refusing to materialize #{@byte_size} bytes from '#{path}' into RAM; keep huge streams as loose disc extents"
            end
            return File.read(path).to_slice
          end
          Bytes.empty
        end

        # Streams payload bytes directly into `io` in 256 KB chunks.
        def write_to(io : IO) : UInt64
          if mem = @memory_bytes
            io.write(mem)
            return mem.size.to_u64
          elsif path = @file_path
            return 0_u64 unless File.exists?(path)
            written = 0_u64
            buf = Bytes.new(262_144)
            File.open(path, "rb") do |f|
              while (n = f.read(buf)) > 0
                io.write(buf[0, n])
                written &+= n.to_u64
              end
            end
            return written
          end
          0_u64
        end
      end

      struct PlannedItem
        property iso_path : String      # Relative ISO9660 path (e.g. "DOWNTOWN.PAK" or "SUB/CONFIG.INI")
        property logical_path : String? # Virtual VFS path for loose files
        property payload : PayloadSource
        property zone_id : UInt16
        property zone_name : String
        property pak_archive : PakBuilder::PakArchive?
        property is_system : Bool
        property start_lba : UInt32 = 0_u32

        def initialize(
          @iso_path : String,
          data : Bytes,
          @zone_id : UInt16 = 0_u16,
          @zone_name : String = "default",
          @logical_path : String? = nil,
          @pak_archive : PakBuilder::PakArchive? = nil,
          @is_system : Bool = false,
        )
          @payload = PayloadSource.from_bytes(data)
        end

        def initialize(
          @iso_path : String,
          @payload : PayloadSource,
          @zone_id : UInt16 = 0_u16,
          @zone_name : String = "default",
          @logical_path : String? = nil,
          @pak_archive : PakBuilder::PakArchive? = nil,
          @is_system : Bool = false,
        )
        end

        def byte_size : UInt64
          @payload.byte_size
        end

        def data : Bytes
          @payload.to_bytes
        end

        def data=(bytes : Bytes)
          @payload = PayloadSource.from_bytes(bytes)
        end

        def sector_count : UInt32
          PakBuilder.sectors_for_bytes(@payload.byte_size)
        end

        def end_lba : UInt32
          sc = sector_count
          sc > 0 ? (@start_lba + sc - 1_u32) : @start_lba
        end
      end

      struct LayoutReport
        property items : Array(PlannedItem)
        property toc_entries : Array(PakBuilder::DiscTocEntry)
        property total_sectors : UInt32
        property replica_count : Int32
        property replica_bytes : UInt64

        def initialize(
          @items : Array(PlannedItem),
          @toc_entries : Array(PakBuilder::DiscTocEntry),
          @total_sectors : UInt32,
          @replica_count : Int32,
          @replica_bytes : UInt64,
        )
        end

        def total_bytes : UInt64
          @total_sectors.to_u64 * 2048_u64
        end

        def dvd_usage_percent : Float64
          (@total_sectors.to_f64 / DVD_MAX_SECTORS.to_f64) * 100.0
        end

        # Asserts that every contiguous zone in `manifest` occupies a single unbroken physical LBA span
        # with monotonic `[OVL -> Static Assets -> Stream (.CAS/.CVF)]` sector ordering.
        def verify_contiguous_zones!(manifest : DiscManifest = DiscManifest.current) : Bool
          manifest.zones.each do |zspec|
            next unless zspec.contiguous || manifest.require_contiguous_zones
            zone_items = @items.select { |it| !it.is_system && it.zone_id == zspec.zone_id }
            next if zone_items.empty?

            if zone_items.size != 1
              raise "Contiguous zone '#{zspec.name}' fragmented across #{zone_items.size} separate disc extents!"
            end

            zitem = zone_items[0]
            @items.each do |other|
              next if other.iso_path == zitem.iso_path && other.start_lba == zitem.start_lba
              if other.start_lba <= zitem.end_lba && zitem.start_lba <= other.end_lba
                raise "Contiguous zone '#{zspec.name}' LBA [#{zitem.start_lba}..#{zitem.end_lba}] overlaps '#{other.iso_path}'!"
              end
            end

            if pak = zitem.pak_archive
              max_ovl_sec = 0_u32
              min_static_sec = UInt32::MAX
              max_static_sec = 0_u32
              min_stream_sec = UInt32::MAX

              pak.entries.each do |pe|
                case pe.asset_kind
                when PakBuilder::KIND_OVL
                  max_ovl_sec = pe.offset_sector if pe.offset_sector > max_ovl_sec
                when PakBuilder::KIND_CAS, PakBuilder::KIND_CVF
                  min_stream_sec = pe.offset_sector if pe.offset_sector < min_stream_sec
                else
                  min_static_sec = pe.offset_sector if pe.offset_sector < min_static_sec
                  max_static_sec = pe.offset_sector if pe.offset_sector > max_static_sec
                end
              end

              if max_ovl_sec > 0_u32 && min_static_sec != UInt32::MAX && max_ovl_sec >= min_static_sec
                raise "Contiguous zone '#{zspec.name}' overlay sector (#{max_ovl_sec}) must precede static assets (#{min_static_sec})!"
              end
              if max_static_sec > 0_u32 && min_stream_sec != UInt32::MAX && max_static_sec >= min_stream_sec
                raise "Contiguous zone '#{zspec.name}' static assets (#{max_static_sec}) must precede streams (#{min_stream_sec})!"
              end
            end
          end
          true
        end

        def format_map : String
          String.build do |io|
            io.puts "=============================================================================="
            io.puts "                   CITRINE PS2 PHYSICAL DISC LBA LAYOUT MAP                   "
            io.puts "=============================================================================="
            io.puts sprintf("  %-18s %-12s %-10s %-10s %-12s %s", "LBA RANGE", "SECTORS", "SIZE (KB)", "ZONE", "TYPE", "ISO PATH")
            io.puts "------------------------------------------------------------------------------"
            @items.each do |item|
              kind_str = if item.is_system
                           "BOOT/SYS"
                         elsif pak = item.pak_archive
                           "PAK(#{pak.entries.size})"
                         else
                           "LOOSE"
                         end
              kb = (item.byte_size + 1023_u64) // 1024_u64
              lba_range = sprintf("%07d..%07d", item.start_lba, item.end_lba)
              io.puts sprintf("  %-18s %-12d %-10d %-10s %-12s %s",
                lba_range, item.sector_count, kb, item.zone_name[0, ::Math.min(10, item.zone_name.size)], kind_str, item.iso_path)
            end
            io.puts "------------------------------------------------------------------------------"
            mb = total_bytes.to_f64 / (1024.0 * 1024.0)
            rep_kb = @replica_bytes.to_f64 / 1024.0
            io.puts sprintf("  Total Image:   %.2f MB (%d sectors, %.3f%% of 4.70 GB DVD-ROM)", mb, @total_sectors, dvd_usage_percent)
            io.puts sprintf("  GTA Replicas:  %d physical locality copies (%.1f KB duplicated)", @replica_count, rep_kb)
            io.puts sprintf("  VFS Index:     %d total addressable entries in DISC.TOC", @toc_entries.size)
            io.puts "=============================================================================="
          end
        end
      end

      # Matches a normalized path (e.g. `"assets/downtown/road.cbt"` or `"downtown/road.cbt"`)
      # against a glob or prefix pattern (e.g. `"assets/downtown/**"`, `"downtown/*"`, `"*.cbt"`).
      def self.matches_pattern?(norm_path : String, raw_pattern : String) : Bool
        pat = PakBuilder.normalize_path(raw_pattern)
        stripped_path = PakBuilder.strip_assets_prefix(norm_path)
        stripped_pat = PakBuilder.strip_assets_prefix(pat)

        return true if pat == "**" || pat == "*"
        [norm_path, stripped_path].each do |cand|
          [pat, stripped_pat].each do |p|
            return true if cand == p
            if p.ends_with?("/**")
              prefix = p[0...-3]
              return true if cand == prefix || cand.starts_with?("#{prefix}/")
            elsif p.ends_with?("/*")
              prefix = p[0...-2]
              if cand.starts_with?("#{prefix}/")
                rest = cand[(prefix.size + 1)..-1]
                return true unless rest.includes?('/')
              end
            elsif p.ends_with?("/")
              return true if cand.starts_with?(p)
            elsif p.includes?('*')
              regex_str = "\\A" + Regex.escape(p).gsub("\\*\\*", ".*").gsub("\\*", "[^/]*") + "\\z"
              return true if Regex.new(regex_str).matches?(cand)
            end
          end
        end
        false
      end

      # Backward-compatible in-memory `Hash(String, Bytes)` entry point.
      def self.plan_assets(
        raw_assets : Hash(String, Bytes),
        manifest : DiscManifest = DiscManifest.current,
        pack_unclaimed : Bool = false,
      ) : Tuple(Array(PlannedItem), Int32, UInt64)
        payloads = Hash(String, PayloadSource).new(initial_capacity: raw_assets.size)
        raw_assets.each { |k, v| payloads[k] = PayloadSource.from_bytes(v) }
        plan_payload_assets(payloads, manifest: manifest, pack_unclaimed: pack_unclaimed)
      end

      # Plans non-system `PayloadSource` assets into ordered `PlannedItem`s (zone `.PAK`s, default `ASSETS.PAK`,
      # `side_by_side` adjacent groups, and disk-streamed loose ISO9660 extents).
      def self.plan_payload_assets(
        raw_assets : Hash(String, PayloadSource),
        manifest : DiscManifest = DiscManifest.current,
        pack_unclaimed : Bool = false,
      ) : Tuple(Array(PlannedItem), Int32, UInt64)
        norm_map = Hash(String, Tuple(String, PayloadSource)).new
        raw_assets.each do |orig_key, payload|
          norm = PakBuilder.normalize_path(orig_key)
          next if ["system.cnf", "citrine.elf", "game.cbc", "s.irx", "cio.irx", "disc.toc"].includes?(norm)
          norm_map[norm] = {orig_key.gsub('\\', '/').lstrip('/'), payload}
        end

        claimed = Set(String).new
        planned_pool = Hash(String, PlannedItem).new
        ordered_keys = [] of String
        replica_count = 0
        replica_bytes = 0_u64

        register_item = ->(key : String, item : PlannedItem) {
          ukey = PakBuilder.normalize_path(key)
          planned_pool[ukey] = item
          ordered_keys << ukey unless ordered_keys.includes?(ukey)
        }

        # 1. Pre-built `.pak` files in `raw_assets` stay intact and get parsed for `DISC.TOC`
        norm_map.each do |norm, (orig_path, payload)|
          if norm.ends_with?(".pak") && payload.byte_size >= 32_u64
            hdr = payload.read_header(32)
            if hdr.size >= 32 && hdr[0, 4] == "CPA1".to_slice
              bytes = payload.to_bytes
              entries = PakBuilder.read(bytes)
              zid = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2])
              pak = PakBuilder::PakArchive.new(
                name: orig_path.upcase,
                zone_id: zid,
                bytes: bytes,
                entries: entries,
                toc_sectors: IO::ByteFormat::LittleEndian.decode(UInt32, bytes[12, 4]),
                data_start_sector: IO::ByteFormat::LittleEndian.decode(UInt32, bytes[16, 4]),
                total_sectors: PakBuilder.sectors_for_bytes(bytes.size)
              )
              claimed << norm
              register_item.call(orig_path, PlannedItem.new(orig_path.upcase, bytes, zid, "pak_#{zid}", pak_archive: pak))
            end
          end
        end

        # 2. Explicit `DiscZoneSpec` zones (primary placed assets + GTA-style replicated assets)
        manifest.zones.each do |zone|
          is_contig = zone.contiguous || manifest.require_contiguous_zones
          pak_inputs = [] of Tuple(String, Bytes, UInt16)
          deferred_streams = [] of Tuple(String, Bytes, UInt16)
          seen_in_zone = Set(String).new

          if is_contig && (ov_tgt = zone.overlay_target)
            norm_ov = PakBuilder.normalize_path(ov_tgt)
            norm_map.each do |norm, (_orig, payload)|
              if norm == norm_ov || matches_pattern?(norm, norm_ov)
                seen_in_zone << norm
                claimed << norm
                pak_inputs << {norm, payload.to_bytes, 0_u16}
              end
            end
          end

          each_matching_asset = ->(raw_pat : String, cb : Proc(String, PayloadSource, Nil)) {
            pat_norm = PakBuilder.normalize_path(raw_pat)
            if !pat_norm.includes?('*') && !pat_norm.ends_with?("/")
              stripped = PakBuilder.strip_assets_prefix(pat_norm)
              [pat_norm, stripped, "assets/#{stripped}"].uniq.each do |cand_key|
                next if cand_key.ends_with?(".pak")
                if found = norm_map[cand_key]?
                  cb.call(cand_key, found[1])
                end
              end
            else
              norm_map.each do |norm, (_orig, payload)|
                next if norm.ends_with?(".pak")
                if matches_pattern?(norm, raw_pat)
                  cb.call(norm, payload)
                end
              end
            end
          }

          zone.place_patterns.each do |pat|
            each_matching_asset.call(pat, ->(norm : String, payload : PayloadSource) {
              if !seen_in_zone.includes?(norm)
                seen_in_zone << norm
                claimed << norm
                kind = PakBuilder.detect_asset_kind(norm)
                if is_contig && (kind == PakBuilder::KIND_CAS || kind == PakBuilder::KIND_CVF)
                  deferred_streams << {norm, payload.to_bytes, PakBuilder::FLAG_STREAM}
                else
                  pak_inputs << {norm, payload.to_bytes, 0_u16}
                end
              end
              nil
            })
          end

          zone.replicate_patterns.each do |pat|
            each_matching_asset.call(pat, ->(norm : String, payload : PayloadSource) {
              if !seen_in_zone.includes?(norm)
                seen_in_zone << norm
                if claimed.includes?(norm)
                  replica_count += 1
                  replica_bytes += payload.byte_size
                else
                  claimed << norm
                end
                pak_inputs << {norm, payload.to_bytes, PakBuilder::FLAG_REPLICA}
              end
              nil
            })
          end

          if is_contig
            zone.stream_patterns.each do |spat|
              each_matching_asset.call(spat, ->(norm : String, payload : PayloadSource) {
                if !seen_in_zone.includes?(norm)
                  seen_in_zone << norm
                  claimed << norm
                  deferred_streams << {norm, payload.to_bytes, PakBuilder::FLAG_STREAM}
                end
                nil
              })
            end
            deferred_streams.each { |ds| pak_inputs << ds }
          end

          if !pak_inputs.empty?
            pak_name = (zone.pack_name || "#{zone.name.upcase}.PAK").upcase
            pak = PakBuilder.build(pak_inputs, name: pak_name, zone_id: zone.zone_id)
            register_item.call(pak_name, PlannedItem.new(pak_name, pak.bytes, zone.zone_id, zone.name, pak_archive: pak))
          end

          if !is_contig && zone.side_by_side_items.size >= 2
            manifest.add_side_by_side(zone.side_by_side_items)
          end
        end

        # 3. Identify loose items:
        #    - Explicit `manifest.loose_patterns`
        #    - Optical `.cas` / `.cvf` streams not placed inside a contiguous zone (prevents default ASSETS.PAK from absorbing multi-GB streams!)
        #    - Files >= 16 MB not explicitly placed in a zone
        #    - `side_by_side` members & numbered `trackNN.cas` / `.vag`
        exact_loose_set = Set(String).new
        glob_loose_pats = [] of String
        manifest.loose_patterns.each do |lp|
          pnorm = PakBuilder.normalize_path(lp)
          if !pnorm.includes?('*') && !pnorm.ends_with?("/")
            stripped = PakBuilder.strip_assets_prefix(pnorm)
            exact_loose_set << pnorm
            exact_loose_set << stripped
            exact_loose_set << "assets/#{stripped}"
          else
            glob_loose_pats << lp
          end
        end

        loose_keys = Set(String).new
        norm_map.each do |norm, (_orig, payload)|
          next if claimed.includes?(norm)
          base = File.basename(norm)
          kind = PakBuilder.detect_asset_kind(norm)
          is_stream = (kind == PakBuilder::KIND_CAS || kind == PakBuilder::KIND_CVF)
          is_huge = payload.byte_size >= 16_u64 * 1024_u64 * 1024_u64
          is_numbered_track = (base =~ /\Atrack\d+\.(cas|vag)\z/i) != nil
          is_explicit_loose = exact_loose_set.includes?(norm) || glob_loose_pats.any? { |lp| matches_pattern?(norm, lp) }
          is_sbs_member = manifest.side_by_side_groups.any? do |grp|
            grp.any? { |g| matches_pattern?(norm, g) }
          end
          if is_stream || is_huge || is_numbered_track || is_explicit_loose || is_sbs_member || (!pack_unclaimed && !norm.starts_with?("assets/"))
            loose_keys << norm
          end
        end

        # 4. Pack remaining unclaimed static `assets/**` into `ASSETS.PAK`
        if manifest.pack_by_default
          default_pak_inputs = [] of Tuple(String, Bytes, UInt16)
          norm_map.each do |norm, (_orig, payload)|
            next if claimed.includes?(norm) || loose_keys.includes?(norm)
            if pack_unclaimed || norm.starts_with?("assets/")
              claimed << norm
              default_pak_inputs << {norm, payload.to_bytes, 0_u16}
            end
          end

          if !default_pak_inputs.empty?
            def_name = manifest.default_pack_name.upcase
            def_pak = PakBuilder.build(default_pak_inputs, name: def_name, zone_id: 0_u16)
            register_item.call(def_name, PlannedItem.new(def_name, def_pak.bytes, 0_u16, "default", pak_archive: def_pak))
          end
        end

        # 5. Remaining unclaimed items become loose ISO9660 files (preserving disk-backed `PayloadSource` without reading into RAM!)
        norm_map.each do |norm, (orig_path, payload)|
          next if claimed.includes?(norm)
          claimed << norm
          iso_rel = sanitize_iso_rel_path(orig_path)
          register_item.call(norm, PlannedItem.new(iso_rel, payload, 0_u16, "loose", logical_path: norm))
        end

        # 6. Enforce `side_by_side` physical LBA adjacency groups
        manifest.side_by_side_groups.each do |group|
          matched_group_keys = [] of String
          group.each do |g_pat|
            ordered_keys.each do |okey|
              item = planned_pool[okey]
              norm_iso = PakBuilder.normalize_path(item.iso_path)
              if okey == PakBuilder.normalize_path(g_pat) || matches_pattern?(okey, g_pat) || matches_pattern?(norm_iso, g_pat)
                matched_group_keys << okey unless matched_group_keys.includes?(okey)
              end
            end
          end

          next if matched_group_keys.size < 2
          anchor_idx = ordered_keys.index(matched_group_keys.first) || 0
          ordered_keys.reject! { |k| matched_group_keys.includes?(k) }
          insert_pos = ::Math.min(anchor_idx, ordered_keys.size)
          matched_group_keys.each_with_index do |mk, offset|
            ordered_keys.insert(insert_pos + offset, mk)
          end
        end

        final_items = ordered_keys.map { |k| planned_pool[k] }
        {final_items, replica_count, replica_bytes}
      end

      def self.sanitize_iso_rel_path(raw_path : String) : String
        clean = raw_path.gsub('\\', '/').strip
        while clean.starts_with?("./")
          clean = clean[2..-1]
        end
        clean = clean.lstrip('/')
        if semi = clean.index(';')
          clean = clean[0...semi]
        end
        parts = clean.split('/').reject(&.empty?)
        return "FILE.BIN" if parts.empty?
        parts.map_with_index do |seg, idx|
          up = seg.upcase.gsub(/[^A-Z0-9_\.]/, "_")
          if idx < parts.size - 1
            up.gsub('.', '_')[0, ::Math.min(31, up.size)]
          elsif up.size <= 30
            up
          else
            ext = File.extname(up)
            ext = ext[0, 5] if ext.size > 5
            stem_max = (21 - ext.size).clamp(8, 21)
            h_hex = PakBuilder.fnv1a_32(clean.downcase).to_s(16).upcase.rjust(8, '0')
            "#{up[0, stem_max]}_#{h_hex}#{ext}"
          end
        end.join('/')
      end
    end
  end
end
