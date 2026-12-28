# Citrine Compile-Time Tools & Unified Asset Importer SDK (`require "citrine/tools"`)
#
# Write project-specific compile-time tools in Crystal that run during `citrine compile`,
# `citrine iso`, or `citrine run` (via `{{ run("tools/my_tool.cr", ...) }}` or `Citrine.run_tool`),
# or standalone via `citrine tool run tools/my_tool.cr`.

require "./tools/context"
require "./tools/font_importer"
require "./tools/music_importer"
require "./tools/texture_importer"
require "./tools/model_importer"
require "./tools/video_importer"

module Citrine
  module Tools
    def self.context : Context
      Context.current
    end

    def self.project_dir : String
      Context.current.project_dir
    end

    def self.cache_dir : String
      Context.current.cache_dir
    end

    def self.cache_path(rel : String) : String
      Context.current.cache_path(rel)
    end

    def self.add_loose_pattern(pattern : String) : Nil
      Context.current.add_loose_pattern(pattern)
    end

    def self.build_session : String
      Context.current.build_session
    end

    def self.log(msg : String) : Nil
      Context.current.log(msg)
    end

    def self.resolve_path(path : String) : String
      Context.current.resolve_path(path)
    end

    def self.cached_artifact(
      rel_cache_path : String,
      inputs : Array(String) = [] of String,
      config_tag : String = "",
      &producer : String -> Nil
    ) : String
      Context.current.cached_artifact(rel_cache_path, inputs, config_tag, &producer)
    end

    def self.emit_disc_file(
      source_path : String,
      target_name : String? = nil,
      loose : Bool = false,
      zone : String? = nil,
      metadata : Hash(String, String) = {} of String => String,
    ) : String
      Context.current.emit_disc_file(source_path, target_name, loose, zone, metadata)
    end

    def self.set_media(kind : Symbol | String) : Nil
      Context.current.set_media(kind)
    end
  end
end
