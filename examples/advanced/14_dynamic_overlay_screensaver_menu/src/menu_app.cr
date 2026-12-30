# Dynamic Overlay Lifecycle Coordinator & Single-Loop Controller (`MenuApp`)
#
# Enforces strict 1-example-at-a-time PS2 RAM residency:
# - On the Menu screen: 0 examples reside in `.ovl_text` (`0x002C0040`) or `.ovl_rodata` (`0x00780000`).
# - After 12s of menu inactivity (or pressing `Triangle` / `Cross`), loads strictly ONE `.OVL` binary
#   from optical disc into `0x002C0000`, syncs R5900 I-Cache/D-Cache, and runs it inside this single `main_loop`.
# - Rotates automatically every 180 hardware seconds (3 minutes) via Fisher-Yates shuffled deck, or
#   on `L1` / `R1` shoulder triggers; pressing `Start` immediately unloads the active overlay to 0 B RAM!

require "citrine"
require "./config"
require "./clock"
require "./playlist"

module AdvMenu
  class MenuApp
    getter clock : MenuClock
    getter playlist : PlaylistDeck
    getter selected_idx : Int32
    getter active_idx : Int32 # -1 when on menu (0 overlays in RAM!), 0..7 when an overlay is mounted
    getter active_seed : UInt32
    getter frame_count : Int32
    getter loads_count : Int32
    getter unloads_count : Int32
    getter banner_timer : Int32
    getter showcase_mode : Bool

    # Live PS2 hardware memory & residency telemetry
    getter canaries_ok : Bool
    getter live_heap_bytes : Int32
    getter gc_cycles : Int32
    getter explicit_allocs : Int32
    getter vram_free_blocks : Int32
    getter ovl_code_bytes : Int32
    getter ovl_rodata_bytes : Int32
    getter mount_error_timer : Int32

    @pending_action : Int32 # 0=none, 1=load_target, 2=unload_to_menu
    @pending_target_idx : Int32
    @nav_hold_dir : Int32
    @nav_hold_frames : Int32
    @exit_chord_frames : Int32

    def initialize
      @clock = MenuClock.new
      @playlist = PlaylistDeck.new
      @selected_idx = 0
      @active_idx = -1
      @active_seed = 0_u32
      @frame_count = 0
      @loads_count = 0
      @unloads_count = 0
      @banner_timer = 0
      @showcase_mode = true

      @canaries_ok = true
      @live_heap_bytes = 0
      @gc_cycles = 0
      @explicit_allocs = 0
      @vram_free_blocks = 7424
      @ovl_code_bytes = 0
      @ovl_rodata_bytes = 0
      @mount_error_timer = 0

      @pending_action = 0
      @pending_target_idx = 0
      @nav_hold_dir = 0
      @nav_hold_frames = 0
      @exit_chord_frames = 0

      sample_telemetry
    end

    def self.disc_path(idx : Int32) : String
      if idx == 0
        "OVL/EX01.OVL"
      elsif idx == 1
        "OVL/EX02.OVL"
      elsif idx == 2
        "OVL/EX03.OVL"
      elsif idx == 3
        "OVL/EX04.OVL"
      elsif idx == 4
        "OVL/EX05.OVL"
      elsif idx == 5
        "OVL/EX06.OVL"
      elsif idx == 6
        "OVL/EX07.OVL"
      elsif idx == 7
        "OVL/EX08.OVL"
      elsif idx == 8
        "OVL/EX09.OVL"
      elsif idx == 9
        "OVL/EX10.OVL"
      else
        "OVL/EX11.OVL"
      end
    end

    def self.title(idx : Int32) : String
      if idx == 0
        "01. 2D Verlet Windmill Chamber"
      elsif idx == 1
        "02. 3D Verlet Cloth & Spheres"
      elsif idx == 2
        "03. VU0 3D Particle Nova (2048 DMA)"
      elsif idx == 3
        "04. Classic Win95 3D Pipes"
      elsif idx == 4
        "05. Classic Win95 3D Maze (STQ)"
      elsif idx == 5
        "06. PS2 3D Starfield Odyssey"
      elsif idx == 6
        "07. Classic Win95 Mystify Your Mind"
      elsif idx == 7
        "08. Classic Win95 OpenGL 3D FlowerBox"
      elsif idx == 8
        "09. 3D GL Blend Alchemy (GS ALPHA_1)"
      elsif idx == 9
        "10. 3D Color-Space & Volume Slicer"
      else
        "11. 3D GL Crystal Cathedral & Mirror"
      end
    end

    def self.subtitle(idx : Int32) : String
      if idx == 0
        "VU0 SIMD 2D Verlet Physics + Rotating Windmill + Cooperative Telemetry Fiber"
      elsif idx == 1
        "VU0 3D Cloth Pinning + Gouraud PSMZ32 Colliding Spheres + Zero-Churn Arena"
      elsif idx == 2
        "2,048 Hardware Additive 3D Particles via Direct UCAB GIF DMA + 4 Force Regimes"
      elsif idx == 3
        "Authentic Connected Same-Color Pipe & Joint Builder + Teapot Easter Egg + Chrome"
      elsif idx == 4
        "Hardware STQ Perspective Brick/Wood Maze + Wall-Follower + 180-Deg Polyhedron Flip"
      elsif idx == 5
        "1,024 Doppler Warp Stars + 3D Textured Planets, Saturnian Rings, Moons & Comets"
      elsif idx == 6
        "GS Hardware Additive 24-Deep Phosphor Polygon Trails + 3D Neon Depth-Ribbon Tunnel"
      elsif idx == 7
        "486-Vert / 768-Tri Spherical-Harmonic Cube-to-Flower Morph + Blinn-Phong Gouraud"
      elsif idx == 8
        "RGB Additive Cones + CMY Subtractive Filters + 2-Pass Stained Glass + COLCLAMP=0"
      elsif idx == 9
        "View-Aligned 3D RGB Cube Volume + 3D HSV Cone/Helix + 20-Slice STQ Nebula Tomography"
      else
        "Planar 3D Mirror Scale(1,-1,1) + STQ Glass Floor + Rose Window + Additive God-Rays"
      end
    end

    def self.category_badge(idx : Int32) : String
      if idx <= 2
        "PS2 TECH"
      elsif idx <= 7
        "SCREENSAVER"
      else
        "3D GL BLEND"
      end
    end

    def menu_idle_remaining : Int32
      rem = Config::MENU_IDLE_LAUNCH_SEC - @clock.mode_seconds
      rem < 0 ? 0 : rem
    end

    def demo_time_remaining : Int32
      rem = Config::DEMO_PLAY_DURATION_SEC - @clock.mode_seconds
      rem < 0 ? 0 : rem
    end

    def show_overlay_banner? : Bool
      return false if @active_idx < 0
      @banner_timer > 0 || demo_time_remaining <= 5 ||
        pad_down?(Button::L2) || pad_down?(Button::R2)
    end

    private def pad_pressed?(btn : Button) : Bool
      Citrine.button_pressed?(0, btn) || Citrine.button_pressed?(1, btn)
    end

    private def pad_down?(btn : Button) : Bool
      Citrine.button_down?(0, btn) || Citrine.button_down?(1, btn)
    end

    private def pad_analog_x : Float32
      a0 = Citrine.get_analog(0, 0)
      a1 = Citrine.get_analog(1, 0)
      a0.abs >= a1.abs ? a0 : a1
    end

    private def pad_analog_y : Float32
      a0 = Citrine.get_analog(0, 1)
      a1 = Citrine.get_analog(1, 1)
      a0.abs >= a1.abs ? a0 : a1
    end

    # Executes at the TOP of each `Citrine.main_loop` iteration (outside `begin_drawing..end_drawing`)!
    def step_frame
      # 1. Execute any queued code overlay load / offload cleanly before stepping or opening GS frame!
      if @pending_action == 1
        perform_load_overlay(@pending_target_idx)
        @pending_action = 0
      elsif @pending_action == 2
        perform_unload_to_menu
        @pending_action = 0
      end

      @clock.begin_frame
      @frame_count += 1
      @mount_error_timer -= 1 if @mount_error_timer > 0

      if @active_idx >= 0 && Citrine.overlay_loaded?
        step_active_overlay_mode
      else
        @active_idx = -1
        step_menu_mode
      end

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        sample_telemetry
        emit_heartbeat_log
      end
    end

    private def any_menu_activity? : Bool
      return true if pad_pressed?(Button::Select) || pad_pressed?(Button::L1) || pad_pressed?(Button::R1)
      lx = pad_analog_x
      ly = pad_analog_y
      lx.abs > 0.28_f32 || ly.abs > 0.28_f32
    end

    private def step_menu_mode
      @exit_chord_frames = 0
      want_dir = 0
      if pad_down?(Button::Up)
        want_dir = -1
      elsif pad_down?(Button::Down)
        want_dir = 1
      end

      if pad_pressed?(Button::Up)
        @selected_idx = (@selected_idx - 1 + Config::NUM_EXAMPLES) % Config::NUM_EXAMPLES
        @nav_hold_dir = -1
        @nav_hold_frames = 0
        @clock.reset_mode_timer
      elsif pad_pressed?(Button::Down)
        @selected_idx = (@selected_idx + 1) % Config::NUM_EXAMPLES
        @nav_hold_dir = 1
        @nav_hold_frames = 0
        @clock.reset_mode_timer
      elsif want_dir != 0
        if want_dir != @nav_hold_dir
          @nav_hold_dir = want_dir
          @nav_hold_frames = 0
        else
          @nav_hold_frames += 1
          if @nav_hold_frames >= 18 && ((@nav_hold_frames - 18) % 6 == 0)
            @selected_idx = (@selected_idx + want_dir + Config::NUM_EXAMPLES) % Config::NUM_EXAMPLES
          end
        end
        @clock.reset_mode_timer
      else
        @nav_hold_dir = 0
        @nav_hold_frames = 0
        if pad_pressed?(Button::Left)
          @selected_idx = (@selected_idx - 4 + Config::NUM_EXAMPLES) % Config::NUM_EXAMPLES
          @clock.reset_mode_timer
        elsif pad_pressed?(Button::Right)
          @selected_idx = (@selected_idx + 4) % Config::NUM_EXAMPLES
          @clock.reset_mode_timer
        elsif any_menu_activity?
          @clock.reset_mode_timer
        end
      end

      if pad_pressed?(Button::Square)
        @playlist.toggle_shuffle
        @clock.reset_mode_timer
      end

      if pad_pressed?(Button::Cross) || pad_pressed?(Button::Circle) || pad_pressed?(Button::Start)
        # Launch user-highlighted example directly (and continue 3-min rotation afterward)
        @showcase_mode = true
        @playlist.record_manual_pick(@selected_idx)
        queue_load(@selected_idx)
      elsif pad_pressed?(Button::Triangle)
        # Start randomized 3-minute showcase immediately!
        @showcase_mode = true
        nxt = @playlist.draw_next_index
        @selected_idx = nxt
        queue_load(nxt)
      elsif @clock.mode_seconds >= Config::MENU_IDLE_LAUNCH_SEC
        # Left alone with no buttons pressed for 12s -> auto-start 3-minute shuffled showcase!
        @showcase_mode = true
        nxt = @playlist.draw_next_index
        @selected_idx = nxt
        queue_load(nxt)
      end
    end

    private def step_active_overlay_mode
      @banner_timer -= 1 if @banner_timer > 0

      if pad_down?(Button::Triangle) && pad_down?(Button::Circle)
        @exit_chord_frames += 1
      else
        @exit_chord_frames = 0
      end

      if pad_pressed?(Button::Start) || @exit_chord_frames >= 18
        # Offload active overlay code/rodata/bss/fibers/VRAM back to 0 B and return to menu!
        @exit_chord_frames = 0
        @pending_action = 2
        return
      elsif pad_pressed?(Button::R1)
        nxt = @playlist.step_manual(@active_idx, 1)
        @selected_idx = nxt
        queue_load(nxt)
        return
      elsif pad_pressed?(Button::L1)
        prv = @playlist.step_manual(@active_idx, -1)
        @selected_idx = prv
        queue_load(prv)
        return
      elsif @showcase_mode && @clock.mode_seconds >= Config::DEMO_PLAY_DURATION_SEC
        # 3 minutes (180s) elapsed -> offload current example & load next shuffled example!
        nxt = @playlist.draw_next_index
        @selected_idx = nxt
        queue_load(nxt)
        return
      end

      Citrine.overlay_step
    end

    private def queue_load(idx : Int32)
      @pending_target_idx = idx
      @pending_action = 1
    end

    private def perform_load_overlay(idx : Int32)
      path = MenuApp.disc_path(idx)
      seed = @playlist.mint_fresh_demo_seed
      ok = Citrine.overlay_load(path, seed)
      if ok != 0
        @active_idx = idx
        @active_seed = seed
        @loads_count += 1
        @banner_timer = Config::BANNER_SHOW_FRAMES
        @mount_error_timer = 0
        @clock.reset_mode_timer
        sample_telemetry
        log_overlay_mount(idx, path, seed)
      else
        @active_idx = -1
        @mount_error_timer = 240
        @clock.reset_mode_timer
        sample_telemetry
        debug_puts "[MENU] ERROR: Failed to mount overlay"
      end
    end

    private def perform_unload_to_menu
      prev_idx = @active_idx
      Citrine.overlay_unload
      @active_idx = -1
      @active_seed = 0_u32
      @unloads_count += 1
      @banner_timer = 0
      @clock.reset_mode_timer
      sample_telemetry
      log_overlay_unmount(prev_idx)
    end

    private def log_overlay_mount(idx : Int32, path : String, seed : UInt32)
      Citrine.make_vm_context(:menu_mount_log) do
        msg = "[MENU] LOADED ID=#{Citrine.overlay_active_id} IDX=#{idx + 1} PATH=#{path} CODE_B=#{@ovl_code_bytes} RO_B=#{@ovl_rodata_bytes} SEED=#{seed} LIVE_B=#{@live_heap_bytes} VRAM_FREE=#{@vram_free_blocks}"
        debug_puts msg
      end
    end

    private def log_overlay_unmount(prev_idx : Int32)
      Citrine.make_vm_context(:menu_unmount_log) do
        msg = "[MENU] OFFLOADED PREV_IDX=#{prev_idx + 1} ACTIVE_ID=#{Citrine.overlay_active_id} CODE_B=#{@ovl_code_bytes} RO_B=#{@ovl_rodata_bytes} LIVE_B=#{@live_heap_bytes} VRAM_FREE=#{@vram_free_blocks}"
        debug_puts msg
      end
    end

    private def emit_heartbeat_log
      c_str = @canaries_ok ? "OK" : "FAIL"
      ovl_id = Citrine.overlay_active_id
      Citrine.make_vm_context(:menu_heartbeat) do
        msg = "[SOAK] FRAME=#{@frame_count} OVL_ID=#{ovl_id} CODE_B=#{@ovl_code_bytes} RO_B=#{@ovl_rodata_bytes} LOADS=#{@loads_count} UNLOADS=#{@unloads_count} LIVE_B=#{@live_heap_bytes} VRAM_FREE=#{@vram_free_blocks} GC=#{@gc_cycles} EXPM=#{@explicit_allocs} CANARY=#{c_str} TIME=00:#{(@clock.total_seconds // 60) % 60}:#{@clock.total_seconds % 60} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
        debug_puts msg
      end
    end

    def sample_telemetry
      c0 = Pointer(UInt32).new(0x70000000_u32)[0]
      c1 = Pointer(UInt32).new(0x70003000_u32)[0]
      c2 = Pointer(UInt32).new(0x70003FFC_u32)[0]
      c3 = Pointer(UInt32).new(0x0047FFF0_u32)[0]
      c4 = Pointer(UInt32).new(0x01F00000_u32)[0]
      base_ok = (c0 == 0xDEADBEEF_u32) && (c1 == 0xCAFEBABE_u32) && (c2 == 0xDEADC0DE_u32) &&
                (c3 == 0xC1725C2A_u32) && (c4 == 0xBEEFCAFE_u32)
      if Citrine.overlay_loaded?
        oc0 = Pointer(UInt32).new(0x002C003C_u32)[0]
        oc1 = Pointer(UInt32).new(0x003DFFF0_u32)[0]
        @canaries_ok = base_ok && (oc0 == 0xC1720F1A_u32) && (oc1 == 0xC1720F1B_u32)
      else
        @canaries_ok = base_ok
      end

      heap_top = Pointer(UInt32).new(0x7000008C_u32)[0]
      free_b = Pointer(UInt32).new(0x700000B4_u32)[0]
      mapped = heap_top >= 0x00A00000_u32 ? (heap_top - 0x00A00000_u32) : 0_u32
      @live_heap_bytes = mapped > free_b ? (mapped - free_b).to_i32 : 0
      @gc_cycles = Pointer(UInt32).new(0x700000B8_u32)[0].to_i32
      @explicit_allocs = Pointer(UInt32).new(0x700000BC_u32)[0].to_i32
      @vram_free_blocks = Citrine.texture_query(0_u32, 7)
      @ovl_code_bytes = Citrine.overlay_code_bytes
      @ovl_rodata_bytes = Citrine.overlay_rodata_bytes
    end

    def free
      Citrine.overlay_unload if Citrine.overlay_loaded?
      @playlist.free
    end
  end
end
