require "citrine"
require "./src/font_macros"
require "./src/catalog"

# ==============================================================================
# Advanced 04 — Pan-Unicode & Bitmap Font Explorer (`examples/advanced/04_pan_unicode_font_explorer`)
# ==============================================================================
# Streams hundreds of vector, pixel-grid, bitmap, and pan-Unicode fonts on demand
# from sharded `CPA1` `.PAK` zones on DVD/CD into PlayStation 2 GS `PSMT8` VRAM!
#
# Supported Font Formats:
#   - TrueType `.ttf` & `.ttc` (`glyf` outlines, native `1:1` pixel-grid auto-detect)
#   - OpenType `.otf` & `.otc` (`glyf` AND PostScript `CFF ` Type 2 cubic-Bézier outlines)
#   - Web Open Font Format `.woff` (WOFF 1.0 zlib-compressed SFNT)
#   - AngelCode BMFont `.fnt` (Text, XML, Binary v3 + `.png`/`.bmp` pages)
#   - Adobe / X11 `.bdf` & GNU Unifont `.hex` bitmap fonts
#   - BitFontMaker2 & Row-Bitmask `.json` bitmap fonts
#   - Grid Tile-Sheet `.png` / `.bmp` bitmap fonts (GB Studio `16x14` + `#FF00FF` var-width, Monogram, CP437)
#
# To pack your entire Game Dev font archive onto a single PS2 DVD ISO:
#   $env:CITRINE_FONT_CATALOG = "F:/Game Dev/asset_catalog.json"
#   .\bin\citrine.exe iso examples/advanced/04_pan_unicode_font_explorer/main.cr -o build/font_explorer_gamedev.iso
# ==============================================================================

# Default self-contained repo showcase (10 permissive CC0 / OFL-1.1 fonts across 8 formats & scripts)
add_font "fonts_src/monogram-bitfontmaker.json", "Monogram Extended", "Bitmap JSON Fonts", "CC0-1.0"
add_font "fonts_src/AvenuePixel-Regular.otf", "Avenue Pixel", "PostScript CFF (.otf)", "OFL-1.1"
add_font "fonts_src/Abstractus.woff", "Abstractus", "WOFF 1.0 WebFonts", "OFL-1.1"
add_font "fonts_src/BadComic-Regular.ttf", "Bad Comic", "Scalable Vector (.ttf)", "OFL-1.1"
add_font "fonts_src/citrine_arcade_7px.fnt", "Citrine Arcade 7px", "AngelCode BMFont (.fnt)", "CC0-1.0"
add_font "fonts_src/citrine_term_6x10.bdf", "Citrine Terminal 6x10", "X11 BDF Bitmap (.bdf)", "CC0-1.0"
add_font "fonts_src/dot_gothic_8x8-mono.png", "Dot Gothic 8x8 DMG", "GB Studio Grid (.png)", "OFL-1.1"
add_font "../01_optical_music_player/assets/fonts/m3x6.ttf", "m3x6 Ultra-Micro", "Pan-Unicode Pixel (.ttf)", "CC0-1.0"
add_font "../01_optical_music_player/assets/fonts/BoutiqueBitmap9x9.ttf", "BoutiqueBitmap 9x9 CJK", "Pan-Unicode CJK (.ttf)", "OFL-1.1"
add_font "../01_optical_music_player/assets/fonts/VonwaonBitmap-16px.ttf", "VonwaonBitmap 16px CJK", "Pan-Unicode CJK (.ttf)", "CC0-1.0"

build_font_disc!

VIEW_SPECIMEN = 0
VIEW_UNICODE  = 1
VIEW_CHARMAP  = 2
VIEW_ATLAS    = 3

FILTER_AUTO     = 0
FILTER_NEAREST  = 1
FILTER_BILINEAR = 2

def hex_nibble_ascii(d : Int32) : UInt8
  d < 10 ? (48 + d).to_u8 : (55 + d).to_u8
end

def format_hex4(val : Int32) : String
  v = val & 0xFFFF
  buf = Bytes.new(7)
  buf[0] = 85_u8 # 'U'
  buf[1] = 43_u8 # '+'
  buf[2] = hex_nibble_ascii((v >> 12) & 15)
  buf[3] = hex_nibble_ascii((v >> 8) & 15)
  buf[4] = hex_nibble_ascii((v >> 4) & 15)
  buf[5] = hex_nibble_ascii(v & 15)
  buf[6] = 0_u8
  res = String.new(buf.to_unsafe, 6)
  GC.free(buf.to_unsafe.as(Void*))
  res
end

def utf8_single_char(cp : Int32) : String
  buf = Bytes.new(5)
  if cp < 0x80
    buf[0] = cp.to_u8
    buf[1] = 0_u8
    String.new(buf.to_unsafe, 1)
  elsif cp < 0x800
    buf[0] = (0xC0 | (cp >> 6)).to_u8
    buf[1] = (0x80 | (cp & 0x3F)).to_u8
    buf[2] = 0_u8
    String.new(buf.to_unsafe, 2)
  elsif cp < 0x10000
    buf[0] = (0xE0 | (cp >> 12)).to_u8
    buf[1] = (0x80 | ((cp >> 6) & 0x3F)).to_u8
    buf[2] = (0x80 | (cp & 0x3F)).to_u8
    buf[3] = 0_u8
    String.new(buf.to_unsafe, 3)
  else
    buf[0] = (0xF0 | (cp >> 18)).to_u8
    buf[1] = (0x80 | ((cp >> 12) & 0x3F)).to_u8
    buf[2] = (0x80 | ((cp >> 6) & 0x3F)).to_u8
    buf[3] = (0x80 | (cp & 0x3F)).to_u8
    buf[4] = 0_u8
    String.new(buf.to_unsafe, 4)
  end
end

def build_cjk_hangul_sample_table : Array(Int32)
  arr = Array(Int32).new(112, 0x3042)
  sample_str = "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほアイウエオカキクケコサシスセソタチツテトナニヌネノ" \
               "色匂散我世誰常有奥山今越浅夢酔東京幻想冒険魔法装備宝箱風車月光星空銀河剣士記録設定文字書体日本語漢字" \
               "다람쥐헌쳇바퀴에타고파한글픽셀모험시작설정★☆♪♫▲▼■●┌─┐│└┘█"
  idx = 0
  n = sample_str.bytesize
  bi = 0
  while bi < n && idx < 112
    b0 = sample_str.byte_at(bi).to_i32
    cp = 0x3042
    step = 1
    if b0 < 0x80
      cp = b0
      step = 1
    elsif (b0 & 0xE0) == 0xC0 && bi + 1 < n
      cp = ((b0 & 0x1F) << 6) | (sample_str.byte_at(bi + 1).to_i32 & 0x3F)
      step = 2
    elsif (b0 & 0xF0) == 0xE0 && bi + 2 < n
      cp = ((b0 & 0x0F) << 12) | ((sample_str.byte_at(bi + 1).to_i32 & 0x3F) << 6) | (sample_str.byte_at(bi + 2).to_i32 & 0x3F)
      step = 3
    end
    arr[idx] = cp
    idx += 1
    bi += step
  end
  arr
end

