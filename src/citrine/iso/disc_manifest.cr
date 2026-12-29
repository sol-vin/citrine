module Citrine
  module ISO
    enum TrackType
      Data
      CdAudio
      DvdVideo
    end

    class DiscAsset
      property source_path : String
      property target_name : String
      property track_type : TrackType
      property track_number : Int32?
      property metadata : Hash(String, String)

      def initialize(
        @source_path : String,
        @target_name : String,
        @track_type : TrackType = TrackType::Data,
        @track_number : Int32? = nil,
        @metadata : Hash(String, String) = {} of String => String,
      )
      end
    end

    # Declarative physical disc zone specification for co-located `.PAK` packing,
    # `side_by_side` LBA adjacency, and GTA-style spatial asset duplication (`replicates`).
    class DiscZoneSpec
      property name : String
      property zone_id : UInt16
      property pack_name : String?
      property contiguous : Bool = false
      property overlay_target : String? = nil
      property place_patterns : Array(String) = [] of String
      property replicate_patterns : Array(String) = [] of String
      property stream_patterns : Array(String) = [] of String
      property side_by_side_items : Array(String) = [] of String
      @place_pattern_set : Set(String) = Set(String).new

      def initialize(@name : String, @zone_id : UInt16, @pack_name : String? = nil, @contiguous : Bool = false)
      end

      def add_place_pattern(pattern : String) : Nil
        p = pattern.strip
        return if p.empty?
        key = p.gsub('\\', '/').downcase
        return if @place_pattern_set.includes?(key)
        @place_pattern_set << key
        @place_patterns << p
      end
    end

    record OverlaySpec, id : UInt16, target_name : String, source_path : String

    class DiscManifest
      property assets : Array(DiscAsset) = [] of DiscAsset
      property overlays : Array(OverlaySpec) = [] of OverlaySpec
      property media_type : Symbol = :dvd # :cd (700 MB) or :dvd (4.70 GB)
      property pack_by_default : Bool = true
      property default_pack_name : String = "ASSETS.PAK"
      property require_contiguous_zones : Bool = false
      property zones : Array(DiscZoneSpec) = [] of DiscZoneSpec
      property side_by_side_groups : Array(Array(String)) = [] of Array(String)
      property loose_patterns : Array(String) = [] of String
      @data_asset_index : Hash(String, Int32) = Hash(String, Int32).new
      @indexed_assets_len : Int32 = 0
      @loose_pattern_set : Set(String) = Set(String).new

      # Global singleton manifest for current compilation session
      @@current : DiscManifest? = nil

      def self.current : DiscManifest
        @@current ||= new
      end

      def self.reset!
        @@current = new
      end

      def clear
        @assets.clear
        @overlays.clear
        @zones.clear
        @side_by_side_groups.clear
        @loose_patterns.clear
        @data_asset_index.clear
        @indexed_assets_len = 0
        @loose_pattern_set.clear
        @pack_by_default = true
        @default_pack_name = "ASSETS.PAK"
        @require_contiguous_zones = false
      end

      private def sync_data_asset_index! : Nil
        return if @indexed_assets_len == @assets.size
        @data_asset_index.clear
        @assets.each_with_index do |a, idx|
          if a.track_type == TrackType::Data
            @data_asset_index[a.target_name.gsub('\\', '/').downcase] = idx
          end
        end
        @indexed_assets_len = @assets.size
      end

      def ensure_zone(name : String, pack_name : String? = nil) : DiscZoneSpec
        clean = name.strip.downcase
        if existing = @zones.find { |z| z.name.downcase == clean }
          existing.pack_name = pack_name if pack_name
          return existing
        end
        zid = (@zones.size + 1).to_u16
        default_pak = pack_name || "#{clean.upcase.gsub(/[^A-Z0-9_]/, "_")}.PAK"
        spec = DiscZoneSpec.new(clean, zid, default_pak)
        @zones << spec
        spec
      end

      def zone_id_for(name : String) : UInt16
        clean = name.strip.downcase
        return 0_u16 if clean.empty? || clean == "default" || clean == "boot"
        ensure_zone(clean).zone_id
      end

      def add_side_by_side(items : Array(String))
        cleaned = items.map(&.strip).reject(&.empty?)
        @side_by_side_groups << cleaned if cleaned.size >= 2
      end

      def add_loose_pattern(pattern : String)
        p = pattern.strip
        return if p.empty? || @loose_pattern_set.includes?(p)
        @loose_pattern_set << p
        @loose_patterns << p
      end

      def add_overlay(id : Int32 | UInt16, target_name : String, source_path : String) : OverlaySpec
        uid = id.to_u16
        clean_target = target_name.gsub('\\', '/').lstrip('/')
        spec = OverlaySpec.new(uid, clean_target, source_path)
        if idx = @overlays.index { |o| o.id == uid || o.target_name.downcase == clean_target.downcase }
          @overlays[idx] = spec
        else
          @overlays << spec
        end
        spec
      end

      def has_file?(name : String) : Bool
        sync_data_asset_index!
        norm = name.gsub('\\', '/').downcase
        @data_asset_index.has_key?(norm)
      end

      def add_file(source : String, target : String? = nil, metadata : Hash(String, String) = {} of String => String) : DiscAsset
        sync_data_asset_index!
        tname = target || File.basename(source)
        norm = tname.gsub('\\', '/').downcase
        if (idx = @data_asset_index[norm]?) && idx < @assets.size
          existing = @assets[idx]
          existing.source_path = source
          metadata.each { |k, v| existing.metadata[k] = v }
          return existing
        end
        asset = DiscAsset.new(source, tname, TrackType::Data, metadata: metadata)
        @data_asset_index[norm] = @assets.size
        @assets << asset
        @indexed_assets_len = @assets.size
        asset
      end

      def add_texture(source : String, target : String? = nil, width : Int32 = 128, height : Int32 = 128, clut : Int32 = 8) : DiscAsset
        tname = target || File.basename(source).sub(/\.(png|jpg|jpeg|bmp)$/i, ".cbt")
        meta = {
          "width"  => width.to_s,
          "height" => height.to_s,
          "clut"   => clut.to_s,
          "kind"   => "texture",
        }
        add_file(source, tname, meta)
      end

      def add_video(source : String, target : String? = nil, fps : Int32 = 15, width : Int32 = 320, height : Int32 = 224) : DiscAsset
        tname = target || File.basename(source).sub(/\.(mp4|avi|mov|mkv|webm)$/i, ".cvf")
        meta = {
          "fps"    => fps.to_s,
          "width"  => width.to_s,
          "height" => height.to_s,
          "kind"   => "video",
        }
        add_file(source, tname, meta)
      end

      def add_cd_track(source : String, track_num : Int32? = nil) : DiscAsset
        tname = File.basename(source)
        t_num = track_num || (next_cd_track_number)
        meta = {
          "kind" => "cdda_track",
        }
        asset = DiscAsset.new(source, tname, TrackType::CdAudio, track_number: t_num, metadata: meta)
        @assets << asset
        asset
      end

      def add_dvd_video(source : String, target : String? = nil) : DiscAsset
        tname = target || File.basename(source).sub(/\.(mp4|avi|mov|mkv)$/i, ".m2v")
        meta = {
          "kind" => "dvd_video",
        }
        asset = DiscAsset.new(source, tname, TrackType::DvdVideo, metadata: meta)
        @assets << asset
        asset
      end

      def add_spu2_sound(source : String, target : String? = nil) : DiscAsset
        tname = target || File.basename(source).sub(/\.(wav|ogg|mp3|flac)$/i, ".vag")
        meta = {
          "kind" => "spu2_sound",
        }
        add_file(source, tname, meta)
      end

      def next_cd_track_number : Int32
        cd_tracks = @assets.select { |a| a.track_type == TrackType::CdAudio }
        if cd_tracks.empty?
          2 # Track 1 is always ISO9660 Data
        else
          (cd_tracks.compact_map(&.track_number).max? || 1) + 1
        end
      end

      def data_files : Array(DiscAsset)
        @assets.select { |a| a.track_type == TrackType::Data }
      end

      def cd_audio_tracks : Array(DiscAsset)
        @assets.select { |a| a.track_type == TrackType::CdAudio }.sort_by { |a| a.track_number || 999 }
      end

      def has_cd_audio? : Bool
        @assets.any? { |a| a.track_type == TrackType::CdAudio }
      end
    end
  end
end
