require "../importers/font_importer"
require "./context"

module Citrine
  module Tools
    record FallbackFontConfig,
      path : String,
      point_size : Int32 = 0,
      pixel_snap : Bool? = nil,
      y_offset : Int32 = 0,
      face_index : Int32 = 0

    # Compile-time Font Importer for Citrine Tools (`require "citrine/tools"`).
    # Supports `.ttf`, `.ttc`, `.otf` (auto-selecting sibling `TTF(glyf)` when `.otf` is `CFF`-only),
    # and AngelCode `.fnt` (+ `.png`/`.bmp` pages), including per-face native pixel-grid fallback chains,
    # UTF-8 NFC corpus normalization, and multi-page `PSMT8` `CBF2` atlas generation.
    module FontImporter
      DEFAULT_UNICODE_PRESETS = [
        :ascii,
        :latin_ext,
        :punctuation,
        :symbols,
        :hiragana,
        :katakana,
        :cjk_symbols,
      ]

      # Resolves an `.otf` (`CFF`-only) path to a sibling `TTF(glyf)` `.ttf` file when available in the font pack.
      def self.resolve_glyf_font_path(font_path : String, face_index : Int32 = 0) : String
        return font_path unless File.file?(font_path)
        bytes = File.read(font_path).to_slice
        return font_path unless Importers::FontImporter.cff_only?(bytes, face_index)

        dir = File.dirname(File.expand_path(font_path))
        stem = File.basename(font_path, File.extname(font_path))
        candidates = [
          File.join(dir, "#{stem}.ttf"),
          File.expand_path(File.join("..", "#{stem}.ttf"), dir),
          File.expand_path(File.join("..", "TTF", "#{stem}.ttf"), dir),
          File.expand_path(File.join("..", "ttf", "#{stem}.ttf"), dir),
          File.expand_path(File.join("..", "TrueType (.ttf)", "#{stem}.ttf"), dir),
        ]
        if sib = candidates.find { |c| File.file?(c) }
          Context.current.log("[FontImporter] Auto-selected sibling TrueType(glyf) '#{sib}' for CFF-only '#{font_path}'.") rescue nil
          return sib
        end

        Context.current.log("[FontImporter] Warning: '#{font_path}' uses PostScript CFF outlines without a TrueType 'glyf' table.") rescue nil
        font_path
      end

      # Imports a Unicode-capable `.ttf` / `.ttc` / `.otf` font (with optional per-face `fallback_configs`,
      # `fallback_font_paths`, and NFC-normalized corpus text) into a `.cbf` (`CBF1` / `CBF2`) asset on disk.
      def self.import_unicode(
        primary_font_path : String,
        output_path : String,
        point_size : Int32 = 16,
        fallback_font_paths : Array(String) = [] of String,
        fallback_configs : Array(FallbackFontConfig) = [] of FallbackFontConfig,
        presets : Array(Symbol) = DEFAULT_UNICODE_PRESETS,
        corpus : Enumerable(String) | String = "",
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
        max_page_dim : Int32 = 512,
        max_pages : Int32 = 8,
        face_index : Int32 = 0,
        normalize_pixel_metrics : Bool = false,
      ) : Importers::BitmapFont
        eff_primary = resolve_glyf_font_path(primary_font_path, face_index)
        primary_bytes = File.read(eff_primary).to_slice

        specs = [] of Importers::FallbackFontSpec
        fallback_configs.each do |cfg|
          eff_fb = resolve_glyf_font_path(cfg.path, cfg.face_index)
          next unless File.file?(eff_fb)
          specs << Importers::FallbackFontSpec.new(
            bytes: File.read(eff_fb).to_slice,
            point_size: cfg.point_size,
            pixel_snap: cfg.pixel_snap,
            y_offset: cfg.y_offset,
            face_index: cfg.face_index
          )
        end

        fallbacks = fallback_font_paths.compact_map do |fp|
          eff_fb = resolve_glyf_font_path(fp, 0)
          File.file?(eff_fb) ? File.read(eff_fb).to_slice : nil
        end

        corpus_str = if corpus.is_a?(String)
                       corpus
                     else
                       String.build do |io|
                         corpus.each { |s| io << s << '\n' }
                       end
                     end
        norm_corpus = corpus_str.empty? ? "" : (corpus_str.unicode_normalize(:nfc) rescue corpus_str)

        font = Importers::FontImporter.import_unicode_ttf(
          primary_bytes,
          point_size: point_size,
          name: File.basename(eff_primary, File.extname(eff_primary)),
          presets: presets,
          corpus: norm_corpus,
          fallback_fonts: fallbacks,
          fallback_specs: specs,
          pixel_snap: pixel_snap,
          bold: bold,
          contrast_gamma: contrast_gamma,
          max_page_dim: max_page_dim,
          max_pages: max_pages,
          face_index: face_index,
          normalize_pixel_metrics: normalize_pixel_metrics
        )

        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, font.to_cbf)
        font
      end

      # Standard ASCII `.ttf` / `.otf` / `.fnt` -> `.cbf` importer.
      def self.import(
        font_path : String,
        output_path : String,
        point_size : Int32 = 16,
        pixel_snap : Bool = false,
        bold : Bool = false,
        contrast_gamma : Float64 = 0.72,
        normalize_pixel_metrics : Bool = false,
      ) : Importers::BitmapFont
        ext = File.extname(font_path).downcase
        stem = File.basename(font_path, ext)
        font = if ext == ".fnt"
                 Importers::FontImporter.import_fnt_file(font_path, stem)
               else
                 eff_p = resolve_glyf_font_path(font_path, 0)
                 Importers::FontImporter.import_ttf(
                   File.read(eff_p).to_slice,
                   point_size: point_size,
                   name: stem,
                   pixel_snap: pixel_snap,
                   bold: bold,
                   contrast_gamma: contrast_gamma,
                   normalize_pixel_metrics: normalize_pixel_metrics
                 )
               end
        Dir.mkdir_p(File.dirname(output_path))
        File.write(output_path, font.to_cbf)
        font
      end
    end
  end
end
