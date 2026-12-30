# Citrine 3D Collision, Trigger Zones, SphereCast & Rigid Projectile Subsystem (`CCOL` v1)
# Modular engine abstraction - require "citrine/collision3d"

require "../citrine"
require "./math"

module Citrine
  module Collision3D
    SHAPE_AABB       = 0
    SHAPE_OBB_Y      = 1
    SHAPE_CYLINDER_Y = 2
    SHAPE_SPHERE     = 3

    FLAG_TRIGGER = 1
    FLAG_ENABLED = 2

    # Standard collision layer bitmasks compatible with 3D FPS worlds:
    LAYER_WORLD    = 1_u16 # Static floors, walls, props
    LAYER_PLAYER   = 2_u16 # Player character hull
    LAYER_EXIT     = 4_u16 # Room boundary / portal trigger walls
    LAYER_INTERACT = 8_u16 # Clickable / focusable / pickable props

    struct MoveResult
      property position : Vector3
      property velocity : Vector3
      property on_floor : Bool
      property hit_wall : Bool
      property wall_normal : Vector3

      def initialize(
        @position : Vector3,
        @velocity : Vector3,
        @on_floor : Bool = false,
        @hit_wall : Bool = false,
        @wall_normal : Vector3 = Vector3.up,
      )
      end
    end

    struct CastHit
      property hit : Bool
      property distance : Float32
      property point : Vector3
      property normal : Vector3
      property user_id : Int32
      property tag_hash : UInt32
      property collider_index : Int32

      def initialize(
        @hit : Bool = false,
        @distance : Float32 = Float32::MAX,
        @point : Vector3 = Vector3.zero,
        @normal : Vector3 = Vector3.up,
        @user_id : Int32 = -1,
        @tag_hash : UInt32 = 0_u32,
        @collider_index : Int32 = -1,
      )
      end
    end

    private struct DepenResult
      property hit : Bool
      property push_x : Float32
      property push_y : Float32
      property push_z : Float32
      property nx : Float32
      property ny : Float32
      property nz : Float32

      def initialize(
        @hit : Bool = false,
        @push_x : Float32 = 0.0_f32,
        @push_y : Float32 = 0.0_f32,
        @push_z : Float32 = 0.0_f32,
        @nx : Float32 = 0.0_f32,
        @ny : Float32 = 1.0_f32,
        @nz : Float32 = 0.0_f32,
      )
      end
    end

    def self.hash_name(name : String) : UInt32
      h = 0x811C9DC5_u32
      i = 0
      n = name.bytesize
      while i < n
        h = (h ^ name.byte_at(i).to_u32) &* 0x01000193_u32
        i += 1
      end
      h
    end

    # Zero-allocation 3D collision & trigger world backed by atomic Emotion Engine buffers.
    # Supports `.ccol` binary streaming from `.PAK` / VFS as well as dynamic runtime collider registration.
    class CollisionWorld3D
      # Collider SoA layout:
      #   meta_i32 (6 ints / collider): kind, flags, user_id, layer_mask(layer | mask<<16), tag_hash_bits, reserved
      #   geom_f32 (9 floats / collider): cx, cy, cz, ex, ey, ez, cos_y, sin_y, param
      # Triangle SoA layout:
      #   tri_f32 (9 floats / tri): x0,y0,z0, x1,y1,z1, x2,y2,z2
      #   tri_i32 (1 int / tri): layer | (mask << 16)
      COL_I32_STRIDE = 6
      COL_F32_STRIDE = 9
      TRI_F32_STRIDE = 9

      getter collider_count : Int32
      getter triangle_count : Int32
      getter max_colliders : Int32
      getter max_triangles : Int32

      @col_i32 : Pointer(Int32)
      @col_f32 : Pointer(Float32)
      @tri_f32 : Pointer(Float32)
      @tri_i32 : Pointer(Int32)
      @allocated : Bool

      # Trigger enter/exit bitset (supports up to 128 trigger colliders: 4 x 32-bit words)
      @prev_trig_bits : Pointer(UInt32)
      @curr_trig_bits : Pointer(UInt32)

      def initialize(max_colliders : Int32 = 256, max_triangles : Int32 = 0)
        @max_colliders = max_colliders.clamp(8, 2048)
        @max_triangles = max_triangles.clamp(0, 16384)
        @collider_count = 0
        @triangle_count = 0

        @col_i32 = Pointer(Int32).malloc(@max_colliders * COL_I32_STRIDE)
        @col_f32 = Pointer(Float32).malloc(@max_colliders * COL_F32_STRIDE)
        @tri_f32 = @max_triangles > 0 ? Pointer(Float32).malloc(@max_triangles * TRI_F32_STRIDE) : Pointer(Float32).null
        @tri_i32 = @max_triangles > 0 ? Pointer(Int32).malloc(@max_triangles) : Pointer(Int32).null
        @prev_trig_bits = Pointer(UInt32).malloc(4)
        @curr_trig_bits = Pointer(UInt32).malloc(4)
        4.times do |i|
          @prev_trig_bits[i] = 0_u32
          @curr_trig_bits[i] = 0_u32
        end
        @allocated = true
      end

      private def self.decode_i32_le(buf : Bytes, off : Int32) : Int32
        buf[off].to_i32 | (buf[off + 1].to_i32 << 8) | (buf[off + 2].to_i32 << 16) | (buf[off + 3].to_i32 << 24)
      end

      private def self.decode_f32_le(buf : Bytes, off : Int32) : Float32
        Float32.from_bits(decode_i32_le(buf, off))
      end

      # Loads a `.ccol` binary collision world directly from disc / `.PAK`, sizing capacity to exact file contents
      # plus `extra_dynamic_slots` for runtime-spawned props/projectiles.
      def self.load(path : String, extra_dynamic_slots : Int32 = 32) : CollisionWorld3D
        fsize = File.size(path)
        return CollisionWorld3D.new(64, 0) if fsize < 16

        raw = Bytes.new(fsize)
        got = File.read_at(path, 0, raw, fsize)
        if got < 16 || raw[0] != 0x43_u8 || raw[1] != 0x43_u8 || raw[2] != 0x4F_u8 || raw[3] != 0x4C_u8
          return CollisionWorld3D.new(64, 0)
        end

        c_cnt = (raw[6].to_i32 | (raw[7].to_i32 << 8))
        t_cnt = (raw[8].to_i32 | (raw[9].to_i32 << 8))
        tri_off = decode_i32_le(raw, 12)

        w = CollisionWorld3D.new(c_cnt + extra_dynamic_slots, t_cnt)

        ci = 0
        while ci < c_cnt
          off = 16 + ci * 48
          break if off + 48 > got
          kind = raw[off].to_i32
          flags = raw[off + 1].to_i32
          uid = raw[off + 2].to_i32 | (raw[off + 3].to_i32 << 8)
          layer = raw[off + 4].to_i32 | (raw[off + 5].to_i32 << 8)
          mask = raw[off + 6].to_i32 | (raw[off + 7].to_i32 << 8)
          tag_word = decode_i32_le(raw, off + 40)

          ib = ci * COL_I32_STRIDE
          fb = ci * COL_F32_STRIDE
          w.raw_set_col_i32(ib + 0, kind)
          w.raw_set_col_i32(ib + 1, flags)
          w.raw_set_col_i32(ib + 2, uid)
          w.raw_set_col_i32(ib + 3, layer | (mask << 16))
          w.raw_set_col_i32(ib + 4, tag_word)
          w.raw_set_col_i32(ib + 5, 0)

          8.times { |fi| w.raw_set_col_f32(fb + fi, decode_f32_le(raw, off + 8 + (fi << 2))) }
          w.raw_set_col_f32(fb + 8, decode_f32_le(raw, off + 44))
          ci += 1
        end
        w.raw_set_counts(c_cnt, 0)

        ti = 0
        while ti < t_cnt
          off = tri_off + ti * 40
          break if off + 40 > got
          layer = raw[off + 36].to_i32 | (raw[off + 37].to_i32 << 8)
          mask = raw[off + 38].to_i32 | (raw[off + 39].to_i32 << 8)
          tb = ti * TRI_F32_STRIDE
          9.times { |fi| w.raw_set_tri_f32(tb + fi, decode_f32_le(raw, off + (fi << 2))) }
          w.raw_set_tri_i32(ti, layer | (mask << 16))
          ti += 1
        end
        w.raw_set_counts(ci, ti)
        w
      end

      protected def raw_set_col_i32(idx : Int32, val : Int32)
        @col_i32[idx] = val
      end

      protected def raw_set_col_f32(idx : Int32, val : Float32)
        @col_f32[idx] = val
      end

      protected def raw_set_tri_f32(idx : Int32, val : Float32)
        @tri_f32[idx] = val
      end

      protected def raw_set_tri_i32(idx : Int32, val : Int32)
        @tri_i32[idx] = val
      end

      protected def raw_set_counts(c : Int32, t : Int32)
        @collider_count = c
        @triangle_count = t
      end

      def clear_triggers_state! : Nil
        return unless @allocated
        4.times do |i|
          @prev_trig_bits[i] = 0_u32
          @curr_trig_bits[i] = 0_u32
        end
        nil
      end

      def free! : Nil
        if @allocated
          GC.free(@col_i32.as(Void*))
          GC.free(@col_f32.as(Void*))
          if @max_triangles > 0
            GC.free(@tri_f32.as(Void*))
            GC.free(@tri_i32.as(Void*))
          end
          GC.free(@prev_trig_bits.as(Void*))
          GC.free(@curr_trig_bits.as(Void*))
          @allocated = false
          @collider_count = 0
          @triangle_count = 0
        end
        nil
      end

      def finalize
        free!
      end

      def add_aabb(
        center : Vector3,
        half_extents : Vector3,
        layer : UInt16 = LAYER_WORLD,
        mask : UInt16 = 0xFFFF_u16,
        is_trigger : Bool = false,
        user_id : Int32 = 0,
        name : String = "",
        enabled : Bool = true,
      ) : Int32
        add_raw_collider(
          SHAPE_AABB, is_trigger, enabled, user_id, layer, mask,
          center.x, center.y, center.z,
          half_extents.x, half_extents.y, half_extents.z,
          1.0_f32, 0.0_f32, Collision3D.hash_name(name)
        )
      end

      def add_obb_y(
        center : Vector3,
        half_extents : Vector3,
        yaw_rad : Float32,
        layer : UInt16 = LAYER_WORLD,
        mask : UInt16 = 0xFFFF_u16,
        is_trigger : Bool = false,
        user_id : Int32 = 0,
        name : String = "",
        enabled : Bool = true,
      ) : Int32
        add_raw_collider(
          SHAPE_OBB_Y, is_trigger, enabled, user_id, layer, mask,
          center.x, center.y, center.z,
          half_extents.x, half_extents.y, half_extents.z,
          Math.cos(yaw_rad).to_f32, Math.sin(yaw_rad).to_f32, Collision3D.hash_name(name)
        )
      end

      def add_cylinder_y(
        center : Vector3,
        radius : Float32,
        half_height : Float32,
        layer : UInt16 = LAYER_WORLD,
        mask : UInt16 = 0xFFFF_u16,
        is_trigger : Bool = false,
        user_id : Int32 = 0,
        name : String = "",
        enabled : Bool = true,
      ) : Int32
        add_raw_collider(
          SHAPE_CYLINDER_Y, is_trigger, enabled, user_id, layer, mask,
          center.x, center.y, center.z,
          radius, half_height, 0.0_f32,
          1.0_f32, 0.0_f32, Collision3D.hash_name(name)
        )
      end

      def add_sphere(
        center : Vector3,
        radius : Float32,
        layer : UInt16 = LAYER_INTERACT,
        mask : UInt16 = 0xFFFF_u16,
        is_trigger : Bool = false,
        user_id : Int32 = 0,
        name : String = "",
        enabled : Bool = true,
      ) : Int32
        add_raw_collider(
          SHAPE_SPHERE, is_trigger, enabled, user_id, layer, mask,
          center.x, center.y, center.z,
          radius, 0.0_f32, 0.0_f32,
          1.0_f32, 0.0_f32, Collision3D.hash_name(name)
        )
      end

      private def add_raw_collider(
        kind : Int32,
        is_trigger : Bool,
        enabled : Bool,
        user_id : Int32,
        layer : UInt16,
        mask : UInt16,
        cx : Float32, cy : Float32, cz : Float32,
        ex : Float32, ey : Float32, ez : Float32,
        cos_y : Float32, sin_y : Float32,
        tag_hash : UInt32,
      ) : Int32
        return -1 if !@allocated || @collider_count >= @max_colliders
        idx = @collider_count
        ib = idx * COL_I32_STRIDE
        fb = idx * COL_F32_STRIDE
        flags = (is_trigger ? FLAG_TRIGGER : 0) | (enabled ? FLAG_ENABLED : 0)

        @col_i32[ib + 0] = kind
        @col_i32[ib + 1] = flags
        @col_i32[ib + 2] = user_id
        @col_i32[ib + 3] = layer.to_i32 | (mask.to_i32 << 16)
        @col_i32[ib + 4] = tag_hash.to_i32
        @col_i32[ib + 5] = 0

        @col_f32[fb + 0] = cx
        @col_f32[fb + 1] = cy
        @col_f32[fb + 2] = cz
        @col_f32[fb + 3] = ex
        @col_f32[fb + 4] = ey
        @col_f32[fb + 5] = ez
        @col_f32[fb + 6] = cos_y
        @col_f32[fb + 7] = sin_y
        @col_f32[fb + 8] = 0.0_f32

        @collider_count = idx + 1
        idx
      end

      def set_collider_position(idx : Int32, pos : Vector3) : Nil
        return if !@allocated || idx < 0 || idx >= @collider_count
        fb = idx * COL_F32_STRIDE
        @col_f32[fb + 0] = pos.x
        @col_f32[fb + 1] = pos.y
        @col_f32[fb + 2] = pos.z
        nil
      end

      def set_collider_enabled(idx : Int32, enabled : Bool) : Nil
        return if !@allocated || idx < 0 || idx >= @collider_count
        ib = idx * COL_I32_STRIDE
        if enabled
          @col_i32[ib + 1] = @col_i32[ib + 1] | FLAG_ENABLED
        else
          @col_i32[ib + 1] = @col_i32[ib + 1] & ~FLAG_ENABLED
        end
        nil
      end

      def set_user_id_enabled(user_id : Int32, enabled : Bool) : Nil
        return unless @allocated
        i = 0
        while i < @collider_count
          ib = i * COL_I32_STRIDE
          if @col_i32[ib + 2] == user_id
            set_collider_enabled(i, enabled)
          end
          i += 1
        end
        nil
      end

      def collider_user_id(idx : Int32) : Int32
        return -1 if !@allocated || idx < 0 || idx >= @collider_count
        @col_i32[idx * COL_I32_STRIDE + 2]
      end

      def collider_center(idx : Int32) : Vector3
        return Vector3.zero if !@allocated || idx < 0 || idx >= @collider_count
        fb = idx * COL_F32_STRIDE
        Vector3.new(@col_f32[fb + 0], @col_f32[fb + 1], @col_f32[fb + 2])
      end

      # Moves an axis-aligned character box hull (`half_extents`) by `vel * dt` with iterative sliding,
      # floor normal classification (`ny >= 0.68`), and GoldSrc-style stair stepping (`step_height`).
      def move_and_slide_box(
        pos : Vector3,
        vel : Vector3,
        half_extents : Vector3,
        dt : Float32,
        step_height : Float32 = 0.457_f32,
        mask : UInt16 = LAYER_WORLD,
        ignore_collider_index : Int32 = -1,
      ) : MoveResult
        return MoveResult.new(pos, vel) if !@allocated || dt <= 0.0_f32

        px = pos.x + vel.x * dt
        py = pos.y + vel.y * dt
        pz = pos.z + vel.z * dt
        vx = vel.x
        vy = vel.y
        vz = vel.z

        on_floor = false
        hit_wall = false
        wnx = 0.0_f32
        wny = 1.0_f32
        wnz = 0.0_f32

        mask_i = mask.to_i32

        # 3 iterative depenetration & slide passes across solid primitives + static triangles
        pass = 0
        while pass < 3
          ci = 0
          while ci < @collider_count
            if ci != ignore_collider_index
              ib = ci * COL_I32_STRIDE
              flags = @col_i32[ib + 1]
              if (flags & FLAG_ENABLED) != 0 && (flags & FLAG_TRIGGER) == 0
                c_layer = @col_i32[ib + 3] & 0xFFFF
                if (c_layer & mask_i) != 0
                  fb = ci * COL_F32_STRIDE
                  dep = depenetrate_box_vs_collider(
                    px, py, pz, half_extents.x, half_extents.y, half_extents.z,
                    @col_i32[ib + 0], fb
                  )
                  if dep.hit
                    # Check stair step-up on steep horizontal walls when moving horizontally
                    stepped = false
                    if step_height > 0.01_f32 && dep.ny < 0.35_f32 && pass == 0
                      # If obstacle top is within `step_height` above feet (`py - half_extents.y`), step onto it!
                      obs_top = collider_top_y(@col_i32[ib + 0], fb)
                      feet_y = pos.y - half_extents.y
                      climb = obs_top - feet_y
                      if climb > 0.005_f32 && climb <= step_height
                        py = obs_top + half_extents.y + 0.002_f32
                        if vy < 0.0_f32
                          vy = 0.0_f32
                        end
                        on_floor = true
                        stepped = true
                      end
                    end

                    if !stepped
                      px += dep.push_x
                      py += dep.push_y
                      pz += dep.push_z

                      vn = vx * dep.nx + vy * dep.ny + vz * dep.nz
                      if vn < 0.0_f32
                        vx -= dep.nx * vn
                        vy -= dep.ny * vn
                        vz -= dep.nz * vn
                      end

                      if dep.ny >= 0.68_f32
                        on_floor = true
                      elsif dep.ny > -0.68_f32
                        hit_wall = true
                        wnx = dep.nx
                        wny = dep.ny
                        wnz = dep.nz
                      end
                    end
                  end
                end
              end
            end
            ci += 1
          end

          # Static triangle mesh collision (capsule-sphere approximation at feet + torso)
          if @triangle_count > 0
            rad = Math.min(half_extents.x, half_extents.z)
            feet_center_y = py - half_extents.y + rad
            ti = 0
            while ti < @triangle_count
              t_layer = @tri_i32[ti] & 0xFFFF
              if (t_layer & mask_i) != 0
                dep_t = depenetrate_sphere_vs_tri(px, feet_center_y, pz, rad, ti * TRI_F32_STRIDE)
                if dep_t.hit
                  px += dep_t.push_x
                  py += dep_t.push_y
                  pz += dep_t.push_z
                  feet_center_y += dep_t.push_y
                  vn = vx * dep_t.nx + vy * dep_t.ny + vz * dep_t.nz
                  if vn < 0.0_f32
                    vx -= dep_t.nx * vn
                    vy -= dep_t.ny * vn
                    vz -= dep_t.nz * vn
                  end
                  if dep_t.ny >= 0.65_f32
                    on_floor = true
                  else
                    hit_wall = true
                    wnx = dep_t.nx
                    wny = dep_t.ny
                    wnz = dep_t.nz
                  end
                end
              end
              ti += 1
            end
          end

          pass += 1
        end

        MoveResult.new(
          Vector3.new(px, py, pz),
          Vector3.new(vx, vy, vz),
          on_floor,
          hit_wall,
          Vector3.new(wnx, wny, wnz)
        )
      end

      # Evaluates a single 32-collider slice (`word_idx` in `0..3` -> colliders `word_idx*32 .. word_idx*32 + 31`)
      # of `FLAG_TRIGGER` volumes against `pos` + `half_extents` without mutating world-global trigger state,
      # allowing multiple split-screen `FPSController3D` instances to track independent trigger bitsets with 0 allocations.
      def evaluate_triggers_word(word_idx : Int32, pos : Vector3, half_extents : Vector3, mask : UInt16 = 0xFFFF_u16) : UInt32
        return 0_u32 if !@allocated || word_idx < 0 || word_idx >= 4
        start_ci = word_idx << 5
        return 0_u32 if start_ci >= @collider_count
        end_ci = Math.min(start_ci + 32, Math.min(@collider_count, 128))
        mask_i = mask.to_i32
        bits = 0_u32
        ci = start_ci
        while ci < end_ci
          ib = ci * COL_I32_STRIDE
          flags = @col_i32[ib + 1]
          if (flags & FLAG_ENABLED) != 0 && (flags & FLAG_TRIGGER) != 0
            c_layer = @col_i32[ib + 3] & 0xFFFF
            if (c_layer & mask_i) != 0
              fb = ci * COL_F32_STRIDE
              dep = depenetrate_box_vs_collider(
                pos.x, pos.y, pos.z, half_extents.x, half_extents.y, half_extents.z,
                @col_i32[ib + 0], fb
              )
              if dep.hit
                bits = bits | (1_u32 << (ci & 31))
              end
            end
          end
          ci += 1
        end
        bits
      end

      # Checks whether a solid obstruction blocks `pos` + `half_extents` (e.g. ceiling clearance before standing up from crouch).
      def overlaps_solid_box?(
        pos : Vector3,
        half_extents : Vector3,
        mask : UInt16 = LAYER_WORLD,
        ignore_collider_index : Int32 = -1,
      ) : Bool
        return false unless @allocated
        mask_i = mask.to_i32
        ci = 0
        while ci < @collider_count
          if ci != ignore_collider_index
            ib = ci * COL_I32_STRIDE
            flags = @col_i32[ib + 1]
            if (flags & FLAG_ENABLED) != 0 && (flags & FLAG_TRIGGER) == 0
              c_layer = @col_i32[ib + 3] & 0xFFFF
              if (c_layer & mask_i) != 0
                dep = depenetrate_box_vs_collider(
                  pos.x, pos.y, pos.z, half_extents.x, half_extents.y, half_extents.z,
                  @col_i32[ib + 0], ci * COL_F32_STRIDE
                )
                return true if dep.hit
              end
            end
          end
          ci += 1
        end
        false
      end

      # Evaluates all enabled `FLAG_TRIGGER` volumes against `pos` + `half_extents`,
      # updating internal bitsets so `trigger_just_entered?(idx)` and `trigger_just_exited?(idx)` can be polled.
      def step_triggers(pos : Vector3, half_extents : Vector3, mask : UInt16 = 0xFFFF_u16) : Nil
        return unless @allocated
        4.times do |w_i|
          @prev_trig_bits[w_i] = @curr_trig_bits[w_i]
          @curr_trig_bits[w_i] = evaluate_triggers_word(w_i, pos, half_extents, mask)
        end
        nil
      end

      def trigger_inside?(idx : Int32) : Bool
        return false if !@allocated || idx < 0 || idx >= 128
        (@curr_trig_bits[idx >> 5] & (1_u32 << (idx & 31))) != 0_u32
      end

      def trigger_just_entered?(idx : Int32) : Bool
        return false if !@allocated || idx < 0 || idx >= 128
        w = idx >> 5
        b = 1_u32 << (idx & 31)
        ((@curr_trig_bits[w] & b) != 0_u32) && ((@prev_trig_bits[w] & b) == 0_u32)
      end

      def trigger_just_exited?(idx : Int32) : Bool
        return false if !@allocated || idx < 0 || idx >= 128
        w = idx >> 5
        b = 1_u32 << (idx & 31)
        ((@curr_trig_bits[w] & b) == 0_u32) && ((@prev_trig_bits[w] & b) != 0_u32)
      end

      # Queries whether any enabled trigger collider with `user_id` currently overlaps the player hull.
      def trigger_active?(user_id : Int32) : Bool
        return false unless @allocated
        limit = Math.min(@collider_count, 128)
        ci = 0
        while ci < limit
          ib = ci * COL_I32_STRIDE
          if @col_i32[ib + 2] == user_id && (@col_i32[ib + 1] & FLAG_TRIGGER) != 0
            if (@curr_trig_bits[ci >> 5] & (1_u32 << (ci & 31))) != 0_u32
              return true
            end
          end
          ci += 1
        end
        false
      end

      # Queries whether the player hull entered the union of trigger colliders sharing `user_id` on this frame.
      def trigger_entered?(user_id : Int32) : Bool
        return false unless @allocated
        limit = Math.min(@collider_count, 128)
        curr_any = false
        prev_any = false
        ci = 0
        while ci < limit
          ib = ci * COL_I32_STRIDE
          if @col_i32[ib + 2] == user_id && (@col_i32[ib + 1] & FLAG_TRIGGER) != 0
            w = ci >> 5
            b = 1_u32 << (ci & 31)
            curr_any = true if (@curr_trig_bits[w] & b) != 0_u32
            prev_any = true if (@prev_trig_bits[w] & b) != 0_u32
          end
          ci += 1
        end
        curr_any && !prev_any
      end

      # Queries whether the player hull exited the union of trigger colliders sharing `user_id` on this frame.
      def trigger_exited?(user_id : Int32) : Bool
        return false unless @allocated
        limit = Math.min(@collider_count, 128)
        curr_any = false
        prev_any = false
        ci = 0
        while ci < limit
          ib = ci * COL_I32_STRIDE
          if @col_i32[ib + 2] == user_id && (@col_i32[ib + 1] & FLAG_TRIGGER) != 0
            w = ci >> 5
            b = 1_u32 << (ci & 31)
            curr_any = true if (@curr_trig_bits[w] & b) != 0_u32
            prev_any = true if (@prev_trig_bits[w] & b) != 0_u32
          end
          ci += 1
        end
        prev_any && !curr_any
      end

      # 3D Swept SphereCast / Raycast (`radius = 0.0` for exact raycast, `radius > 0` for Godot `ShapeCast3D` gaze/focus).
      def sphere_cast(
        origin : Vector3,
        dir : Vector3,
        radius : Float32 = 0.08_f32,
        max_dist : Float32 = 2.1_f32,
        mask : UInt16 = LAYER_INTERACT,
        include_triggers : Bool = true,
        ignore_collider_index : Int32 = -1,
      ) : CastHit
        return CastHit.new if !@allocated || max_dist <= 0.0_f32

        dlen = Math.sqrt(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z).to_f32
        return CastHit.new if dlen < 0.0001_f32
        dx = dir.x / dlen
        dy = dir.y / dlen
        dz = dir.z / dlen

        best = CastHit.new
        mask_i = mask.to_i32
        rad = radius < 0.0_f32 ? 0.0_f32 : radius

        ci = 0
        while ci < @collider_count
          if ci != ignore_collider_index
            ib = ci * COL_I32_STRIDE
            flags = @col_i32[ib + 1]
            if (flags & FLAG_ENABLED) != 0 && (include_triggers || (flags & FLAG_TRIGGER) == 0)
              c_layer = @col_i32[ib + 3] & 0xFFFF
              if (c_layer & mask_i) != 0
                fb = ci * COL_F32_STRIDE
                kind = @col_i32[ib + 0]
                hit_t = cast_ray_expanded_collider(origin.x, origin.y, origin.z, dx, dy, dz, rad, max_dist, kind, fb)
                if hit_t >= 0.0_f32 && hit_t < best.distance
                  hx = origin.x + dx * hit_t
                  hy = origin.y + dy * hit_t
                  hz = origin.z + dz * hit_t
                  best = CastHit.new(
                    hit: true,
                    distance: hit_t,
                    point: Vector3.new(hx, hy, hz),
                    normal: Vector3.new(-dx, -dy, -dz),
                    user_id: @col_i32[ib + 2],
                    tag_hash: @col_i32[ib + 4].to_u32,
                    collider_index: ci
                  )
                end
              end
            end
          end
          ci += 1
        end
        best
      end

      private def collider_top_y(kind : Int32, fb : Int32) : Float32
        cy = @col_f32[fb + 1]
        case kind
        when SHAPE_SPHERE
          cy + @col_f32[fb + 3]
        else
          cy + @col_f32[fb + 4]
        end
      end

      private def depenetrate_box_vs_collider(
        px : Float32, py : Float32, pz : Float32,
        hx : Float32, hy : Float32, hz : Float32,
        kind : Int32, fb : Int32,
      ) : DepenResult
        cx = @col_f32[fb + 0]
        cy = @col_f32[fb + 1]
        cz = @col_f32[fb + 2]
        ex = @col_f32[fb + 3]
        ey = @col_f32[fb + 4]
        ez = @col_f32[fb + 5]

        case kind
        when SHAPE_AABB
          dx = px - cx
          ox = (hx + ex) - dx.abs
          return DepenResult.new if ox <= 0.0_f32

          dy = py - cy
          oy = (hy + ey) - dy.abs
          return DepenResult.new if oy <= 0.0_f32

          dz = pz - cz
          oz = (hz + ez) - dz.abs
          return DepenResult.new if oz <= 0.0_f32

          if oy <= ox && oy <= oz
            sy = dy >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            DepenResult.new(true, 0.0_f32, oy * sy, 0.0_f32, 0.0_f32, sy, 0.0_f32)
          elsif ox <= oz
            sx = dx >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            DepenResult.new(true, ox * sx, 0.0_f32, 0.0_f32, sx, 0.0_f32, 0.0_f32)
          else
            sz = dz >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            DepenResult.new(true, 0.0_f32, 0.0_f32, oz * sz, 0.0_f32, 0.0_f32, sz)
          end
        when SHAPE_OBB_Y
          dy = py - cy
          oy = (hy + ey) - dy.abs
          return DepenResult.new if oy <= 0.0_f32

          cos_y = @col_f32[fb + 6]
          sin_y = @col_f32[fb + 7]
          wx = px - cx
          wz = pz - cz
          # Transform delta into OBB local XZ space (player hull approximated as cylinder radius = max(hx, hz) on XZ)
          lx = wx * cos_y + wz * sin_y
          lz = -wx * sin_y + wz * cos_y
          pr = (hx + hz) * 0.5_f32

          ox = (pr + ex) - lx.abs
          return DepenResult.new if ox <= 0.0_f32
          oz = (pr + ez) - lz.abs
          return DepenResult.new if oz <= 0.0_f32

          if oy <= ox && oy <= oz
            sy = dy >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            DepenResult.new(true, 0.0_f32, oy * sy, 0.0_f32, 0.0_f32, sy, 0.0_f32)
          elsif ox <= oz
            slx = lx >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            wnx = slx * cos_y
            wnz = slx * sin_y
            DepenResult.new(true, wnx * ox, 0.0_f32, wnz * ox, wnx, 0.0_f32, wnz)
          else
            slz = lz >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            wnx = -slz * sin_y
            wnz = slz * cos_y
            DepenResult.new(true, wnx * oz, 0.0_f32, wnz * oz, wnx, 0.0_f32, wnz)
          end
        when SHAPE_CYLINDER_Y
          dy = py - cy
          oy = (hy + ey) - dy.abs
          return DepenResult.new if oy <= 0.0_f32

          dx = px - cx
          dz = pz - cz
          pr = (hx + hz) * 0.5_f32
          tot_r = pr + ex
          dist_sq = dx * dx + dz * dz
          return DepenResult.new if dist_sq >= tot_r * tot_r

          dist = Math.sqrt(dist_sq).to_f32
          orad = tot_r - dist
          if oy < orad
            sy = dy >= 0.0_f32 ? 1.0_f32 : -1.0_f32
            DepenResult.new(true, 0.0_f32, oy * sy, 0.0_f32, 0.0_f32, sy, 0.0_f32)
          else
            nx = dist > 0.0001_f32 ? (dx / dist) : 1.0_f32
            nz = dist > 0.0001_f32 ? (dz / dist) : 0.0_f32
            DepenResult.new(true, nx * orad, 0.0_f32, nz * orad, nx, 0.0_f32, nz)
          end
        else # SHAPE_SPHERE
          # Closest point on player AABB to sphere center
          qx = cx.clamp(px - hx, px + hx)
          qy = cy.clamp(py - hy, py + hy)
          qz = cz.clamp(pz - hz, pz + hz)
          dx = px - cx
          dy = py - cy
          dz = pz - cz
          sx = qx - cx
          sy = qy - cy
          sz = qz - cz
          d_sq = sx * sx + sy * sy + sz * sz
          return DepenResult.new if d_sq >= ex * ex

          d = Math.sqrt(d_sq).to_f32
          if d > 0.0001_f32
            pen = ex - d
            nx = sx / d
            ny = sy / d
            nz = sz / d
            DepenResult.new(true, nx * pen, ny * pen, nz * pen, nx, ny, nz)
          else
            clen = Math.sqrt(dx * dx + dy * dy + dz * dz).to_f32
            nx = clen > 0.0001_f32 ? (dx / clen) : 0.0_f32
            ny = clen > 0.0001_f32 ? (dy / clen) : 1.0_f32
            nz = clen > 0.0001_f32 ? (dz / clen) : 0.0_f32
            DepenResult.new(true, nx * ex, ny * ex, nz * ex, nx, ny, nz)
          end
        end
      end

      private def depenetrate_sphere_vs_tri(sx : Float32, sy : Float32, sz : Float32, rad : Float32, tb : Int32) : DepenResult
        ax = @tri_f32[tb + 0]; ay = @tri_f32[tb + 1]; az = @tri_f32[tb + 2]
        bx = @tri_f32[tb + 3]; by = @tri_f32[tb + 4]; bz = @tri_f32[tb + 5]
        cx = @tri_f32[tb + 6]; cy = @tri_f32[tb + 7]; cz = @tri_f32[tb + 8]

        # Fast AABB reject
        min_x = Math.min(ax, Math.min(bx, cx)) - rad
        return DepenResult.new if sx < min_x
        max_x = Math.max(ax, Math.max(bx, cx)) + rad
        return DepenResult.new if sx > max_x
        min_z = Math.min(az, Math.min(bz, cz)) - rad
        return DepenResult.new if sz < min_z
        max_z = Math.max(az, Math.max(bz, cz)) + rad
        return DepenResult.new if sz > max_z
        min_y = Math.min(ay, Math.min(by, cy)) - rad
        return DepenResult.new if sy < min_y
        max_y = Math.max(ay, Math.max(by, cy)) + rad
        return DepenResult.new if sy > max_y

        # Closest point on triangle ABC to P(sx, sy, sz) (Christer Ericson RTCD algorithm)
        abx = bx - ax; aby = by - ay; abz = bz - az
        acx = cx - ax; acy = cy - ay; acz = cz - az
        apx = sx - ax; apy = sy - ay; apz = sz - az

        d1 = abx * apx + aby * apy + abz * apz
        d2 = acx * apx + acy * apy + acz * apz
        qx = ax; qy = ay; qz = az
        found = false

        if d1 <= 0.0_f32 && d2 <= 0.0_f32
          qx = ax
          qy = ay
          qz = az
          found = true
        end

        if !found
          bpx = sx - bx; bpy = sy - by; bpz = sz - bz
          d3 = abx * bpx + aby * bpy + abz * bpz
          d4 = acx * bpx + acy * bpy + acz * bpz
          if d3 >= 0.0_f32 && d4 <= d3
            qx = bx
            qy = by
            qz = bz
            found = true
          end

          if !found
            vc = d1 * d4 - d3 * d2
            if vc <= 0.0_f32 && d1 >= 0.0_f32 && d3 <= 0.0_f32
              v = d1 / (d1 - d3)
              qx = ax + abx * v; qy = ay + aby * v; qz = az + abz * v
              found = true
            end
          end

          if !found
            cpx = sx - cx; cpy = sy - cy; cpz = sz - cz
            d5 = abx * cpx + aby * cpy + abz * cpz
            d6 = acx * cpx + acy * cpy + acz * cpz
            if d6 >= 0.0_f32 && d5 <= d6
              qx = cx
              qy = cy
              qz = cz
              found = true
            end

            if !found
              vb = d5 * d2 - d1 * d6
              if vb <= 0.0_f32 && d2 >= 0.0_f32 && d6 <= 0.0_f32
                w = d2 / (d2 - d6)
                qx = ax + acx * w; qy = ay + acy * w; qz = az + acz * w
                found = true
              end
            end

            if !found
              va = d3 * d6 - d5 * d4
              if va <= 0.0_f32 && (d4 - d3) >= 0.0_f32 && (d5 - d6) >= 0.0_f32
                w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
                qx = bx + (cx - bx) * w; qy = by + (cy - by) * w; qz = bz + (cz - bz) * w
                found = true
              end
            end

            if !found
              denom = 1.0_f32 / (va + vb + vc)
              v = vb * denom
              w = vc * denom
              qx = ax + abx * v + acx * w
              qy = ay + aby * v + acy * w
              qz = az + abz * v + acz * w
            end
          end
        end

        dx = sx - qx
        dy = sy - qy
        dz = sz - qz
        dist_sq = dx * dx + dy * dy + dz * dz
        return DepenResult.new if dist_sq >= rad * rad || dist_sq < 0.0000001_f32

        dist = Math.sqrt(dist_sq).to_f32
        pen = rad - dist
        nx = dx / dist
        ny = dy / dist
        nz = dz / dist
        DepenResult.new(true, nx * pen, ny * pen, nz * pen, nx, ny, nz)
      end

      private def cast_ray_expanded_collider(
        ox : Float32, oy : Float32, oz : Float32,
        dx : Float32, dy : Float32, dz : Float32,
        rad : Float32, max_dist : Float32,
        kind : Int32, fb : Int32,
      ) : Float32
        cx = @col_f32[fb + 0]
        cy = @col_f32[fb + 1]
        cz = @col_f32[fb + 2]
        ex = @col_f32[fb + 3]
        ey = @col_f32[fb + 4]
        ez = @col_f32[fb + 5]

        case kind
        when SHAPE_SPHERE
          tot_r = ex + rad
          ocx = ox - cx
          ocy = oy - cy
          ocz = oz - cz
          b = ocx * dx + ocy * dy + ocz * dz
          c = (ocx * ocx + ocy * ocy + ocz * ocz) - tot_r * tot_r
          return 0.0_f32 if c <= 0.0_f32
          return -1.0_f32 if b > 0.0_f32
          disc = b * b - c
          return -1.0_f32 if disc < 0.0_f32
          t = -b - Math.sqrt(disc).to_f32
          (t >= 0.0_f32 && t <= max_dist) ? t : -1.0_f32
        when SHAPE_OBB_Y
          cos_y = @col_f32[fb + 6]
          sin_y = @col_f32[fb + 7]
          rx = ox - cx
          ry = oy - cy
          rz = oz - cz
          lox = rx * cos_y + rz * sin_y
          loz = -rx * sin_y + rz * cos_y
          ldx = dx * cos_y + dz * sin_y
          ldz = -dx * sin_y + dz * cos_y
          ray_vs_local_aabb(lox, ry, loz, ldx, dy, ldz, ex + rad, ey + rad, ez + rad, max_dist)
        when SHAPE_CYLINDER_Y
          ray_vs_local_aabb(ox - cx, oy - cy, oz - cz, dx, dy, dz, ex + rad, ey + rad, ex + rad, max_dist)
        else
          ray_vs_local_aabb(ox - cx, oy - cy, oz - cz, dx, dy, dz, ex + rad, ey + rad, ez + rad, max_dist)
        end
      end

      private def ray_vs_local_aabb(
        ox : Float32, oy : Float32, oz : Float32,
        dx : Float32, dy : Float32, dz : Float32,
        hx : Float32, hy : Float32, hz : Float32,
        max_dist : Float32,
      ) : Float32
        tmin = 0.0_f32
        tmax = max_dist

        if dx.abs < 0.00001_f32
          return -1.0_f32 if ox < -hx || ox > hx
        else
          inv = 1.0_f32 / dx
          t1 = (-hx - ox) * inv
          t2 = (hx - ox) * inv
          t_lo = t1 < t2 ? t1 : t2
          t_hi = t1 > t2 ? t1 : t2
          tmin = t_lo if t_lo > tmin
          tmax = t_hi if t_hi < tmax
          return -1.0_f32 if tmin > tmax
        end

        if dy.abs < 0.00001_f32
          return -1.0_f32 if oy < -hy || oy > hy
        else
          inv = 1.0_f32 / dy
          t1 = (-hy - oy) * inv
          t2 = (hy - oy) * inv
          t_lo = t1 < t2 ? t1 : t2
          t_hi = t1 > t2 ? t1 : t2
          tmin = t_lo if t_lo > tmin
          tmax = t_hi if t_hi < tmax
          return -1.0_f32 if tmin > tmax
        end

        if dz.abs < 0.00001_f32
          return -1.0_f32 if oz < -hz || oz > hz
        else
          inv = 1.0_f32 / dz
          t1 = (-hz - oz) * inv
          t2 = (hz - oz) * inv
          t_lo = t1 < t2 ? t1 : t2
          t_hi = t1 > t2 ? t1 : t2
          tmin = t_lo if t_lo > tmin
          tmax = t_hi if t_hi < tmax
          return -1.0_f32 if tmin > tmax
        end

        tmin <= max_dist ? tmin : -1.0_f32
      end
    end

    # Fixed-capacity pool of rigid 3D spherical bodies (pickable/throwable props, rolling balls, projectiles)
    # synchronized optionally with `Collision3D::World` interactable colliders.
    class RigidSpherePool
      # 10 floats / body: px, py, pz, vx, vy, vz, radius, restitution, damping, age
      # 4 ints / body: state(0=inactive, 1=world_sim, 2=held, 3=collided_event), world_collider_idx, user_id, destroy_on_hit
      BODY_F32_STRIDE = 10
      BODY_I32_STRIDE =  4

      property gravity : Float32
      getter capacity : Int32

      @bf : Pointer(Float32)
      @bi : Pointer(Int32)
      @allocated : Bool

      def initialize(capacity : Int32 = 32, @gravity : Float32 = 18.0_f32)
        @capacity = capacity.clamp(2, 128)
        @bf = Pointer(Float32).malloc(@capacity * BODY_F32_STRIDE)
        @bi = Pointer(Int32).malloc(@capacity * BODY_I32_STRIDE)
        ni = @capacity * BODY_I32_STRIDE
        i = 0
        while i < ni
          @bi[i] = 0
          i += 1
        end
        nf = @capacity * BODY_F32_STRIDE
        j = 0
        while j < nf
          @bf[j] = 0.0_f32
          j += 1
        end
        @allocated = true
      end

      def free! : Nil
        if @allocated
          GC.free(@bf.as(Void*))
          GC.free(@bi.as(Void*))
          @allocated = false
        end
        nil
      end

      def finalize
        free!
      end

      def spawn(
        world : CollisionWorld3D,
        pos : Vector3,
        vel : Vector3 = Vector3.zero,
        radius : Float32 = 0.25_f32,
        user_id : Int32 = 100,
        restitution : Float32 = 0.35_f32,
        damping : Float32 = 0.8_f32,
        destroy_on_thrown_hit : Bool = false,
        interactable : Bool = true,
        frozen : Bool = false,
      ) : Int32
        return -1 unless @allocated
        slot = -1
        i = 0
        while i < @capacity
          if @bi[i * BODY_I32_STRIDE] == 0
            slot = i
            break
          end
          i += 1
        end
        return -1 if slot < 0

        c_idx = interactable ? world.add_sphere(pos, radius * 1.35_f32, LAYER_INTERACT, 0xFFFF_u16, true, user_id, "") : -1

        fb = slot * BODY_F32_STRIDE
        ib = slot * BODY_I32_STRIDE
        @bf[fb + 0] = pos.x
        @bf[fb + 1] = pos.y
        @bf[fb + 2] = pos.z
        @bf[fb + 3] = vel.x
        @bf[fb + 4] = vel.y
        @bf[fb + 5] = vel.z
        @bf[fb + 6] = radius
        @bf[fb + 7] = restitution
        @bf[fb + 8] = damping
        @bf[fb + 9] = 0.0_f32

        @bi[ib + 0] = frozen ? 4 : 1 # 4 = frozen/affixed in mid-air until held; 1 = active world simulation
        @bi[ib + 1] = c_idx
        @bi[ib + 2] = user_id
        @bi[ib + 3] = destroy_on_thrown_hit ? 1 : 0
        slot
      end

      def find_by_user_id(user_id : Int32) : Int32
        return -1 unless @allocated
        i = 0
        while i < @capacity
          ib = i * BODY_I32_STRIDE
          st = @bi[ib + 0]
          if (st == 1 || st == 4) && @bi[ib + 2] == user_id
            return i
          end
          i += 1
        end
        -1
      end

      def hold(world : CollisionWorld3D, slot : Int32) : Bool
        return false if !@allocated || slot < 0 || slot >= @capacity
        ib = slot * BODY_I32_STRIDE
        st = @bi[ib + 0]
        return false if st != 1 && st != 4
        @bi[ib + 0] = 2 # held by player
        c_idx = @bi[ib + 1]
        world.set_collider_enabled(c_idx, false) if c_idx >= 0
        true
      end

      def throw_held(world : CollisionWorld3D, slot : Int32, origin : Vector3, impulse_vel : Vector3, destroy_on_hit : Bool = true) : Bool
        return false if !@allocated || slot < 0 || slot >= @capacity
        ib = slot * BODY_I32_STRIDE
        return false if @bi[ib + 0] != 2
        fb = slot * BODY_F32_STRIDE

        @bf[fb + 0] = origin.x
        @bf[fb + 1] = origin.y
        @bf[fb + 2] = origin.z
        @bf[fb + 3] = impulse_vel.x
        @bf[fb + 4] = impulse_vel.y
        @bf[fb + 5] = impulse_vel.z
        @bf[fb + 9] = 0.0_f32

        @bi[ib + 0] = 1
        @bi[ib + 3] = destroy_on_hit ? 2 : 0 # 2 = armed thrown projectile!
        c_idx = @bi[ib + 1]
        if c_idx >= 0
          world.set_collider_position(c_idx, origin)
          world.set_collider_enabled(c_idx, !destroy_on_hit)
        end
        true
      end

      def active?(slot : Int32) : Bool
        return false if !@allocated || slot < 0 || slot >= @capacity
        st = @bi[slot * BODY_I32_STRIDE]
        st == 1 || st == 2 || st == 4
      end

      def frozen?(slot : Int32) : Bool
        return false if !@allocated || slot < 0 || slot >= @capacity
        @bi[slot * BODY_I32_STRIDE] == 4
      end

      def held?(slot : Int32) : Bool
        return false if !@allocated || slot < 0 || slot >= @capacity
        @bi[slot * BODY_I32_STRIDE] == 2
      end

      def position(slot : Int32) : Vector3
        return Vector3.zero if !@allocated || slot < 0 || slot >= @capacity
        fb = slot * BODY_F32_STRIDE
        Vector3.new(@bf[fb + 0], @bf[fb + 1], @bf[fb + 2])
      end

      def set_position(slot : Int32, pos : Vector3) : Nil
        return if !@allocated || slot < 0 || slot >= @capacity
        fb = slot * BODY_F32_STRIDE
        @bf[fb + 0] = pos.x
        @bf[fb + 1] = pos.y
        @bf[fb + 2] = pos.z
        nil
      end

      def step(world : CollisionWorld3D, dt : Float32) : Int32
        return 0 if !@allocated || dt <= 0.0_f32
        hit_events = 0
        i = 0
        while i < @capacity
          ib = i * BODY_I32_STRIDE
          if @bi[ib + 0] == 1
            fb = i * BODY_F32_STRIDE
            rad = @bf[fb + 6]
            rest = @bf[fb + 7]
            damp = (1.0_f32 - @bf[fb + 8] * dt).clamp(0.0_f32, 1.0_f32)

            vx = @bf[fb + 3] * damp
            vy = (@bf[fb + 4] - @gravity * dt) * damp
            vz = @bf[fb + 5] * damp
            cur_pos = Vector3.new(@bf[fb + 0], @bf[fb + 1], @bf[fb + 2])
            half = Vector3.new(rad, rad, rad)

            res = world.move_and_slide_box(cur_pos, Vector3.new(vx, vy, vz), half, dt, 0.0_f32, LAYER_WORLD)
            collided = res.on_floor || res.hit_wall

            if collided && @bi[ib + 3] == 2
              # Thrown rigid body despawns on impact!
              @bi[ib + 0] = 0
              c_idx = @bi[ib + 1]
              world.set_collider_enabled(c_idx, false) if c_idx >= 0
              hit_events += 1
            else
              if res.on_floor && vy < -0.5_f32
                res_vy = -vy * rest
                res_vx = res.velocity.x * 0.85_f32
                res_vz = res.velocity.z * 0.85_f32
              else
                res_vx = res.velocity.x
                res_vy = res.velocity.y
                res_vz = res.velocity.z
              end

              @bf[fb + 0] = res.position.x
              @bf[fb + 1] = res.position.y
              @bf[fb + 2] = res.position.z
              @bf[fb + 3] = res_vx
              @bf[fb + 4] = res_vy
              @bf[fb + 5] = res_vz
              @bf[fb + 9] = @bf[fb + 9] + dt

              c_idx = @bi[ib + 1]
              world.set_collider_position(c_idx, res.position) if c_idx >= 0
            end
          end
          i += 1
        end
        hit_events
      end
    end
  end
end
