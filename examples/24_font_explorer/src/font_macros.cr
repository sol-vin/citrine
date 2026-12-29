# ==============================================================================
# Custom Compile-Time Multi-Format Font Disc Macros for `24_font_explorer`
# ==============================================================================
# Powered by general-purpose `citrine/tools` (`{{ run("tools/pack_fonts.cr", ...) }}`).
# Supports `.ttf`, `.ttc`, `.otf`/`.otc` (`glyf` & PostScript `CFF ` Type 2),
# `.woff` (WOFF 1.0), `.fnt` (Text/XML/Binary BMFont + `.png`/`.bmp`),
# `.bdf` (X11/Adobe BDF), `.hex` (GNU Unifont), `.json` (BitFontMaker2 & row-bitmask),
# and `.png`/`.bmp` grid bitmap font sheets (GB Studio `16x14` + `#FF00FF` variable width, Monogram, CP437).

# Queues a single font file for `CBF1`/`CBF2` baking and disc packing.
macro add_font(font_path, title = "", category = "", license = "", point_size = 0)
  {{ run("tools/pack_fonts.cr", "add_font", font_path, title, category, license, point_size) }}
end

# Recursively scans a directory for supported vector and bitmap fonts and queues them under `category`.
macro add_font_dir(folder_path, category = "")
  {{ run("tools/pack_fonts.cr", "add_dir", folder_path, category) }}
end

# Scans a large font repository root (or `CITRINE_FONT_CATALOG`) and packs fonts within `max_disc_mb`.
macro add_font_collection(root_folder, max_disc_mb = 4320, limit = 0)
  {{ run("tools/pack_fonts.cr", "add_collection", root_folder, max_disc_mb, limit) }}
end

# Bakes all queued fonts into cached `CBF1`/`CBF2` (`PSMT8`) disc assets across sharded `.PAK` zones,
# builds the 3-tier `1:1` pan-Unicode UI chrome fonts, writes `fonts/catalog.bin` (`CFNT` v1),
# and splices `FONT_COUNT`, `CATALOG_BIN_PATH`, and UI font constants into `main.cr`.
macro build_font_disc!
  {{ run("tools/pack_fonts.cr", "finalize") }}
end
