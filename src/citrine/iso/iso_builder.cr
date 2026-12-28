require "file_utils"
require "./elf_builder"
require "./overlay_builder"
require "./sound_irx_builder"
require "./citrine_io_irx_builder"
require "./pak_builder"
require "./disc_manifest"
require "./disc_layout_planner"
require "./udf_bridge_builder"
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
    alias UdfBridgeBuilder = Citrine::ISO::UdfBridgeBuilder

    SECTOR_SIZE      =        2048
    DVD_AUTO_SECTORS = 300_000_u32 # Auto-enable Sony PS2 DVD ISO9660 + UDF 1.02 Bridge above ~614 MB

    record IsoFile, name : String, data : Bytes, sector : UInt32, size : UInt32

    private class IsoFileLeaf
      property ident : String # Uppercase ISO identifier with ";1", e.g. "CONFIG.INI;1"
      property sector : UInt32 = 0_u32
      property size : UInt32 = 0_u32
      property raw_byte_size : UInt64 = 0_u64
      property item_index : Int32
      property udf_icb_lba : UInt32 = 0_u32
      property udf_icb_byte_len : UInt32 = 0_u32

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
      property unpadded_record_len : UInt32 = 2048_u32
      property udf_fid_lba : UInt32 = 0_u32
      property udf_fid_byte_len : UInt32 = 0_u32
      property udf_icb_lba : UInt32 = 0_u32
      property udf_icb_byte_len : UInt32 = 0_u32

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
      extra_file_paths : Hash(String, String) = {} of String => String,
      dvd_udf : Bool? = nil,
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
        pack_extra: pack_extra,
        extra_file_paths: extra_file_paths,
        dvd_udf: dvd_udf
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
      extra_file_paths : Hash(String, String) = {} of String => String,
      dvd_udf : Bool? = nil,
    )
      manifest = DiscManifest.current

      # Merge in-memory `extra_files` and disk-backed `extra_file_paths` into `PayloadSource` map
      dedup_payloads = Hash(String, DiscLayoutPlanner::PayloadSource).new
      seen_ci = Set(String).new
      extra_files.each do |k, v|
        clean_k = k.gsub('\\', '/').lstrip('/')
        if semi = clean_k.index(';')
          clean_k = clean_k[0...semi]
        end
        ci = clean_k.downcase
        next if seen_ci.includes?(ci)
        seen_ci << ci
        dedup_payloads[clean_k] = DiscLayoutPlanner::PayloadSource.from_bytes(v)
      end
      extra_file_paths.each do |k, fpath|
        next unless File.exists?(fpath)
        clean_k = k.gsub('\\', '/').lstrip('/')
        if semi = clean_k.index(';')
          clean_k = clean_k[0...semi]
        end
        ci = clean_k.downcase
        next if seen_ci.includes?(ci)
        seen_ci << ci
        dedup_payloads[clean_k] = DiscLayoutPlanner::PayloadSource.from_file(fpath)
      end

      # Numbered root-level `trackNN.vag` / `trackNN.cas` discovery for legacy / CD-player compatibility
      numbered_cas = dedup_payloads.select { |k, _| File.basename(k) =~ /\Atrack\d+\.cas\z/i }.to_a.sort_by do |k, _|
        (md = File.basename(k).match(/(\d+)/)) ? md[1].to_i : 999
      end
      any_cas = dedup_payloads.select { |k, _| k.downcase.ends_with?(".cas") }.to_a.sort_by do |k, _|
        (md = File.basename(k).match(/(\d+)/)) ? md[1].to_i : 999
      end
      cas_files = !numbered_cas.empty? ? numbered_cas : any_cas

      numbered_vags = dedup_payloads.select { |k, _| !k.includes?('/') && k.downcase.ends_with?(".vag") }.to_a.sort_by do |k, _|
        (md = k.match(/(\d+)/)) ? md[1].to_i : 999
      end

      all_vag_tracks = if !vag_tracks.empty?
                         vag_tracks
                       elsif cas_files.empty?
                         numbered_vags.map { |(_, p)| p.to_bytes }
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
        dedup_payloads.reject! { |k, _| File.basename(k) =~ /\Atrack\d+\.vag\z/i }
        all_vag_tracks = [] of Bytes
        vag_bytes = nil
        audio_tracks = [] of String
      elsif numbered_vags.empty? && !all_vag_tracks.empty? && vag_tracks.size > 0
        all_vag_tracks.each_with_index do |tdata, idx|
          tnum = sprintf("%02d", idx + 1)
          dedup_payloads["TRACK#{tnum}.VAG"] ||= DiscLayoutPlanner::PayloadSource.from_bytes(tdata)
        end
      end

      cio_irx_bytes = (dedup_payloads["CIO.IRX"]? || dedup_payloads["cio.irx"]?).try(&.to_bytes) || CitrineIoIrxBuilder.build
      custom_sirx = (dedup_payloads["S.IRX"]? || dedup_payloads["s.irx"]?).try(&.to_bytes)

      has_cvf = dedup_payloads.any? { |k, _| k.downcase.ends_with?(".cvf") }
      has_sfx_vags = dedup_payloads.any? { |k, _| k.downcase.ends_with?(".vag") && !(File.basename(k) =~ /\Atrack\d+\.vag\z/i) }
      use_streaming = custom_sirx.nil? && (
        !cas_files.empty? ||
        has_cvf ||
        has_sfx_vags ||
        !manifest.zones.empty? ||
        numbered_vags.size > 1 ||
        all_vag_tracks.size > 1 ||
        numbered_vags.any? { |_, d| d.byte_size > 131_072_u64 } ||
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
          next if dedup_payloads.keys.any? { |k| k.downcase == ov_spec.target_name.downcase }
          built_ovl = Citrine::ISO::OverlayBuilder.build(
            ov_spec.id,
            ov_spec.target_name,
            ov_spec.source_path,
            host_syms
          )
          dedup_payloads[ov_spec.target_name] = DiscLayoutPlanner::PayloadSource.from_bytes(built_ovl.bytes)
        end
      end

      system_cnf = "BOOT2 = cdrom0:\\CITRINE.ELF;1\r\nVER = 1.00\r\nVMODE = NTSC\r\n".to_slice

      user_asset_map = dedup_payloads.reject do |k, _|
        up = k.upcase
        ["SYSTEM.CNF", "CITRINE.ELF", "GAME.CBC", "S.IRX", "CIO.IRX", "DISC.TOC"].includes?(up)
      end

      use_pack_unclaimed = pack_extra || !manifest.zones.empty? || !manifest.side_by_side_groups.empty?
      planned_assets, replica_count, replica_bytes = DiscLayoutPlanner.plan_payload_assets(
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

      # Determine whether this image uses Sony PS2 DVD-ROM (ISO9660 + UDF 1.02 Bridge) or compact CD-ROM (ISO9660)
      est_payload_sectors = all_items.reduce(0_u64) { |acc, it| acc + it.sector_count.to_u64 }
      use_dvd_udf = if !dvd_udf.nil?
                      dvd_udf.not_nil!
                    else
                      audio_tracks.empty? && est_payload_sectors > DVD_AUTO_SECTORS.to_u64
                    end

      # Measure exact multi-sector directory sizes
      bfs_dirs.each do |dnode|
        unpadded = compute_directory_unpadded_length(dnode, xa: use_dvd_udf)
        dnode.unpadded_record_len = unpadded
        dnode.byte_length = PakBuilder.sectors_for_bytes(unpadded.to_u64) * SECTOR_SIZE.to_u32
      end

      # Measure exact Path Table byte length & sector count
      pt_byte_size = compute_path_table_byte_size(bfs_dirs)
      pt_sectors = PakBuilder.sectors_for_bytes(pt_byte_size.to_u64)

      sec_l_pt = 18_u32
      sec_l_pt_opt = 0_u32
      sec_m_pt = 18_u32 + pt_sectors
      sec_m_pt_opt = 0_u32
      partition_start_lba = 0_u32
      partition_size = 0_u32
      backup_avdp_lba = 0_u32
      pad_before_backup_avdp = 0
      udf_file_leaves = [] of IsoFileLeaf

      if use_dvd_udf
        sec_l_pt = UdfBridgeBuilder::LBA_PT_START
        sec_l_pt_opt = sec_l_pt + pt_sectors
        sec_m_pt = sec_l_pt_opt + pt_sectors
        sec_m_pt_opt = sec_m_pt + pt_sectors
        dir_cursor = sec_m_pt_opt + pt_sectors

        bfs_dirs.each do |dnode|
          dnode.sector = dir_cursor
          dir_cursor += dnode.byte_length // SECTOR_SIZE.to_u32
        end

        partition_start_lba = dir_cursor
        fid_cursor = partition_start_lba + 2_u32 # 2 sectors for UDF File Set Descriptor + Terminator

        bfs_dirs.each do |dnode|
          child_names = dnode.sorted_children_entries.map do |ch|
            ch.is_a?(IsoDirNode) ? ch.name : ch.sort_key
          end
          dnode.udf_fid_lba = fid_cursor
          dnode.udf_fid_byte_len = UdfBridgeBuilder.calculate_fid_byte_length(child_names)
          fid_cursor += PakBuilder.sectors_for_bytes(dnode.udf_fid_byte_len.to_u64)
        end

        icb_cursor = fid_cursor
        bfs_dirs.each do |dnode|
          dnode.udf_icb_lba = icb_cursor
          dnode.udf_icb_byte_len = UdfBridgeBuilder.compute_icb_byte_length(dnode.udf_fid_byte_len.to_u64)
          icb_cursor += 1_u32
        end

        bfs_dirs.each do |dnode|
          dnode.files.sort_by(&.sort_key).each { |lf| udf_file_leaves << lf }
        end
        udf_file_leaves.each do |lf|
          it = all_items[lf.item_index]
          lf.udf_icb_lba = icb_cursor
          lf.udf_icb_byte_len = UdfBridgeBuilder.compute_icb_byte_length(it.byte_size)
          icb_cursor += 1_u32
        end

        sec_cursor = icb_cursor
        all_items.each_with_index do |item, idx|
          item.start_lba = sec_cursor
          all_items[idx] = item
          sec_cursor += item.sector_count
        end

        raw_after_files = sec_cursor
        total_sectors = UdfBridgeBuilder.align16_u32(raw_after_files + 1_u32)
        backup_avdp_lba = total_sectors - 1_u32
        pad_before_backup_avdp = (backup_avdp_lba - raw_after_files).to_i
        partition_size = backup_avdp_lba - partition_start_lba
      else
        dir_cursor = sec_m_pt + pt_sectors
        bfs_dirs.each do |dnode|
          dnode.sector = dir_cursor
          dir_cursor += dnode.byte_length // SECTOR_SIZE.to_u32
        end

        sec_cursor = dir_cursor
        all_items.each_with_index do |item, idx|
          item.start_lba = sec_cursor
          all_items[idx] = item
          sec_cursor += item.sector_count
        end
        total_sectors = sec_cursor
      end

      # Backfill file LBAs & byte sizes into directory leaves
      bfs_dirs.each do |dnode|
        dnode.files.each do |leaf|
          it = all_items[leaf.item_index]
          leaf.sector = it.start_lba
          leaf.raw_byte_size = it.byte_size
          leaf.size = it.byte_size.clamp(0_u64, UInt32::MAX.to_u64).to_u32
        end
      end

      # Build final `DISC.TOC` (`DTOC`) mapping every `.PAK` entry, replica, and loose file to its exact physical `disc_lba`!
      toc_entries = Array(PakBuilder::DiscTocEntry).new(expected_toc_entries)
      cas_lba_lookup = Hash(String, Tuple(UInt32, UInt32, UInt16, UInt16)).new # norm_path => {audio_lba, bank_count, pitch, cas_flags}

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
              is_cas = pe.data[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01]
              cflags = is_cas ? IO::ByteFormat::LittleEndian.decode(UInt16, pe.data[6, 2]) : 0x0001_u16
              pitch = is_cas ? IO::ByteFormat::LittleEndian.decode(UInt16, pe.data[12, 2]) : 0x075A_u16
              banks = ((pe.data.size - 2048) // 16384).to_u32
              cas_lba_lookup[pe.logical_path] ||= {phys_lba + 1_u32, banks, pitch, cflags}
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
            byte_size: item.byte_size.clamp(0_u64, UInt32::MAX.to_u64).to_u32,
            zone_id: item.zone_id,
            flags: flags,
            asset_kind: kind
          )
          if kind == PakBuilder::KIND_CAS && item.byte_size >= 2048_u64
            hdr = item.payload.read_header(32)
            is_cas = hdr.size >= 16 && hdr[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01]
            cflags = is_cas ? IO::ByteFormat::LittleEndian.decode(UInt16, hdr[6, 2]) : 0x0001_u16
            pitch = is_cas ? IO::ByteFormat::LittleEndian.decode(UInt16, hdr[12, 2]) : 0x075A_u16
            banks = ((item.byte_size - 2048_u64) // 16384_u64).to_u32
            cas_lba_lookup[stripped] ||= {item.start_lba + 1_u32, banks, pitch, cflags}
            cas_lba_lookup[File.basename(stripped)] ||= {item.start_lba + 1_u32, banks, pitch, cflags}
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
          cas_files.each do |(fname, payload)|
            norm_f = PakBuilder.strip_assets_prefix(PakBuilder.normalize_path(fname))
            if found = (cas_lba_lookup[norm_f]? || cas_lba_lookup[File.basename(norm_f)]?)
              track_table << SoundIrxBuilder::TrackInfo.new(found[0], found[1], found[2], found[3])
            else
              hdr = payload.read_header(32)
              is_cas = hdr.size >= 16 && hdr[0, 4] == Bytes[0x43, 0x41, 0x53, 0x01]
              cflags = is_cas ? IO::ByteFormat::LittleEndian.decode(UInt16, hdr[6, 2]) : 0x0001_u16
              pitch_reg = is_cas ? IO::ByteFormat::LittleEndian.decode(UInt16, hdr[12, 2]) : 0x075A_u16
              banks = payload.byte_size > 2048_u64 ? ((payload.byte_size - 2048_u64) // 16384_u64).to_u32 : 0_u32
              track_table << SoundIrxBuilder::TrackInfo.new(0_u32, banks, pitch_reg, cflags)
            end
          end
        else
          numbered_vags.each do |(fname, payload)|
            norm_f = PakBuilder.strip_assets_prefix(PakBuilder.normalize_path(fname))
            found_lba = toc_entries.find { |te| te.logical_path == norm_f }.try(&.disc_lba) || 0_u32
            track_table << SoundIrxBuilder::TrackInfo.new(found_lba, (payload.byte_size // 16384_u64).to_u32, 0x0000_u16, 0x0001_u16)
          end
        end

        final_sirx = SoundIrxBuilder.build_streaming(track_table, startup_vag: startup_vag_asset)
        sirx_item = all_items[sirx_item_idx]
        sirx_item.data = final_sirx
        all_items[sirx_item_idx] = sirx_item
      end

      # Refresh `DISC.TOC` / `S.IRX` sizes in root directory leaves if needed
      root_dir.files.each do |leaf|
        it = all_items[leaf.item_index]
        leaf.raw_byte_size = it.byte_size
        leaf.size = it.byte_size.clamp(0_u64, UInt32::MAX.to_u64).to_u32
        if use_dvd_udf
          leaf.udf_icb_byte_len = UdfBridgeBuilder.compute_icb_byte_length(it.byte_size)
        end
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

      # Write ISO9660 (+ UDF 1.02 Bridge when `use_dvd_udf` is active) image
      FileUtils.mkdir_p(File.dirname(output_path))
      File.open(output_path, "wb") do |io|
        # Sectors 0..15: System Area (32 KB)
        UdfBridgeBuilder.write_zero_sectors(io, 16)

        # Sector 16: ISO9660 Primary Volume Descriptor (PVD)
        pvd_root_len = use_dvd_udf ? root_dir.unpadded_record_len : root_dir.byte_length
        write_pvd(
          io,
          total_sectors,
          pt_byte_size,
          sec_l_pt,
          sec_m_pt,
          root_dir.sector,
          pvd_root_len,
          sec_l_pt_opt: sec_l_pt_opt,
          sec_m_pt_opt: sec_m_pt_opt,
          dvd_mode: use_dvd_udf
        )

        # Sector 17: ISO9660 Volume Descriptor Set Terminator
        write_terminator(io)

        if use_dvd_udf
          # Sectors 18..20: ECMA-167 Extended Area Descriptors (BEA01, NSR02, TEA01)
          UdfBridgeBuilder.write_extended_descriptors(io)
          # Sectors 21..31: Reserved zero sectors (11)
          UdfBridgeBuilder.write_zero_sectors(io, 11)
          # Sectors 32..47: UDF 1.02 Main Volume Descriptor Sequence (16)
          UdfBridgeBuilder.write_udf_vds(io, UdfBridgeBuilder::LBA_UDF_MAIN, partition_start_lba, partition_size)
          # Sectors 48..63: UDF 1.02 Reserve Volume Descriptor Sequence (16)
          UdfBridgeBuilder.write_udf_vds(io, UdfBridgeBuilder::LBA_UDF_RSRV, partition_start_lba, partition_size)
          # Sectors 64..65: UDF Logical Volume Integrity Descriptor + Terminator (2)
          UdfBridgeBuilder.write_lvid(io, partition_size, udf_file_leaves.size.to_u32, bfs_dirs.size.to_u32)
          # Sectors 66..255: Reserved zero sectors (190)
          UdfBridgeBuilder.write_zero_sectors(io, 190)
          # Sector 256: Main Anchor Volume Descriptor Pointer (AVDP)
          UdfBridgeBuilder.write_avdp(io, UdfBridgeBuilder::LBA_ANCHOR)

          # Sectors 257..: 2x Type-L Path Tables + 2x Type-M Path Tables
          write_path_table(io, bfs_dirs, pt_sectors, little_endian: true)
          write_path_table(io, bfs_dirs, pt_sectors, little_endian: true)
          write_path_table(io, bfs_dirs, pt_sectors, little_endian: false)
          write_path_table(io, bfs_dirs, pt_sectors, little_endian: false)

          # Breadth-first Multi-Sector ISO9660 Directory Extents (with 14-byte XA attributes)
          bfs_dirs.each do |dnode|
            write_directory_extent(io, dnode, xa: true)
          end

          # UDF Partition Start: 2-sector File Set Descriptor + Terminator
          UdfBridgeBuilder.write_fsd(io, partition_start_lba, root_dir.udf_icb_lba, root_dir.udf_icb_byte_len)

          # UDF File Identifier Descriptors (FIDs) per BFS directory
          bfs_dirs.each do |dnode|
            parent_node = dnode.parent || dnode
            fchildren = dnode.sorted_children_entries.map do |ch|
              if ch.is_a?(IsoDirNode)
                UdfBridgeBuilder::FidChildSpec.new(ch.name, true, ch.udf_icb_lba, ch.udf_icb_byte_len)
              else
                UdfBridgeBuilder::FidChildSpec.new(ch.sort_key, false, ch.udf_icb_lba, ch.udf_icb_byte_len)
              end
            end
            UdfBridgeBuilder.write_directory_fids(
              io,
              dnode.udf_fid_lba,
              dnode.udf_fid_byte_len,
              partition_start_lba,
              parent_node.udf_icb_lba,
              parent_node.udf_icb_byte_len,
              fchildren
            )
          end

          # UDF Information Control Blocks (ICBs): 1 sector per directory (root uid=0, subdirs/files uid=16+)
          next_uid = 16_u64
          bfs_dirs.each_with_index do |dnode, didx|
            uid = didx == 0 ? 0_u64 : next_uid
            next_uid += 1_u64 if didx > 0
            link_cnt = (dnode.subdirs.size + 1).clamp(1, 65535).to_u16
            UdfBridgeBuilder.write_file_entry_icb(
              io,
              dnode.udf_icb_lba,
              partition_start_lba,
              dnode.udf_fid_lba,
              dnode.udf_fid_byte_len.to_u64,
              is_dir: true,
              file_link_count: link_cnt,
              unique_id: uid
            )
          end
          udf_file_leaves.each do |lf|
            UdfBridgeBuilder.write_file_entry_icb(
              io,
              lf.udf_icb_lba,
              partition_start_lba,
              lf.sector,
              lf.raw_byte_size,
              is_dir: false,
              file_link_count: 1_u16,
              unique_id: next_uid
            )
            next_uid += 1_u64
          end
        else
          # Type-L & Type-M Path Tables
          write_path_table(io, bfs_dirs, pt_sectors, little_endian: true)
          write_path_table(io, bfs_dirs, pt_sectors, little_endian: false)

          # Breadth-first Multi-Sector Directory Extents
          bfs_dirs.each do |dnode|
            write_directory_extent(io, dnode, xa: false)
          end
        end

        # Physical File Extents (streamed in 256 KB chunks directly to disk in exact PlannedItem LBA order!)
        all_items.each do |item|
          written = item.payload.write_to(io)
          if written == 0_u64
            SECTOR_SIZE.times { io.write_byte(0_u8) }
          else
            rem = (written % SECTOR_SIZE.to_u64).to_i
            if rem != 0
              (SECTOR_SIZE - rem).times { io.write_byte(0_u8) }
            end
          end
        end

        if use_dvd_udf
          UdfBridgeBuilder.write_zero_sectors(io, pad_before_backup_avdp) if pad_before_backup_avdp > 0
          UdfBridgeBuilder.write_avdp(io, backup_avdp_lba)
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

    private def record_byte_length(name_len : Int32, xa : Bool = false) : Int32
      33 + name_len + (name_len.even? ? 1 : 0) + (xa ? 14 : 0)
    end

    # Computes exact unpadded ISO9660 directory byte length respecting ECMA-119 §6.8.1.3
    # (no directory record may straddle a 2,048-byte sector boundary).
    private def compute_directory_unpadded_length(dir : IsoDirNode, xa : Bool = false) : UInt32
      total = 0_u32

      advance = ->(rec_len : Int32) {
        off_in_sec = (total % SECTOR_SIZE.to_u32).to_i
        if off_in_sec + rec_len > SECTOR_SIZE
          total += (SECTOR_SIZE - off_in_sec).to_u32
        end
        total += rec_len.to_u32
      }

      advance.call(record_byte_length(1, xa: xa)) # "."
      advance.call(record_byte_length(1, xa: xa)) # ".."
      dir.sorted_children_entries.each do |child|
        id_len = child.is_a?(IsoDirNode) ? child.name.bytesize : child.ident.bytesize
        advance.call(record_byte_length(id_len, xa: xa))
      end

      total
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

    private def write_directory_extent(io : IO, dir : IsoDirNode, xa : Bool = false)
      target_bytes = dir.byte_length.to_i
      buf = IO::Memory.new(target_bytes)

      parent_node = dir.parent || dir
      self_len = xa ? dir.unpadded_record_len : dir.byte_length
      parent_len = xa ? parent_node.unpadded_record_len : parent_node.byte_length
      write_directory_record_aligned(buf, "\0", dir.sector, self_len, is_dir: true, xa: xa)
      write_directory_record_aligned(buf, "\x01", parent_node.sector, parent_len, is_dir: true, xa: xa)

      dir.sorted_children_entries.each do |child|
        if child.is_a?(IsoDirNode)
          ch_len = xa ? child.unpadded_record_len : child.byte_length
          write_directory_record_aligned(buf, child.name, child.sector, ch_len, is_dir: true, xa: xa)
        else
          write_directory_record_aligned(buf, child.ident, child.sector, child.size, is_dir: false, xa: xa)
        end
      end

      while buf.pos < target_bytes
        buf.write_byte(0_u8)
      end
      io.write(buf.to_slice)
    end

    private def write_directory_record_aligned(buf : IO::Memory, name : String, sector : UInt32, size : UInt32, is_dir : Bool, xa : Bool = false)
      rec_len = record_byte_length(name.bytesize, xa: xa)
      off_in_sec = buf.pos % SECTOR_SIZE
      if off_in_sec + rec_len > SECTOR_SIZE
        (SECTOR_SIZE - off_in_sec).times { buf.write_byte(0_u8) }
      end
      write_directory_record(buf, name, sector, size, is_dir, xa: xa)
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
      sec_l_pt_opt : UInt32 = 0_u32,
      sec_m_pt_opt : UInt32 = 0_u32,
      dvd_mode : Bool = false,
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
      pvd.write_bytes(sec_l_pt_opt, IO::ByteFormat::LittleEndian)

      pvd.write_bytes(sec_m_pt, IO::ByteFormat::BigEndian)
      pvd.write_bytes(sec_m_pt_opt, IO::ByteFormat::BigEndian)

      write_directory_record(pvd, "\0", root_sector, root_byte_len, is_dir: true, xa: false)

      pvd.write("CITRINE_VOLUME_SET".ljust(128, ' ').to_slice)
      pvd.write("SOL-VIN CITRINE".ljust(128, ' ').to_slice)
      pvd.write("CITRINE ISO BUILDER".ljust(128, ' ').to_slice)
      app_id = dvd_mode ? "PLAYSTATION" : "CITRINE PLAYSTATION 2 RUNNER"
      pvd.write(app_id.ljust(128, ' ').to_slice)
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

    private def write_directory_record(io : IO, name : String, sector : UInt32, size : UInt32, is_dir : Bool, xa : Bool = false)
      name_bytes = name.to_slice
      rec_len = record_byte_length(name_bytes.size, xa: xa).to_u8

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

      if xa
        14.times { io.write_byte(0_u8) }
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