def charmap_codepoint_for(block_id : Int32, cell_idx : Int32, cjk_table : Array(Int32)) : Int32
  case block_id
  when 0 # ASCII Printable & Box basics
    cp = 32 + cell_idx
    cp <= 126 ? cp : (0x00A1 + (cp - 127))
  when 1 # Latin-1 & European Accents
    0x00A1 + cell_idx
  when 2 # Cyrillic
    0x0410 + cell_idx
  when 3 # Greek & Mathematical/UI Symbols
    cell_idx < 64 ? (0x0391 + cell_idx) : (0x2190 + (cell_idx - 64))
  when 4 # Japanese Hiragana & Katakana
    cell_idx < 56 ? (0x3041 + cell_idx) : (0x30A1 + (cell_idx - 56))
  else # Curated CJK Kanji, Hangul & Retro Glyphs
    cjk_table[cell_idx.clamp(0, 111)]
  end
end

def charmap_block_title(block_id : Int32) : String
  case block_id
  when 0 then "BLOCK 1/6: ASCII PRINTABLE (U+0020..U+007E)"
  when 1 then "BLOCK 2/6: LATIN-EXT & EUROPEAN (U+00A1..U+0110)"
  when 2 then "BLOCK 3/6: CYRILLIC ALPHABET (U+0410..U+047F)"
  when 3 then "BLOCK 4/6: GREEK & ARROWS (U+0391..U+03D0)"
  when 4 then "BLOCK 5/6: JAPANESE HIRAGANA & KATAKANA"
  else        "BLOCK 6/6: CJK KANJI, KOREAN HANGUL & SYMBOLS"
  end
end

def draw_panel_box(x : Int32, y : Int32, w : Int32, h : Int32, bg : Color, border : Color) : Nil
  Citrine.draw_rectangle(x, y, w, h, bg)
  Citrine.draw_rectangle(x, y, w, 1, border)
  Citrine.draw_rectangle(x, y + h - 1, w, 1, border)
  Citrine.draw_rectangle(x, y, 1, h, border)
  Citrine.draw_rectangle(x + w - 1, y, 1, h, border)
end

def draw_badge_pill(font : Font, text : String, x : Int32, y : Int32, bg : Color, fg : Color, pad_x : Int32 = 5, h : Int32 = 14) : Int32
  tw = font.measure(text, font.size)
  pw = tw + pad_x * 2
  Citrine.draw_rectangle(x, y, pw, h, bg)
  ty = y + (h - font.line_height) // 2
  font.draw(text, x + pad_x, ty, font.size, fg)
  pw
end

def effective_nearest_for(entry : FontCatalogEntry, filter_mode : Int32) : Bool
  if filter_mode == 1
    true
  elsif filter_mode == 2
    false
  else
    entry.pixel_or_bitmap?
  end
end

# ------------------------------------------------------------------------------
# Top-Level PS2 Font Explorer Runtime Loop (`640 x 448` Progressive Scan)
# ------------------------------------------------------------------------------
Citrine.init_window(640, 448, "Citrine PS2 Typeface & Unicode Font Explorer")
Citrine.set_target_fps(60)
Citrine.set_video_mode(Citrine::VideoMode::EDTV_480P)

ui_micro = Font.load(UI_MICRO_FONT_PATH, true)
ui_font = Font.load(UI_FONT_PATH, true)
ui_title = Font.load(UI_TITLE_FONT_PATH, true)

catalog = FontCatalog.load(CATALOG_BIN_PATH)
total_fonts = catalog.font_count
cjk_sample_table = build_cjk_hangul_sample_table

format_cycle = ["TTF", "OTF-CFF", "OTF", "WOFF", "FNT", "BDF", "JSON", "PNG", "TTC"]
fmt_cycle_idx = 0

cur_idx = 0
cur_entry = catalog.entry_at(0)
filter_mode = FILTER_AUTO
cur_nearest = effective_nearest_for(cur_entry, filter_mode)
specimen_font = Font.load(cur_entry.cbf_path, cur_nearest)

view_mode = VIEW_SPECIMEN
show_guides = true

# Charmap state
cmap_block = 0
cmap_cursor = 33 # 'A' (32 + 33 = 65)
cmap_hold_timer = 0

# Atlas preview state
cur_atlas_page = 0
atlas_zoom_1to1 = false

# Catalog drawer state
drawer_open = false
drawer_cursor = 0
drawer_hold_timer = 0

# Automated Hands-Free Soak Tour state
soak_active = SOAK_TOUR_DEFAULT
soak_timer = 0
soak_streamed_count = 1

switch_font = ->(next_idx : Int32, force_reload : Bool) {
  wrapped = (next_idx % total_fonts + total_fonts) % total_fonts
  if wrapped != cur_idx || force_reload
    next_ent = catalog.entry_at(wrapped)
    want_near = effective_nearest_for(next_ent, filter_mode)
    specimen_font.unload
    GC.collect
    specimen_font = Font.load(next_ent.cbf_path, want_near)
    cur_idx = wrapped
    cur_entry = next_ent
    cur_nearest = want_near
    cur_atlas_page = 0
    soak_streamed_count += 1

    # Auto-pick an interesting Unicode block in Charmap if switching while in Charmap
    if next_ent.has_cjk? || next_ent.has_hangul?
      cmap_block = 5 if view_mode == VIEW_CHARMAP && cmap_block == 0
    elsif next_ent.has_cyrillic?
      cmap_block = 2 if view_mode == VIEW_CHARMAP && cmap_block == 0
    end
  end
}

p1 = Citrine.player(0)
frame_num = 0

# Reusable static theme palette colors (zero per-frame struct churn)
col_bg = Color.new(11_u8, 14_u8, 22_u8, 255_u8)
col_header = Color.new(17_u8, 22_u8, 34_u8, 255_u8)
col_card = Color.new(18_u8, 23_u8, 36_u8, 255_u8)
col_card_alt = Color.new(14_u8, 18_u8, 29_u8, 255_u8)
col_border = Color.new(40_u8, 52_u8, 78_u8, 255_u8)
col_footer = Color.new(14_u8, 18_u8, 28_u8, 255_u8)
col_white = Color.new(244_u8, 247_u8, 255_u8, 255_u8)
col_bright = Color.new(220_u8, 228_u8, 245_u8, 255_u8)
col_muted = Color.new(132_u8, 148_u8, 178_u8, 255_u8)
col_dim = Color.new(74_u8, 86_u8, 112_u8, 255_u8)
col_dark_txt = Color.new(12_u8, 16_u8, 24_u8, 255_u8)
col_guide_base = Color.new(255_u8, 168_u8, 64_u8, 90_u8)
col_guide_top = Color.new(64_u8, 200_u8, 255_u8, 65_u8)
col_emerald = Color.new(56_u8, 224_u8, 148_u8, 255_u8)
col_emerald_bg = Color.new(20_u8, 64_u8, 48_u8, 255_u8)
col_amber = Color.new(255_u8, 196_u8, 72_u8, 255_u8)
col_cyan = Color.new(82_u8, 212_u8, 255_u8, 255_u8)
col_overlay = Color.new(7_u8, 10_u8, 17_u8, 238_u8)
col_checker_a = Color.new(20_u8, 25_u8, 38_u8, 255_u8)
col_checker_b = Color.new(28_u8, 35_u8, 52_u8, 255_u8)

Citrine.debug_puts("[24_FONT_EXPLORER] Booted with #{total_fonts} fonts across #{catalog.pack_count} packs (#{catalog.unicode_font_count} Unicode).")

