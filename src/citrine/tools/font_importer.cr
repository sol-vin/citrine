require "../importers/font_importer"
require "./context"

module Citrine
  module Tools
    # Compile-time Font Importer for Citrine Tools (`require "citrine/tools"`).
    # Supports `.ttf`, `.ttc` (TrueType Collections), and `.fnt` AngelCode bitmap fonts,
    # including Unicode / CJK corpus harvesting, preset script blocks, multi-font fallback chains,
    # and multi-page `PSMT8` `CBF2` atlas generation.
    module FontImporter
      DEFAULT_UNICODE_PRESETS = [
        :ascii,
        :latin_ext,
        :punctuation,
        :hiragana,
        :katakana,
        :cjk_symbols,
      ]

      # Imports a Unicode-capable `.ttf` or `.ttc` font (with optional fallback font chain and corpus text)
      # into a `.cbf` (`CBF1` / `CBF2`) asset on disk.
      def self.import_unicode(
        primary_font_path : String,
        output_path : String,
        point_size : Int32 = 16,
        fallback_font_paths : Array(String) = [] of String,
        presets : Array(Symbol) = DEFAULT_UNICODE_PRESETS,
        corpus : Enumerable(String) | String = "",
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
        max_page_dim : Int32 = 512,
        face_index : Int32 = 0,
      ) : Importers::BitmapFont
        primary_bytes = File.read(primary_font_path).to_slice
        fallbacks = fallback_font_paths.compact_map do |fp|
          File.file?(fp) ? File.read(fp).to_slice : nil
        end

        corpus_str = if corpus.is_a?(String)
                       corpus
                     else
                       String.build do |io|
                         corpus.each { |s| io << s << '\n' }
                       end
                     end

        font = Importers::FontImporter.import_unicode_ttf(
          primary_bytes,
          point_size: point_size,
          name: File.basename(primary_font_path, File.extname(primary_font_path)),
          presets: presets,
          corpus: corpus_str,
          fallback_fonts: fallbacks,
          pixel_snap: pixel_snap,
          bold: bold,
          contrast_gamma: contrast_gamma,
          max_page_dim: max_page_dim,
          face_index: face_index
        )

        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, font.to_cbf)
        font
      end

      # Standard ASCII `.ttf` / `.fnt` -> `.cbf` importer.
      def self.import(
        font_path : String,
        output_path : String,
        point_size : Int32 = 16,
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
      ) : Importers::BitmapFont
        ext = File.extname(font_path).downcase
        stem = File.basename(font_path, ext)
        font = if ext == ".fnt"
                 Importers::FontImporter.import_fnt(File.read(font_path), stem)
               else
                 Importers::FontImporter.import_ttf(
                   File.read(font_path).to_slice,
                   point_size: point_size,
                   name: stem,
                   pixel_snap: pixel_snap,
                   bold: bold,
                   contrast_gamma: contrast_gamma
                 )
               end
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, font.to_cbf)
        font
      end
    end
  end
end
