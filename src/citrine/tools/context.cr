require "json"
require "file_utils"

module Citrine
  module Tools
    struct ManifestFileDirective
      include JSON::Serializable

      property source_path : String
      property target_name : String
      property loose : Bool
      property zone : String?
      property metadata : Hash(String, String)

      def initialize(
        @source_path : String,
        @target_name : String,
        @loose : Bool = false,
        @zone : String? = nil,
        @metadata : Hash(String, String) = {} of String => String,
      )
      end
    end

    class ManifestPayload
      include JSON::Serializable

      property media_type : String? = nil
      property pack_by_default : Bool? = nil
      property default_pack_name : String? = nil
      property loose_patterns : Array(String) = [] of String
      property files : Array(ManifestFileDirective) = [] of ManifestFileDirective

      def initialize
      end
    end

    # Execution context for user-written compile-time Citrine tools (`citrine tools`).
    # Automatically bridges generated/cached assets back into the parent `citrine compile` / `citrine iso`
    # `DiscManifest` via `CITRINE_TOOL_MANIFEST` while keeping `STDOUT` clean for Crystal AST emission.
    class Context
      getter project_dir : String
      getter caller_dir : String
      getter caller_file : String?
      getter cache_dir : String
      getter build_session : String
      getter manifest_path : String?
      getter manifest : ManifestPayload
      @file_index_by_target : Hash(String, Int32) = Hash(String, Int32).new
      @loose_pattern_set : Set(String) = Set(String).new
      @defer_save : Bool = false
      @dirty_manifest : Bool = false

      @@current : Context? = nil

      def self.current : Context
        @@current ||= new
      end

      def initialize
        @project_dir = File.expand_path(ENV["CITRINE_PROJECT_DIR"]?.presence || Dir.current)
        raw_cf = ENV["CITRINE_CALLER_FILE"]?.presence
        @caller_file = raw_cf ? File.expand_path(raw_cf) : nil
        @caller_dir = File.expand_path(ENV["CITRINE_CALLER_DIR"]?.presence || (@caller_file ? File.dirname(@caller_file.not_nil!) : @project_dir))
        @cache_dir = File.expand_path(ENV["CITRINE_CACHE_DIR"]?.presence || File.join(@project_dir, ".citrine", "cache"))
        @build_session = ENV["CITRINE_BUILD_SESSION"]?.presence || "standalone"
        @manifest_path = ENV["CITRINE_TOOL_MANIFEST"]?.presence
        @manifest = if (mp = @manifest_path) && File.exists?(mp) && File.size(mp) > 2
                      ManifestPayload.from_json(File.read(mp)) rescue ManifestPayload.new
                    else
                      ManifestPayload.new
                    end
        @manifest.files.each_with_index do |fd, idx|
          @file_index_by_target[fd.target_name.downcase] = idx
        end
        @manifest.loose_patterns.each { |lp| @loose_pattern_set << lp }
        Dir.mkdir_p(@cache_dir)
      end

      def log(msg : String) : Nil
        STDERR.puts(msg)
        STDERR.flush
      end

      def resolve_path(path : String) : String
        p = path.strip
        return p if Path[p].absolute?
        cand_proj = File.expand_path(p, @project_dir)
        return cand_proj if File.exists?(cand_proj) || Dir.exists?(cand_proj)
        cand_caller = File.expand_path(p, @caller_dir)
        return cand_caller if File.exists?(cand_caller) || Dir.exists?(cand_caller)
        cand_proj
      end

      def cache_path(rel : String) : String
        full = File.join(@cache_dir, rel)
        Dir.mkdir_p(File.dirname(full))
        full
      end

      # Incremental file caching helper: runs `producer` only if `out_abs` does not exist
      # or any file in `inputs` / `config_tag` has changed since the last stamp.
      def cached_artifact(
        rel_cache_path : String,
        inputs : Array(String) = [] of String,
        config_tag : String = "",
        &producer : String -> Nil
      ) : String
        out_abs = cache_path(rel_cache_path)
        stamp_abs = "#{out_abs}.stamp"
        sig = compute_inputs_signature(inputs, config_tag)

        if File.exists?(out_abs) && File.size(out_abs) > 0 && File.exists?(stamp_abs)
          old_sig = File.read(stamp_abs).strip rescue ""
          return out_abs if old_sig == sig
        end

        Dir.mkdir_p(File.dirname(out_abs))
        producer.call(out_abs)
        File.write(stamp_abs, sig) if File.exists?(out_abs)
        out_abs
      end

      def set_media(kind : Symbol | String) : Nil
        @manifest.media_type = kind.to_s.downcase
        save_manifest!
      end

      def set_pack_by_default(enabled : Bool, default_pack : String? = nil) : Nil
        @manifest.pack_by_default = enabled
        @manifest.default_pack_name = default_pack if default_pack
        save_manifest!
      end

      def add_loose_pattern(pattern : String) : Nil
        unless @loose_pattern_set.includes?(pattern)
          @loose_pattern_set << pattern
          @manifest.loose_patterns << pattern
          save_manifest!
        end
      end

      # Defers synchronous JSON manifest disk flushes until the end of the block (O(N) for thousands of assets).
      def batch_emit(&block : -> Nil) : Nil
        prev_defer = @defer_save
        @defer_save = true
        begin
          block.call
        ensure
          @defer_save = prev_defer
          flush_manifest! if !@defer_save && @dirty_manifest
        end
      end

      # Registers a disk file to be placed on the compiled PlayStation 2 ISO / `.PAK`.
      def emit_disc_file(
        source_path : String,
        target_name : String? = nil,
        loose : Bool = false,
        zone : String? = nil,
        metadata : Hash(String, String) = {} of String => String,
      ) : String
        abs_src = File.expand_path(source_path, @project_dir)
        tgt = (target_name || File.basename(abs_src)).gsub('\\', '/').lstrip('/')
        key = tgt.downcase
        directive = ManifestFileDirective.new(abs_src, tgt, loose, zone, metadata)
        if idx = @file_index_by_target[key]?
          @manifest.files[idx] = directive
        else
          @file_index_by_target[key] = @manifest.files.size
          @manifest.files << directive
        end
        save_manifest!
        tgt
      end

      def save_manifest! : Nil
        if @defer_save
          @dirty_manifest = true
          return
        end
        flush_manifest!
      end

      def flush_manifest! : Nil
        @dirty_manifest = false
        if mp = @manifest_path
          Dir.mkdir_p(File.dirname(mp))
          File.write(mp, @manifest.to_json)
        end
      end

      private def compute_inputs_signature(inputs : Array(String), config_tag : String) : String
        h = 0xCBF29CE484222325_u64
        mix = ->(s : String) {
          s.each_byte do |b|
            h = (h ^ b.to_u64) &* 0x100000001B3_u64
          end
        }
        mix.call(config_tag)
        inputs.each do |inp|
          mix.call("|")
          mix.call(inp)
          if File.exists?(inp)
            info = File.info(inp)
            mix.call(":#{info.size}:#{info.modification_time.to_unix_ms}")
          else
            mix.call(":missing")
          end
        end
        h.to_s(16).rjust(16, '0')
      end
    end
  end
end
