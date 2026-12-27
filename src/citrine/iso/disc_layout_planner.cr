require "./disc_manifest"
require "./pak_builder"

module Citrine
  module ISO
    # Plans physical 2,048-byte sector placement on PlayStation 2 CD-ROM and 4.70 GB DVD-ROM media.
    # Implements:
    # - Pack-by-default (`ASSETS.PAK`) for `assets/**/*`
    # - Zone-specific `.PAK` containers (`Citrine.disc_layout { zone :downtown ... }`)
    # - GTA-style physical spatial duplication (`replicate "shared/..."`) across multiple zones
    # - Zero-gap `side_by_side` physical LBA adjacency to prevent optical head seeks
    class DiscLayoutPlanner
      DVD_MAX_SECTORS = 2_295_104_u64 # 4.70 GB single-layer PS2 DVD-ROM
      CD_MAX_SECTORS  =   333_000_u64 # ~681 MB PS2 CD-ROM

      struct PlannedItem
        property iso_path : String      # Relative ISO9660 path (e.g. "DOWNTOWN.PAK" or "SUB/CONFIG.INI")
        property logical_path : String? # Virtual VFS path for loose files
        property data : Bytes
        property zone_id : UInt16
        property zone_name : String
        property pak_archive : PakBuilder::PakArchive?
        property is_system : Bool
        property start_lba : UInt32 = 0_u32

        def initialize(
          @iso_path : String,
          @data : Bytes,
          @zone_id : UInt16 = 0_u16,
          @zone_name : String = "default",
          @logical_path : String? = nil,
          @pak_archive : PakBuilder::PakArchive? = nil,
          @is_system : Bool = false,
        )
        end

        def sector_count : UInt32
          PakBuilder.sectors_for_bytes(@data.size)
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
            # Verify no foreign non-system item overlaps `[zitem.start_lba .. zitem.end_lba]`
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
              kb = (item.data.size + 1023) // 1024
              lba_range = sprintf("%07d..%07d", item.start_lba, item.end_lba)
              io.puts sprintf("  %-18s %-12d %-10d %-10s %-12s %s",
                lba_range, item.sector_count, kb, item.zone_name[0, Math.min(10, item.zone_name.size)], kind_str, item.iso_path)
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

      # Plans non-system assets into ordered `PlannedItem`s (zone `.PAK`s, default `ASSETS.PAK`,
      # `side_by_side` adjacent groups, and loose ISO9660 files).
      def self.plan_assets(
        raw_assets : Hash(String, Bytes),
        manifest : DiscManifest = DiscManifest.current,
        pack_unclaimed : Bool = false,
      ) : Tuple(Array(PlannedItem), Int32, UInt64)
        # Normalize input map while preserving deterministic insertion order
        norm_map = Hash(String, Tuple(String, Bytes)).new
        raw_assets.each do |orig_key, bytes|
          norm = PakBuilder.normalize_path(orig_key)
          next if ["system.cnf", "citrine.elf", "game.cbc", "s.irx", "cio.irx", "disc.toc"].includes?(norm)
          norm_map[norm] = {orig_key.gsub('\\', '/').lstrip('/'), bytes}
        end

        claimed = Set(String).new
        planned_pool = Hash(String, PlannedItem).new # key (upper iso_path or norm_path) => PlannedItem
        ordered_keys = [] of String
        replica_count = 0
        replica_bytes = 0_u64

        register_item = ->(key : String, item : PlannedItem) {
          ukey = PakBuilder.normalize_path(key)
          planned_pool[ukey] = item
          ordered_keys << ukey unless ordered_keys.includes?(ukey)
        }

        # 1. Pre-built `.pak` files in `raw_assets` stay intact and get parsed for `DISC.TOC`
        norm_map.each do |norm, (orig_path, bytes)|
          if norm.ends_with?(".pak") && bytes.size >= 32 && bytes[0, 4] == "CPA1".to_slice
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

        # 2. Explicit `DiscZoneSpec` zones (primary placed assets + GTA-style replicated assets!)
        manifest.zones.each do |zone|
          is_contig = zone.contiguous || manifest.require_contiguous_zones
          pak_inputs = [] of Tuple(String, Bytes, UInt16)
          deferred_streams = [] of Tuple(String, Bytes, UInt16)
          seen_in_zone = Set(String).new

          # Part 1 (Contiguous Zone Lead): Dynamic COV1 code overlay placed right at sector offset 1
          if is_contig && (ov_tgt = zone.overlay_target)
            norm_ov = PakBuilder.normalize_path(ov_tgt)
            norm_map.each do |norm, (_orig, bytes)|
              if norm == norm_ov || matches_pattern?(norm, norm_ov)
                seen_in_zone << norm
                claimed << norm
                pak_inputs << {norm, bytes, 0_u16}
              end
            end
          end

          # Primary zone assets (defer `.cas`/`.cvf` streams to tail when contiguous!)
          zone.place_patterns.each do |pat|
            norm_map.each do |norm, (_orig, bytes)|
              next if norm.ends_with?(".pak")
              if matches_pattern?(norm, pat) && !seen_in_zone.includes?(norm)
                seen_in_zone << norm
                claimed << norm
                kind = PakBuilder.detect_asset_kind(norm)
                if is_contig && (kind == PakBuilder::KIND_CAS || kind == PakBuilder::KIND_CVF)
                  deferred_streams << {norm, bytes, PakBuilder::FLAG_STREAM}
                else
                  pak_inputs << {norm, bytes, 0_u16}
                end
              end
            end
          end

          # Replicated shared assets (GTA-style locality copies stored right inside this zone's PAK!)
          zone.replicate_patterns.each do |pat|
            norm_map.each do |norm, (_orig, bytes)|
              next if norm.ends_with?(".pak")
              if matches_pattern?(norm, pat) && !seen_in_zone.includes?(norm)
                seen_in_zone << norm
                # Note: If already claimed (or replicated elsewhere), count as physical replica!
                if claimed.includes?(norm)
                  replica_count += 1
                  replica_bytes += bytes.size.to_u64
                else
                  claimed << norm
                end
                pak_inputs << {norm, bytes, PakBuilder::FLAG_REPLICA}
              end
            end
          end

          # Part 3 (Contiguous Zone Tail): Streaming `.cas` / `.cvf` tracks aligned at the end of the PAK
          if is_contig
            zone.stream_patterns.each do |spat|
              norm_map.each do |norm, (_orig, bytes)|
                next if norm.ends_with?(".pak")
                if matches_pattern?(norm, spat) && !seen_in_zone.includes?(norm)
                  seen_in_zone << norm
                  claimed << norm
                  deferred_streams << {norm, bytes, PakBuilder::FLAG_STREAM}
                end
              end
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

        # 3. Identify explicitly loose items (matching `manifest.loose_patterns` or numbered `trackNN.cas` / `.vag`)
        loose_keys = Set(String).new
        norm_map.each do |norm, (_orig, _bytes)|
          next if claimed.includes?(norm)
          base = File.basename(norm)
          is_numbered_track = (base =~ /\Atrack\d+\.(cas|vag)\z/i) != nil
          is_explicit_loose = manifest.loose_patterns.any? { |lp| matches_pattern?(norm, lp) }
          # Also keep any asset explicitly referenced in a `side_by_side` group as an addressable loose item alongside its neighbor!
          is_sbs_member = manifest.side_by_side_groups.any? do |grp|
            grp.any? { |g| matches_pattern?(norm, g) }
          end
          if is_numbered_track || is_explicit_loose || is_sbs_member || (!pack_unclaimed && !norm.starts_with?("assets/"))
            loose_keys << norm
          end
        end

        # 4. Pack remaining unclaimed `assets/**` (or all unclaimed when `pack_unclaimed && manifest.pack_by_default`) into `ASSETS.PAK`
        if manifest.pack_by_default
          default_pak_inputs = [] of Tuple(String, Bytes, UInt16)
          norm_map.each do |norm, (_orig, bytes)|
            next if claimed.includes?(norm) || loose_keys.includes?(norm)
            if pack_unclaimed || norm.starts_with?("assets/")
              claimed << norm
              default_pak_inputs << {norm, bytes, 0_u16}
            end
          end

          if !default_pak_inputs.empty?
            def_name = manifest.default_pack_name.upcase
            def_pak = PakBuilder.build(default_pak_inputs, name: def_name, zone_id: 0_u16)
            register_item.call(def_name, PlannedItem.new(def_name, def_pak.bytes, 0_u16, "default", pak_archive: def_pak))
          end
        end

        # 5. Remaining unclaimed items become loose ISO9660 files (preserving nested subdirectory paths!)
        norm_map.each do |norm, (orig_path, bytes)|
          next if claimed.includes?(norm)
          claimed << norm
          iso_rel = sanitize_iso_rel_path(orig_path)
          register_item.call(norm, PlannedItem.new(iso_rel, bytes, 0_u16, "loose", logical_path: norm))
        end

        # 6. Enforce `side_by_side` physical LBA adjacency groups!
        # Reorders `ordered_keys` so items in each `side_by_side` group sit consecutively with zero interleaved files.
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
          insert_pos = Math.min(anchor_idx, ordered_keys.size)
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
            # ISO9660 directory identifier (no dots in standard d-characters)
            up.gsub('.', '_')[0, Math.min(31, up.size)]
          else
            up[0, Math.min(30, up.size)]
          end
        end.join('/')
      end
    end
  end
end
