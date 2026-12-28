# Citrine GoldSrc-Style 3D First-Person Character Controller
# Modular engine abstraction - require "citrine/fps"

require "../citrine"
require "./math"
require "./draw3d"
require "./collision3d"
require "./input/usb"

module Citrine
  module FPS
    # Reusable GoldSrc-style 3D first-person character controller supporting:
    # - DualShock 2 dual-stick + D-Pad movement & smooth analog look (Ports 0 & 1)
    # - Automatic PS2 USB Keyboard (`WASD` / Arrows / Space / E) & USB Mouse mouselook
    # - Exact ground/air Quake/GoldSrc wish-direction acceleration, stop-speed friction, stair step-up, and knockback
    # - Configurable `Interact` 3D sphere-cast / raycast focus tracking (`on_focus` / `on_unfocus` / primary & secondary click)
    # - Rigid-body pickup & throw integration + movement stillness timer + footstep cadence counter
    class FPSController3D
      @px : Float32
      @py : Float32
      @pz : Float32
      @vx : Float32
      @vy : Float32
      @vz : Float32
      @hx : Float32
      @hy : Float32
      @hz : Float32
      property yaw : Float32      # Horizontal heading in radians (0 = -Z forward)
      property pitch : Float32    # Vertical look angle in radians (-1.48 .. +1.48)
      property roll_deg : Float32 # Optional camera tilt / death roll
      property fov : Float32      # Vertical/horizontal perspective FOV (default 90.0)

      # Movement & Hull Tuning (GoldSrc defaults)
      property eye_offset : Float32
      property forward_speed : Float32
      property side_speed : Float32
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

      # Look & Interaction Tuning
      property look_sensitivity : Float32 # DualShock right-stick rad/sec at full deflection
      property mouse_sensitivity : Float32
      property interact_radius : Float32
      property interact_range : Float32
      property interact_mask : UInt16
      property locked : Bool
      property dpad_turn : Bool

      # Live Readout State
      getter on_floor : Bool
      getter still_time : Float32
      getter focused_user_id : Int32
      getter prev_focused_user_id : Int32
      getter focused_collider_index : Int32
      getter focused_distance : Float32
      property held_rigid_slot : Int32
      property footstep_interval : Float32
      getter footstep_triggered : Bool
      getter mouse_lmb_just_pressed : Bool
      getter mouse_rmb_just_pressed : Bool

      @footstep_accum : Float32
      @prev_mouse_lmb : Bool
      @prev_mouse_rmb : Bool

      def initialize(
        spawn_pos : Vector3 = Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        @yaw : Float32 = 0.0_f32,
        @pitch : Float32 = 0.0_f32,
      )
        @px = spawn_pos.x
        @py = spawn_pos.y
        @pz = spawn_pos.z
        @vx = 0.0_f32
        @vy = 0.0_f32
        @vz = 0.0_f32
        @roll_deg = 0.0_f32
        @fov = 90.0_f32

        @hx = 0.4065_f32
        @hy = 0.9145_f32
        @hz = 0.4065_f32
        @eye_offset = 0.711_f32
        @forward_speed = 10.16_f32
        @side_speed = 10.16_f32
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

        @look_sensitivity = 2.65_f32
        @mouse_sensitivity = 0.0032_f32
        @interact_radius = 0.08_f32
        @interact_range = 2.10_f32
        @interact_mask = Collision3D::LAYER_INTERACT
        @locked = false
        @dpad_turn = false

        @on_floor = false
        @still_time = 0.0_f32
        @focused_user_id = -1
        @prev_focused_user_id = -1
        @focused_collider_index = -1
        @focused_distance = Float32::MAX
        @held_rigid_slot = -1
        @footstep_interval = 0.42_f32
        @footstep_accum = 0.0_f32
        @footstep_triggered = false
        @prev_mouse_lmb = false
        @prev_mouse_rmb = false
        @mouse_lmb_just_pressed = false
        @mouse_rmb_just_pressed = false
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

      def hull_half : Vector3
        Vector3.new(@hx, @hy, @hz)
      end

      def hull_half=(v : Vector3) : Vector3
        @hx = v.x
        @hy = v.y
        @hz = v.z
        v
      end

      def camera : Camera3D
        ep = eye_position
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
        Camera3D.new(
          position: ep,
          target: Vector3.new(ep.x + ld.x, ep.y + ld.y, ep.z + ld.z),
          up: up_vec,
          fovy: @fov
        )
      end

      # Resets per-room overrides (`interact_radius`, `interact_range`, `jump_enabled`, `roll_deg`, `locked`, `held_rigid_slot`)
      # whenever transitioning to a new room.
      def reset_room_overrides! : Nil
        @interact_radius = 0.08_f32
        @interact_range = 2.10_f32
        @interact_mask = Collision3D::LAYER_INTERACT
        @jump_enabled = false
        @roll_deg = 0.0_f32
        @locked = false
        @held_rigid_slot = -1
        @focused_user_id = -1
        @prev_focused_user_id = -1
        @focused_collider_index = -1
        @still_time = 0.0_f32
        @footstep_accum = 0.0_f32
        @footstep_triggered = false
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
        @pitch = pitch_rad.clamp(-1.48_f32, 1.48_f32)
        @on_floor = false
        @still_time = 0.0_f32
        nil
      end

      def eye_position : Vector3
        Vector3.new(@px, @py + @eye_offset, @pz)
      end

      def look_direction : Vector3
        cp = Math.cos(@pitch).to_f32
        sp = Math.sin(@pitch).to_f32
        sy = Math.sin(@yaw).to_f32
        cy = Math.cos(@yaw).to_f32
        # Yaw = 0 faces -Z; +Yaw turns right (+X)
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
        nil
      end

      # Polls primary interact / left-click across DualShock 2 (`Cross` / `R1` / `R2`) and USB Mouse/Keyboard (`LMB` / `E` / `Z`).
      def primary_interact_pressed? : Bool
        return false if @locked
        key_ez = Citrine::Input::Keyboard.connected? && (
          Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_E) ||
          Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_Z)
        )
        Citrine.button_pressed?(0, Button::Cross) ||
          Citrine.button_pressed?(0, Button::R1) ||
          Citrine.button_pressed?(0, Button::R2) ||
          Citrine.button_pressed?(1, Button::Cross) ||
          Citrine.button_pressed?(1, Button::R1) ||
          @mouse_lmb_just_pressed ||
          key_ez
      end

      # Polls secondary interact / right-click / TitleCard peek (`Circle` / `Square` / `L1` / `RMB` / `Tab`).
      def secondary_interact_down? : Bool
        mouse_rmb = Citrine::Input::Mouse.connected? && Citrine::Input::Mouse.button_down?(1)
        key_tab = Citrine::Input::Keyboard.connected? && Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_TAB)
        Citrine.button_down?(0, Button::Circle) ||
          Citrine.button_down?(0, Button::Square) ||
          Citrine.button_down?(0, Button::L1) ||
          Citrine.button_down?(1, Button::Circle) ||
          Citrine.button_down?(1, Button::Square) ||
          Citrine.button_down?(1, Button::L1) ||
          mouse_rmb ||
          key_tab
      end

      def secondary_interact_pressed? : Bool
        return false if @locked
        Citrine.button_pressed?(0, Button::Circle) ||
          Citrine.button_pressed?(0, Button::Square) ||
          Citrine.button_pressed?(0, Button::L1) ||
          Citrine.button_pressed?(1, Button::Circle) ||
          Citrine.button_pressed?(1, Button::Square) ||
          Citrine.button_pressed?(1, Button::L1) ||
          @mouse_rmb_just_pressed
      end

      def focus_just_entered? : Bool
        @focused_user_id >= 0 && @focused_user_id != @prev_focused_user_id
      end

      def focus_just_exited? : Bool
        @prev_focused_user_id >= 0 && @focused_user_id != @prev_focused_user_id
      end

      # Steps input, GoldSrc physics, world collision, trigger volumes, footstep cadence, and `Interact` sphere-cast.
      def step(world : Collision3D::CollisionWorld3D, dt : Float32) : Nil
        @footstep_triggered = false
        return if dt <= 0.0_f32
        eff_dt = dt > 0.05_f32 ? 0.05_f32 : dt

        if Citrine::USB.present?
          Citrine::USB.poll
        end
        has_mouse = Citrine::Input::Mouse.connected?
        has_kb = Citrine::Input::Keyboard.connected?

        move_x = 0.0_f32
        move_fwd = 0.0_f32

        if !@locked
          # 1. Camera Look (DualShock 2 Right Stick + optional USB Mouse)
          rx0 = apply_deadzone(Citrine.get_analog(0, 2))
          ry0 = apply_deadzone(Citrine.get_analog(0, 3))
          rx1 = apply_deadzone(Citrine.get_analog(1, 2))
          ry1 = apply_deadzone(Citrine.get_analog(1, 3))
          rx = rx0.abs >= rx1.abs ? rx0 : rx1
          ry = ry0.abs >= ry1.abs ? ry0 : ry1

          # Smooth quadratic response curve for precise center aiming + fast turns
          curved_rx = rx * (0.45_f32 + 0.55_f32 * rx.abs)
          curved_ry = ry * (0.45_f32 + 0.55_f32 * ry.abs)

          @yaw += curved_rx * @look_sensitivity * eff_dt
          @pitch -= curved_ry * (@look_sensitivity * 0.80_f32) * eff_dt

          if has_mouse
            @yaw += Citrine::Input::Mouse.delta_x.to_f32 * @mouse_sensitivity
            @pitch -= Citrine::Input::Mouse.delta_y.to_f32 * @mouse_sensitivity
          end

          while @yaw > 3.1415927_f32
            @yaw -= 6.2831853_f32
          end
          while @yaw < -3.1415927_f32
            @yaw += 6.2831853_f32
          end
          @pitch = @pitch.clamp(-1.48_f32, 1.48_f32)

          # 2. Movement Wish Vector (DualShock 2 Left Stick + D-Pad + optional USB WASD)
          lx0 = apply_deadzone(Citrine.get_analog(0, 0))
          ly0 = apply_deadzone(Citrine.get_analog(0, 1))
          lx1 = apply_deadzone(Citrine.get_analog(1, 0))
          ly1 = apply_deadzone(Citrine.get_analog(1, 1))
          move_x = lx0.abs >= lx1.abs ? lx0 : lx1
          move_fwd = -(ly0.abs >= ly1.abs ? ly0 : ly1)

          if Citrine.button_down?(0, Button::Up) || Citrine.button_down?(1, Button::Up) ||
             (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_W) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_UP)))
            move_fwd += 1.0_f32
          end
          if Citrine.button_down?(0, Button::Down) || Citrine.button_down?(1, Button::Down) ||
             (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_S) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_DOWN)))
            move_fwd -= 1.0_f32
          end
          if @dpad_turn
            if Citrine.button_down?(0, Button::Right) || Citrine.button_down?(1, Button::Right)
              @yaw += @look_sensitivity * 0.85_f32 * eff_dt
            end
            if Citrine.button_down?(0, Button::Left) || Citrine.button_down?(1, Button::Left)
              @yaw -= @look_sensitivity * 0.85_f32 * eff_dt
            end
            while @yaw > 3.1415927_f32
              @yaw -= 6.2831853_f32
            end
            while @yaw < -3.1415927_f32
              @yaw += 6.2831853_f32
            end
            if has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_D) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_RIGHT))
              move_x += 1.0_f32
            end
            if has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_A) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_LEFT))
              move_x -= 1.0_f32
            end
          else
            if Citrine.button_down?(0, Button::Right) || Citrine.button_down?(1, Button::Right) ||
               (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_D) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_RIGHT)))
              move_x += 1.0_f32
            end
            if Citrine.button_down?(0, Button::Left) || Citrine.button_down?(1, Button::Left) ||
               (has_kb && (Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_A) || Citrine::Input::Keyboard.key_down?(Citrine::Input::Keyboard::KEY_LEFT)))
              move_x -= 1.0_f32
            end
          end

          move_x = move_x.clamp(-1.0_f32, 1.0_f32)
          move_fwd = move_fwd.clamp(-1.0_f32, 1.0_f32)
        end

        # 3. GoldSrc Friction & Wish-Acceleration
        vx = @vx
        vy = @vy
        vz = @vz

        if @on_floor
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
        end

        fwd = flat_forward
        rgt = flat_right
        wish_x = fwd.x * (move_fwd * @forward_speed) + rgt.x * (move_x * @side_speed)
        wish_z = fwd.z * (move_fwd * @forward_speed) + rgt.z * (move_x * @side_speed)
        wish_speed = Math.sqrt(wish_x * wish_x + wish_z * wish_z).to_f32
        if wish_speed > 0.0001_f32
          wish_dir_x = wish_x / wish_speed
          wish_dir_z = wish_z / wish_speed
          wish_speed = @max_speed if wish_speed > @max_speed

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

        # Jump (when enabled by room) & Gravity
        if !@locked && @jump_enabled && @on_floor && (
             Citrine.button_pressed?(0, Button::Triangle) ||
             Citrine.button_pressed?(1, Button::Triangle) ||
             (has_kb && Citrine::Input::Keyboard.key_pressed?(Citrine::Input::Keyboard::KEY_SPACE))
           )
          vy = Math.sqrt(2.0_f32 * @gravity * @jump_height).to_f32
          @on_floor = false
        elsif !@on_floor
          vy -= @gravity * eff_dt
        else
          # Gentle downward snap keeps player grounded on subtle slopes
          vy = -0.25_f32 if vy <= 0.0_f32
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

        # 4. Collide & Slide + Trigger Evaluation
        cur_pos = Vector3.new(@px, @py, @pz)
        cur_hull = Vector3.new(@hx, @hy, @hz)
        res = world.move_and_slide_box(cur_pos, Vector3.new(vx, vy, vz), cur_hull, eff_dt, @step_height, Collision3D::LAYER_WORLD)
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

        world.step_triggers(Vector3.new(@px, @py, @pz), cur_hull, Collision3D::LAYER_EXIT | Collision3D::LAYER_INTERACT | Collision3D::LAYER_WORLD)

        # 5. Stillness Timer & Footstep Cadence
        horiz_sq = @vx * @vx + @vz * @vz
        if horiz_sq < 0.06_f32 && move_x.abs < 0.05_f32 && move_fwd.abs < 0.05_f32
          @still_time += eff_dt
          @footstep_accum = @footstep_interval * 0.65_f32
        else
          @still_time = 0.0_f32
          if @on_floor && horiz_sq > 0.45_f32
            @footstep_accum += eff_dt
            if @footstep_accum >= @footstep_interval
              @footstep_accum = 0.0_f32
              @footstep_triggered = true
            end
          end
        end

        # 6. Camera Sync & 3D Interact SphereCast
        @prev_focused_user_id = @focused_user_id
        if @locked
          @focused_user_id = -1
          @focused_collider_index = -1
          @focused_distance = Float32::MAX
        else
          cast = world.sphere_cast(eye_position, look_direction, @interact_radius, @interact_range, @interact_mask, true)
          if cast.hit
            @focused_user_id = cast.user_id
            @focused_collider_index = cast.collider_index
            @focused_distance = cast.distance
          else
            @focused_user_id = -1
            @focused_collider_index = -1
            @focused_distance = Float32::MAX
          end
        end
        nil
      end

      def sync_camera! : Nil
        nil
      end

      private def apply_deadzone(v : Float32, dz : Float32 = 0.18_f32) : Float32
        av = v.abs
        return 0.0_f32 if av <= dz
        sign = v < 0.0_f32 ? -1.0_f32 : 1.0_f32
        sign * ((av - dz) / (1.0_f32 - dz)).clamp(0.0_f32, 1.0_f32)
      end
    end
  end
end
