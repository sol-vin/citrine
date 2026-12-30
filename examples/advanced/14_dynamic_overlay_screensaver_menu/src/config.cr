# Citrine PS2 Advanced Example 00 — Dynamic Overlay Screensaver & Tech Showcase Menu Configuration

module AdvMenu
  module Config
    SCREEN_WIDTH  = 640
    SCREEN_HEIGHT = 448
    TARGET_FPS    =  60

    NUM_EXAMPLES      = 11
    VISIBLE_MENU_ROWS =  8

    # Unattended Attract / Screensaver Showcase Timers (measured via EE COP0 Count wall-clock!)
    MENU_IDLE_LAUNCH_SEC   =  12 # Launch shuffled showcase after 12s of no input on menu
    DEMO_PLAY_DURATION_SEC = 180 # Play each loaded example for 3 minutes (180 seconds)
    BANNER_SHOW_FRAMES     = 240 # Show compact overlay title/timer pill for 4s after load
    HEARTBEAT_INTERVAL     =  60
  end
end
