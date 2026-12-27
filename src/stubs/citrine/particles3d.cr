# Citrine Zero-Allocation 3D Particle Emitter Subsystem
# Modular engine abstraction - require "citrine/particles3d"

require "../citrine"
require "./math"
require "./draw3d"
require "./gl"
require "./billboard3d"

module Citrine
  module Particles3D
    enum EmissionShape : UInt8
      Point  = 0
      Box    = 1
      Sphere = 2
      Ring   = 3
    end

    # Fixed-capacity SoA 3D particle emitter using atomic Emotion Engine pointers (zero per-frame GC allocations).
    # Renders all active particles in a single camera-aligned `GL::QUADS` batch with read-only Z-testing (`ZMSK=1`).
    class ParticleEmitter3D
      # 9 floats per particle: px, py, pz, vx, vy, vz, age, max_life, size_mul
      PARTICLE_STRIDE = 9

      property origin : Vector3
      property shape : EmissionShape
      property box_extents : Vector3
      property sphere_radius : Float32
      property velocity_base : Vector3
      property velocity_spread : Vector3
      property gravity : Vector3
      property damping : Float32
      property spawn_rate : Float32
      property lifetime_min : Float32
      property lifetime_max : Float32
      property size_start : Float32
      property size_end : Float32
      property color_start : Color
      property color_end : Color
      property texture : Texture
      property additive : Bool
      property aspect_ratio : Float32
      property alpha_cutout : Bool
      property nearest_filter : Bool
      property emitting : Bool
      getter capacity : Int32
      getter active_count : Int32

      @data : Pointer(Float32)
      @allocated : Bool
      @spawn_accum : Float32
      @rng_state : UInt32
      @cursor : Int32

      def initialize(
        capacity : Int32 = 128,
        @origin : Vector3 = Vector3.zero,
        @shape : EmissionShape = EmissionShape::Box,
        @box_extents : Vector3 = Vector3.new(8.0_f32, 4.0_f32, 8.0_f32),
        @sphere_radius : Float32 = 4.0_f32,
        @velocity_base : Vector3 = Vector3.new(0.0_f32, 0.2_f32, 0.0_f32),
        @velocity_spread : Vector3 = Vector3.new(0.4_f32, 0.4_f32, 0.4_f32),
        @gravity : Vector3 = Vector3.zero,
        @damping : Float32 = 0.0_f32,
        @spawn_rate : Float32 = 24.0_f32,
        @lifetime_min : Float32 = 2.5_f32,
        @lifetime_max : Float32 = 5.0_f32,
        @size_start : Float32 = 0.14_f32,
        @size_end : Float32 = 0.04_f32,
        @color_start : Color = Color.new(255_u8, 255_u8, 255_u8, 240_u8),
        @color_end : Color = Color.new(180_u8, 200_u8, 255_u8, 0_u8),
        @texture : Texture = Texture.new(0_u32, 0, 0),
        @additive : Bool = true,
        @aspect_ratio : Float32 = 1.0_f32,
        @alpha_cutout : Bool = false,
        @nearest_filter : Bool = false,
        seed : UInt32 = 0x9E3779B9_u32,
      )
        @capacity = capacity.clamp(4, 1024)
        @data = Pointer(Float32).malloc(@capacity * PARTICLE_STRIDE)
        @allocated = true
        @active_count = 0
        @spawn_accum = 0.0_f32
        @rng_state = seed == 0_u32 ? 0xA5A5F00D_u32 : seed
        @cursor = 0
        @emitting = true

        i = 0
        total = @capacity * PARTICLE_STRIDE
        while i < total
          @data[i] = 0.0_f32
          i += 1
        end
      end

      # Pre-warms the emitter so ambient starfields/dust are already populated on frame 0.
      def prewarm(seconds : Float32 = 3.0_f32, step_dt : Float32 = 0.1_f32) : Nil
        t = 0.0_f32
        while t < seconds
          step(step_dt)
          t += step_dt
        end
        nil
      end

      def burst(count : Int32) : Nil
        return unless @allocated
        i = 0
        while i < count
          spawn_one!
          i += 1
        end
        nil
      end

      def step(dt : Float32) : Nil
        return if !@allocated || dt <= 0.0_f32

        if @emitting && @spawn_rate > 0.0_f32
          @spawn_accum += @spawn_rate * dt
          while @spawn_accum >= 1.0_f32
            spawn_one!
            @spawn_accum -= 1.0_f32
          end
        end

        damp_factor = (1.0_f32 - @damping * dt).clamp(0.0_f32, 1.0_f32)
        gx = @gravity.x * dt
        gy = @gravity.y * dt
        gz = @gravity.z * dt

        alive = 0
        i = 0
        while i < @capacity
          base = i * PARTICLE_STRIDE
          max_l = @data[base + 7]
          if max_l > 0.0_f32
            age = @data[base + 6] + dt
            if age >= max_l
              @data[base + 7] = 0.0_f32
            else
              vx = (@data[base + 3] + gx) * damp_factor
              vy = (@data[base + 4] + gy) * damp_factor
              vz = (@data[base + 5] + gz) * damp_factor
              @data[base + 0] = @data[base + 0] + vx * dt
              @data[base + 1] = @data[base + 1] + vy * dt
              @data[base + 2] = @data[base + 2] + vz * dt
              @data[base + 3] = vx
              @data[base + 4] = vy
              @data[base + 5] = vz
              @data[base + 6] = age
              alive += 1
            end
          end
          i += 1
        end
        @active_count = alive
        nil
      end

      def draw(cam : Camera3D) : Nil
        return if !@allocated || @active_count <= 0

        basis = Billboard3D.camera_basis(cam)
        rx = basis.right.x
        ry = basis.right.y
        rz = basis.right.z
        ux = basis.up.x
        uy = basis.up.y
        uz = basis.up.z

        GL.push_matrix
        GL.load_identity
        GL.cull_face(GL::CULL_NONE)
        if @alpha_cutout
          GL.depth_mask(true)
          GL.alpha_test(true, 32)
          GL.blend_mode(GL::BLEND_NONE)
        else
          GL.depth_mask(false)
          GL.alpha_test(false)
          GL.blend_mode(@additive ? GL::BLEND_ADD : GL::BLEND_ALPHA)
        end

        has_tex = false
        if @texture.handle != 0_u32
          GL.bind_texture(@texture)
          GL.tex_filter(!@nearest_filter)
          GL.tex_wrap(true)
          has_tex = true
        else
          GL.unbind_texture
        end

        GL.begin(GL::QUADS)
        r0 = @color_start.r.to_f32
        g0 = @color_start.g.to_f32
        b0 = @color_start.b.to_f32
        a0 = @color_start.a.to_f32
        dr = @color_end.r.to_f32 - r0
        dg = @color_end.g.to_f32 - g0
        db = @color_end.b.to_f32 - b0
        da = @color_end.a.to_f32 - a0
        ds = @size_end - @size_start

        i = 0
        while i < @capacity
          base = i * PARTICLE_STRIDE
          max_l = @data[base + 7]
          if max_l > 0.0_f32
            t = (@data[base + 6] / max_l).clamp(0.0_f32, 1.0_f32)
            half_h = (@size_start + ds * t) * @data[base + 8] * 0.5_f32
            if half_h > 0.001_f32
              half_w = half_h * @aspect_ratio
              cr = (r0 + dr * t).clamp(0.0_f32, 255.0_f32).to_u8
              cg = (g0 + dg * t).clamp(0.0_f32, 255.0_f32).to_u8
              cb = (b0 + db * t).clamp(0.0_f32, 255.0_f32).to_u8
              ca = (a0 + da * t).clamp(0.0_f32, 255.0_f32).to_u8

              px = @data[base + 0]
              py = @data[base + 1]
              pz = @data[base + 2]

              rx_s = rx * half_w
              ry_s = ry * half_w
              rz_s = rz * half_w
              ux_s = ux * half_h
              uy_s = uy * half_h
              uz_s = uz * half_h

              GL.color(cr, cg, cb, ca)
              if has_tex
                GL.tex_coord(0.0_f32, 0.0_f32); GL.vertex(px - rx_s + ux_s, py - ry_s + uy_s, pz - rz_s + uz_s)
                GL.tex_coord(0.0_f32, 1.0_f32); GL.vertex(px - rx_s - ux_s, py - ry_s - uy_s, pz - rz_s - uz_s)
                GL.tex_coord(1.0_f32, 1.0_f32); GL.vertex(px + rx_s - ux_s, py + ry_s - uy_s, pz + rz_s - uz_s)
                GL.tex_coord(1.0_f32, 0.0_f32); GL.vertex(px + rx_s + ux_s, py + ry_s + uy_s, pz + rz_s + uz_s)
              else
                GL.vertex(px - rx_s + ux_s, py - ry_s + uy_s, pz - rz_s + uz_s)
                GL.vertex(px - rx_s - ux_s, py - ry_s - uy_s, pz - rz_s - uz_s)
                GL.vertex(px + rx_s - ux_s, py + ry_s - uy_s, pz + rz_s - uz_s)
                GL.vertex(px + rx_s + ux_s, py + ry_s + uy_s, pz + rz_s + uz_s)
              end
            end
          end
          i += 1
        end
        GL.end

        GL.tex_filter(true)
        GL.tex_wrap(false)
        GL.alpha_test(false)
        GL.unbind_texture
        GL.blend_mode(GL::BLEND_NONE)
        GL.depth_mask(true)
        GL.pop_matrix
        nil
      end

      def free! : Nil
        if @allocated
          GC.free(@data.as(Void*))
          @allocated = false
          @active_count = 0
        end
        nil
      end

      def finalize
        free!
      end

      private def rand_f32 : Float32
        x = @rng_state
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        @rng_state = x
        (x & 0xFFFF_u32).to_f32 / 65535.0_f32
      end

      private def rand_signed : Float32
        rand_f32 * 2.0_f32 - 1.0_f32
      end

      private def spawn_one! : Nil
        slot = @cursor
        @cursor += 1
        @cursor = 0 if @cursor >= @capacity
        base = slot * PARTICLE_STRIDE

        ox = @origin.x
        oy = @origin.y
        oz = @origin.z

        case @shape
        when EmissionShape::Box
          ox += rand_signed * @box_extents.x
          oy += rand_signed * @box_extents.y
          oz += rand_signed * @box_extents.z
        when EmissionShape::Sphere
          dx = rand_signed
          dy = rand_signed
          dz = rand_signed
          dlen = Math.sqrt(dx * dx + dy * dy + dz * dz).to_f32
          if dlen > 0.001_f32
            r = @sphere_radius * rand_f32
            ox += (dx / dlen) * r
            oy += (dy / dlen) * r
            oz += (dz / dlen) * r
          end
        when EmissionShape::Ring
          ang = rand_f32 * 6.2831853_f32
          ox += Math.cos(ang).to_f32 * @sphere_radius
          oy += rand_signed * @box_extents.y
          oz += Math.sin(ang).to_f32 * @sphere_radius
        end

        @data[base + 0] = ox
        @data[base + 1] = oy
        @data[base + 2] = oz
        @data[base + 3] = @velocity_base.x + rand_signed * @velocity_spread.x
        @data[base + 4] = @velocity_base.y + rand_signed * @velocity_spread.y
        @data[base + 5] = @velocity_base.z + rand_signed * @velocity_spread.z
        @data[base + 6] = 0.0_f32
        @data[base + 7] = @lifetime_min + (@lifetime_max - @lifetime_min) * rand_f32
        @data[base + 8] = 0.75_f32 + 0.5_f32 * rand_f32
        nil
      end
    end
  end
end
