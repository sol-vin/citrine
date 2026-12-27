# Retro Windows 95 Plus! / PlayStation 2 Dynamic Overlay Showcase UI & Auto-Fading Banner

require "citrine"
require "./config"
require "./menu_app"

module AdvMenu
  class MenuRenderer
    BG_DARK      = Color.new(8_u8, 12_u8, 24_u8, 255_u8)
    WIN_TEAL     = Color.new(12_u8, 54_u8, 72_u8, 255_u8)
    PANEL_BG     = Color.new(14_u8, 20_u8, 36_u8, 242_u8)
    PANEL_BORDER = Color.new(72_u8, 108_u8, 168_u8, 255_u8)
    TITLE_NAVY   = Color.new(16_u8, 42_u8, 118_u8, 255_u8)
    TITLE_CYAN   = Color.new(24_u8, 112_u8, 178_u8, 255_u8)
    ROW_IDLE     = Color.new(20_u8, 28_u8, 48_u8, 255_u8)
    ROW_SEL      = Color.new(34_u8, 74_u8, 146_u8, 255_u8)
    ROW_SEL_EDGE = Color.new(110_u8, 196_u8, 255_u8, 255_u8)
    BADGE_PS2    = Color.new(124_u8, 48_u8, 168_u8, 255_u8)
    BADGE_WIN95  = Color.new(22_u8, 118_u8, 96_u8, 255_u8)
    BADGE_GL3D   = Color.new(196_u8, 62_u8, 114_u8, 255_u8)
    LBL_GOLD     = Color.new(251_u8, 191_u8, 36_u8, 255_u8)
    LBL_MUTED    = Color.new(158_u8, 174_u8, 204_u8, 255_u8)
    BAR_TRACK    = Color.new(24_u8, 34_u8, 56_u8, 255_u8)
    BANNER_BG    = Color.new(8_u8, 12_u8, 24_u8, 218_u8)

    def draw(app : MenuApp)
      if app.active_idx >= 0 && Citrine.overlay_loaded?
        Citrine.overlay_draw
        Citrine.set_blend_mode(0)
        draw_overlay_banner(app) if app.show_overlay_banner?
      else
        draw_menu_screen(app)
      end
    end

    private def draw_menu_screen(app : MenuApp)
      Citrine.clear_background(BG_DARK)

      # Subtle animated retro grid backdrop on the menu
      scroll = (app.frame_count // 2) % 32
      gx = scroll
      while gx < Config::SCREEN_WIDTH
        Citrine.draw_line(gx, 28, gx, Config::SCREEN_HEIGHT, WIN_TEAL)
        gx += 32
      end
      gy = 28 + scroll
      while gy < Config::SCREEN_HEIGHT
        Citrine.draw_line(0, gy, Config::SCREEN_WIDTH, gy, WIN_TEAL)
        gy += 32
      end

      # Classic Win95 / PS2 SDK Gradient Title Bar
      Citrine.draw_rectangle(0, 0, Config::SCREEN_WIDTH, 30, TITLE_NAVY)
      Citrine.draw_rectangle(360, 0, 280, 30, TITLE_CYAN)
      Citrine.draw_text("CITRINE PS2 // DYNAMIC OVERLAY SHOWCASE & SCREENSAVER SUITE", 14, 8, 11, Color::White)

      # Left Column: Auto-Scrolling 8-Row Viewport over all 11 Advanced Examples (`x=14..404, y=40..336`)
      Citrine.draw_rectangle(12, 38, 396, 300, PANEL_BORDER)
      Citrine.draw_rectangle(14, 40, 392, 296, PANEL_BG)

      vis = Config::VISIBLE_MENU_ROWS
      max_top = Config::NUM_EXAMPLES - vis
      scroll_top = app.selected_idx - (vis // 2)
      scroll_top = 0 if scroll_top < 0
      scroll_top = max_top if scroll_top > max_top

      s_hi = (app.selected_idx + 1) // 10
      s_lo = (app.selected_idx + 1) % 10
      up_ind = scroll_top > 0 ? "^" : " "
      dn_ind = scroll_top < max_top ? "v" : " "
      Citrine.draw_text("OVERLAY SUITE (#{s_hi}#{s_lo} / #{Config::NUM_EXAMPLES})", 22, 44, 9, LBL_GOLD)
      Citrine.draw_text("#{up_ind} SCROLL #{dn_ind}", 326, 44, 9, Color::Cyan)

      row = 0
      while row < vis
        i = scroll_top + row
        ry = 58 + row * 34
        sel = (i == app.selected_idx)
        if sel
          Citrine.draw_rectangle(20, ry - 1, 372, 31, ROW_SEL_EDGE)
          Citrine.draw_rectangle(22, ry + 1, 368, 27, ROW_SEL)
        else
          Citrine.draw_rectangle(22, ry + 1, 368, 27, ROW_IDLE)
        end

        badge_col = i <= 2 ? BADGE_PS2 : (i <= 7 ? BADGE_WIN95 : BADGE_GL3D)
        Citrine.draw_rectangle(27, ry + 4, 78, 20, badge_col)
        Citrine.draw_text(MenuApp.category_badge(i), 31, ry + 9, 9, Color::White)

        t_col = sel ? LBL_GOLD : Color::White
        Citrine.draw_text(MenuApp.title(i), 111, ry + 8, 10, t_col)
        row += 1
      end

      # Proportional Vertical Scrollbar Track & Thumb (`x=396..402, y=58..326`)
      Citrine.draw_rectangle(396, 58, 6, 268, BAR_TRACK)
      thumb_h = (268 * vis) // Config::NUM_EXAMPLES
      thumb_y = 58 + ((268 - thumb_h) * scroll_top) // (max_top > 0 ? max_top : 1)
      Citrine.draw_rectangle(396, thumb_y, 6, thumb_h, ROW_SEL_EDGE)

      # Right Column Top: Dynamic COV1 Memory Residency Monitor (`x=416..628, y=38..214`)
      Citrine.draw_rectangle(416, 38, 212, 178, PANEL_BORDER)
      Citrine.draw_rectangle(418, 40, 208, 174, PANEL_BG)
      Citrine.draw_text("R5900 OVERLAY RESIDENCY", 428, 48, 10, LBL_GOLD)
      Citrine.draw_line(426, 63, 618, 63, PANEL_BORDER)

      Citrine.draw_text("MOUNTED OVL : NONE (0 / #{Config::NUM_EXAMPLES})", 428, 72, 9, Color::Cyan)
      Citrine.draw_text("EXAMPLE CODE: 0 KB IN RAM", 428, 90, 9, Color::Green)
      Citrine.draw_text("OVL RODATA  : 0 KB IN RAM", 428, 108, 9, Color::Green)
      Citrine.draw_text("HOST HEAP   : #{app.live_heap_bytes // 1024} KB LIVE", 428, 126, 9, Color::White)
      Citrine.draw_text("GS VRAM FREE: #{app.vram_free_blocks} / 7424", 428, 144, 9, Color::White)
      c_col = app.canaries_ok ? Color::Green : Color::Red
      c_txt = app.canaries_ok ? "5/5 INTACT" : "CORRUPT"
      Citrine.draw_text("CANARIES    : #{c_txt}", 428, 162, 9, c_col)
      Citrine.draw_text("SWAPS       : #{app.loads_count} LD / #{app.unloads_count} UNL", 428, 180, 9, LBL_MUTED)
      Citrine.draw_text("FPS #{app.clock.fps}   EE #{app.clock.ee_load_pct}%", 428, 196, 9, LBL_GOLD)

      # Right Column Bottom: 3-Minute Shuffled Attract / Rotation Card (`x=416..628, y=224..338`)
      Citrine.draw_rectangle(416, 224, 212, 114, PANEL_BORDER)
      Citrine.draw_rectangle(418, 226, 208, 110, PANEL_BG)
      Citrine.draw_text("ATTRACT ROTATION (3:00)", 428, 234, 10, LBL_GOLD)
      Citrine.draw_line(426, 249, 618, 249, PANEL_BORDER)

      ord_txt = app.playlist.shuffle_enabled ? "SHUFFLED (RTC)" : "SEQUENTIAL"
      Citrine.draw_text("ORDER : #{ord_txt}", 428, 258, 9, Color::Cyan)
      nxt_i = app.playlist.peek_next_index
      Citrine.draw_text("UP NEXT: #{MenuApp.disc_path(nxt_i)}", 428, 276, 9, Color::White)

      rem = app.menu_idle_remaining
      Citrine.draw_text("AUTO-START IN #{rem}s...", 428, 296, 10, Color::Green)
      Citrine.draw_rectangle(428, 314, 188, 12, BAR_TRACK)
      elapsed = Config::MENU_IDLE_LAUNCH_SEC - rem
      fill_w = (elapsed * 184) // Config::MENU_IDLE_LAUNCH_SEC
      fill_w = 184 if fill_w > 184
      Citrine.draw_rectangle(430, 316, fill_w, 8, LBL_GOLD)

      # Bottom Selected Example Inspector & DualShock 2 Controls (`x=12..628, y=346..438`)
      Citrine.draw_rectangle(12, 346, 616, 92, PANEL_BORDER)
      Citrine.draw_rectangle(14, 348, 612, 88, PANEL_BG)

      s_idx = app.selected_idx
      Citrine.draw_text("#{MenuApp.title(s_idx)}  [#{MenuApp.disc_path(s_idx)}]", 24, 356, 11, LBL_GOLD)
      Citrine.draw_text(MenuApp.subtitle(s_idx), 24, 376, 9, Color::White)
      if app.mount_error_timer > 0
        Citrine.draw_text("ERROR: Could not mount #{MenuApp.disc_path(s_idx)} from disc! Rebuild ISO with updated citrine CLI.", 24, 394, 9, Color::Red)
      else
        Citrine.draw_text("Strict 1-overlay residency: streams .OVL into 0x002C0000 & purges 100% of code/VRAM on exit.", 24, 394, 9, LBL_MUTED)
      end
      Citrine.draw_line(22, 411, 618, 411, PANEL_BORDER)
      Citrine.draw_text("[UP/DN] Select  [X/O] Launch  [TRI] Shuffle Now  [SQ] Order  (Demo: [L1/R1] Swap [START / TRI+O] Menu)", 20, 418, 9, Color::Cyan)
    end

    private def draw_overlay_banner(app : MenuApp)
      rem = app.demo_time_remaining
      mm = rem // 60
      ss = rem % 60
      m0 = mm // 10; m1 = mm % 10
      s0 = ss // 10; s1 = ss % 10
      id_hi = (app.active_idx + 1) // 10
      id_lo = (app.active_idx + 1) % 10
      kb = (app.ovl_code_bytes + app.ovl_rodata_bytes) // 1024

      bx = 296
      by = 414
      bw = 334
      bh = 26
      Citrine.draw_rectangle(bx - 2, by - 2, bw + 4, bh + 4, ROW_SEL_EDGE)
      Citrine.draw_rectangle(bx, by, bw, bh, BANNER_BG)
      Citrine.draw_text("OVL #{id_hi}#{id_lo} (#{kb}KB) NEXT #{m0}#{m1}:#{s0}#{s1} [L1/R1] [START]", bx + 8, by + 7, 9, LBL_GOLD)
    end
  end
end
