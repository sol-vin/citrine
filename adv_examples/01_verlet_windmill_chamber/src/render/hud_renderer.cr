# Compact Zero-Churn Telemetry HUD Overlay rendered in the bottom-left and top-right corners.

require "citrine"
require "../config"
require "../sim/world"

module WindmillSim
  class HudRenderer
    HUD_BG     = Color.new(16_u8, 22_u8, 34_u8, 255_u8)
    HUD_BORDER = Color.new(70_u8, 95_u8, 130_u8, 255_u8)
    LBL_INLET  = Color.new(80_u8, 235_u8, 160_u8, 255_u8)
    LBL_OUTLET = Color.new(245_u8, 110_u8, 100_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)

    def draw(world : World)
      tel = world.telemetry
      sp = world.spawner
      sol = world.solver
      clk = world.clock

      # Top-right compact real-time hardware wall clock (HH:MM:SS) & EE perf card
      # Positioned below the y=0..28 header banner and clear of the chamber & outlet label.
      Citrine.draw_rectangle(452, 36, 178, 50, HUD_BORDER)
      Citrine.draw_rectangle(454, 38, 174, 46, HUD_BG)

      hh = clk.hours
      mm = clk.minutes
      ss = clk.seconds
      h0 = hh // 10
      h1 = hh % 10
      m0 = mm // 10
      m1 = mm % 10
      s0 = ss // 10
      s1 = ss % 10
      Citrine.draw_text("TIME #{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1}", 464, 44, 11, LBL_GOLD)

      fps_val = clk.fps
      fps_col = fps_val >= 55 ? Color::Green : (fps_val >= 30 ? LBL_GOLD : Color::Red)
      Citrine.draw_text("FPS #{fps_val}  EE #{clk.ee_load_pct}%", 464, 66, 10, fps_col)

      # Corner zone labels (clear of chamber and tubes)
      Citrine.draw_text("INLET 45 NW", 14, 152, 11, LBL_INLET)
      Citrine.draw_text("SPAWN ->", 14, 168, 10, Color::White)

      Citrine.draw_text("OUTLET 45 SE", 494, 260, 11, LBL_OUTLET)
      Citrine.draw_text("OFFSCREEN DEL", 494, 276, 10, Color::White)

      # Bottom-left compact live soak telemetry card
      Citrine.draw_rectangle(10, 356, 236, 84, HUD_BORDER)
      Citrine.draw_rectangle(12, 358, 232, 80, HUD_BG)

      live_kb = tel.last_live_bytes // 1024
      Citrine.draw_text("POOL #{world.pool.active_count}/#{Config::POOL_CAPACITY} SPN #{sp.total_spawned} DEL #{sp.total_despawned}", 18, 364, 10, Color::White)
      Citrine.draw_text("MOV #{sol.frame_moved_count} ANG #{world.windmill.angle_degrees} OOB #{sol.nan_or_oob_count}", 18, 382, 10, Color::Green)
      Citrine.draw_text("HEAP #{live_kb}KB GC #{tel.last_gc_cycles} PTR #{tel.last_explicit_allocs}", 18, 400, 10, LBL_GOLD)

      canary_col = tel.canaries_ok ? Color::Cyan : Color::Red
      canary_lbl = tel.canaries_ok ? "5/5 OK" : "FAULT!"
      Citrine.draw_text("F #{world.frame_count} CANARY #{canary_lbl}", 18, 418, 10, canary_col)
    end
  end
end
