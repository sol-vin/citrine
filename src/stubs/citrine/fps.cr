# Citrine Configurable Callback-Driven 3D First-Person Controller & Split-Screen Rig
# Modular engine abstraction - require "citrine/fps"

require "../citrine"
require "citrine/math"
require "citrine/draw3d"
require "citrine/collision3d"
require "citrine/input/usb"

module Citrine
  module FPS
    # Locomotion physics solver mode for `FPSController3D`.
    enum MovementMode : UInt8
      Grounded = 0 # Quake/GoldSrc ground friction, air-strafe wish acceleration, gravity & stair step-up
      Fly      = 1 # 6-DOF flight with world collision sliding and smooth 3D damping (zero gravity)
      Noclip   = 2 # Free-camera 6-DOF flight ignoring solid world geometry (still evaluates triggers if enabled)
      Custom   = 3 # Delegates locomotion integration entirely to `#custom_physics` callback
    end

    # Hardware GS scissored split-screen layout presets (`640x448` EDTV 480p / NTSC or `640x512` PAL).
    enum SplitLayout : UInt8
      Full         = 0 # 1P: Full screen (640x448)
      Horizontal2P = 1 # 2P: Top / Bottom widescreen bands (640x224 each)
      Vertical2P   = 2 # 2P: Left / Right columns (320x448 each)
      Triple3P     = 3 # 3P: Top-wide Player 1 (640x224) + Bottom-Left P2 (320x224) + Bottom-Right P3 (320x224)
      Quad4P       = 4 # 4P: Four 4:3 quadrants (320x224 each)
    end

    # Scissored sub-viewport rectangle in GS screen pixels (`0..640` x `0..448/512`).
    # Allocated as a lightweight value struct in Tier-1 Scratch (`0` Managed Heap bytes).
    struct Viewport
      property x : Int32
      property y : Int32
      property width : Int32
      property height : Int32

      def initialize(
        @x : Int32 = 0,
        @y : Int32 = 0,
        @width : Int32 = 640,
        @height : Int32 = 448,
      )
      end

      def center_x : Int32
        @x + (@width >> 1)
      end

      def center_y : Int32
        @y + (@height >> 1)
      end

      def right : Int32
        @x + @width
      end

      def bottom : Int32
        @y + @height
      end

      def aspect : Float32
        h = @height > 0 ? @height : 1
        @width.to_f32 / h.to_f32
      end

      # Computes the sub-viewport rectangle for `player_idx` (`0..3`) under `layout`.
      def self.for_split(
        layout : SplitLayout,
        player_idx : Int32,
        screen_w : Int32 = 640,
        screen_h : Int32 = 448,
      ) : Viewport
        hw = screen_w >> 1
        hh = screen_h >> 1
        idx = player_idx.clamp(0, 3)
        case layout
        when SplitLayout::Horizontal2P
          idx == 0 ? Viewport.new(0, 0, screen_w, hh) : Viewport.new(0, hh, screen_w, screen_h - hh)
        when SplitLayout::Vertical2P
          idx == 0 ? Viewport.new(0, 0, hw, screen_h) : Viewport.new(hw, 0, screen_w - hw, screen_h)
        when SplitLayout::Triple3P
          if idx == 0
            Viewport.new(0, 0, screen_w, hh)
          elsif idx == 1
            Viewport.new(0, hh, hw, screen_h - hh)
          else
            Viewport.new(hw, hh, screen_w - hw, screen_h - hh)
          end
        when SplitLayout::Quad4P
          vx = (idx & 1) == 0 ? 0 : hw
          vy = (idx & 2) == 0 ? 0 : hh
          vw = (idx & 1) == 0 ? hw : (screen_w - hw)
          vh = (idx & 2) == 0 ? hh : (screen_h - hh)
          Viewport.new(vx, vy, vw, vh)
        else
          Viewport.new(0, 0, screen_w, screen_h)
        end
      end
    end

    # Normalized single-frame controller/keyboard/AI input snapshot passed through
    # `#input_provider` and `#input_filter` callbacks (`0` Managed Heap bytes).
    struct FPSInputSample
      FLAG_JUMP_PRESSED      =   1_u32
      FLAG_JUMP_DOWN         =   2_u32
      FLAG_SPRINT_DOWN       =   4_u32
      FLAG_CROUCH_DOWN       =   8_u32
      FLAG_CROUCH_PRESSED    =  16_u32
      FLAG_PRIMARY_PRESSED   =  32_u32
      FLAG_PRIMARY_DOWN      =  64_u32
      FLAG_SECONDARY_PRESSED = 128_u32
      FLAG_SECONDARY_DOWN    = 256_u32

      property move_x : Float32
      property move_fwd : Float32
      property move_up : Float32
      property look_x : Float32
      property look_y : Float32
      property flags : UInt32

      def initialize(
        @move_x : Float32 = 0.0_f32,
        @move_fwd : Float32 = 0.0_f32,
        @move_up : Float32 = 0.0_f32,
        @look_x : Float32 = 0.0_f32,
        @look_y : Float32 = 0.0_f32,
        jump_pressed : Bool = false,
        jump_down : Bool = false,
        sprint_down : Bool = false,
        crouch_down : Bool = false,
        crouch_pressed : Bool = false,
        primary_pressed : Bool = false,
        primary_down : Bool = false,
        secondary_pressed : Bool = false,
        secondary_down : Bool = false,
      )
        f = 0_u32
        f |= FLAG_JUMP_PRESSED if jump_pressed
        f |= FLAG_JUMP_DOWN if jump_down
        f |= FLAG_SPRINT_DOWN if sprint_down
        f |= FLAG_CROUCH_DOWN if crouch_down
        f |= FLAG_CROUCH_PRESSED if crouch_pressed
        f |= FLAG_PRIMARY_PRESSED if primary_pressed
        f |= FLAG_PRIMARY_DOWN if primary_down
        f |= FLAG_SECONDARY_PRESSED if secondary_pressed
        f |= FLAG_SECONDARY_DOWN if secondary_down
        @flags = f
      end

      def self.from_raw(
        move_x : Float32,
        move_fwd : Float32,
        move_up : Float32,
        look_x : Float32,
        look_y : Float32,
        flags : UInt32,
      ) : FPSInputSample
        s = FPSInputSample.new(move_x, move_fwd, move_up, look_x, look_y)
        s.flags = flags
        s
      end

      def jump_pressed : Bool
        (@flags & FLAG_JUMP_PRESSED) != 0_u32
      end

      def jump_pressed=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_JUMP_PRESSED) : (@flags & ~FLAG_JUMP_PRESSED)
        v
      end

      def jump_down : Bool
        (@flags & FLAG_JUMP_DOWN) != 0_u32
      end

      def jump_down=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_JUMP_DOWN) : (@flags & ~FLAG_JUMP_DOWN)
        v
      end

      def sprint_down : Bool
        (@flags & FLAG_SPRINT_DOWN) != 0_u32
      end

      def sprint_down=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_SPRINT_DOWN) : (@flags & ~FLAG_SPRINT_DOWN)
        v
      end

      def crouch_down : Bool
        (@flags & FLAG_CROUCH_DOWN) != 0_u32
      end

      def crouch_down=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_CROUCH_DOWN) : (@flags & ~FLAG_CROUCH_DOWN)
        v
      end

      def crouch_pressed : Bool
        (@flags & FLAG_CROUCH_PRESSED) != 0_u32
      end

      def crouch_pressed=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_CROUCH_PRESSED) : (@flags & ~FLAG_CROUCH_PRESSED)
        v
      end

      def primary_pressed : Bool
        (@flags & FLAG_PRIMARY_PRESSED) != 0_u32
      end

      def primary_pressed=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_PRIMARY_PRESSED) : (@flags & ~FLAG_PRIMARY_PRESSED)
        v
      end

      def primary_down : Bool
        (@flags & FLAG_PRIMARY_DOWN) != 0_u32
      end

      def primary_down=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_PRIMARY_DOWN) : (@flags & ~FLAG_PRIMARY_DOWN)
        v
      end

      def secondary_pressed : Bool
        (@flags & FLAG_SECONDARY_PRESSED) != 0_u32
      end

      def secondary_pressed=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_SECONDARY_PRESSED) : (@flags & ~FLAG_SECONDARY_PRESSED)
        v
      end

      def secondary_down : Bool
        (@flags & FLAG_SECONDARY_DOWN) != 0_u32
      end

      def secondary_down=(v : Bool) : Bool
        @flags = v ? (@flags | FLAG_SECONDARY_DOWN) : (@flags & ~FLAG_SECONDARY_DOWN)
        v
      end
    end

    # Remappable DualShock 2 button & stick layout descriptor (`-1` unbinds any button slot).
    struct FPSBindings
      property jump_button : Int32
      property crouch_button : Int32
      property sprint_button : Int32
      property primary_button_a : Int32
      property primary_button_b : Int32
      property primary_button_c : Int32
      property secondary_button_a : Int32
      property secondary_button_b : Int32
      property secondary_button_c : Int32
      property dpad_turn : Bool
      property southpaw : Bool
      property invert_look_x : Bool
      property invert_look_y : Bool
      property deadzone : Float32

      def initialize(
        jump_button : Button | Int32 = Button::Triangle,
        crouch_button : Button | Int32 = Button::L2,
        sprint_button : Button | Int32 = Button::L3,
        primary_button_a : Button | Int32 = Button::Cross,
        primary_button_b : Button | Int32 = Button::R1,
        primary_button_c : Button | Int32 = Button::R2,
        secondary_button_a : Button | Int32 = Button::Circle,
        secondary_button_b : Button | Int32 = Button::Square,
        secondary_button_c : Button | Int32 = Button::L1,
        @dpad_turn : Bool = false,
        @southpaw : Bool = false,
        @invert_look_x : Bool = false,
        @invert_look_y : Bool = false,
        @deadzone : Float32 = 0.18_f32,
      )
        @jump_button = jump_button.is_a?(Button) ? jump_button.value.to_i32 : jump_button
        @crouch_button = crouch_button.is_a?(Button) ? crouch_button.value.to_i32 : crouch_button
        @sprint_button = sprint_button.is_a?(Button) ? sprint_button.value.to_i32 : sprint_button
        @primary_button_a = primary_button_a.is_a?(Button) ? primary_button_a.value.to_i32 : primary_button_a
        @primary_button_b = primary_button_b.is_a?(Button) ? primary_button_b.value.to_i32 : primary_button_b
        @primary_button_c = primary_button_c.is_a?(Button) ? primary_button_c.value.to_i32 : primary_button_c
        @secondary_button_a = secondary_button_a.is_a?(Button) ? secondary_button_a.value.to_i32 : secondary_button_a
        @secondary_button_b = secondary_button_b.is_a?(Button) ? secondary_button_b.value.to_i32 : secondary_button_b
        @secondary_button_c = secondary_button_c.is_a?(Button) ? secondary_button_c.value.to_i32 : secondary_button_c
      end

      # Modern console shooter preset (`Cross` = Jump, `R1`/`R2` = Primary, `L1` = Secondary, `Circle` = Crouch, `L3` = Sprint).
      def self.tactical_shooter : FPSBindings
        FPSBindings.new(
          jump_button: Button::Cross,
          crouch_button: Button::Circle,
          sprint_button: Button::L3,
          primary_button_a: Button::R1,
          primary_button_b: Button::R2,
          primary_button_c: -1,
          secondary_button_a: Button::L1,
          secondary_button_b: Button::Square,
          secondary_button_c: -1
        )
      end
    end

    # Configurable, callback-extensible, zero-heap-churn 3D first-person character controller supporting:
    # - Multi-controller isolation (`port: 0..3`, legacy dual-pad `port: -1`, or padless/AI `port: -2`)
    # - Hardware GS scissored split-screen sub-viewports (`#viewport`, `#render_viewport`, `SplitScreenRig`)
    # - Remappable `FPSBindings` + optional USB Keyboard/Mouse + procedural AI/replay `#input_provider`
    # - `MovementMode` (`Grounded`, `Fly`, `Noclip`, `Custom`), sprint, ceiling-checked crouch, coyote time & jump buffer
    # - Per-player 128-collider trigger tracking (no split-screen trigger clobbering!) & `body_collider_index` hull exclusion
    # - 20+ first-class `Proc` / `&block` callbacks for locomotion, triggers, gaze interaction, camera modifiers & HUD
    class FPSController3D
      PORT_ANY_DUAL = -1 # Legacy single-player convenience: accepts input from either Port 0 or Port 1
      PORT_DISABLED = -2 # Disables DualShock polling (for USB Keyboard/Mouse-only or AI-bot `input_provider` players)

      @px : Float32
      @py : Float32
      @pz : Float32
      @vx : Float32
      @vy : Float32
      @vz : Float32
      @hx : Float32
      @hy : Float32
      @hz : Float32
      @stand_hy : Float32
      @stand_eye_offset : Float32
      @active_eye_offset : Float32

      # Player & Hardware Routing
      property player_index : Int32
      property port : Int32
      property use_keyboard_mouse : Bool
      property movement_mode : MovementMode

      # Orientation & Camera
      property yaw : Float32
      property pitch : Float32
      property min_pitch : Float32
      property max_pitch : Float32
      property roll_deg : Float32
      property fov : Float32

      # Movement & Hull Tuning (GoldSrc defaults)
      property forward_speed : Float32
      property side_speed : Float32
      property fly_vertical_speed : Float32
      property max_speed : Float32
      property max_air_speed : Float32
      property acceleration : Float32
      property air_acceleration : Float32
      property friction : Float32
      property stop_speed : Float32
      property gravity : Float32
      property jump_height : Float32
      property step_height : Float32
      property jump_enabled : Bool
      property coyote_time : Float32
      property jump_buffer_time : Float32

      # Sprint, Crouch, Head-Bob & Rumble
      property sprint_enabled : Bool
      property sprint_multiplier : Float32
      getter sprinting : Bool

      property crouch_enabled : Bool
      property crouch_toggle : Bool
      property crouch_hull_half_y : Float32
      property crouch_eye_offset : Float32
      property crouch_speed_multiplier : Float32
      property crouch_lerp_speed : Float32
      getter crouching : Bool

      property head_bob_enabled : Bool
      property head_bob_amplitude : Float32
      property head_bob_frequency : Float32
      getter head_bob_phase : Float32

      property rumble_enabled : Bool

      # Collision & Trigger Masks
      property collision_mask : UInt16
      property trigger_mask : UInt16
      property body_collider_index : Int32
      property sync_world_triggers : Bool

      # Look & Interaction Tuning
      property look_sensitivity : Float32
      property pitch_sensitivity_scale : Float32
      property mouse_sensitivity : Float32
      property interact_radius : Float32
      property interact_range : Float32
      property interact_mask : UInt16
      property locked : Bool

      # Live Readout State
      getter on_floor : Bool
      getter still_time : Float32
      getter air_time : Float32
      getter focused_user_id : Int32
      getter prev_focused_user_id : Int32
      getter focused_collider_index : Int32
      getter prev_focused_collider_index : Int32
      getter focused_distance : Float32
      getter focused_tag_hash : UInt32
      property held_rigid_slot : Int32
      property footstep_interval : Float32
      getter footstep_triggered : Bool
      getter footstep_count : Int32
      getter mouse_lmb_just_pressed : Bool
      getter mouse_rmb_just_pressed : Bool

      # Scalar storage for zero-heap-promotion structs (Viewport, Bindings, InputSample, CastHit, Per-Player Triggers)
      @vp_x : Int32
      @vp_y : Int32
      @vp_w : Int32
      @vp_h : Int32

      @bind_jump_btn : Int32
      @bind_crouch_btn : Int32
      @bind_sprint_btn : Int32
      @bind_primary_a : Int32
      @bind_primary_b : Int32
      @bind_primary_c : Int32
      @bind_secondary_a : Int32
      @bind_secondary_b : Int32
      @bind_secondary_c : Int32
      @bind_dpad_turn : Bool
      @bind_southpaw : Bool
      @bind_invert_look_x : Bool
      @bind_invert_look_y : Bool
      @bind_deadzone : Float32

      @in_move_x : Float32
      @in_move_fwd : Float32
      @in_move_up : Float32
      @in_look_x : Float32
      @in_look_y : Float32
      @in_flags : UInt32

      @focused_px : Float32
      @focused_py : Float32
      @focused_pz : Float32
      @focused_nx : Float32
      @focused_ny : Float32
      @focused_nz : Float32

      @trig_prev0 : UInt32
      @trig_prev1 : UInt32
      @trig_prev2 : UInt32
      @trig_prev3 : UInt32
      @trig_curr0 : UInt32
      @trig_curr1 : UInt32
      @trig_curr2 : UInt32
      @trig_curr3 : UInt32
      @last_world : Collision3D::CollisionWorld3D?

      @footstep_accum : Float32
      @coyote_timer : Float32
      @jump_buffer_timer : Float32
      @rumble_timer : Float32
      @rumble_active : Bool
      @crouch_toggled_on : Bool
      @prev_mouse_lmb : Bool
      @prev_mouse_rmb : Bool
      @@last_usb_poll_frame : Int32 = -1
      @@usb_poll_tick : Int32 = 0

      # =======================================================================
      # First-Class Proc Callbacks (Property + Idiomatic `&block` Registration)
      # =======================================================================
      property input_provider : Proc(FPSController3D, Float32, FPSInputSample)? = nil
      property input_filter : Proc(FPSController3D, FPSInputSample, FPSInputSample)? = nil
      property look_curve : Proc(Float32, Float32)? = nil
      property on_pre_step : Proc(FPSController3D, Float32, Nil)? = nil
      property custom_physics : Proc(FPSController3D, Collision3D::CollisionWorld3D, FPSInputSample, Float32, Nil)? = nil
      property on_post_step : Proc(FPSController3D, Float32, Nil)? = nil
      property can_jump : Proc(FPSController3D, Bool)? = nil
      property on_jump : Proc(FPSController3D, Nil)? = nil
      property on_land : Proc(FPSController3D, Float32, Nil)? = nil
      property on_footstep : Proc(FPSController3D, Int32, Nil)? = nil
      property on_crouch_change : Proc(FPSController3D, Bool, Nil)? = nil
      property on_sprint_change : Proc(FPSController3D, Bool, Nil)? = nil
      property on_wall_hit : Proc(FPSController3D, Vector3, Float32, Nil)? = nil
      property on_trigger_enter : Proc(FPSController3D, Int32, Int32, Nil)? = nil
      property on_trigger_stay : Proc(FPSController3D, Int32, Int32, Float32, Nil)? = nil
      property on_trigger_exit : Proc(FPSController3D, Int32, Int32, Nil)? = nil
      property on_focus_enter : Proc(FPSController3D, Collision3D::CastHit, Nil)? = nil
      property on_focus_exit : Proc(FPSController3D, Int32, Int32, Nil)? = nil
      property on_primary_interact : Proc(FPSController3D, Collision3D::CastHit, Nil)? = nil
      property on_secondary_interact : Proc(FPSController3D, Collision3D::CastHit, Nil)? = nil
      property camera_modifier : Proc(FPSController3D, Camera3D, Camera3D)? = nil
      property on_render_3d : Proc(FPSController3D, Camera3D, Viewport, Nil)? = nil
      property on_render_hud : Proc(FPSController3D, Viewport, Nil)? = nil

      def initialize(
        spawn_pos : Vector3 = Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        @yaw : Float32 = 0.0_f32,
        @pitch : Float32 = 0.0_f32,
        @player_index : Int32 = 0,
        port : Int32 = PORT_ANY_DUAL,
        use_keyboard_mouse : Bool? = nil,
      )
        @px = spawn_pos.x
        @py = spawn_pos.y
        @pz = spawn_pos.z
        @vx = 0.0_f32
        @vy = 0.0_f32
        @vz = 0.0_f32
        @port = port
        @use_keyboard_mouse = use_keyboard_mouse.nil? ? (@player_index == 0) : use_keyboard_mouse.not_nil!
        @movement_mode = MovementMode::Grounded

        @min_pitch = -1.48_f32
        @max_pitch = 1.48_f32
        @roll_deg = 0.0_f32
        @fov = 90.0_f32

        @hx = 0.4065_f32
        @hy = 0.9145_f32
        @hz = 0.4065_f32
        @stand_hy = 0.9145_f32
        @stand_eye_offset = 0.711_f32
        @active_eye_offset = 0.711_f32

        @forward_speed = 10.16_f32
        @side_speed = 10.16_f32
        @fly_vertical_speed = 8.128_f32
        @max_speed = 8.128_f32
        @max_air_speed = 0.762_f32
        @acceleration = 10.0_f32
        @air_acceleration = 10.0_f32
        @friction = 4.0_f32
        @stop_speed = 2.54_f32
        @gravity = 20.32_f32
        @jump_height = 1.143_f32
        @step_height = 0.457_f32
        @jump_enabled = false
        @coyote_time = 0.08_f32
        @jump_buffer_time = 0.08_f32

        @sprint_enabled = false
        @sprint_multiplier = 1.45_f32
        @sprinting = false

        @crouch_enabled = false
        @crouch_toggle = false
        @crouch_hull_half_y = 0.52_f32
        @crouch_eye_offset = 0.38_f32
        @crouch_speed_multiplier = 0.55_f32
        @crouch_lerp_speed = 12.0_f32
        @crouching = false
        @crouch_toggled_on = false

        @head_bob_enabled = false
        @head_bob_amplitude = 0.035_f32
        @head_bob_frequency = 9.5_f32
        @head_bob_phase = 0.0_f32

        @rumble_enabled = true
        @rumble_timer = 0.0_f32
        @rumble_active = false

        @collision_mask = Collision3D::LAYER_WORLD
        @trigger_mask = Collision3D::LAYER_EXIT | Collision3D::LAYER_INTERACT | Collision3D::LAYER_WORLD
        @body_collider_index = -1
        @sync_world_triggers = (@player_index == 0)

        @look_sensitivity = 2.65_f32
        @pitch_sensitivity_scale = 0.80_f32
        @mouse_sensitivity = 0.0032_f32
        @interact_radius = 0.08_f32
        @interact_range = 2.10_f32
        @interact_mask = Collision3D::LAYER_INTERACT
        @locked = false

        @vp_x = 0
        @vp_y = 0
        @vp_w = 640
        @vp_h = 448

        @bind_jump_btn = Button::Triangle.value.to_i32
        @bind_crouch_btn = Button::L2.value.to_i32
        @bind_sprint_btn = Button::L3.value.to_i32
        @bind_primary_a = Button::Cross.value.to_i32
        @bind_primary_b = Button::R1.value.to_i32
        @bind_primary_c = Button::R2.value.to_i32
        @bind_secondary_a = Button::Circle.value.to_i32
        @bind_secondary_b = Button::Square.value.to_i32
        @bind_secondary_c = Button::L1.value.to_i32
        @bind_dpad_turn = false
        @bind_southpaw = false
        @bind_invert_look_x = false
        @bind_invert_look_y = false
        @bind_deadzone = 0.18_f32

        @in_move_x = 0.0_f32
        @in_move_fwd = 0.0_f32
        @in_move_up = 0.0_f32
        @in_look_x = 0.0_f32
        @in_look_y = 0.0_f32
        @in_flags = 0_u32

        @on_floor = false
        @still_time = 0.0_f32
        @air_time = 0.0_f32
        @focused_user_id = -1
        @prev_focused_user_id = -1
        @focused_collider_index = -1
        @prev_focused_collider_index = -1
        @focused_distance = Float32::MAX
        @focused_tag_hash = 0_u32
        @focused_px = 0.0_f32
        @focused_py = 0.0_f32
        @focused_pz = 0.0_f32
        @focused_nx = 0.0_f32
        @focused_ny = 1.0_f32
        @focused_nz = 0.0_f32

        @trig_prev0 = 0_u32
        @trig_prev1 = 0_u32
        @trig_prev2 = 0_u32
        @trig_prev3 = 0_u32
        @trig_curr0 = 0_u32
        @trig_curr1 = 0_u32
        @trig_curr2 = 0_u32
        @trig_curr3 = 0_u32
        @last_world = nil

        @held_rigid_slot = -1
        @footstep_interval = 0.42_f32
        @footstep_accum = 0.0_f32
        @footstep_triggered = false
        @footstep_count = 0
        @coyote_timer = 0.0_f32
        @jump_buffer_timer = 0.0_f32
        @prev_mouse_lmb = false
        @prev_mouse_rmb = false
        @mouse_lmb_just_pressed = false
        @mouse_rmb_just_pressed = false
      end

      # Idiomatic `&block` callback registration overloads (coexist with `ctrl.on_jump` / `ctrl.on_jump = proc`)
      def input_provider(&block : FPSController3D, Float32 -> FPSInputSample) : Nil
        @input_provider = block
        nil
      end

      def input_filter(&block : FPSController3D, FPSInputSample -> FPSInputSample) : Nil
        @input_filter = block
        nil
      end

      def look_curve(&block : Float32 -> Float32) : Nil
        @look_curve = block
        nil
      end

      def on_pre_step(&block : FPSController3D, Float32 -> Nil) : Nil
        @on_pre_step = block
        nil
      end

      def custom_physics(&block : FPSController3D, Collision3D::CollisionWorld3D, FPSInputSample, Float32 -> Nil) : Nil
        @custom_physics = block
        nil
      end

      def on_post_step(&block : FPSController3D, Float32 -> Nil) : Nil
        @on_post_step = block
        nil
      end

      def can_jump(&block : FPSController3D -> Bool) : Nil
        @can_jump = block
        nil
      end

      def on_jump(&block : FPSController3D -> Nil) : Nil
        @on_jump = block
        nil
      end

      def on_land(&block : FPSController3D, Float32 -> Nil) : Nil
        @on_land = block
        nil
      end

      def on_footstep(&block : FPSController3D, Int32 -> Nil) : Nil
        @on_footstep = block
        nil
      end

      def on_crouch_change(&block : FPSController3D, Bool -> Nil) : Nil
        @on_crouch_change = block
        nil
      end

      def on_sprint_change(&block : FPSController3D, Bool -> Nil) : Nil
        @on_sprint_change = block
        nil
      end

      def on_wall_hit(&block : FPSController3D, Vector3, Float32 -> Nil) : Nil
        @on_wall_hit = block
        nil
      end

      def on_trigger_enter(&block : FPSController3D, Int32, Int32 -> Nil) : Nil
        @on_trigger_enter = block
        nil
      end

      def on_trigger_stay(&block : FPSController3D, Int32, Int32, Float32 -> Nil) : Nil
        @on_trigger_stay = block
        nil
      end

      def on_trigger_exit(&block : FPSController3D, Int32, Int32 -> Nil) : Nil
        @on_trigger_exit = block
        nil
      end

      def on_focus_enter(&block : FPSController3D, Collision3D::CastHit -> Nil) : Nil
        @on_focus_enter = block
        nil
      end

      def on_focus_exit(&block : FPSController3D, Int32, Int32 -> Nil) : Nil
        @on_focus_exit = block
        nil
      end

      def on_primary_interact(&block : FPSController3D, Collision3D::CastHit -> Nil) : Nil
        @on_primary_interact = block
        nil
      end

      def on_secondary_interact(&block : FPSController3D, Collision3D::CastHit -> Nil) : Nil
        @on_secondary_interact = block
        nil
      end

      def camera_modifier(&block : FPSController3D, Camera3D -> Camera3D) : Nil
        @camera_modifier = block
        nil
      end

      def on_render_3d(&block : FPSController3D, Camera3D, Viewport -> Nil) : Nil
        @on_render_3d = block
        nil
      end

      def on_render_hud(&block : FPSController3D, Viewport -> Nil) : Nil
        @on_render_hud = block
        nil
      end

      # Clears all registered runtime callbacks on this controller (useful when hot-swapping room overlays).
      def clear_callbacks! : Nil
        @input_provider = nil
        @input_filter = nil
        @look_curve = nil
        @on_pre_step = nil
        @custom_physics = nil
        @on_post_step = nil
        @can_jump = nil
        @on_jump = nil
        @on_land = nil
        @on_footstep = nil
        @on_crouch_change = nil
        @on_sprint_change = nil
        @on_wall_hit = nil
        @on_trigger_enter = nil
        @on_trigger_stay = nil
        @on_trigger_exit = nil
        @on_focus_enter = nil
        @on_focus_exit = nil
        @on_primary_interact = nil
        @on_secondary_interact = nil
        @camera_modifier = nil
        @on_render_3d = nil
        @on_render_hud = nil
        nil
      end

      def eye_offset : Float32
        @stand_eye_offset
      end

      def eye_offset=(v : Float32) : Float32
        @stand_eye_offset = v
        @active_eye_offset = v unless @crouching
        v
      end

      def dpad_turn : Bool
        @bind_dpad_turn
      end

      def dpad_turn=(v : Bool) : Bool
        @bind_dpad_turn = v
        v
      end

      def bindings : FPSBindings
        FPSBindings.new(
          jump_button: @bind_jump_btn,
          crouch_button: @bind_crouch_btn,
          sprint_button: @bind_sprint_btn,
          primary_button_a: @bind_primary_a,
          primary_button_b: @bind_primary_b,
          primary_button_c: @bind_primary_c,
          secondary_button_a: @bind_secondary_a,
          secondary_button_b: @bind_secondary_b,
          secondary_button_c: @bind_secondary_c,
          dpad_turn: @bind_dpad_turn,
          southpaw: @bind_southpaw,
          invert_look_x: @bind_invert_look_x,
          invert_look_y: @bind_invert_look_y,
          deadzone: @bind_deadzone
        )
      end

      def bindings=(b : FPSBindings) : FPSBindings
        @bind_jump_btn = b.jump_button
        @bind_crouch_btn = b.crouch_button
        @bind_sprint_btn = b.sprint_button
        @bind_primary_a = b.primary_button_a
        @bind_primary_b = b.primary_button_b
        @bind_primary_c = b.primary_button_c
        @bind_secondary_a = b.secondary_button_a
        @bind_secondary_b = b.secondary_button_b
        @bind_secondary_c = b.secondary_button_c
        @bind_dpad_turn = b.dpad_turn
        @bind_southpaw = b.southpaw
        @bind_invert_look_x = b.invert_look_x
        @bind_invert_look_y = b.invert_look_y
        @bind_deadzone = b.deadzone.clamp(0.0_f32, 0.85_f32)
        b
      end

      def viewport : Viewport
        Viewport.new(@vp_x, @vp_y, @vp_w, @vp_h)
      end

      def viewport=(vp : Viewport) : Viewport
        @vp_x = vp.x
        @vp_y = vp.y
        @vp_w = vp.width > 0 ? vp.width : 1
        @vp_h = vp.height > 0 ? vp.height : 1
        vp
      end

      def set_viewport(x : Int32, y : Int32, width : Int32, height : Int32) : Nil
        @vp_x = x
        @vp_y = y
        @vp_w = width > 0 ? width : 1
        @vp_h = height > 0 ? height : 1
        nil
      end

      def last_input : FPSInputSample
        FPSInputSample.from_raw(@in_move_x, @in_move_fwd, @in_move_up, @in_look_x, @in_look_y, @in_flags)
      end

      def focused_hit : Collision3D::CastHit
        if @focused_collider_index >= 0
          Collision3D::CastHit.new(
            hit: true,
            distance: @focused_distance,
            point: Vector3.new(@focused_px, @focused_py, @focused_pz),
            normal: Vector3.new(@focused_nx, @focused_ny, @focused_nz),
            user_id: @focused_user_id,
            tag_hash: @focused_tag_hash,
            collider_index: @focused_collider_index
          )
        else
          Collision3D::CastHit.new
        end
      end

      def position : Vector3
        Vector3.new(@px, @py, @pz)
      end

      def position=(v : Vector3) : Vector3
        @px = v.x
        @py = v.y
        @pz = v.z
        v
      end

      def velocity : Vector3
        Vector3.new(@vx, @vy, @vz)
      end

      def velocity=(v : Vector3) : Vector3
        @vx = v.x
        @vy = v.y
        @vz = v.z
        v
      end

      def horizontal_speed : Float32
        Math.sqrt(@vx * @vx + @vz * @vz).to_f32
      end

      def moving? : Bool
        (@vx * @vx + @vz * @vz) > 0.06_f32 || @in_move_x.abs > 0.05_f32 || @in_move_fwd.abs > 0.05_f32
      end

      def is_moving : Bool
        moving?
      end

      def hull_half : Vector3
        Vector3.new(@hx, @hy, @hz)
      end

      def hull_half=(v : Vector3) : Vector3
        @hx = v.x
        @hy = v.y
        @hz = v.z
        @stand_hy = v.y unless @crouching
        v
      end

      def camera : Camera3D
        ep = eye_position
        if @head_bob_enabled && @on_floor
          bob_y = Math.sin(@head_bob_phase).to_f32 * @head_bob_amplitude
          rgt = flat_right
          bob_x = Math.cos(@head_bob_phase * 0.5_f32).to_f32 * (@head_bob_amplitude * 0.45_f32)
          ep = Vector3.new(ep.x + rgt.x * bob_x, ep.y + bob_y, ep.z + rgt.z * bob_x)
        end
        ld = look_direction
        up_vec = if @roll_deg.abs > 0.1_f32
                   rad = @roll_deg * 0.017453292_f32
                   rgt = flat_right
                   cr = Math.cos(rad).to_f32
                   sr = Math.sin(rad).to_f32
                   Vector3.new(rgt.x * sr, cr, rgt.z * sr)
                 else
                   Vector3.up
                 end
        base_cam = Camera3D.new(
          position: ep,
          target: Vector3.new(ep.x + ld.x, ep.y + ld.y, ep.z + ld.z),
          up: up_vec,
          fovy: @fov
        )
        if mod_cb = @camera_modifier
          mod_cb.call(self, base_cam)
        else
          base_cam
        end
      end

      # Executes this controller's scissored 3D + 2D HUD pass on the Graphics Synthesizer.
      def render_viewport(reset_after : Bool = true) : Nil
        vp = viewport
        Citrine.set_viewport(vp.x, vp.y, vp.width, vp.height)
        cam = camera
        if r3d = @on_render_3d
          Citrine.begin_mode_3d(cam)
          r3d.call(self, cam, vp)
          Citrine.end_mode_3d
        end
        if rhud = @on_render_hud
          rhud.call(self, vp)
        end
        Citrine.reset_viewport if reset_after
        nil
      end

      # Scoped block helper setting GS viewport/scissor and `BeginMode3D(camera)` for this player.
      def with_viewport_3d(reset_after : Bool = false, &block : Camera3D, Viewport -> Nil) : Nil
        vp = viewport
        cam = camera
        Citrine.set_viewport(vp.x, vp.y, vp.width, vp.height)
        Citrine.begin_mode_3d(cam)
        begin
          yield cam, vp
        ensure
          Citrine.end_mode_3d
          Citrine.reset_viewport if reset_after
        end
        nil
      end

      # Fires a timed DualShock 2 vibration pulse on this controller's assigned hardware port(s).
      def rumble_pulse(small : Int32, large : Int32, duration : Float32 = 0.12_f32) : Nil
        return if !@rumble_enabled || duration <= 0.0_f32
        sm = small.clamp(0, 1)
        lg = large.clamp(0, 255)
        apply_port_rumble(sm, lg)
        @rumble_timer = duration
        @rumble_active = true
        nil
      end

      def stop_rumble! : Nil
        if @rumble_active
          apply_port_rumble(0, 0)
          @rumble_active = false
          @rumble_timer = 0.0_f32
        end
        nil
      end

      # Resets per-room overrides whenever transitioning to a new room.
      def reset_room_overrides! : Nil
        @interact_radius = 0.08_f32
        @interact_range = 2.10_f32
        @interact_mask = Collision3D::LAYER_INTERACT
        @jump_enabled = false
        @sprint_enabled = false
        @crouch_enabled = false
        @sprinting = false
        @crouching = false
        @crouch_toggled_on = false
        @hy = @stand_hy
        @active_eye_offset = @stand_eye_offset
        @movement_mode = MovementMode::Grounded
        @roll_deg = 0.0_f32
        @locked = false
        @held_rigid_slot = -1
        @focused_user_id = -1
        @prev_focused_user_id = -1
        @focused_collider_index = -1
        @prev_focused_collider_index = -1
        @focused_distance = Float32::MAX
        @focused_tag_hash = 0_u32
        @still_time = 0.0_f32
        @air_time = 0.0_f32
        @footstep_accum = 0.0_f32
        @footstep_triggered = false
        @coyote_timer = 0.0_f32
        @jump_buffer_timer = 0.0_f32
        @trig_prev0 = 0_u32
        @trig_prev1 = 0_u32
        @trig_prev2 = 0_u32
        @trig_prev3 = 0_u32
        @trig_curr0 = 0_u32
        @trig_curr1 = 0_u32
        @trig_curr2 = 0_u32
        @trig_curr3 = 0_u32
        @last_world = nil
        stop_rumble!
        @vx = 0.0_f32
        @vy = 0.0_f32
        @vz = 0.0_f32
        nil
      end

      def spawn_at(pos : Vector3, yaw_rad : Float32 = 0.0_f32, pitch_rad : Float32 = 0.0_f32) : Nil
        @px = pos.x
        @py = pos.y
        @pz = pos.z
        @vx = 0.0_f32
        @vy = 0.0_f32
        @vz = 0.0_f32
        @yaw = yaw_rad
        @pitch = pitch_rad.clamp(@min_pitch, @max_pitch)
        @on_floor = false
        @still_time = 0.0_f32
        @air_time = 0.0_f32
        @coyote_timer = 0.0_f32
        @jump_buffer_timer = 0.0_f32
        nil
      end

      def eye_position : Vector3
        Vector3.new(@px, @py + @active_eye_offset, @pz)
      end

      def look_direction : Vector3
        cp = Math.cos(@pitch).to_f32
        sp = Math.sin(@pitch).to_f32
        sy = Math.sin(@yaw).to_f32
        cy = Math.cos(@yaw).to_f32
        Vector3.new(sy * cp, sp, -cy * cp)
      end

      def flat_forward : Vector3
        Vector3.new(Math.sin(@yaw).to_f32, 0.0_f32, -Math.cos(@yaw).to_f32)
      end

      def flat_right : Vector3
        Vector3.new(Math.cos(@yaw).to_f32, 0.0_f32, Math.sin(@yaw).to_f32)
      end

      def hold_anchor_position(dist : Float32 = 1.15_f32) : Vector3
        ep = eye_position
        ld = look_direction
        Vector3.new(ep.x + ld.x * dist, ep.y + ld.y * dist - 0.12_f32, ep.z + ld.z * dist)
      end

      def apply_knockback(from_point : Vector3, power_hori : Float32, power_vert : Float32) : Nil
        dx = @px - from_point.x
        dz = @pz - from_point.z
        dlen = Math.sqrt(dx * dx + dz * dz).to_f32
        nx = dlen > 0.001_f32 ? (dx / dlen) : -Math.sin(@yaw).to_f32
        nz = dlen > 0.001_f32 ? (dz / dlen) : Math.cos(@yaw).to_f32
        @vx = nx * power_hori
        @vy = power_vert
        @vz = nz * power_hori
        @on_floor = false
        @coyote_timer = 0.0_f32
        nil
      end

      # Per-player trigger queries (isolated across all split-screen controllers!)
      def trigger_inside_index?(idx : Int32) : Bool
        return false if idx < 0 || idx >= 128
        (trig_curr_word(idx >> 5) & (1_u32 << (idx & 31))) != 0_u32
      end

      def trigger_just_entered_index?(idx : Int32) : Bool
        return false if idx < 0 || idx >= 128
        w = idx >> 5
        b = 1_u32 << (idx & 31)
        ((trig_curr_word(w) & b) != 0_u32) && ((trig_prev_word(w) & b) == 0_u32)
      end

      def trigger_just_exited_index?(idx : Int32) : Bool
        return false if idx < 0 || idx >= 128
        w = idx >> 5
        b = 1_u32 << (idx & 31)
        ((trig_curr_word(w) & b) == 0_u32) && ((trig_prev_word(w) & b) != 0_u32)
      end

      def trigger_active?(user_id : Int32) : Bool
        trigger_active?(user_id, @last_world)
      end

      def trigger_active?(user_id : Int32, world : Collision3D::CollisionWorld3D?) : Bool
        w = world
        return false unless w
        limit = Math.min(w.collider_count, 128)
        ci = 0
        while ci < limit
          if w.collider_user_id(ci) == user_id && trigger_inside_index?(ci)
            return true
          end
          ci += 1
        end
        false
      end

      def trigger_entered?(user_id : Int32) : Bool
        trigger_entered?(user_id, @last_world)
      end

      def trigger_entered?(user_id : Int32, world : Collision3D::CollisionWorld3D?) : Bool
        w = world
        return false unless w
        limit = Math.min(w.collider_count, 128)
        curr_any = false
        prev_any = false
        ci = 0
        while ci < limit
          if w.collider_user_id(ci) == user_id
            wi = ci >> 5
            b = 1_u32 << (ci & 31)
            curr_any = true if (trig_curr_word(wi) & b) != 0_u32
            prev_any = true if (trig_prev_word(wi) & b) != 0_u32
          end
          ci += 1
        end
        curr_any && !prev_any
      end

      def trigger_exited?(user_id : Int32) : Bool
        trigger_exited?(user_id, @last_world)
      end

      def trigger_exited?(user_id : Int32, world : Collision3D::CollisionWorld3D?) : Bool
        w = world
        return false unless w
        limit = Math.min(w.collider_count, 128)
        curr_any = false
        prev_any = false
        ci = 0
        while ci < limit
          if w.collider_user_id(ci) == user_id
            wi = ci >> 5
            b = 1_u32 << (ci & 31)
            curr_any = true if (trig_curr_word(wi) & b) != 0_u32
            prev_any = true if (trig_prev_word(wi) & b) != 0_u32
          end
          ci += 1
        end
        prev_any && !curr_any
      end

      # Polls primary interact across this controller's last sampled input (or live pad/KB/mouse if queried mid-frame).
      def primary_interact_pressed? : Bool
        return false if @locked
        if (@in_flags & FPSInputSample::FLAG_PRIMARY_PRESSED) != 0_u32
          return true
        end
        return false unless @input_provider.nil?
        key_ez = @use_keyboard_mouse && Citrine::Input::Keyboard.connected? && (
          Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_E) ||
          Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_Z)
        )
        pad_btn_pressed?(@bind_primary_a) ||
          pad_btn_pressed?(@bind_primary_b) ||
          pad_btn_pressed?(@bind_primary_c) ||
          (@use_keyboard_mouse && @mouse_lmb_just_pressed) ||
          key_ez
      end

      def primary_interact_down? : Bool
        return false if @locked
        if (@in_flags & FPSInputSample::FLAG_PRIMARY_DOWN) != 0_u32
          return true
        end
        return false unless @input_provider.nil?
        mouse_lmb = @use_keyboard_mouse && Citrine::Input::Mouse.connected? && Citrine::Input::Mouse.button_down?(0)
        key_ez = @use_keyboard_mouse && Citrine::Input::Keyboard.connected? && (
          Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_E) ||
          Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_Z)
        )
        pad_btn_down?(@bind_primary_a) ||
          pad_btn_down?(@bind_primary_b) ||
          pad_btn_down?(@bind_primary_c) ||
          mouse_lmb ||
          key_ez
      end

      def secondary_interact_down? : Bool
        if (@in_flags & FPSInputSample::FLAG_SECONDARY_DOWN) != 0_u32
          return true
        end
        return false unless @input_provider.nil?
        mouse_rmb = @use_keyboard_mouse && Citrine::Input::Mouse.connected? && Citrine::Input::Mouse.button_down?(1)
        key_tab = @use_keyboard_mouse && Citrine::Input::Keyboard.connected? && Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_TAB)
        pad_btn_down?(@bind_secondary_a) ||
          pad_btn_down?(@bind_secondary_b) ||
          pad_btn_down?(@bind_secondary_c) ||
          mouse_rmb ||
          key_tab
      end

      def secondary_interact_pressed? : Bool
        return false if @locked
        if (@in_flags & FPSInputSample::FLAG_SECONDARY_PRESSED) != 0_u32
          return true
        end
        return false unless @input_provider.nil?
        pad_btn_pressed?(@bind_secondary_a) ||
          pad_btn_pressed?(@bind_secondary_b) ||
          pad_btn_pressed?(@bind_secondary_c) ||
          (@use_keyboard_mouse && @mouse_rmb_just_pressed)
      end

      def focus_just_entered? : Bool
        @focused_user_id >= 0 && @focused_user_id != @prev_focused_user_id
      end

      def focus_just_exited? : Bool
        @prev_focused_user_id >= 0 && @focused_user_id != @prev_focused_user_id
      end

      # Steps input, callbacks, locomotion physics, collision, per-player trigger events, footsteps, rumble & gaze cast.
      def step(world : Collision3D::CollisionWorld3D, dt : Float32) : Nil
        @footstep_triggered = false
        return if dt <= 0.0_f32
        eff_dt = dt > 0.05_f32 ? 0.05_f32 : dt
        @last_world = world

        # Update timed DualShock 2 rumble pulse
        if @rumble_active
          @rumble_timer -= eff_dt
          if @rumble_timer <= 0.0_f32
            stop_rumble!
          end
        end

        if pre_cb = @on_pre_step
          pre_cb.call(self, eff_dt)
        end

        # 1. Sample Input (via custom `#input_provider` or isolated DualShock 2 port + optional USB KB/Mouse)
        sample = if provider = @input_provider
                   provider.call(self, eff_dt)
                 else
                   sample_hardware_input(eff_dt)
                 end

        if filter = @input_filter
          sample = filter.call(self, sample)
        end

        if @locked
          sample = FPSInputSample.new(
            secondary_down: sample.secondary_down
          )
        end

        @in_move_x = sample.move_x.clamp(-1.0_f32, 1.0_f32)
        @in_move_fwd = sample.move_fwd.clamp(-1.0_f32, 1.0_f32)
        @in_move_up = sample.move_up.clamp(-1.0_f32, 1.0_f32)
        @in_look_x = sample.look_x
        @in_look_y = sample.look_y
        @in_flags = sample.flags

        # 2. Apply Camera Look Rotation (`look_x`, `look_y` are angular deltas in radians for this step)
        if !@locked
          @yaw += @in_look_x
          @pitch -= @in_look_y
          wrap_yaw!
          @pitch = @pitch.clamp(@min_pitch, @max_pitch)
        end

        # 3. Sprint & Ceiling-Checked Crouch State Machine
        update_crouch_and_sprint!(world, sample, eff_dt)

        # 4. Locomotion & World Collision (`Grounded`, `Fly`, `Noclip`, or `Custom`)
        was_on_floor = @on_floor
        pre_impact_vy = -@vy

        case @movement_mode
        when MovementMode::Custom
          if cphys = @custom_physics
            cphys.call(self, world, sample, eff_dt)
          end
        when MovementMode::Fly, MovementMode::Noclip
          step_fly_or_noclip_physics!(world, sample, eff_dt, @movement_mode == MovementMode::Noclip)
        else
          step_grounded_physics!(world, sample, eff_dt)
        end

        if !was_on_floor && @on_floor
          @air_time = 0.0_f32
          if (land_cb = @on_land) && pre_impact_vy > 0.6_f32
            land_cb.call(self, pre_impact_vy)
          end
        elsif !@on_floor
          @air_time += eff_dt
        end

        # Sync optional dynamic player hull collider on shared world for player-vs-player collision
        if @body_collider_index >= 0
          world.set_collider_position(@body_collider_index, Vector3.new(@px, @py, @pz))
        end

        # 5. Per-Player 128-Collider Trigger Evaluation & Callbacks
        step_player_triggers!(world, eff_dt)

        # 6. Stillness Timer, Head-Bob & Footstep Cadence
        horiz_sq = @vx * @vx + @vz * @vz
        if horiz_sq < 0.06_f32 && @in_move_x.abs < 0.05_f32 && @in_move_fwd.abs < 0.05_f32
          @still_time += eff_dt
          @footstep_accum = @footstep_interval * 0.65_f32
          @head_bob_phase *= 0.85_f32
        else
          @still_time = 0.0_f32
          if @on_floor && horiz_sq > 0.45_f32
            speed_ratio = (Math.sqrt(horiz_sq).to_f32 / (@max_speed > 0.1_f32 ? @max_speed : 1.0_f32)).clamp(0.55_f32, 1.65_f32)
            @head_bob_phase += eff_dt * @head_bob_frequency * speed_ratio
            eff_interval = @footstep_interval / speed_ratio
            @footstep_accum += eff_dt
            if @footstep_accum >= eff_interval
              @footstep_accum = 0.0_f32
              @footstep_triggered = true
              foot_idx = @footstep_count & 1
              @footstep_count += 1
              if fs_cb = @on_footstep
                fs_cb.call(self, foot_idx)
              end
            end
          end
        end

        # 7. 3D Gaze / Interact SphereCast & Focus/Interact Callbacks
        step_gaze_and_interact!(world, sample)

        if post_cb = @on_post_step
          post_cb.call(self, eff_dt)
        end
        nil
      end

      def sync_camera! : Nil
        nil
      end

      # =======================================================================
      # Internal Helpers (Zero Heap Churn)
      # =======================================================================

      private def wrap_yaw! : Nil
        while @yaw > 3.1415927_f32
          @yaw -= 6.2831853_f32
        end
        while @yaw < -3.1415927_f32
          @yaw += 6.2831853_f32
        end
        nil
      end

      private def apply_port_rumble(sm : Int32, lg : Int32) : Nil
        if @port == PORT_ANY_DUAL
          Citrine.set_rumble(0, sm, lg)
          Citrine.set_rumble(1, sm, lg)
        elsif @port >= 0 && @port < 4
          p = @port
          Citrine.set_rumble(p, sm, lg)
        end
        nil
      end

      private def pad_btn_down?(btn_idx : Int32) : Bool
        return false if btn_idx < 0 || @port == PORT_DISABLED
        if @port == PORT_ANY_DUAL
          Citrine.button_down?(0, btn_idx) || Citrine.button_down?(1, btn_idx)
        elsif @port >= 0 && @port < 4
          p = @port
          Citrine.button_down?(p, btn_idx)
        else
          false
        end
      end

      private def pad_btn_pressed?(btn_idx : Int32) : Bool
        return false if btn_idx < 0 || @port == PORT_DISABLED
        if @port == PORT_ANY_DUAL
          Citrine.button_pressed?(0, btn_idx) || Citrine.button_pressed?(1, btn_idx)
        elsif @port >= 0 && @port < 4
          p = @port
          Citrine.button_pressed?(p, btn_idx)
        else
          false
        end
      end

      private def pad_axis(axis : Int32) : Float32
        return 0.0_f32 if @port == PORT_DISABLED
        if @port == PORT_ANY_DUAL
          a0 = apply_deadzone(Citrine.get_analog(0, axis), @bind_deadzone)
          a1 = apply_deadzone(Citrine.get_analog(1, axis), @bind_deadzone)
          a0.abs >= a1.abs ? a0 : a1
        elsif @port >= 0 && @port < 4
          p = @port
          apply_deadzone(Citrine.get_analog(p, axis), @bind_deadzone)
        else
          0.0_f32
        end
      end

      private def sample_hardware_input(eff_dt : Float32) : FPSInputSample
        has_mouse = false
        has_kb = false
        if @use_keyboard_mouse
          if Citrine::USB.present?
            Citrine::USB.poll
          end
          has_mouse = Citrine::Input::Mouse.connected?
          has_kb = Citrine::Input::Keyboard.connected?
        end

        if has_mouse
          cur_lmb = Citrine::Input::Mouse.button_down?(0)
          cur_rmb = Citrine::Input::Mouse.button_down?(1)
          @mouse_lmb_just_pressed = cur_lmb && !@prev_mouse_lmb
          @mouse_rmb_just_pressed = cur_rmb && !@prev_mouse_rmb
          @prev_mouse_lmb = cur_lmb
          @prev_mouse_rmb = cur_rmb
        else
          @mouse_lmb_just_pressed = false
          @mouse_rmb_just_pressed = false
          @prev_mouse_lmb = false
          @prev_mouse_rmb = false
        end

        move_ax_x = @bind_southpaw ? 2 : 0
        move_ax_y = @bind_southpaw ? 3 : 1
        look_ax_x = @bind_southpaw ? 0 : 2
        look_ax_y = @bind_southpaw ? 1 : 3

        rx = pad_axis(look_ax_x)
        ry = pad_axis(look_ax_y)
        rx = -rx if @bind_invert_look_x
        ry = -ry if @bind_invert_look_y

        curved_rx = if lcurve = @look_curve
                      lcurve.call(rx)
                    else
                      rx * (0.45_f32 + 0.55_f32 * rx.abs)
                    end
        curved_ry = if lcurve2 = @look_curve
                      lcurve2.call(ry)
                    else
                      ry * (0.45_f32 + 0.55_f32 * ry.abs)
                    end

        look_dx = curved_rx * @look_sensitivity * eff_dt
        look_dy = curved_ry * (@look_sensitivity * @pitch_sensitivity_scale) * eff_dt

        if has_mouse
          mx = Citrine::Input::Mouse.delta_x.to_f32 * @mouse_sensitivity
          my = Citrine::Input::Mouse.delta_y.to_f32 * @mouse_sensitivity
          look_dx += @bind_invert_look_x ? -mx : mx
          look_dy += @bind_invert_look_y ? -my : my
        end

        move_x = pad_axis(move_ax_x)
        move_fwd = -pad_axis(move_ax_y)

        if pad_btn_down?(Button::Up.value.to_i32) ||
           (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_W) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_UP)))
          move_fwd += 1.0_f32
        end
        if pad_btn_down?(Button::Down.value.to_i32) ||
           (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_S) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_DOWN)))
          move_fwd -= 1.0_f32
        end

        if @bind_dpad_turn
          if pad_btn_down?(Button::Right.value.to_i32)
            look_dx += @look_sensitivity * 0.85_f32 * eff_dt
          end
          if pad_btn_down?(Button::Left.value.to_i32)
            look_dx -= @look_sensitivity * 0.85_f32 * eff_dt
          end
          if has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_D) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_RIGHT))
            move_x += 1.0_f32
          end
          if has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_A) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_LEFT))
            move_x -= 1.0_f32
          end
        else
          if pad_btn_down?(Button::Right.value.to_i32) ||
             (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_D) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_RIGHT)))
            move_x += 1.0_f32
          end
          if pad_btn_down?(Button::Left.value.to_i32) ||
             (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_A) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_LEFT)))
            move_x -= 1.0_f32
          end
        end

        kb_jump_pressed = has_kb && Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_SPACE)
        kb_jump_down = has_kb && Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_SPACE)
        kb_crouch_down = has_kb && Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_C)
        kb_crouch_pressed = has_kb && Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_C)
        kb_sprint_down = has_kb && Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_Q)
        kb_pri_pressed = has_kb && (
          Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_E) ||
          Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_Z)
        )
        kb_pri_down = has_kb && (
          Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_E) ||
          Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_Z)
        )
        kb_sec_down = has_kb && Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_TAB)
        kb_sec_pressed = has_kb && Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_TAB)

        j_down = pad_btn_down?(@bind_jump_btn) || kb_jump_down
        c_down = pad_btn_down?(@bind_crouch_btn) || kb_crouch_down
        move_up = (j_down ? 1.0_f32 : 0.0_f32) - (c_down ? 1.0_f32 : 0.0_f32)

        FPSInputSample.new(
          move_x: move_x.clamp(-1.0_f32, 1.0_f32),
          move_fwd: move_fwd.clamp(-1.0_f32, 1.0_f32),
          move_up: move_up,
          look_x: look_dx,
          look_y: look_dy,
          jump_pressed: pad_btn_pressed?(@bind_jump_btn) || kb_jump_pressed,
          jump_down: j_down,
          sprint_down: pad_btn_down?(@bind_sprint_btn) || kb_sprint_down,
          crouch_down: c_down,
          crouch_pressed: pad_btn_pressed?(@bind_crouch_btn) || kb_crouch_pressed,
          primary_pressed: pad_btn_pressed?(@bind_primary_a) || pad_btn_pressed?(@bind_primary_b) || pad_btn_pressed?(@bind_primary_c) || @mouse_lmb_just_pressed || kb_pri_pressed,
          primary_down: pad_btn_down?(@bind_primary_a) || pad_btn_down?(@bind_primary_b) || pad_btn_down?(@bind_primary_c) || @prev_mouse_lmb || kb_pri_down,
          secondary_pressed: pad_btn_pressed?(@bind_secondary_a) || pad_btn_pressed?(@bind_secondary_b) || pad_btn_pressed?(@bind_secondary_c) || @mouse_rmb_just_pressed || kb_sec_pressed,
          secondary_down: pad_btn_down?(@bind_secondary_a) || pad_btn_down?(@bind_secondary_b) || pad_btn_down?(@bind_secondary_c) || @prev_mouse_rmb || kb_sec_down
        )
      end

      private def update_crouch_and_sprint!(
        world : Collision3D::CollisionWorld3D,
        sample : FPSInputSample,
        eff_dt : Float32,
      ) : Nil
        want_crouch = false
        if @crouch_enabled && @movement_mode == MovementMode::Grounded
          if @crouch_toggle
            if sample.crouch_pressed
              @crouch_toggled_on = !@crouch_toggled_on
            end
            want_crouch = @crouch_toggled_on
          else
            want_crouch = sample.crouch_down
          end
        else
          @crouch_toggled_on = false
        end

        if want_crouch && !@crouching
          # Keep feet anchored on floor while shrinking hull height
          feet_y = @py - @hy
          @hy = @crouch_hull_half_y
          @py = feet_y + @hy
          @crouching = true
          if c_cb = @on_crouch_change
            c_cb.call(self, true)
          end
        elsif !want_crouch && @crouching
          # Verify ceiling clearance before standing back up
          feet_y = @py - @hy
          stand_center_y = feet_y + @stand_hy + 0.005_f32
          blocked = world.overlaps_solid_box?(
            Vector3.new(@px, stand_center_y, @pz),
            Vector3.new(@hx * 0.96_f32, @stand_hy, @hz * 0.96_f32),
            @collision_mask,
            @body_collider_index
          )
          if !blocked
            @hy = @stand_hy
            @py = feet_y + @stand_hy
            @crouching = false
            if c_cb = @on_crouch_change
              c_cb.call(self, false)
            end
          end
        end

        target_eye = @crouching ? @crouch_eye_offset : @stand_eye_offset
        alpha = (@crouch_lerp_speed * eff_dt).clamp(0.0_f32, 1.0_f32)
        @active_eye_offset += (target_eye - @active_eye_offset) * alpha

        moving_intent = (@in_move_x.abs > 0.1_f32 || @in_move_fwd.abs > 0.1_f32)
        new_sprint = @sprint_enabled && !@crouching && sample.sprint_down && moving_intent
        if new_sprint != @sprinting
          @sprinting = new_sprint
          if sp_cb = @on_sprint_change
            sp_cb.call(self, new_sprint)
          end
        end
        nil
      end

      private def step_grounded_physics!(
        world : Collision3D::CollisionWorld3D,
        sample : FPSInputSample,
        eff_dt : Float32,
      ) : Nil
        vx = @vx
        vy = @vy
        vz = @vz

        if @on_floor
          @coyote_timer = @coyote_time
          hspeed = Math.sqrt(vx * vx + vz * vz).to_f32
          if hspeed > 0.001_f32
            ctrl = hspeed < @stop_speed ? @stop_speed : hspeed
            drop = ctrl * @friction * eff_dt
            newspeed = hspeed - drop
            newspeed = 0.0_f32 if newspeed < 0.0_f32
            scale = newspeed / hspeed
            vx *= scale
            vz *= scale
          else
            vx = 0.0_f32
            vz = 0.0_f32
          end
        elsif @coyote_timer > 0.0_f32
          @coyote_timer -= eff_dt
          @coyote_timer = 0.0_f32 if @coyote_timer < 0.0_f32
        end

        if sample.jump_pressed
          @jump_buffer_timer = @jump_buffer_time > 0.001_f32 ? @jump_buffer_time : eff_dt
        elsif @jump_buffer_timer > 0.0_f32
          @jump_buffer_timer -= eff_dt
          @jump_buffer_timer = 0.0_f32 if @jump_buffer_timer < 0.0_f32
        end

        speed_scale = 1.0_f32
        if @crouching
          speed_scale *= @crouch_speed_multiplier
        elsif @sprinting
          speed_scale *= @sprint_multiplier
        end
        eff_max_speed = @max_speed * speed_scale

        fwd = flat_forward
        rgt = flat_right
        wish_x = fwd.x * (@in_move_fwd * @forward_speed * speed_scale) + rgt.x * (@in_move_x * @side_speed * speed_scale)
        wish_z = fwd.z * (@in_move_fwd * @forward_speed * speed_scale) + rgt.z * (@in_move_x * @side_speed * speed_scale)
        wish_speed = Math.sqrt(wish_x * wish_x + wish_z * wish_z).to_f32
        if wish_speed > 0.0001_f32
          wish_dir_x = wish_x / wish_speed
          wish_dir_z = wish_z / wish_speed
          wish_speed = eff_max_speed if wish_speed > eff_max_speed

          if @on_floor
            cur_proj = vx * wish_dir_x + vz * wish_dir_z
            add_speed = wish_speed - cur_proj
            if add_speed > 0.0_f32
              accel_speed = @acceleration * eff_dt * wish_speed
              accel_speed = add_speed if accel_speed > add_speed
              vx += accel_speed * wish_dir_x
              vz += accel_speed * wish_dir_z
            end
          else
            wish_air = wish_speed > @max_air_speed ? @max_air_speed : wish_speed
            cur_proj = vx * wish_dir_x + vz * wish_dir_z
            add_speed = wish_air - cur_proj
            if add_speed > 0.0_f32
              accel_speed = @air_acceleration * eff_dt * wish_speed
              accel_speed = add_speed if accel_speed > add_speed
              vx += accel_speed * wish_dir_x
              vz += accel_speed * wish_dir_z
            end
          end
        end

        jump_ready = @on_floor || @coyote_timer > 0.0_f32
        jump_wanted = sample.jump_pressed || @jump_buffer_timer > 0.0_f32
        jump_allowed = if cj = @can_jump
                         cj.call(self)
                       else
                         @jump_enabled
                       end

        if !@locked && jump_allowed && jump_ready && jump_wanted
          vy = Math.sqrt(2.0_f32 * @gravity * @jump_height).to_f32
          @on_floor = false
          @coyote_timer = 0.0_f32
          @jump_buffer_timer = 0.0_f32
          if j_cb = @on_jump
            j_cb.call(self)
          end
        elsif !@on_floor
          vy -= @gravity * eff_dt
        else
          vy = -0.25_f32 if vy <= 0.0_f32
        end

        pre_hspeed = Math.sqrt(vx * vx + vz * vz).to_f32
        cur_pos = Vector3.new(@px, @py, @pz)
        cur_hull = Vector3.new(@hx, @hy, @hz)
        res = world.move_and_slide_box(
          cur_pos,
          Vector3.new(vx, vy, vz),
          cur_hull,
          eff_dt,
          @step_height,
          @collision_mask,
          @body_collider_index
        )
        rp = res.position
        rv = res.velocity
        @px = rp.x
        @py = rp.y
        @pz = rp.z
        @vx = rv.x
        @vy = rv.y
        @vz = rv.z
        @on_floor = res.on_floor
        if @on_floor && @vy < 0.0_f32
          @vy = 0.0_f32
        end
        if res.hit_wall && (wh_cb = @on_wall_hit) && pre_hspeed > 0.5_f32
          wh_cb.call(self, res.wall_normal, pre_hspeed)
        end
        nil
      end

      private def step_fly_or_noclip_physics!(
        world : Collision3D::CollisionWorld3D,
        sample : FPSInputSample,
        eff_dt : Float32,
        noclip : Bool,
      ) : Nil
        _ = sample
        speed_scale = @sprinting ? @sprint_multiplier : 1.0_f32
        ld = look_direction
        rgt = flat_right
        target_vx = (ld.x * @in_move_fwd + rgt.x * @in_move_x) * @max_speed * speed_scale
        target_vy = ld.y * @in_move_fwd * @max_speed * speed_scale + @in_move_up * @fly_vertical_speed * speed_scale
        target_vz = (ld.z * @in_move_fwd + rgt.z * @in_move_x) * @max_speed * speed_scale

        blend = (@acceleration * eff_dt).clamp(0.0_f32, 1.0_f32)
        @vx += (target_vx - @vx) * blend
        @vy += (target_vy - @vy) * blend
        @vz += (target_vz - @vz) * blend
        @on_floor = false

        if noclip
          @px += @vx * eff_dt
          @py += @vy * eff_dt
          @pz += @vz * eff_dt
        else
          res = world.move_and_slide_box(
            Vector3.new(@px, @py, @pz),
            Vector3.new(@vx, @vy, @vz),
            Vector3.new(@hx, @hy, @hz),
            eff_dt,
            0.0_f32,
            @collision_mask,
            @body_collider_index
          )
          @px = res.position.x
          @py = res.position.y
          @pz = res.position.z
          @vx = res.velocity.x
          @vy = res.velocity.y
          @vz = res.velocity.z
        end
        nil
      end

      private def trig_prev_word(w : Int32) : UInt32
        case w
        when 0 then @trig_prev0
        when 1 then @trig_prev1
        when 2 then @trig_prev2
        else        @trig_prev3
        end
      end

      private def trig_curr_word(w : Int32) : UInt32
        case w
        when 0 then @trig_curr0
        when 1 then @trig_curr1
        when 2 then @trig_curr2
        else        @trig_curr3
        end
      end

      private def step_player_triggers!(world : Collision3D::CollisionWorld3D, eff_dt : Float32) : Nil
        p_vec = Vector3.new(@px, @py, @pz)
        h_vec = Vector3.new(@hx, @hy, @hz)

        @trig_prev0 = @trig_curr0
        @trig_prev1 = @trig_curr1
        @trig_prev2 = @trig_curr2
        @trig_prev3 = @trig_curr3

        @trig_curr0 = world.evaluate_triggers_word(0, p_vec, h_vec, @trigger_mask)
        @trig_curr1 = world.evaluate_triggers_word(1, p_vec, h_vec, @trigger_mask)
        @trig_curr2 = world.evaluate_triggers_word(2, p_vec, h_vec, @trigger_mask)
        @trig_curr3 = world.evaluate_triggers_word(3, p_vec, h_vec, @trigger_mask)

        if @sync_world_triggers
          world.step_triggers(p_vec, h_vec, @trigger_mask)
        end

        has_enter = !@on_trigger_enter.nil?
        has_stay = !@on_trigger_stay.nil?
        has_exit = !@on_trigger_exit.nil?
        return unless has_enter || has_stay || has_exit

        4.times do |wi|
          prev_w = trig_prev_word(wi)
          curr_w = trig_curr_word(wi)
          next if prev_w == 0_u32 && curr_w == 0_u32
          entered_w = curr_w & ~prev_w
          exited_w = prev_w & ~curr_w
          base_ci = wi << 5
          bit_i = 0
          while bit_i < 32
            b = 1_u32 << bit_i
            ci = base_ci + bit_i
            if has_enter && (entered_w & b) != 0_u32
              if enter_cb = @on_trigger_enter
                enter_cb.call(self, world.collider_user_id(ci), ci)
              end
            end
            if has_stay && (curr_w & b) != 0_u32
              if stay_cb = @on_trigger_stay
                stay_cb.call(self, world.collider_user_id(ci), ci, eff_dt)
              end
            end
            if has_exit && (exited_w & b) != 0_u32
              if exit_cb = @on_trigger_exit
                exit_cb.call(self, world.collider_user_id(ci), ci)
              end
            end
            bit_i += 1
          end
        end
        nil
      end

      private def step_gaze_and_interact!(
        world : Collision3D::CollisionWorld3D,
        sample : FPSInputSample,
      ) : Nil
        @prev_focused_user_id = @focused_user_id
        @prev_focused_collider_index = @focused_collider_index

        cast = if @locked || @interact_range <= 0.0_f32
                 Collision3D::CastHit.new
               else
                 world.sphere_cast(
                   eye_position,
                   look_direction,
                   @interact_radius,
                   @interact_range,
                   @interact_mask,
                   true,
                   @body_collider_index
                 )
               end

        if cast.hit
          @focused_user_id = cast.user_id
          @focused_collider_index = cast.collider_index
          @focused_distance = cast.distance
          @focused_tag_hash = cast.tag_hash
          @focused_px = cast.point.x
          @focused_py = cast.point.y
          @focused_pz = cast.point.z
          @focused_nx = cast.normal.x
          @focused_ny = cast.normal.y
          @focused_nz = cast.normal.z
        else
          @focused_user_id = -1
          @focused_collider_index = -1
          @focused_distance = Float32::MAX
          @focused_tag_hash = 0_u32
        end

        if @focused_collider_index != @prev_focused_collider_index
          if @prev_focused_collider_index >= 0
            if fexit = @on_focus_exit
              fexit.call(self, @prev_focused_user_id, @prev_focused_collider_index)
            end
          end
          if @focused_collider_index >= 0
            if fenter = @on_focus_enter
              fenter.call(self, cast)
            end
          end
        end

        if !@locked
          if sample.primary_pressed
            if pri_cb = @on_primary_interact
              pri_cb.call(self, cast)
            end
          end
          if sample.secondary_pressed
            if sec_cb = @on_secondary_interact
              sec_cb.call(self, cast)
            end
          end
        end
        nil
      end

      private def apply_deadzone(v : Float32, dz : Float32 = 0.18_f32) : Float32
        av = v.abs
        return 0.0_f32 if av <= dz
        denom = 1.0_f32 - dz
        return 0.0_f32 if denom <= 0.001_f32
        sign = v < 0.0_f32 ? -1.0_f32 : 1.0_f32
        sign * ((av - dz) / denom).clamp(0.0_f32, 1.0_f32)
      end
    end

    # Multi-controller 1P..4P split-screen coordinator managing sub-viewport layout,
    # optional dynamic `LAYER_PLAYER` player-vs-player collision hulls, scissored 3D/2D rendering,
    # and crisp split-screen divider borders on the PlayStation 2 Graphics Synthesizer.
    class SplitScreenRig
      PLAYER_USER_ID_BASE = 900

      getter players : Array(FPSController3D)
      getter layout : SplitLayout
      property screen_width : Int32
      property screen_height : Int32
      property divider_color : Color
      property divider_thickness : Int32
      property on_render_scene_3d : Proc(FPSController3D, Camera3D, Viewport, Nil)? = nil
      property on_render_player_hud : Proc(FPSController3D, Viewport, Nil)? = nil

      def initialize(
        @layout : SplitLayout = SplitLayout::Horizontal2P,
        @screen_width : Int32 = 640,
        @screen_height : Int32 = 448,
      )
        @players = [] of FPSController3D
        @divider_color = Color.new(28_u8, 34_u8, 46_u8, 255_u8)
        @divider_thickness = 2
      end

      def self.default_layout(player_count : Int32) : SplitLayout
        case player_count
        when 0, 1 then SplitLayout::Full
        when 2    then SplitLayout::Horizontal2P
        when 3    then SplitLayout::Triple3P
        else           SplitLayout::Quad4P
        end
      end

      def player_count : Int32
        @players.size
      end

      def on_render_scene_3d(&block : FPSController3D, Camera3D, Viewport -> Nil) : Nil
        @on_render_scene_3d = block
        nil
      end

      def on_render_player_hud(&block : FPSController3D, Viewport -> Nil) : Nil
        @on_render_player_hud = block
        nil
      end

      # Creates, registers, and returns a new `FPSController3D` assigned to its isolated port & split viewport.
      def add_player(
        spawn_pos : Vector3,
        yaw : Float32 = 0.0_f32,
        pitch : Float32 = 0.0_f32,
        port : Int32? = nil,
        use_keyboard_mouse : Bool? = nil,
      ) : FPSController3D
        idx = @players.size
        eff_port = port.nil? ? idx : port.not_nil!
        eff_kbm = use_keyboard_mouse.nil? ? (idx == 0) : use_keyboard_mouse.not_nil!
        ctrl = FPSController3D.new(
          spawn_pos: spawn_pos,
          yaw: yaw,
          pitch: pitch,
          player_index: idx,
          port: eff_port,
          use_keyboard_mouse: eff_kbm
        )
        ctrl.sync_world_triggers = false
        @players << ctrl
        recompute_viewports!
        ctrl
      end

      # Attaches an existing `FPSController3D` to this split-screen rig.
      def attach_player(ctrl : FPSController3D) : FPSController3D
        ctrl.player_index = @players.size
        ctrl.sync_world_triggers = false if @players.size > 0
        @players << ctrl
        recompute_viewports!
        ctrl
      end

      def layout=(new_layout : SplitLayout) : SplitLayout
        @layout = new_layout
        recompute_viewports!
        new_layout
      end

      def recompute_viewports! : Nil
        n = @players.size
        i = 0
        while i < n
          @players[i].viewport = Viewport.for_split(@layout, i, @screen_width, @screen_height)
          i += 1
        end
        nil
      end

      # Registers dynamic `LAYER_PLAYER` solid box hulls on `world` for every player in the rig
      # so players physically collide with and can focus/interact with each other without self-colliding.
      def enable_player_collision!(
        world : Collision3D::CollisionWorld3D,
        base_user_id : Int32 = PLAYER_USER_ID_BASE,
      ) : Nil
        n = @players.size
        i = 0
        while i < n
          p = @players[i]
          cid = world.add_aabb(
            center: p.position,
            half_extents: p.hull_half,
            layer: Collision3D::LAYER_PLAYER,
            mask: 0xFFFF_u16,
            is_trigger: false,
            user_id: base_user_id + i
          )
          p.body_collider_index = cid
          p.collision_mask = p.collision_mask | Collision3D::LAYER_PLAYER
          i += 1
        end
        nil
      end

      # Steps all active players matching the current `SplitLayout` capacity (`1`, `2`, `3`, or `4`).
      def active_viewport_count : Int32
        max_slots = case @layout
                    when SplitLayout::Full         then 1
                    when SplitLayout::Horizontal2P then 2
                    when SplitLayout::Vertical2P   then 2
                    when SplitLayout::Triple3P     then 3
                    else                                4
                    end
        Math.min(@players.size, max_slots)
      end

      def step(world : Collision3D::CollisionWorld3D, dt : Float32) : Nil
        cnt = active_viewport_count
        i = 0
        while i < cnt
          @players[i].step(world, dt)
          i += 1
        end
        nil
      end

      # Renders all active scissored 3D player viewports, per-player 2D HUD overlays, and split divider borders.
      def render : Nil
        cnt = active_viewport_count
        i = 0
        while i < cnt
          p = @players[i]
          vp = p.viewport
          cam = p.camera
          Citrine.set_viewport(vp.x, vp.y, vp.width, vp.height)
          Citrine.begin_mode_3d(cam)
          if shared_3d = @on_render_scene_3d
            shared_3d.call(p, cam, vp)
          end
          if own_3d = p.on_render_3d
            own_3d.call(p, cam, vp)
          end
          Citrine.end_mode_3d

          if shared_hud = @on_render_player_hud
            shared_hud.call(p, vp)
          end
          if own_hud = p.on_render_hud
            own_hud.call(p, vp)
          end
          i += 1
        end

        Citrine.reset_viewport
        draw_dividers!
        nil
      end

      def draw_dividers! : Nil
        return if @divider_thickness <= 0 || active_viewport_count <= 1
        t = @divider_thickness
        ht = t >> 1
        hw = @screen_width >> 1
        hh = @screen_height >> 1

        case @layout
        when SplitLayout::Horizontal2P
          Citrine.draw_rectangle(0, hh - ht, @screen_width, t, @divider_color)
        when SplitLayout::Vertical2P
          Citrine.draw_rectangle(hw - ht, 0, t, @screen_height, @divider_color)
        when SplitLayout::Triple3P
          Citrine.draw_rectangle(0, hh - ht, @screen_width, t, @divider_color)
          Citrine.draw_rectangle(hw - ht, hh, t, @screen_height - hh, @divider_color)
        when SplitLayout::Quad4P
          Citrine.draw_rectangle(0, hh - ht, @screen_width, t, @divider_color)
          Citrine.draw_rectangle(hw - ht, 0, t, @screen_height, @divider_color)
        end
        nil
      end
    end
  end
end
