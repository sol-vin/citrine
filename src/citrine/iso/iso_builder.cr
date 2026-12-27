require "file_utils"
require "./elf_builder"
require "./overlay_builder"
require "./sound_irx_builder"
require "./citrine_io_irx_builder"
require "./pak_builder"
require "./disc_manifest"
require "./disc_layout_planner"
require "../importers/sound_importer"

module Citrine
  # Constructs standard ISO9660 filesystem images (.iso) bootable on PlayStation 2 (PCSX2 or real hardware).
  # Supports:
  # - Multi-sector ECMA-119 directories (thousands of files without 2,048B sector boundary corruption)
  # - Nested subdirectory hierarchies up to depth 8 with full Type-L and Type-M Path Tables
  # - Single-layer 4.70 GB PS2 DVD-ROM and CD-ROM layouts
  # - Contiguous `.PAK` (`CPA1`) archives, `side_by_side` physical LBA co-location, and GTA-style zone replicas (`DISC.TOC`)
  class IsoBuilder
    alias SoundIrxBuilder = Citrine::ISO::SoundIrxBuilder
    alias CitrineIoIrxBuilder = Citrine::ISO::CitrineIoIrxBuilder
    alias PakBuilder = Citrine::ISO::PakBuilder
    alias DiscManifest = Citrine::ISO::DiscManifest
    alias DiscLayoutPlanner = Citrine::ISO::DiscLayoutPlanner

    SECTOR_SIZE = 2048

    record IsoFile, name : String, data : Bytes, sector : UInt32, size : UInt32

    private class IsoFileLeaf
      property ident : String # Uppercase ISO identifier with ";1", e.g. "CONFIG.INI;1"
      property sector : UInt32 = 0_u32
      property size : UInt32 = 0_u32
      property item_index : Int32

      def initialize(@ident : String, @item_index : Int32)
      end

      def sort_key : String
        @ident.split(';').first
      end
    end

    private class IsoDirNode
      property name : String # "" for root, uppercase directory identifier for subdirs (no ";1")
      property parent : IsoDirNode?
      property subdirs : Hash(String, IsoDirNode) = Hash(String, IsoDirNode).new
      property files : Array(IsoFileLeaf) = [] of IsoFileLeaf
      property path_table_index : UInt16 = 1_u16
      property sector : UInt32 = 20_u32
      property byte_length : UInt32 = 2048_u32

      def initialize(@name : String, @parent : IsoDirNode? = nil)
      end

      def sorted_children_entries : Array(IsoDirNode | IsoFileLeaf)
        combined = [] of (IsoDirNode | IsoFileLeaf)
        @subdirs.each_value { |d| combined << d }
        @files.each { |f| combined << f }
        combined.sort_by! do |entry|
          entry.is_a?(IsoDirNode) ? entry.name : entry.sort_key
        end
        combined
      end
    end

    @@last_layout_report : DiscLayoutPlanner::LayoutReport? = nil

    def self.last_layout_report : DiscLayoutPlanner::LayoutReport?
      @@last_layout_report
    end

    def self.build(
      output_path : String,
      cbc_bytes : Bytes,
      elf_bytes : Bytes? = nil,
      extra_files : Hash(String, Bytes) = {} of String => Bytes,
      input_schedule : Array(VirtualInput) = [] of VirtualInput,
      audio_tracks : Array(String) = [] of String,
      vag_bytes : Bytes? = nil,
      vag_tracks : Array(Bytes) = [] of Bytes,
      boot_screen : Bool? = nil,
      pack_extra : Bool = false,
    )
      builder = new
      builder.build(
        output_path,
        cbc_bytes,
        elf_bytes,
        extra_files,
        input_schedule,
        audio_tracks,
        vag_bytes,
        vag_tracks,
        boot_screen,
        pack_extra: pack_extra
      )
    end

    def build(
      output_path : String,
      cbc_bytes : Bytes,
      elf_bytes : Bytes? = nil,
      extra_files : Hash(String, Bytes) = {} of String => Bytes,
      input_schedule : Array(VirtualInput) = [] of VirtualInput,
      audio_tracks : Array(String) = [] of String,
      vag_bytes : Bytes? = nil,
      vag_tracks : Array(Bytes) = [] of Bytes,
      boot_screen : Bool? = nil,
      pack_extra : Bool = false,
    )
      manifest = DiscManifest.current

      # Preserve normalized paths (including nested subdirectories!) while deduplicating case-insensitively
      dedup_extra = Hash(String, Bytes).new
      seen_ci = Set(String).new
      extra_files.each do |k, v|
        clean_k = k.gsub('\\', '/').lstrip('/')
        if semi = clean_k.index(';')
          clean_k = clean_k[0...semi]
        end
        ci = clean_k.downcase
        next if seen_ci.includes?(ci)
        seen_ci << ci
        dedup_extra[clean_k] = v
      end
      extra_files = dedup_extra

      # Numbered root-level `trackNN.vag` / `trackNN.cas` discovery for legacy / CD-player compatibility
      numbered_cas = extra_files.select { |k, _| File.basename(k) =~ /\Atrack\d+\.cas\z/i }.to_a.sort_by do |k, _|
        (md = File.basename(k).match(/(\d+)/)) ? md[1].to_i : 999
      end
      any_cas = extra_files.select { |k, _| k.downcase.ends_with?(".cas") }.to_a.sort_by do |k, _|
        (md = File.basename(k).match(/(\d+)/)) ? md[1].to_i : 999
      end
      cas_files = !numbered_cas.empty? ? numbered_cas : any_cas

      numbered_vags = extra_files.select { |k, _| !k.includes?('/') && k.downcase.ends_with?(".vag") }.to_a.sort_by do |k, _|
        (md = k.match(/(\d+)/)) ? md[1].to_i : 999
      end

      all_vag_tracks = if !vag_tracks.empty?
                         vag_tracks
                       elsif cas_files.empty?
                         numbered_vags.map(&.[1])
                       else
                         [] of Bytes
                       end

      startup_vag_asset : Bytes? = nil
      if all_vag_tracks.empty?
        startup_path = File.exists?("startup.wav") ? "startup.wav" : (File.exists?(File.join(Dir.current, "startup.wav")) ? File.join(Dir.current, "startup.wav") : nil)
        if startup_path
          begin
            wav_bytes = File.read(startup_path).to_slice
            asset = Citrine::Importers::SoundImporter.import_wav(wav_bytes)
            if asset.pcm_samples.size > 0
              target_rate = (asset.pcm_samples.size.to_f / 2.0).round.to_i
              asset.sample_rate = target_rate.clamp(11025, 48000)
            end
            startup_vag = asset.to_vag("startup", loop_audio: false)
            all_vag_tracks = [startup_vag] unless !cas_files.empty?
            startup_vag_asset = startup_vag
          rescue
          end
        end
      else
        startup_vag_asset = all_vag_tracks.first?
      end

      if !cas_files.empty?
        # Keep non-track `.vag` SFX files (e.g. `assets/sfx/laser.vag` or `sfx/beep.vag`) intact for runtime SPU2 SFX!
        # Only prune stale auto-generated `trackNN.vag` duplicates of album tracks.
        extra_files.reject! { |k, _| File.basename(k) =~ /\Atrack\d+\.vag\z/i }
        all_vag_tracks = [] of Bytes
        vag_bytes = nil
        audio_tracks = [] of String
      elsif numbered_vags.empty? && !all_vag_tracks.empty? && vag_tracks.size > 0
        all_vag_tracks.each_with_index do |tdata, idx|
          tnum = sprintf("%02d", idx + 1)
          extra_files["TRACK#{tnum}.VAG"] ||= tdata
        end
      end

      cio_irx_bytes = extra_files["CIO.IRX"]? || extra_files["cio.irx"]? || CitrineIoIrxBuilder.build
      custom_sirx = extra_files["S.IRX"]? || extra_files["s.irx"]?

      # Always build streaming-capable S.IRX when `.cas` files, `.cvf` videos, or `DiscLayout` zones exist,
      # OR when multi-track / large VAG streams exist, so dynamic LBA streaming works out-of-the-box!
      has_cvf = extra_files.any? { |k, _| k.downcase.ends_with?(".cvf") }
      has_sfx_vags = extra_files.any? { |k, _| k.downcase.ends_with?(".vag") && !(File.basename(k) =~ /\Atrack\d+\.vag\z/i) }
      use_streaming = custom_sirx.nil? && (
        !cas_files.empty? ||
        has_cvf ||
        has_sfx_vags ||
        !manifest.zones.empty? ||
        numbered_vags.size > 1 ||
        all_vag_tracks.size > 1 ||
        numbered_vags.any? { |_, d| d.size > 131072 } ||
        all_vag_tracks.any? { |d| d.size > 131072 }
      )

      vag_extra = vag_bytes || all_vag_tracks.first?
      elf_data = elf_bytes || ElfBuilder.build_default_runner_elf(
        cbc_bytes,
        input_schedule,
        vag_bytes: (use_streaming ? nil : vag_extra),
        vag_tracks: (use_streaming ? [] of Bytes : all_vag_tracks),
        boot_screen: boot_screen
      )

      # Compile & package any registered dynamic MIPS R5900 code overlays (COV1) against resident CITRINE.ELF symbols
      cbc_profile = Citrine::ISO::ProgramProfile.from_cbc(cbc_bytes)
      merged_overlays = Hash(String, Citrine::ISO::OverlaySpec).new
      manifest.overlays.each do |ov|
        merged_overlays[ov.target_name.downcase] = ov
      end
      cbc_profile.overlay_specs.each do |(oid, otgt, osrc)|
        clean_t = otgt.gsub('\\', '/').lstrip('/')
        merged_overlays[clean_t.downcase] ||= Citrine::ISO::OverlaySpec.new(oid, clean_t, osrc)
      end

      unless merged_overlays.empty?
        host_syms = extract_elf_symbols(elf_data)
        if host_syms.empty?
          host_syms = ElfBuilder.last_host_labels
        end
        merged_overlays.values.sort_by(&.id).each do |ov_spec|
          next if extra_files.keys.any? { |k| k.downcase == ov_spec.target_name.downcase }
          built_ovl = Citrine::ISO::OverlayBuilder.build(
            ov_spec.id,
            ov_spec.target_name,
            ov_spec.source_path,
            host_syms
          )
          extra_files[ov_spec.target_name] = built_ovl.bytes
        end
      end

      system_cnf = "BOOT2 = cdrom0:\\CITRINE.ELF;1\r\nVER = 1.00\r\nVMODE = NTSC\r\n".to_slice

      # Plan non-system assets (zones, GTA-style replicas, default ASSETS.PAK, side_by_side LBA order, and loose files)
      user_asset_map = extra_files.reject do |k, _|
        up = k.upcase
        ["SYSTEM.CNF", "CITRINE.ELF", "GAME.CBC", "S.IRX", "CIO.IRX", "DISC.TOC"].includes?(up)
      end

      use_pack_unclaimed = pack_extra || !manifest.zones.empty? || !manifest.side_by_side_groups.empty?
      planned_assets, replica_count, replica_bytes = DiscLayoutPlanner.plan_assets(
        user_asset_map,
        manifest: manifest,
        pack_unclaimed: use_pack_unclaimed
      )

      # Count total `DISC.TOC` entries ahead of time so `DISC.TOC` sector size is exact before LBA assignment
      expected_toc_entries = planned_assets.sum do |item|
        if pak = item.pak_archive
          pak.entries.size
        else
          1
        end
      end
      zone_count = (manifest.zones.size + 1).to_u16
      placeholder_toc = PakBuilder.encode_disc_toc(
        Array(PakBuilder::DiscTocEntry).new(expected_toc_entries) do
          PakBuilder::DiscTocEntry.new("", 0_u32, 0_u32, 0_u32, 0_u32, 0_u16, 0_u16, 0_u8)
        end,
        zone_count: zone_count
      )

      placeholder_sirx = if cs = custom_sirx
                           cs
                         elsif use_streaming
                           # Reserve up to Math.max(cas_files.size, numbered_vags.size) static slots (identical ELF PT_LOAD size 0x6000!)
                           dummy_tracks = Array(SoundIrxBuilder::TrackInfo).new(Math.max(cas_files.size, numbered_vags.size)) do
                             SoundIrxBuilder::TrackInfo.new(0_u32, 0_u32, 0x075A_u16)
                           end
                           SoundIrxBuilder.build_streaming(dummy_tracks, startup_vag: startup_vag_asset)
                         else
                           SoundIrxBuilder.build(all_vag_tracks.empty? ? (vag_extra ? [vag_extra] : [] of Bytes) : all_vag_tracks)
                         end

      all_items = [] of DiscLayoutPlanner::PlannedItem
      all_items << DiscLayoutPlanner::PlannedItem.new("SYSTEM.CNF", system_cnf, 0_u16, "boot", is_system: true)
      all_items << DiscLayoutPlanner::PlannedItem.new("CITRINE.ELF", elf_data, 0_u16, "boot", is_system: true)
      all_items << DiscLayoutPlanner::PlannedItem.new("GAME.CBC", cbc_bytes, 0_u16, "boot", is_system: true)
      all_items << DiscLayoutPlanner::PlannedItem.new("S.IRX", placeholder_sirx, 0_u16, "boot", is_system: true)
      all_items << DiscLayoutPlanner::PlannedItem.new("CIO.IRX", cio_irx_bytes, 0_u16, "boot", is_system: true)
      toc_item_idx = all_items.size
      all_items << DiscLayoutPlanner::PlannedItem.new("DISC.TOC", placeholder_toc, 0_u16, "boot", is_system: true)
      sirx_item_idx = 3

      planned_assets.each { |pa| all_items << pa }

      # Build multi-sector hierarchical ISO9660 directory tree
      root_dir = build_directory_tree(all_items)
      bfs_dirs = collect_bfs_directories(root_dir)

      # Measure exact multi-sector directory sizes
      bfs_dirs.each do |dnode|
        dnode.byte_length = compute_directory_byte_length(dnode)
      end

      # Measure exact Path Table byte length & sector count
      pt_byte_size = compute_path_table_byte_size(bfs_dirs)
      pt_sectors = PakBuilder.sectors_for_bytes(pt_byte_size.to_i)

      sec_l_pt = 18_u32
      sec_m_pt = sec_l_pt + pt_sectors
      dir_cursor = sec_m_pt + pt_sectors

      bfs_dirs.each do |dnode|
        dnode.sector = dir_cursor
        dir_cursor += dnode.byte_length // SECTOR_SIZE.to_u32
      end

      # Assign contiguous physical LBAs to every PlannedItem in exact physical layout order!
      sec_cursor = dir_cursor
      all_items.each_with_index do |item, idx|
        item.start_lba = sec_cursor
        all_items[idx] = item
        sec_cursor += item.sector_count
      end
      total_sectors = sec_cursor

      # Backfill file LBAs & byte sizes into directory leaves
      bfs_dirs.each do |dnode|
        dnode.files.each do |leaf|
          it = all_items[leaf.item_index]
          leaf.sector = it.start_lba
          leaf.size = it.data.size.to_u32
        end
      end

      # Build final `DISC.TOC` (`DTOC`) mapping every `.PAK` entry, replica, and loose file to its exact physical `disc_lba`!
      toc_entries = Array(PakBuilder::DiscTocEntry).new(expected_toc_entries)
      cas_lba_lookup = Hash(String, Tuple(UInt32, UInt32, UInt16)).new # norm_path => {audio_lba, bank_count, pitch}

      all_items.each do |item|
        next if item.is_system
        if pak = item.pak_archive
          pak.entries.each do |pe|
            phys_lba = item.start_lba + pe.offset_sector
            alt_str = "assets/#{pe.logical_path}"
            toc_entries << PakBuilder::DiscTocEntry.new(
              logical_path: pe.logical_path,
              path_hash: pe.path_hash,
              alt_hash: PakBuilder.fnv1a_32(alt_str),
              disc_lba: phys_lba,
              byte_size: pe.byte_size,
              zone_id: pak.zone_id,
              flags: pe.flags,
              asset_kind: pe.asset_kind
            )
            if pe.asset_kind == PakBuilder::KIND_CAS && pe.data.size >= 2048
              pitch = pe.data[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01] ? IO::ByteFormat::LittleEndian.decode(UInt16, pe.data[12, 2]) : 0x075A_u16
              banks = ((pe.data.size - 2048) // 16384).to_u32
              cas_lba_lookup[pe.logical_path] ||= {phys_lba + 1_u32, banks, pitch}
            end
          end
        else
          lpath = item.logical_path || PakBuilder.normalize_path(item.iso_path)
          stripped = PakBuilder.strip_assets_prefix(lpath)
          kind = PakBuilder.detect_asset_kind(stripped)
          flags = (kind == PakBuilder::KIND_CAS || kind == PakBuilder::KIND_CVF) ? PakBuilder::FLAG_STREAM : 0_u16
          toc_entries << PakBuilder::DiscTocEntry.new(
            logical_path: stripped,
            path_hash: PakBuilder.fnv1a_32(stripped),
            alt_hash: PakBuilder.fnv1a_32(lpath),
            disc_lba: item.start_lba,
            byte_size: item.data.size.to_u32,
            zone_id: item.zone_id,
            flags: flags,
            asset_kind: kind
          )
          if kind == PakBuilder::KIND_CAS && item.data.size >= 2048
            pitch = item.data[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01] ? IO::ByteFormat::LittleEndian.decode(UInt16, item.data[12, 2]) : 0x075A_u16
            banks = ((item.data.size - 2048) // 16384).to_u32
            cas_lba_lookup[stripped] ||= {item.start_lba + 1_u32, banks, pitch}
            cas_lba_lookup[File.basename(stripped)] ||= {item.start_lba + 1_u32, banks, pitch}
          end
        end
      end

      final_toc_bytes = PakBuilder.encode_disc_toc(toc_entries, zone_count: zone_count)
      toc_item = all_items[toc_item_idx]
      toc_item.data = final_toc_bytes
      all_items[toc_item_idx] = toc_item

      # Finalize streaming `S.IRX` with exact post-layout track LBAs
      if custom_sirx.nil? && use_streaming
        track_table = [] of SoundIrxBuilder::TrackInfo
        if !cas_files.empty?
          cas_files.each do |(fname, data)|
            norm_f = PakBuilder.strip_assets_prefix(PakBuilder.normalize_path(fname))
            if found = (cas_lba_lookup[norm_f]? || cas_lba_lookup[File.basename(norm_f)]?)
              track_table << SoundIrxBuilder::TrackInfo.new(found[0], found[1], found[2])
            else
              pitch_reg = (data.size >= 32 && data[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01]) ? IO::ByteFormat::LittleEndian.decode(UInt16, data[12, 2]) : 0x075A_u16
              banks = data.size > 2048 ? ((data.size - 2048) // 16384).to_u32 : 0_u32
              track_table << SoundIrxBuilder::TrackInfo.new(0_u32, banks, pitch_reg)
            end
          end
        else
          numbered_vags.each do |(fname, data)|
            norm_f = PakBuilder.strip_assets_prefix(PakBuilder.normalize_path(fname))
            found_lba = toc_entries.find { |te| te.logical_path == norm_f }.try(&.disc_lba) || 0_u32
            track_table << SoundIrxBuilder::TrackInfo.new(found_lba, (data.size // 16384).to_u32, 0x0000_u16)
          end
        end

        final_sirx = SoundIrxBuilder.build_streaming(track_table, startup_vag: startup_vag_asset)
        sirx_item = all_items[sirx_item_idx]
        sirx_item.data = final_sirx
        all_items[sirx_item_idx] = sirx_item
      end

      # Refresh `DISC.TOC` size in root directory leaf if needed
      root_dir.files.each do |leaf|
        it = all_items[leaf.item_index]
        leaf.size = it.data.size.to_u32
      end

      @@last_layout_report = DiscLayoutPlanner::LayoutReport.new(
        items: all_items,
        toc_entries: toc_entries,
        total_sectors: total_sectors,
        replica_count: replica_count,
        replica_bytes: replica_bytes
      )
      if manifest.require_contiguous_zones || manifest.zones.any?(&.contiguous)
        @@last_layout_report.not_nil!.verify_contiguous_zones!(manifest)
      end

      # Write ISO9660 image
      FileUtils.mkdir_p(File.dirname(output_path))
      File.open(output_path, "wb") do |io|
        # Sectors 0..15: System Area (32 KB)
        (16 * SECTOR_SIZE).times { io.write_byte(0_u8) }

        # Sector 16: Primary Volume Descriptor (PVD)
        write_pvd(io, total_sectors, pt_byte_size, sec_l_pt, sec_m_pt, root_dir.sector, root_dir.byte_length)

        # Sector 17: Volume Descriptor Set Terminator
        write_terminator(io)

        # Type-L & Type-M Path Tables
        write_path_table(io, bfs_dirs, pt_sectors, little_endian: true)
        write_path_table(io, bfs_dirs, pt_sectors, little_endian: false)

        # Breadth-first Multi-Sector Directory Extents
        bfs_dirs.each do |dnode|
          write_directory_extent(io, dnode)
        end

        # Physical File Extents (in exact PlannedItem LBA order!)
        all_items.each do |item|
          io.write(item.data)
          if item.data.empty?
            SECTOR_SIZE.times { io.write_byte(0_u8) }
          else
            pad = (SECTOR_SIZE - (item.data.size % SECTOR_SIZE)) % SECTOR_SIZE
            pad.times { io.write_byte(0_u8) }
          end
        end
      end

      # Mixed-Mode CUE sheet if Red Book CD-DA audio tracks are present
      if !audio_tracks.empty?
        write_cue_sheet(output_path, audio_tracks)
      end
    end

    private def build_directory_tree(items : Array(DiscLayoutPlanner::PlannedItem)) : IsoDirNode
      root = IsoDirNode.new("")
      items.each_with_index do |item, idx|
        rel = DiscLayoutPlanner.sanitize_iso_rel_path(item.iso_path)
        parts = rel.split('/').reject(&.empty?)
        # Clamp depth to ECMA-119 max hierarchy depth 8 (root = level 1, max 7 nested subdirs)
        if parts.size > 8
          parts = parts[0...7] + [parts[7..-1].join('_')]
        end

        cur = root
        parts[0...-1].each do |dir_seg|
          cur = (cur.subdirs[dir_seg] ||= IsoDirNode.new(dir_seg, cur))
        end

        file_ident = parts.last
        file_ident = "#{file_ident};1" unless file_ident.includes?(';')
        # Avoid duplicate filenames inside the same directory
        unless cur.files.any? { |f| f.ident == file_ident }
          cur.files << IsoFileLeaf.new(file_ident, idx)
        end
      end
      root
    end

    private def collect_bfs_directories(root : IsoDirNode) : Array(IsoDirNode)
      list = [root]
      q_idx = 0
      while q_idx < list.size
        cur = list[q_idx]
        q_idx += 1
        cur.subdirs.keys.sort!.each do |k|
          list << cur.subdirs[k]
        end
      end
      list.each_with_index do |d, idx|
        d.path_table_index = (idx + 1).to_u16
      end
      list
    end

    private def record_byte_length(name_len : Int32) : Int32
      33 + name_len + (name_len.even? ? 1 : 0)
    end

    # Computes exact multi-sector byte length of a directory respecting ECMA-119 §6.8.1.3
    # (no directory record may straddle a 2,048-byte sector boundary).
    private def compute_directory_byte_length(dir : IsoDirNode) : UInt32
      sectors = 1_u32
      off_in_sec = 0

      advance = ->(rec_len : Int32) {
        if off_in_sec + rec_len > SECTOR_SIZE
          sectors += 1_u32
          off_in_sec = rec_len
        else
          off_in_sec += rec_len
        end
      }

      advance.call(record_byte_length(1)) # "."
      advance.call(record_byte_length(1)) # ".."
      dir.sorted_children_entries.each do |child|
        id_len = child.is_a?(IsoDirNode) ? child.name.bytesize : child.ident.bytesize
        advance.call(record_byte_length(id_len))
      end

      sectors * SECTOR_SIZE.to_u32
    end

    private def compute_path_table_byte_size(bfs_dirs : Array(IsoDirNode)) : UInt32
      total = 0_u32
      bfs_dirs.each_with_index do |d, idx|
        id_len = idx == 0 ? 1 : d.name.bytesize
        total += (8 + id_len + (id_len.odd? ? 1 : 0)).to_u32
      end
      total
    end

    private def write_path_table(io : IO, bfs_dirs : Array(IsoDirNode), pt_sectors : UInt32, little_endian : Bool)
      target_bytes = pt_sectors.to_i * SECTOR_SIZE
      pt = IO::Memory.new(target_bytes)

      bfs_dirs.each_with_index do |d, idx|
        id_slice = idx == 0 ? Bytes[0_u8] : d.name.to_slice
        parent_num = d.parent.try(&.path_table_index) || 1_u16

        pt.write_byte(id_slice.size.to_u8)
        pt.write_byte(0_u8)
        if little_endian
          pt.write_bytes(d.sector, IO::ByteFormat::LittleEndian)
          pt.write_bytes(parent_num, IO::ByteFormat::LittleEndian)
        else
          pt.write_bytes(d.sector, IO::ByteFormat::BigEndian)
          pt.write_bytes(parent_num, IO::ByteFormat::BigEndian)
        end
        pt.write(id_slice)
        pt.write_byte(0_u8) if id_slice.size.odd?
      end

      while pt.pos < target_bytes
        pt.write_byte(0_u8)
      end
      io.write(pt.to_slice)
    end

    private def write_directory_extent(io : IO, dir : IsoDirNode)
      target_bytes = dir.byte_length.to_i
      buf = IO::Memory.new(target_bytes)

      parent_node = dir.parent || dir
      write_directory_record_aligned(buf, "\0", dir.sector, dir.byte_length, is_dir: true)
      write_directory_record_aligned(buf, "\x01", parent_node.sector, parent_node.byte_length, is_dir: true)

      dir.sorted_children_entries.each do |child|
        if child.is_a?(IsoDirNode)
          write_directory_record_aligned(buf, child.name, child.sector, child.byte_length, is_dir: true)
        else
          write_directory_record_aligned(buf, child.ident, child.sector, child.size, is_dir: false)
        end
      end

      while buf.pos < target_bytes
        buf.write_byte(0_u8)
      end
      io.write(buf.to_slice)
    end

    private def write_directory_record_aligned(buf : IO::Memory, name : String, sector : UInt32, size : UInt32, is_dir : Bool)
      rec_len = record_byte_length(name.bytesize)
      off_in_sec = buf.pos % SECTOR_SIZE
      if off_in_sec + rec_len > SECTOR_SIZE
        (SECTOR_SIZE - off_in_sec).times { buf.write_byte(0_u8) }
      end
      write_directory_record(buf, name, sector, size, is_dir)
    end

    private def write_both_endian_u32(io : IO, val : UInt32)
      io.write_bytes(val, IO::ByteFormat::LittleEndian)
      io.write_bytes(val, IO::ByteFormat::BigEndian)
    end

    private def write_both_endian_u16(io : IO, val : UInt16)
      io.write_bytes(val, IO::ByteFormat::LittleEndian)
      io.write_bytes(val, IO::ByteFormat::BigEndian)
    end

    private def write_pvd(
      io : IO,
      total_sectors : UInt32,
      pt_byte_size : UInt32,
      sec_l_pt : UInt32,
      sec_m_pt : UInt32,
      root_sector : UInt32,
      root_byte_len : UInt32,
    )
      pvd = IO::Memory.new(SECTOR_SIZE)
      pvd.write_byte(1_u8)
      pvd.write("CD001".to_slice)
      pvd.write_byte(1_u8)
      pvd.write_byte(0_u8)

      pvd.write("PLAYSTATION".ljust(32, ' ').to_slice)
      pvd.write("CITRINE_PS2".ljust(32, ' ').to_slice)

      8.times { pvd.write_byte(0_u8) }
      write_both_endian_u32(pvd, total_sectors)
      32.times { pvd.write_byte(0_u8) }

      write_both_endian_u16(pvd, 1_u16)
      write_both_endian_u16(pvd, 1_u16)
      write_both_endian_u16(pvd, 2048_u16)

      write_both_endian_u32(pvd, pt_byte_size)

      pvd.write_bytes(sec_l_pt, IO::ByteFormat::LittleEndian)
      pvd.write_bytes(0_u32, IO::ByteFormat::LittleEndian)

      pvd.write_bytes(sec_m_pt, IO::ByteFormat::BigEndian)
      pvd.write_bytes(0_u32, IO::ByteFormat::BigEndian)

      write_directory_record(pvd, "\0", root_sector, root_byte_len, is_dir: true)

      pvd.write("CITRINE_VOLUME_SET".ljust(128, ' ').to_slice)
      pvd.write("SOL-VIN CITRINE".ljust(128, ' ').to_slice)
      pvd.write("CITRINE ISO BUILDER".ljust(128, ' ').to_slice)
      pvd.write("CITRINE PLAYSTATION 2 RUNNER".ljust(128, ' ').to_slice)
      pvd.write("".ljust(37, ' ').to_slice)
      pvd.write("".ljust(37, ' ').to_slice)
      pvd.write("".ljust(37, ' ').to_slice)

      ts = "2026100112000000\0".to_slice
      pvd.write(ts)
      pvd.write(ts)
      pvd.write("0000000000000000\0".to_slice)
      pvd.write(ts)

      pvd.write_byte(1_u8)
      pvd.write_byte(0_u8)

      while pvd.pos < SECTOR_SIZE
        pvd.write_byte(0_u8)
      end

      io.write(pvd.to_slice)
    end

    private def write_terminator(io : IO)
      term = IO::Memory.new(SECTOR_SIZE)
      term.write_byte(255_u8)
      term.write("CD001".to_slice)
      term.write_byte(1_u8)
      while term.pos < SECTOR_SIZE
        term.write_byte(0_u8)
      end
      io.write(term.to_slice)
    end

    private def write_directory_record(io : IO, name : String, sector : UInt32, size : UInt32, is_dir : Bool)
      name_bytes = name.to_slice
      rec_len = record_byte_length(name_bytes.size).to_u8

      io.write_byte(rec_len)
      io.write_byte(0_u8)
      write_both_endian_u32(io, sector)
      write_both_endian_u32(io, size)

      io.write(Bytes[126_u8, 10_u8, 1_u8, 12_u8, 0_u8, 0_u8, 0_u8])
      io.write_byte(is_dir ? 2_u8 : 0_u8)
      io.write_byte(0_u8)
      io.write_byte(0_u8)
      write_both_endian_u16(io, 1_u16)

      io.write_byte(name_bytes.size.to_u8)
      io.write(name_bytes)

      if name_bytes.size.even?
        io.write_byte(0_u8)
      end
    end

    # Extracts global function symbols directly from `CITRINE.ELF`'s `.symtab` + `.strtab` sections
    # so `OverlayBuilder` always links against the exact `elf_data` addresses placed on the ISO.
    private def extract_elf_symbols(elf_bytes : Bytes) : Hash(String, UInt32)
      syms = Hash(String, UInt32).new
      return syms if elf_bytes.size < 52
      return syms unless elf_bytes[0, 4] == Bytes[0x7F, 0x45, 0x4C, 0x46]

      shoff = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[32, 4]).to_i32
      shentsize = IO::ByteFormat::LittleEndian.decode(UInt16, elf_bytes[46, 2]).to_i32
      shnum = IO::ByteFormat::LittleEndian.decode(UInt16, elf_bytes[48, 2]).to_i32
      return syms if shoff <= 0 || shentsize < 40 || shoff + shnum * shentsize > elf_bytes.size

      symtab_off = 0
      symtab_sz = 0
      strtab_idx = -1

      shnum.times do |i|
        base = shoff + i * shentsize
        sh_type = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[base + 4, 4])
        if sh_type == 2_u32 # SHT_SYMTAB
          symtab_off = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[base + 16, 4]).to_i32
          symtab_sz = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[base + 20, 4]).to_i32
          strtab_idx = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[base + 24, 4]).to_i32
          break
        end
      end

      return syms if symtab_off <= 0 || symtab_sz <= 0 || strtab_idx < 0 || strtab_idx >= shnum
      str_base = shoff + strtab_idx * shentsize
      str_off = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[str_base + 16, 4]).to_i32
      str_sz = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[str_base + 20, 4]).to_i32
      return syms if str_off <= 0 || str_off + str_sz > elf_bytes.size || symtab_off + symtab_sz > elf_bytes.size

      pos = symtab_off
      limit = symtab_off + symtab_sz
      while pos + 16 <= limit
        st_name = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[pos, 4]).to_i32
        st_val = IO::ByteFormat::LittleEndian.decode(UInt32, elf_bytes[pos + 4, 4])
        if st_name > 0 && st_name < str_sz && st_val > 0_u32
          s_start = str_off + st_name
          nul = elf_bytes[s_start, str_sz - st_name].index(0_u8) || 0
          if nul > 0
            name = String.new(elf_bytes[s_start, nul])
            syms[name] = st_val
          end
        end
        pos += 16
      end

      syms
    end

    private def write_cue_sheet(output_path : String, audio_tracks : Array(String))
      cue_path = output_path.sub(/\.(iso|bin)$/i, ".cue")
      cue_dir = File.dirname(output_path)
      iso_base = File.basename(output_path)

      File.open(cue_path, "w") do |cue|
        cue.puts %(FILE "#{iso_base}" BINARY)
        cue.puts %(  TRACK 01 MODE1/2048)
        cue.puts %(    INDEX 01 00:00:00)

        audio_tracks.each_with_index do |track_path, idx|
          track_num = idx + 2
          track_base = File.basename(track_path)
          target_track_path = File.join(cue_dir, track_base)
          if File.expand_path(track_path) != File.expand_path(target_track_path) && File.exists?(track_path)
            FileUtils.cp(track_path, target_track_path)
          end

          cue.puts %(FILE "#{track_base}" BINARY)
          cue.puts sprintf("  TRACK %02d AUDIO", track_num)
          cue.puts %(    PREGAP 00:02:00)
          cue.puts %(    INDEX 01 00:00:00)
        end
      end
    end
  end
end