while Citrine.window_open?
  frame_num += 1

  # -------------------------------------------------------------------------
  # Input Handling
  # -------------------------------------------------------------------------
  if p1.button_down?(Button::Select) && p1.button_pressed?(Button::Cross)
    soak_active = !soak_active
    soak_timer = 0
    drawer_open = false if soak_active
  elsif p1.button_pressed?(Button::Triangle)
    soak_active = false
    drawer_open = !drawer_open
    drawer_cursor = cur_idx if drawer_open
  elsif drawer_open
    # Catalog Drawer Navigation
    move_dir = 0
    if p1.button_pressed?(Button::Up)
      move_dir = -1
      drawer_hold_timer = 0
    elsif p1.button_pressed?(Button::Down)
      move_dir = 1
      drawer_hold_timer = 0
    elsif p1.button_down?(Button::Up)
      drawer_hold_timer += 1
      move_dir = -1 if drawer_hold_timer > 16 && (drawer_hold_timer & 1) == 0
    elsif p1.button_down?(Button::Down)
      drawer_hold_timer += 1
      move_dir = 1 if drawer_hold_timer > 16 && (drawer_hold_timer & 1) == 0
    else
      drawer_hold_timer = 0
    end

    if move_dir != 0
      drawer_cursor = (drawer_cursor + move_dir + total_fonts) % total_fonts
    elsif p1.button_pressed?(Button::L1)
      drawer_cursor = (drawer_cursor - 9 + total_fonts) % total_fonts
    elsif p1.button_pressed?(Button::R1)
      drawer_cursor = (drawer_cursor + 9) % total_fonts
    elsif p1.button_pressed?(Button::L2)
      drawer_cursor = catalog.jump_pack(drawer_cursor, -1)
    elsif p1.button_pressed?(Button::R2)
      drawer_cursor = catalog.jump_pack(drawer_cursor, 1)
    elsif p1.button_pressed?(Button::Square)
      # Jump to next font with next format in format_cycle
      tries = 0
      while tries < format_cycle.size
        want_fmt = format_cycle[fmt_cycle_idx]
        fmt_cycle_idx = (fmt_cycle_idx + 1) % format_cycle.size
        cand = catalog.next_with_format(drawer_cursor, want_fmt)
        if cand != drawer_cursor || catalog.entry_at(cand).format_tag == want_fmt
          drawer_cursor = cand
          break
        end
        tries += 1
      end
    elsif p1.button_pressed?(Button::Start)
      # Jump to next multilingual Unicode/CJK/Cyrillic font
      drawer_cursor = catalog.next_with_flag(drawer_cursor, 0x03F0, 1)
    elsif p1.button_pressed?(Button::Cross)
      switch_font.call(drawer_cursor, false)
      drawer_open = false
    elsif p1.button_pressed?(Button::Circle)
      drawer_open = false
    end
  else
    # Main Inspector Controls
    if p1.button_pressed?(Button::L1)
      soak_active = false
      switch_font.call(cur_idx - 1, false)
    elsif p1.button_pressed?(Button::R1)
      soak_active = false
      switch_font.call(cur_idx + 1, false)
    elsif p1.button_pressed?(Button::Square)
      soak_active = false
      view_mode = (view_mode + 1) & 3
    elsif p1.button_pressed?(Button::Circle)
      soak_active = false
      filter_mode = (filter_mode + 1) % 3
      switch_font.call(cur_idx, true)
    elsif p1.button_pressed?(Button::Start)
      show_guides = !show_guides
    elsif p1.button_pressed?(Button::Cross)
      soak_active = false
      # Jump to next multilingual Unicode / CJK / Bitmap showcase font
      nxt_u = catalog.next_with_flag(cur_idx, 0x03E2, 1)
      switch_font.call(nxt_u != cur_idx ? nxt_u : (cur_idx + 1), false)
    end

    if view_mode == VIEW_CHARMAP
      if p1.button_pressed?(Button::L2)
        cmap_block = (cmap_block + 5) % 6
      elsif p1.button_pressed?(Button::R2)
        cmap_block = (cmap_block + 1) % 6
      end

      cm_dx = 0
      cm_dy = 0
      if p1.button_pressed?(Button::Left)
        cm_dx = -1; cmap_hold_timer = 0
      elsif p1.button_pressed?(Button::Right)
        cm_dx = 1; cmap_hold_timer = 0
      elsif p1.button_pressed?(Button::Up)
        cm_dy = -1; cmap_hold_timer = 0
      elsif p1.button_pressed?(Button::Down)
        cm_dy = 1; cmap_hold_timer = 0
      elsif p1.button_down?(Button::Left) || p1.button_down?(Button::Right) || p1.button_down?(Button::Up) || p1.button_down?(Button::Down)
        cmap_hold_timer += 1
        if cmap_hold_timer > 14 && (cmap_hold_timer & 3) == 0
          cm_dx = -1 if p1.button_down?(Button::Left)
          cm_dx = 1 if p1.button_down?(Button::Right)
          cm_dy = -1 if p1.button_down?(Button::Up)
          cm_dy = 1 if p1.button_down?(Button::Down)
        end
      else
        cmap_hold_timer = 0
      end

      if cm_dx != 0 || cm_dy != 0
        col_c = (cmap_cursor & 15)
        row_c = (cmap_cursor >> 4)
        col_c = (col_c + cm_dx + 16) & 15
        row_c = (row_c + cm_dy + 7) % 7
        cmap_cursor = (row_c << 4) + col_c
      end
    elsif view_mode == VIEW_ATLAS
      if p1.button_pressed?(Button::Left) && specimen_font.page_count > 1
        cur_atlas_page = (cur_atlas_page - 1 + specimen_font.page_count) % specimen_font.page_count
      elsif p1.button_pressed?(Button::Right) && specimen_font.page_count > 1
        cur_atlas_page = (cur_atlas_page + 1) % specimen_font.page_count
      elsif p1.button_pressed?(Button::Up) || p1.button_pressed?(Button::Down)
        atlas_zoom_1to1 = !atlas_zoom_1to1
      elsif p1.button_pressed?(Button::L2)
        switch_font.call(catalog.jump_pack(cur_idx, -1), false)
      elsif p1.button_pressed?(Button::R2)
        switch_font.call(catalog.jump_pack(cur_idx, 1), false)
      end
    else
      if p1.button_pressed?(Button::L2)
        soak_active = false
        switch_font.call(catalog.jump_pack(cur_idx, -1), false)
      elsif p1.button_pressed?(Button::R2)
        soak_active = false
        switch_font.call(catalog.jump_pack(cur_idx, 1), false)
      end
    end
  end

  # Automated Hands-Free Soak Tour (steps fonts + rotates views periodically)
  if soak_active
    soak_timer += 1
    if soak_timer >= 24
      soak_timer = 0
      step_stride = total_fonts > 80 ? 7 : 1
      switch_font.call(cur_idx + step_stride, false)
      if (soak_streamed_count & 3) == 0
        view_mode = (view_mode + 1) & 3
      end
    end
  end

  # -------------------------------------------------------------------------
  # Rendering (640 x 448 Progressive Scan)
  # -------------------------------------------------------------------------
  acc_col = Color.new(cur_entry.acc_r.to_u8, cur_entry.acc_g.to_u8, cur_entry.acc_b.to_u8, 255_u8)
  acc_dim = Color.new((cur_entry.acc_r // 3).to_u8, (cur_entry.acc_g // 3).to_u8, (cur_entry.acc_b // 3).to_u8, 255_u8)
  free_vram_blks = Citrine.texture_query(0, 7)
  free_vram_kb = (free_vram_blks + 3) >> 2

  Citrine.begin_drawing
  Citrine.clear_background(col_bg)
  Citrine.set_blend_mode(Citrine::BlendMode::Alpha)

  # 1. Top Studio Header Bar (y = 0..42)
  Citrine.draw_rectangle(0, 0, 640, 42, col_header)
  Citrine.draw_rectangle(0, 0, 640, 2, acc_col)
  Citrine.draw_rectangle(0, 41, 640, 1, col_border)

  badge_w = draw_badge_pill(ui_font, cur_entry.format_tag, 12, 7, acc_col, col_dark_txt, 6, 14)
  ui_title.draw_ellipsis(cur_entry.title, 18 + badge_w, 5, 390 - badge_w, ui_title.size, col_white)
  ui_font.draw_ellipsis(cur_entry.subtitle_label, 12, 25, 415, ui_font.size, col_muted)

  # Top-Right Telemetry & Counter Cluster
  pack_num = catalog.pack_number_for(cur_idx)
  counter_str = "#{cur_entry.num_label} / #{catalog.count_label}  •  PACK #{pack_num}/#{catalog.pack_count}"
  ui_font.draw_right(counter_str, 628, 7, ui_font.size, acc_col)

  filt_str = if filter_mode == FILTER_AUTO
               cur_nearest ? "AUTO: NEAREST 1:1" : "AUTO: BILINEAR AA"
             elsif filter_mode == FILTER_NEAREST
               "FORCE: NEAREST 1:1"
             else
               "FORCE: BILINEAR AA"
             end
  vram_str = soak_active ? "SOAK ##{soak_streamed_count} • #{free_vram_kb}KB FREE" : "#{filt_str} • #{free_vram_kb}KB FREE"
  ui_micro.draw_right(vram_str, 628, 26, ui_micro.size, soak_active ? col_emerald : col_cyan)

  # 2. 4-Tab Inspector Navigation Bar (y = 43..63)
  Citrine.draw_rectangle(0, 43, 640, 20, col_card_alt)
  Citrine.draw_rectangle(0, 62, 640, 1, col_border)

  tab_x = 12
  4.times do |ti|
    t_lbl = case ti
            when 0 then "1 SPECIMEN"
            when 1 then "2 UNICODE"
            when 2 then "3 CHARMAP"
            else        "4 GS ATLAS"
            end
    active = (view_mode == ti)
    tw = ui_micro.measure(t_lbl, ui_micro.size) + 14
    if active
      Citrine.draw_rectangle(tab_x, 45, tw, 16, acc_dim)
      Citrine.draw_rectangle(tab_x, 60, tw, 2, acc_col)
      ui_micro.draw(t_lbl, tab_x + 7, 48, ui_micro.size, col_white)
    else
      ui_micro.draw(t_lbl, tab_x + 7, 48, ui_micro.size, col_muted)
    end
    tab_x += tw + 4
  end

  ui_micro.draw_right(cur_entry.metrics_label, 628, 48, ui_micro.size, col_muted)

  # 3. Main Inspector Stage (y = 67..416)
  f_sz = specimen_font.size > 0 ? specimen_font.size : cur_entry.baked_size
  f_sz = 16 if f_sz <= 0

  if view_mode == VIEW_SPECIMEN
    # Compute clean 1x / 2x / 3x display sizes clamped so large 20px vector fonts never overflow cards!
    sz_1x = f_sz.clamp(6, 24)
    sz_2x = if f_sz <= 10
              f_sz * 2
            elsif f_sz <= 16
              f_sz * 2
            else
              28
            end
    sz_3x = if f_sz <= 10
              f_sz * 3
            elsif f_sz <= 14
              f_sz * 3
            else
              38
            end

    # Card 1: 1x Native Hardware Pixel Resolution (y = 68..164)
    draw_panel_box(12, 68, 616, 94, col_card, col_border)
    Citrine.draw_rectangle(12, 68, 3, 94, acc_col)
    ui_micro.draw("1X NATIVE SCALE (#{sz_1x}PX)  •  #{cur_entry.kind_label}", 22, 73, ui_micro.size, acc_col)
    ui_micro.draw_right(cur_entry.scripts_label, 620, 73, ui_micro.size, col_emerald)

    y_line1 = 90
    lh_1x = specimen_font.scaled_line_height(sz_1x).clamp(sz_1x, 30)
    y_line2 = y_line1 + lh_1x + 4
    base_1x = ((specimen_font.base * sz_1x) // f_sz).clamp(4, lh_1x)

    if show_guides
      Citrine.draw_rectangle(22, y_line1, 596, 1, col_guide_top)
      Citrine.draw_rectangle(22, y_line1 + base_1x, 596, 1, col_guide_base)
      Citrine.draw_rectangle(22, y_line2 + base_1x, 596, 1, col_guide_base)
    end

    specimen_font.draw_clipped("THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG  0123456789", 22, y_line1, 596, sz_1x, col_white)
    specimen_font.draw_clipped("Pack my box with five dozen liquor jugs!  !@#$%^&*()_+-=[]{}|;':\",./<>?", 22, y_line2, 596, sz_1x, col_bright)

    # Card 2: 2x Zoom Comparison (y = 168..258)
    draw_panel_box(12, 168, 616, 88, col_card, col_border)
    Citrine.draw_rectangle(12, 168, 3, 88, col_cyan)
    zoom2_lbl = (sz_2x == f_sz * 2) ? "2X INTEGER PIXEL ZOOM (#{sz_2x}PX)" : "MEDIUM DISPLAY SCALE (#{sz_2x}PX)"
    ui_micro.draw(zoom2_lbl, 22, 173, ui_micro.size, col_cyan)
    ui_micro.draw_right(cur_nearest ? "GS SAMPLER: NEAREST (CRISP PIXELS)" : "GS SAMPLER: BILINEAR (SMOOTH AA)", 620, 173, ui_micro.size, col_muted)

    y_2x = 192
    base_2x = ((specimen_font.base * sz_2x) // f_sz).clamp(6, 44)
    if show_guides
      Citrine.draw_rectangle(22, y_2x + base_2x, 596, 1, col_guide_base)
    end
    specimen_font.draw_clipped("AaBbCcDdEeFfGgHhIiJjKkLlMmNnOoPpQqRrSsTtUuVvWwXxYyZz", 22, y_2x, 596, sz_2x, col_white)

    # Card 3: 3x Headline & Automatic Native Multilingual Showcase (y = 262..414)
    draw_panel_box(12, 262, 616, 152, col_card, col_border)
    Citrine.draw_rectangle(12, 262, 3, 152, col_emerald)
    zoom3_lbl = (sz_3x == f_sz * 3) ? "3X HEADLINE ZOOM (#{sz_3x}PX) & NATIVE SCRIPT SHOWCASE" : "HEADLINE SCALE (#{sz_3x}PX) & NATIVE SCRIPT SHOWCASE"
    ui_micro.draw(zoom3_lbl, 22, 267, ui_micro.size, col_emerald)
    ui_micro.draw_right(cur_entry.atlas_label, 620, 267, ui_micro.size, col_muted)

    y_3x = 285
    base_3x = ((specimen_font.base * sz_3x) // f_sz).clamp(8, 52)
    if show_guides
      Citrine.draw_rectangle(22, y_3x + base_3x, 596, 1, col_guide_base)
    end
    specimen_font.draw_clipped("Citrine PS2 • 0123456789 !?@#", 22, y_3x, 596, sz_3x, col_white)

    # Divider + Native Script Specimen Strip inside Card 3
    Citrine.draw_rectangle(22, 344, 596, 1, col_border)
    script_sz = f_sz.clamp(12, 20)
    if cur_entry.has_cjk? || cur_entry.has_kana?
      ui_micro.draw("NATIVE JAPANESE / CJK:", 22, 350, ui_micro.size, col_amber)
      specimen_font.draw_clipped("色は匂へど散りぬるを • ネオ東京・幻想郷・冒険・魔法・装備・宝箱・美しきフォントの世界！", 22, 364, 596, script_sz, col_amber)
      specimen_font.draw_clipped("天地玄黄宇宙洪荒 • 遊戲字體預覽 • Café Münchner Tiếng Việt ★ ♪", 22, 388, 596, script_sz, col_bright)
    elsif cur_entry.has_hangul?
      ui_micro.draw("NATIVE KOREAN HANGUL:", 22, 350, ui_micro.size, col_amber)
      specimen_font.draw_clipped("다람쥐 헌 쳇바퀴에 타고파 • 플레이스테이션 폰트 탐색기 • 한글 픽셀 타이포그래피", 22, 364, 596, script_sz, col_amber)
      specimen_font.draw_clipped("키스의 고유조건은 입술끼리 만나야 하고 • 모험 시작 설정 저장 ★ ♪", 22, 388, 596, script_sz, col_bright)
    elsif cur_entry.has_cyrillic?
      ui_micro.draw("NATIVE CYRILLIC & EUROPEAN:", 22, 350, ui_micro.size, col_amber)
      specimen_font.draw_clipped("Съешь ещё этих мягких французских булок, да выпей чаю! АБВГДЕЁЖЗИЙКЛМНОПРСТ", 22, 364, 596, script_sz, col_amber)
      specimen_font.draw_clipped("Voix ambiguë d'un cœur • Murciélago • Zwölf Boxkämpfer • € £ ¥ ± × ÷", 22, 388, 596, script_sz, col_bright)
    elsif cur_entry.has_greek?
      ui_micro.draw("NATIVE GREEK & EUROPEAN:", 22, 350, ui_micro.size, col_amber)
      specimen_font.draw_clipped("Ξεσκεπάζω την ψυχοφθόρα βδελυγμία • ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ", 22, 364, 596, script_sz, col_amber)
      specimen_font.draw_clipped("Voix ambiguë d'un cœur • El veloz murciélago hindú • € £ ¥", 22, 388, 596, script_sz, col_bright)
    elsif cur_entry.has_latin_ext?
      ui_micro.draw("NATIVE EUROPEAN LATIN-EXT & SYMBOLS:", 22, 350, ui_micro.size, col_amber)
      specimen_font.draw_clipped("Voix ambiguë d'un cœur • El veloz murciélago hindú • Größe • Tiếng Việt", 22, 364, 596, script_sz, col_amber)
      specimen_font.draw_clipped("€ £ ¥ ¢ © ® ™ ° ± × ÷ — … • [READY] SCORE: 98,450  HP 100/100", 22, 388, 596, script_sz, col_bright)
    else
      ui_micro.draw("GAME UI & RETRO HUD SPECIMEN:", 22, 350, ui_micro.size, col_cyan)
      specimen_font.draw_clipped("[PLAYER 1]  SCORE: 098,450   HP: 100/100   MP: 64/64   LV.99", 22, 364, 596, script_sz, col_amber)
      specimen_font.draw_clipped("\"IT'S DANGEROUS TO GO ALONE! TAKE THIS.\"  >> PRESS START <<", 22, 388, 596, script_sz, col_bright)
    end
  elsif view_mode == VIEW_UNICODE
    # View 1: Multilingual Script Coverage Board & UTF-8 Specimens
    draw_panel_box(12, 68, 616, 34, col_card, col_border)
    sx_pill = 18
    8.times do |si|
      s_name, s_on = case si
                     when 0 then {"ASCII", true}
                     when 1 then {"LATIN+", cur_entry.has_latin_ext?}
                     when 2 then {"CYRILLIC", cur_entry.has_cyrillic?}
                     when 3 then {"GREEK", cur_entry.has_greek?}
                     when 4 then {"JP KANA", cur_entry.has_kana?}
                     when 5 then {"CJK HAN", cur_entry.has_cjk?}
                     when 6 then {"HANGUL", cur_entry.has_hangul?}
                     else        {"SYMBOLS", cur_entry.has_symbols?}
                     end
      p_bg = s_on ? col_emerald_bg : col_card_alt
      p_fg = s_on ? col_emerald : col_dim
      pw = draw_badge_pill(ui_micro, s_name, sx_pill, 78, p_bg, p_fg, 6, 14)
      if s_on
        Citrine.draw_rectangle(sx_pill, 91, pw, 1, col_emerald)
      end
      sx_pill += pw + 5
    end

    lane_sz = f_sz.clamp(12, 18)
    5.times do |li|
      ly = 106 + li * 62
      draw_panel_box(12, ly, 616, 58, col_card, col_border)

      lane_title, lane_on, sample_a, sample_b = case li
                                                when 0
                                                  {
                                                    "LATIN-EXT / FR / ES / DE / VI",
                                                    cur_entry.has_latin_ext?,
                                                    "Voix ambiguë d'un cœur • Murciélago hindú • Zwölf Boxkämpfer • Tiếng Việt!",
                                                    "ABCDEFGHIJKLMNOPQRSTUVWXYZ  abcdefghijklmnopqrstuvwxyz  0123456789",
                                                  }
                                                when 1
                                                  {
                                                    "CYRILLIC & GREEK",
                                                    cur_entry.has_cyrillic? || cur_entry.has_greek?,
                                                    "Съешь ещё этих мягких французских булок, да выпей чаю! АБВГДЕЁЖЗИЙКЛМНОП",
                                                    "Ξεσκεπάζω την ψυχοφθόρα βδελυγμία • ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ",
                                                  }
                                                when 2
                                                  {
                                                    "JAPANESE HIRAGANA / KATAKANA / KANJI",
                                                    cur_entry.has_kana? || cur_entry.has_cjk?,
                                                    "色は匂へど散りぬるを我が世誰ぞ常ならむ • アイウエオカキクケコサシスセソ",
                                                    "ネオ東京・幻想郷・冒険・魔法・装備・宝箱・風車・月光・星空・文字・書体",
                                                  }
                                                when 3
                                                  {
                                                    "KOREAN HANGUL & TRADITIONAL CJK",
                                                    cur_entry.has_hangul? || cur_entry.has_cjk?,
                                                    "다람쥐 헌 쳇바퀴에 타고파 • 플레이스테이션 폰트 탐색기 • 한글 픽셀 타이포그래피",
                                                    "天地玄黄宇宙洪荒 • 日月盈昃辰宿列張 • 永字八法 • 遊戲字體預覽",
                                                  }
                                                else
                                                  {
                                                    "CURRENCY, ARROWS, PUNCTUATION & BOX DRAWING",
                                                    cur_entry.has_symbols? || cur_entry.has_latin_ext?,
                                                    "$ € £ ¥ ¢ © ® ™ ° ± × ÷ — – … • ★ ☆ ♪ ♫ ← ↑ → ↓ ▲ ▼ ■ □ ● ○",
                                                    "┌───┬───┐ │ A │ B │ └───┴───┘ █ ▓ ▒ ░  <=> != >= <= [OK]",
                                                  }
                                                end

      Citrine.draw_rectangle(12, ly, 3, 58, lane_on ? col_emerald : col_dim)
      ui_micro.draw(lane_title, 20, ly + 4, ui_micro.size, lane_on ? col_emerald : col_muted)
      ui_micro.draw_right(lane_on ? "COVERED IN FONT" : "UNMAPPED / FALLBACK", 620, ly + 4, ui_micro.size, lane_on ? col_emerald : col_dim)

      txt_col = lane_on ? col_white : col_muted
      specimen_font.draw_clipped(sample_a, 20, ly + 17, 600, lane_sz, txt_col)
      specimen_font.draw_clipped(sample_b, 20, ly + 37, 600, lane_sz, lane_on ? col_bright : col_dim)
    end
  elsif view_mode == VIEW_CHARMAP
    # View 2: Interactive 16x7 Character Map + 8x Hardware Pixel-Grid Loupe
    draw_panel_box(12, 68, 404, 346, col_card, col_border)
    ui_micro.draw(charmap_block_title(cmap_block), 20, 74, ui_micro.size, acc_col)
    ui_micro.draw_right("[L2/R2] BLOCK", 408, 74, ui_micro.size, col_cyan)

    grid_x0 = 18
    grid_y0 = 92
    cell_w = 24
    cell_h = 44

    row_i = 0
    while row_i < 7
      col_i = 0
      while col_i < 16
        cidx = (row_i << 4) + col_i
        cp = charmap_codepoint_for(cmap_block, cidx, cjk_sample_table)
        cx = grid_x0 + col_i * cell_w
        cy = grid_y0 + row_i * cell_h
        is_sel = (cidx == cmap_cursor)
        present = specimen_font.has_glyph?(cp)

        bg_c = is_sel ? acc_dim : (present ? col_card_alt : col_bg)
        Citrine.draw_rectangle(cx, cy, cell_w - 1, cell_h - 2, bg_c)
        if is_sel
          Citrine.draw_rectangle(cx, cy, cell_w - 1, 1, acc_col)
          Citrine.draw_rectangle(cx, cy + cell_h - 3, cell_w - 1, 1, acc_col)
          Citrine.draw_rectangle(cx, cy, 1, cell_h - 2, acc_col)
          Citrine.draw_rectangle(cx + cell_w - 2, cy, 1, cell_h - 2, acc_col)
        end

        if present && cp != 32 && cp != 0x3000
          g_th = specimen_font.glyph_metric(cp, 0)
          g_sx = specimen_font.glyph_metric(cp, 1)
          g_sy = specimen_font.glyph_metric(cp, 2)
          g_w = specimen_font.glyph_metric(cp, 3)
          g_h = specimen_font.glyph_metric(cp, 4)
          if g_th > 0 && g_w > 0 && g_h > 0
            dw = g_w
            dh = g_h
            if dw > cell_w - 4
              dh = (dh * (cell_w - 4)) // dw
              dw = cell_w - 4
            end
            if dh > 26
              dw = (dw * 26) // dh
              dh = 26
            end
            dw = 1 if dw < 1
            dh = 1 if dh < 1
            dx = cx + (cell_w - 1 - dw) // 2
            dy = cy + 4 + (26 - dh) // 2
            Citrine.draw_texture_pro(g_th, g_sx, g_sy, g_w, g_h, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, is_sel ? col_white : col_bright, 0)
          end
        elsif cp == 32
          ui_micro.draw_centered("SP", cx + 11, cy + 12, ui_micro.size, col_muted)
        end

        if is_sel
          ui_micro.draw_centered(format_hex4(cp), cx + 11, cy + 31, ui_micro.size, acc_col)
        else
          Citrine.draw_rectangle(cx + 10, cy + 36, 3, 2, present ? col_emerald : col_dim)
        end

        col_i += 1
      end
      row_i += 1
    end

    # Right Panel: 8x Hardware Pixel-Grid Loupe & Exact Glyph Metrics (x = 422..628)
    draw_panel_box(422, 68, 206, 346, col_card, col_border)
    sel_cp = charmap_codepoint_for(cmap_block, cmap_cursor, cjk_sample_table)
    sel_present = specimen_font.has_glyph?(sel_cp)
    hex_str = format_hex4(sel_cp)

    ui_font.draw("#{hex_str}  (DEC #{sel_cp})", 432, 74, ui_font.size, acc_col)
    ui_micro.draw_right(sel_present ? "MAPPED" : "MISSING", 618, 76, ui_micro.size, sel_present ? col_emerald : col_amber)

    loupe_x = 433
    loupe_y = 94
    loupe_w = 184
    loupe_h = 184
    draw_panel_box(loupe_x, loupe_y, loupe_w, loupe_h, col_bg, col_border)

    g_th = specimen_font.glyph_metric(sel_cp, 0)
    g_sx = specimen_font.glyph_metric(sel_cp, 1)
    g_sy = specimen_font.glyph_metric(sel_cp, 2)
    g_w = specimen_font.glyph_metric(sel_cp, 3)
    g_h = specimen_font.glyph_metric(sel_cp, 4)
    g_xo = specimen_font.glyph_metric(sel_cp, 5)
    g_yo = specimen_font.glyph_metric(sel_cp, 6)
    g_xa = specimen_font.glyph_metric(sel_cp, 7)

    max_dim = g_w > g_h ? g_w : g_h
    max_dim = f_sz if f_sz > max_dim
    max_dim = 8 if max_dim < 8
    zoom = (148 // max_dim).clamp(3, 12)

    # Draw subtle pixel grid inside loupe at `zoom` spacing
    gx = loupe_x + zoom
    grid_col = Color.new(24_u8, 30_u8, 46_u8, 255_u8)
    while gx < loupe_x + loupe_w - 1
      Citrine.draw_rectangle(gx, loupe_y + 1, 1, loupe_h - 2, grid_col)
      gx += zoom
    end
    gy = loupe_y + zoom
    while gy < loupe_y + loupe_h - 1
      Citrine.draw_rectangle(loupe_x + 1, gy, loupe_w - 2, 1, grid_col)
      gy += zoom
    end

    origin_x = loupe_x + (loupe_w - g_xa * zoom) // 2
    origin_y = loupe_y + (loupe_h - specimen_font.line_height * zoom) // 2
    base_line_y = (origin_y + specimen_font.base * zoom).clamp(loupe_y + 4, loupe_y + loupe_h - 4)

    # Pen origin & xadvance vertical guides + baseline horizontal rule
    Citrine.draw_rectangle(loupe_x + 2, base_line_y, loupe_w - 4, 1, col_guide_base)
    if origin_x > loupe_x + 2 && origin_x < loupe_x + loupe_w - 2
      Citrine.draw_rectangle(origin_x, loupe_y + 2, 1, loupe_h - 4, col_guide_top)
    end
    adv_x = origin_x + g_xa * zoom
    if adv_x > loupe_x + 2 && adv_x < loupe_x + loupe_w - 2
      Citrine.draw_rectangle(adv_x, loupe_y + 2, 1, loupe_h - 4, col_guide_top)
    end

    if sel_present && g_th > 0 && g_w > 0 && g_h > 0
      dx = (origin_x + g_xo * zoom).clamp(loupe_x + 4, loupe_x + loupe_w - 8)
      dy = (origin_y + g_yo * zoom).clamp(loupe_y + 4, loupe_y + loupe_h - 8)
      dw = (g_w * zoom).clamp(1, loupe_w - 8)
      dh = (g_h * zoom).clamp(1, loupe_h - 8)
      Citrine.draw_texture_pro(g_th, g_sx, g_sy, g_w, g_h, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, col_white, 0)
    elsif !sel_present
      ui_font.draw_centered("NOT IN FONT", loupe_x + loupe_w // 2, loupe_y + loupe_h // 2 - 6, ui_font.size, col_dim)
    else
      ui_font.draw_centered("WHITESPACE", loupe_x + loupe_w // 2, loupe_y + loupe_h // 2 - 6, ui_font.size, col_muted)
    end

    ui_micro.draw("#{zoom}X PIXEL LOUPE", loupe_x + 5, loupe_y + 4, ui_micro.size, col_cyan)
    ui_micro.draw("BASE", loupe_x + 5, base_line_y - 10, ui_micro.size, col_amber)

    # Exact Metric Table under Loupe
    my = 286
    ui_micro.draw("GLYPH BBOX:", 433, my, ui_micro.size, col_muted)
    ui_micro.draw_right("#{g_w} x #{g_h} PX", 617, my, ui_micro.size, col_white)

    ui_micro.draw("BEARING (XO, YO):", 433, my + 18, ui_micro.size, col_muted)
    ui_micro.draw_right("#{g_xo}, #{g_yo} PX", 617, my + 18, ui_micro.size, col_white)

    ui_micro.draw("X-ADVANCE:", 433, my + 36, ui_micro.size, col_muted)
    ui_micro.draw_right("#{g_xa} PX", 617, my + 36, ui_micro.size, col_emerald)

    ui_micro.draw("ATLAS UV (SX, SY):", 433, my + 54, ui_micro.size, col_muted)
    ui_micro.draw_right("#{g_sx}, #{g_sy}", 617, my + 54, ui_micro.size, col_cyan)

    ui_micro.draw("FONT BASE / LH:", 433, my + 72, ui_micro.size, col_muted)
    ui_micro.draw_right("#{specimen_font.base} / #{specimen_font.line_height} PX", 617, my + 72, ui_micro.size, col_white)

    ui_micro.draw("TOTAL GLYPHS:", 433, my + 90, ui_micro.size, col_muted)
    ui_micro.draw_right("#{specimen_font.glyph_count} BAKED", 617, my + 90, ui_micro.size, acc_col)
  else
    # View 3: Live PSMT8 Hardware GS VRAM Atlas Sheet Preview
    draw_panel_box(12, 68, 404, 346, col_card, col_border)
    aw = specimen_font.atlas_width
    ah = specimen_font.atlas_height
    pg_cnt = specimen_font.page_count > 0 ? specimen_font.page_count : 1
    eff_pg = cur_atlas_page.clamp(0, pg_cnt - 1)
    pg_th = specimen_font.page_texture_handle(eff_pg)

    ui_micro.draw("PSMT8 GS VRAM TEXTURE  •  PAGE #{eff_pg + 1} / #{pg_cnt}  (#{aw}x#{ah})", 20, 74, ui_micro.size, acc_col)
    ui_micro.draw_right(atlas_zoom_1to1 ? "[UP/DN] 1:1 CROP" : "[UP/DN] FIT STAGE", 408, 74, ui_micro.size, col_cyan)

    stage_x = 20
    stage_y = 92
    stage_w = 388
    stage_h = 312
    draw_panel_box(stage_x, stage_y, stage_w, stage_h, col_bg, col_border)

    # Checkerboard backdrop inside atlas stage
    chk = 16
    cy_i = stage_y + 2
    row_parity = 0
    while cy_i < stage_y + stage_h - 2
      ch_h = (cy_i + chk < stage_y + stage_h - 2) ? chk : (stage_y + stage_h - 2 - cy_i)
      cx_i = stage_x + 2
      col_p = row_parity
      while cx_i < stage_x + stage_w - 2
        ch_w = (cx_i + chk < stage_x + stage_w - 2) ? chk : (stage_x + stage_w - 2 - cx_i)
        Citrine.draw_rectangle(cx_i, cy_i, ch_w, ch_h, (col_p & 1) == 0 ? col_checker_a : col_checker_b)
        cx_i += chk
        col_p += 1
      end
      cy_i += chk
      row_parity += 1
    end

    if pg_th > 0 && aw > 0 && ah > 0
      if atlas_zoom_1to1
        sw = aw < (stage_w - 8) ? aw : (stage_w - 8)
        sh = ah < (stage_h - 8) ? ah : (stage_h - 8)
        dx = stage_x + (stage_w - sw) // 2
        dy = stage_y + (stage_h - sh) // 2
        Citrine.draw_texture_pro(pg_th, 0, 0, sw, sh, dx, dy, sw, sh, 0.0_f32, 0.0_f32, 0.0_f32, col_white, 0)
        draw_panel_box(dx - 1, dy - 1, sw + 2, sh + 2, Color::Transparent, acc_col)
      else
        # Aspect-preserving fit inside 380 x 304
        max_w = stage_w - 12
        max_h = stage_h - 12
        dw = aw
        dh = ah
        if dw < max_w // 2 && dh < max_h // 2
          # Integer upscale small bitmap sheets (e.g. 128x128 -> 256x256)
          mult = (max_w // dw) < (max_h // dh) ? (max_w // dw) : (max_h // dh)
          mult = 1 if mult < 1
          dw *= mult
          dh *= mult
        else
          if dw > max_w
            dh = (dh * max_w) // dw
            dw = max_w
          end
          if dh > max_h
            dw = (dw * max_h) // dh
            dh = max_h
          end
        end
        dx = stage_x + (stage_w - dw) // 2
        dy = stage_y + (stage_h - dh) // 2
        Citrine.draw_texture_pro(pg_th, 0, 0, aw, ah, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, col_white, 0)
        draw_panel_box(dx - 1, dy - 1, dw + 2, dh + 2, Color::Transparent, acc_col)
      end
    end

    # Right Hardware Telemetry Card (x = 422..628)
    draw_panel_box(422, 68, 206, 346, col_card, col_border)
    ui_font.draw("HARDWARE GS SPECS", 432, 75, ui_font.size, acc_col)
    Citrine.draw_rectangle(432, 91, 186, 1, col_border)

    ty = 100
    ui_micro.draw("SOURCE FORMAT:", 432, ty, ui_micro.size, col_muted)
    ui_micro.draw_right(cur_entry.format_tag, 618, ty, ui_micro.size, acc_col)

    ui_micro.draw("RASTER ENGINE:", 432, ty + 20, ui_micro.size, col_muted)
    eng_str = cur_entry.true_bitmap? ? "1:1 BITMAP SHEET" : (cur_entry.cff_outline? ? "CFF TYPE-2 CUBIC" : "SFNT GLYF SCAN")
    ui_micro.draw_right(eng_str, 618, ty + 20, ui_micro.size, col_white)

    ui_micro.draw("GS PIXEL PSM:", 432, ty + 40, ui_micro.size, col_muted)
    ui_micro.draw_right("PSMT8 + CSM1 CLUT", 618, ty + 40, ui_micro.size, col_cyan)

    ui_micro.draw("ATLAS GEOMETRY:", 432, ty + 60, ui_micro.size, col_muted)
    ui_micro.draw_right("#{aw}x#{ah} x #{pg_cnt} PG", 618, ty + 60, ui_micro.size, col_white)

    ui_micro.draw("FONT VRAM USED:", 432, ty + 80, ui_micro.size, col_muted)
    used_kb = (cur_entry.vram_blocks + 3) >> 2
    ui_micro.draw_right("#{used_kb} KB (#{cur_entry.vram_blocks} BLK)", 618, ty + 80, ui_micro.size, col_emerald)

    ui_micro.draw("GS VRAM FREE:", 432, ty + 100, ui_micro.size, col_muted)
    ui_micro.draw_right("#{free_vram_kb} KB (#{free_vram_blks} BLK)", 618, ty + 100, ui_micro.size, col_emerald)

    ui_micro.draw("CBF DISC SIZE:", 432, ty + 120, ui_micro.size, col_muted)
    ui_micro.draw_right("#{(cur_entry.cbf_bytes + 1023) >> 10} KB", 618, ty + 120, ui_micro.size, col_white)

    ui_micro.draw("BAKED / CMAP:", 432, ty + 140, ui_micro.size, col_muted)
    ui_micro.draw_right("#{cur_entry.baked_glyphs} / #{cur_entry.source_chars}", 618, ty + 140, ui_micro.size, col_white)

    ui_micro.draw("LICENSE:", 432, ty + 160, ui_micro.size, col_muted)
    ui_micro.draw_right(cur_entry.license_tag, 618, ty + 160, ui_micro.size, col_amber)

    Citrine.draw_rectangle(432, ty + 180, 186, 1, col_border)
    ui_micro.draw("FONT PACK:", 432, ty + 190, ui_micro.size, col_muted)
    ui_font.draw_ellipsis(cur_entry.category, 432, ty + 204, 186, ui_font.size, col_white)

    ui_micro.draw("VFS STREAM PATH:", 432, ty + 228, ui_micro.size, col_muted)
    ui_micro.draw(cur_entry.cbf_path, 432, ty + 242, ui_micro.size, col_cyan)

    if pg_cnt > 1
      ui_micro.draw("[LEFT/RIGHT] FLIP ATLAS PAGE", 432, ty + 272, ui_micro.size, col_amber)
    end
  end

  # 4. Scrollable Disc Font Catalog Drawer Overlay (`Triangle`)
  if drawer_open
    Citrine.draw_rectangle(0, 42, 640, 378, col_overlay)
    draw_panel_box(24, 52, 592, 356, col_card, acc_col)
    Citrine.draw_rectangle(24, 52, 592, 24, col_header)
    Citrine.draw_rectangle(24, 75, 592, 1, col_border)

    sel_pack = catalog.pack_number_for(drawer_cursor)
    ui_font.draw("DISC FONT ARCHIVE (#{total_fonts} TYPEFACES • #{catalog.unicode_font_count} UNICODE)", 34, 58, ui_font.size, col_white)
    ui_micro.draw_right("PACK #{sel_pack}/#{catalog.pack_count} • [SQ] JUMP FORMAT • [START] UNICODE", 606, 60, ui_micro.size, acc_col)

    vis_rows = 9
    half = vis_rows // 2
    start_row = drawer_cursor - half
    start_row = 0 if start_row < 0
    if start_row + vis_rows > total_fonts
      start_row = total_fonts - vis_rows
      start_row = 0 if start_row < 0
    end

    ri = 0
    while ri < vis_rows && (start_row + ri) < total_fonts
      f_idx = start_row + ri
      ent = catalog.entry_at(f_idx)
      ry = 82 + ri * 32
      is_cur = (f_idx == drawer_cursor)
      is_loaded = (f_idx == cur_idx)

      row_acc = Color.new(ent.acc_r.to_u8, ent.acc_g.to_u8, ent.acc_b.to_u8, 255_u8)
      if is_cur
        Citrine.draw_rectangle(32, ry, 576, 29, acc_dim)
        Citrine.draw_rectangle(32, ry, 3, 29, row_acc)
      elsif (ri & 1) == 1
        Citrine.draw_rectangle(32, ry, 576, 29, col_card_alt)
      end

      ui_micro.draw(ent.num_label, 40, ry + 9, ui_micro.size, is_cur ? col_white : col_muted)
      fw_p = draw_badge_pill(ui_micro, ent.format_tag, 70, ry + 7, row_acc, col_dark_txt, 5, 14)
      title_x = 78 + fw_p
      ui_font.draw_ellipsis(ent.title, title_x, ry + 3, 330 - fw_p, ui_font.size, is_loaded ? col_emerald : col_white)
      ui_micro.draw_ellipsis(ent.category, title_x, ry + 16, 330 - fw_p, ui_micro.size, col_muted)

      ui_micro.draw_right("#{ent.baked_size}PX • #{ent.baked_glyphs}G", 600, ry + 4, ui_micro.size, is_cur ? col_white : col_bright)
      ui_micro.draw_right(ent.scripts_label, 600, ry + 16, ui_micro.size, ent.has_unicode_scripts? ? col_emerald : col_dim)

      ri += 1
    end

    Citrine.draw_rectangle(24, 380, 592, 1, col_border)
    ui_micro.draw_centered("[UP/DN] SELECT  •  [L1/R1] PAGE  •  [L2/R2] PACK  •  [SQ] FORMAT  •  [START] UNICODE  •  [X] LOAD  •  [O/TRI] CLOSE", 320, 389, ui_micro.size, col_cyan)
  end

  # 5. Bottom DualShock 2 Controls Legend Bar (y = 420..448)
  Citrine.draw_rectangle(0, 420, 640, 28, col_footer)
  Citrine.draw_rectangle(0, 420, 640, 1, col_border)

  footer_txt = if view_mode == VIEW_CHARMAP
                 "[L1/R1] FONT  •  [DPAD] GLYPH  •  [L2/R2] BLOCK  •  [SQ] VIEW  •  [O] NEAREST/AA  •  [TRI] CATALOG"
               elsif view_mode == VIEW_ATLAS
                 "[L1/R1] FONT  •  [L/R] PAGE  •  [U/D] ZOOM  •  [SQ] VIEW  •  [O] NEAREST/AA  •  [TRI] CATALOG"
               else
                 "[L1/R1] FONT  •  [L2/R2] PACK  •  [SQ] VIEW  •  [O] NEAREST/AA  •  [X] NEXT UNICODE  •  [TRI] CATALOG  •  [SEL+X] SOAK"
               end
  ui_micro.draw_centered(footer_txt, 320, 429, ui_micro.size, col_muted)

  Citrine.end_drawing
end
