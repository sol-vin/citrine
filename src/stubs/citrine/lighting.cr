# Citrine 64-Light Real-Time, Baked-Shadow & Hybrid 3D Lighting Subsystem
# Modular engine abstraction - require "citrine/lighting"
#
# Provides custom colored `Directional`, `Point`, and `Spot` lights (up to `MAX_LIGHTS = 64`
# simultaneously), `Hemisphere` sky/ground ambient, per-submesh World-AABB light culling,
# offline/on-demand static lightmap + raycast occluder shadow & AO baking (`0.0 ms/frame` CPU
# in `Mode::Baked`), `Mode::Hybrid` (baked static GI/shadows + real-time dynamic lights),
# `Mode::CelToon`, and `Mode::Heatmap` on the PlayStation 2 Emotion Engine & Graphics Synthesizer.

require "../citrine"
require "./math"
require "./draw3d"
require "./gl"

module Citrine
  module Lighting
    MAX_LIGHTS    = 64
    MAX_OCCLUDERS = 64

    enum LightKind : Int32
      Disabled    = 0
      Directional = 1
      Point       = 2
      Spot        = 3
    end

    enum ShadingMode : Int32
      Realtime = 0
      Hybrid   = 1
      CelToon  = 2
      Heatmap  = 3
      Baked    = 4
    end

    # Shadow-casting world-space AABB or Sphere occluder used during static lightmap + shadow baking.
    class Occluder
      property is_sphere : Bool
      property min_pt : Vector3
      property max_pt : Vector3
      property center : Vector3
      property radius : Float32

      def initialize(
        @is_sphere : Bool,
        @min_pt : Vector3,
        @max_pt : Vector3,
        @center : Vector3,
        @radius : Float32,
      )
      end

      def self.box(min_pt : Vector3, max_pt : Vector3) : Occluder
        Occluder.new(false, min_pt, max_pt, Vector3.zero, 0.0_f32)
      end

      def self.sphere(center : Vector3, radius : Float32) : Occluder
        Occluder.new(true, Vector3.zero, Vector3.zero, center, radius)
      end
    end

    # Per-submesh pre-allocated lighting & baked irradiance buffers (`0 B/frame` heap churn).
    class LitSubmesh
      getter mesh : Mesh
      getter vertex_count : Int32
      getter baked_rgb : Pointer(Float32)
      getter desc : Pointer(UInt32)
      getter floats : Pointer(Float32)
      property is_textured : Bool
      property local_min : Vector3
      property local_max : Vector3

      def initialize(@mesh : Mesh, @is_textured : Bool)
        @vertex_count = @mesh.vertices.size // 3
        needed_cols = @vertex_count * 4
        while @mesh.colors.size < needed_cols
          @mesh.colors << 255_u8
        end
        @baked_rgb = Pointer(Float32).malloc((@vertex_count > 0 ? @vertex_count : 1) * 3, 0.25_f32)
        @desc = Pointer(UInt32).malloc(8, 0_u32)
        @floats = Pointer(Float32).malloc(12, 0.0_f32)

        # Compute exact local AABB directly from vertex positions
        if @vertex_count > 0
          min_x = @mesh.vertices[0]; max_x = min_x
          min_y = @mesh.vertices[1]; max_y = min_y
          min_z = @mesh.vertices[2]; max_z = min_z
          vi = 1
          while vi < @vertex_count
            vx = @mesh.vertices[vi * 3 + 0]
            vy = @mesh.vertices[vi * 3 + 1]
            vz = @mesh.vertices[vi * 3 + 2]
            min_x = vx if vx < min_x; max_x = vx if vx > max_x
            min_y = vy if vy < min_y; max_y = vy if vy > max_y
            min_z = vz if vz < min_z; max_z = vz if vz > max_z
            vi += 1
          end
          @local_min = Vector3.new(min_x, min_y, min_z)
          @local_max = Vector3.new(max_x, max_y, max_z)
        else
          @local_min = Vector3.new(-0.5_f32, -0.5_f32, -0.5_f32)
          @local_max = Vector3.new(0.5_f32, 0.5_f32, 0.5_f32)
        end
      end

      def prepare_transform!(pos : Vector3, yaw_rad : Float32, scale : Float32) : Nil
        c = Math.cos(yaw_rad).to_f32
        s = Math.sin(yaw_rad).to_f32
        ac = c.abs
        as_ = s.abs

        cx = (@local_min.x + @local_max.x) * 0.5_f32
        cy = (@local_min.y + @local_max.y) * 0.5_f32
        cz = (@local_min.z + @local_max.z) * 0.5_f32
        ex = (@local_max.x - @local_min.x) * 0.5_f32 * scale
        ey = (@local_max.y - @local_min.y) * 0.5_f32 * scale
        ez = (@local_max.z - @local_min.z) * 0.5_f32 * scale

        wcx = pos.x + scale * (c * cx + s * cz)
        wcy = pos.y + scale * cy
        wcz = pos.z + scale * (-s * cx + c * cz)

        wex = ac * ex + as_ * ez
        wey = ey
        wez = as_ * ex + ac * ez

        @floats[0] = pos.x; @floats[1] = pos.y; @floats[2] = pos.z
        @floats[3] = c; @floats[4] = s; @floats[5] = scale
        @floats[6] = wcx - wex; @floats[7] = wcy - wey; @floats[8] = wcz - wez
        @floats[9] = wcx + wex; @floats[10] = wcy + wey; @floats[11] = wcz + wez

        @desc[0] = @vertex_count.to_u32
        @desc[1] = (@mesh.vertices.to_unsafe.address & 0xFFFFFFFF_u32).to_u32
        @desc[2] = @mesh.normals.size >= @vertex_count * 3 ? (@mesh.normals.to_unsafe.address & 0xFFFFFFFF_u32).to_u32 : 0_u32
        @desc[3] = (@mesh.colors.to_unsafe.address & 0xFFFFFFFF_u32).to_u32
        @desc[4] = (@baked_rgb.address & 0xFFFFFFFF_u32).to_u32
        @desc[5] = @is_textured ? 1_u32 : 0_u32
        @desc[6] = (@floats.address & 0xFFFFFFFF_u32).to_u32
        nil
      end
    end

    # Binds a 3D `Model` + world transform for zero-allocation dynamic, baked, or hybrid multi-light shading.
    class LitTarget
      getter model : Model
      getter submeshes : Array(LitSubmesh)
      property position : Vector3
      property yaw_rad : Float32
      property scale : Float32
      getter total_vertices : Int32

      def initialize(
        @model : Model,
        @position : Vector3 = Vector3.zero,
        @yaw_rad : Float32 = 0.0_f32,
        @scale : Float32 = 1.0_f32,
      )
        @submeshes = [] of LitSubmesh
        @total_vertices = 0

        # Mark materials `unlit = true` so `Citrine_DrawModel` uses our custom 64-light COLOR_0 directly
        mi = 0
        while mi < @model.materials.size
          @model.materials[mi].unlit = true
          mi += 1
        end

        si = 0
        while si < @model.meshes.size
          m = @model.meshes[si]
          mat_i = si < @model.mesh_materials.size ? @model.mesh_materials[si] : m.material_index
          has_tex = false
          if mat_i >= 0 && mat_i < @model.materials.size
            if tx = @model.materials[mat_i].texture
              has_tex = tx.handle > 0_u32
            end
          end
          sub = LitSubmesh.new(m, has_tex)
          @total_vertices += sub.vertex_count
          @submeshes << sub
          si += 1
        end
      end

      # Refreshes `is_textured` flags if textures are swapped on the model's materials at runtime.
      def sync_materials! : Nil
        si = 0
        while si < @submeshes.size
          mat_i = si < @model.mesh_materials.size ? @model.mesh_materials[si] : @submeshes[si].mesh.material_index
          has_tex = false
          if mat_i >= 0 && mat_i < @model.materials.size
            @model.materials[mat_i].unlit = true
            if tx = @model.materials[mat_i].texture
              has_tex = tx.handle > 0_u32
            end
          end
          @submeshes[si].is_textured = has_tex
          si += 1
        end
        nil
      end

      def draw(tint : Color = Color::White) : Nil
        svec = Vector3.new(@scale, @scale, @scale)
        Citrine.draw_model_ex(@model, @position, Vector3.new(0.0_f32, 1.0_f32, 0.0_f32), @yaw_rad, svec, tint)
        nil
      end
    end

    # High-capacity PS2 3D Lighting Rig (`MAX_LIGHTS = 64`) with real-time R5900 shading & raycast shadow baking.
    class Rig
      getter light_count : Int32
      getter mode : ShadingMode
      getter last_shade_us : Int32
      getter last_shaded_vertices : Int32
      getter last_evaluated_pairs : Int32
      getter last_total_pairs : Int32
      getter last_bake_ms : Int32

      @desc : Pointer(UInt32)
      @lights : Pointer(Float32)
      @floats : Pointer(Float32)
      @occluder_buf : Pointer(Float32)
      @saved_kinds : Pointer(Int32)
      @baked_uploaded : Bool

      def initialize
        @light_count = 0
        @mode = ShadingMode::Realtime
        @last_shade_us = 0
        @last_shaded_vertices = 0
        @last_evaluated_pairs = 0
        @last_total_pairs = 0
        @last_bake_ms = 0
        @baked_uploaded = false

        @desc = Pointer(UInt32).malloc(8, 0_u32)
        @lights = Pointer(Float32).malloc(MAX_LIGHTS * 16, 0.0_f32)
        @floats = Pointer(Float32).malloc(12, 0.0_f32)
        @occluder_buf = Pointer(Float32).malloc(MAX_OCCLUDERS * 8, 0.0_f32)
        @saved_kinds = Pointer(Int32).malloc(MAX_LIGHTS, 0)

        set_hemisphere(Color.new(42, 54, 86, 255), Color.new(20, 16, 24, 255))
        set_specular_strength(0.45_f32)
        set_overbright_limit(1.65_f32)
      end

      def mode=(new_mode : ShadingMode) : ShadingMode
        if @mode != new_mode
          @mode = new_mode
          @baked_uploaded = false
        end
        @mode
      end

      def clear_lights! : Nil
        @light_count = 0
        @baked_uploaded = false
        nil
      end

      def set_hemisphere(sky_color : Color, ground_color : Color) : Nil
        inv = 0.003921569_f32
        @floats[0] = sky_color.r.to_f32 * inv
        @floats[1] = sky_color.g.to_f32 * inv
        @floats[2] = sky_color.b.to_f32 * inv
        @floats[3] = ground_color.r.to_f32 * inv
        @floats[4] = ground_color.g.to_f32 * inv
        @floats[5] = ground_color.b.to_f32 * inv
        nil
      end

      def set_specular_strength(strength : Float32) : Nil
        @floats[9] = strength.clamp(0.0_f32, 2.0_f32)
        nil
      end

      def set_overbright_limit(limit : Float32) : Nil
        @floats[10] = limit.clamp(1.0_f32, 1.72_f32)
        nil
      end

      # Adds a custom Directional light (`direction_to_light` points towards the light source).
      def add_directional(
        direction_to_light : Vector3,
        color : Color,
        intensity : Float32 = 1.0_f32,
        static : Bool = true,
        specular : Float32 = 1.0_f32,
      ) : Int32
        return -1 if @light_count >= MAX_LIGHTS
        idx = @light_count
        @light_count = idx + 1
        @saved_kinds[idx] = LightKind::Directional.value
        base = idx * 16
        @lights[base + 0] = LightKind::Directional.value.to_f32
        @lights[base + 1] = static ? 1.0_f32 : 0.0_f32
        @lights[base + 2] = 1000.0_f32
        @lights[base + 3] = 0.0_f32
        set_light_direction(idx, direction_to_light)
        set_light_color(idx, color, intensity)
        @lights[base + 15] = specular
        idx
      end

      # Adds a custom colored Point light with smooth windowed inverse-square falloff up to `radius`.
      def add_point(
        position : Vector3,
        color : Color,
        intensity : Float32 = 1.2_f32,
        radius : Float32 = 8.0_f32,
        static : Bool = false,
        specular : Float32 = 0.85_f32,
      ) : Int32
        return -1 if @light_count >= MAX_LIGHTS
        idx = @light_count
        @light_count = idx + 1
        @saved_kinds[idx] = LightKind::Point.value
        base = idx * 16
        r = radius < 0.25_f32 ? 0.25_f32 : radius
        @lights[base + 0] = LightKind::Point.value.to_f32
        @lights[base + 1] = static ? 1.0_f32 : 0.0_f32
        @lights[base + 2] = r
        @lights[base + 3] = 1.0_f32 / (r * r)
        set_light_position(idx, position)
        set_light_color(idx, color, intensity)
        @lights[base + 15] = specular
        idx
      end

      # Adds a custom colored Spot light with smooth inner/outer cone penumbra (`inner_deg .. outer_deg`).
      def add_spot(
        position : Vector3,
        direction : Vector3,
        color : Color,
        intensity : Float32 = 1.6_f32,
        radius : Float32 = 14.0_f32,
        inner_deg : Float32 = 16.0_f32,
        outer_deg : Float32 = 28.0_f32,
        static : Bool = false,
        specular : Float32 = 1.1_f32,
      ) : Int32
        return -1 if @light_count >= MAX_LIGHTS
        idx = @light_count
        @light_count = idx + 1
        @saved_kinds[idx] = LightKind::Spot.value
        base = idx * 16
        r = radius < 0.25_f32 ? 0.25_f32 : radius
        @lights[base + 0] = LightKind::Spot.value.to_f32
        @lights[base + 1] = static ? 1.0_f32 : 0.0_f32
        @lights[base + 2] = r
        @lights[base + 3] = 1.0_f32 / (r * r)
        set_light_position(idx, position)
        set_light_direction(idx, direction)
        set_light_color(idx, color, intensity)
        set_light_cone(idx, inner_deg, outer_deg)
        @lights[base + 15] = specular
        idx
      end

      # Reconfigures an existing light's kind (`Directional`, `Point`, or `Spot`) on the fly.
      def set_light_kind(idx : Int32, kind : LightKind) : Nil
        return if idx < 0 || idx >= @light_count
        @saved_kinds[idx] = kind.value
        @lights[idx * 16 + 0] = kind.value.to_f32
        nil
      end

      def set_light_enabled(idx : Int32, enabled : Bool) : Nil
        return if idx < 0 || idx >= @light_count
        @lights[idx * 16 + 0] = enabled ? @saved_kinds[idx].to_f32 : 0.0_f32
        nil
      end

      def light_enabled?(idx : Int32) : Bool
        return false if idx < 0 || idx >= @light_count
        @lights[idx * 16 + 0] > 0.5_f32
      end

      def set_light_static(idx : Int32, is_static : Bool) : Nil
        return if idx < 0 || idx >= @light_count
        @lights[idx * 16 + 1] = is_static ? 1.0_f32 : 0.0_f32
        nil
      end

      def set_light_radius(idx : Int32, radius : Float32) : Nil
        return if idx < 0 || idx >= @light_count
        r = radius < 0.25_f32 ? 0.25_f32 : radius
        base = idx * 16
        @lights[base + 2] = r
        @lights[base + 3] = 1.0_f32 / (r * r)
        nil
      end

      def set_light_position(idx : Int32, pos : Vector3) : Nil
        return if idx < 0 || idx >= @light_count
        base = idx * 16
        @lights[base + 4] = pos.x
        @lights[base + 5] = pos.y
        @lights[base + 6] = pos.z
        nil
      end

      def light_position(idx : Int32) : Vector3
        return Vector3.zero if idx < 0 || idx >= @light_count
        base = idx * 16
        Vector3.new(@lights[base + 4], @lights[base + 5], @lights[base + 6])
      end

      def set_light_direction(idx : Int32, dir : Vector3) : Nil
        return if idx < 0 || idx >= @light_count
        len = Math.sqrt(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z).to_f32
        inv_l = len > 0.0001_f32 ? (1.0_f32 / len) : 1.0_f32
        base = idx * 16
        @lights[base + 7] = dir.x * inv_l
        @lights[base + 8] = dir.y * inv_l
        @lights[base + 9] = dir.z * inv_l
        nil
      end

      def set_light_color(idx : Int32, color : Color, intensity : Float32 = 1.0_f32) : Nil
        return if idx < 0 || idx >= @light_count
        scale_c = 0.003921569_f32 * intensity
        base = idx * 16
        @lights[base + 10] = color.r.to_f32 * scale_c
        @lights[base + 11] = color.g.to_f32 * scale_c
        @lights[base + 12] = color.b.to_f32 * scale_c
        nil
      end

      def set_light_cone(idx : Int32, inner_deg : Float32, outer_deg : Float32) : Nil
        return if idx < 0 || idx >= @light_count
        in_rad = inner_deg.clamp(1.0_f32, 85.0_f32) * 0.017453292_f32
        out_rad = outer_deg.clamp(inner_deg + 1.0_f32, 89.0_f32) * 0.017453292_f32
        in_cos = Math.cos(in_rad).to_f32
        out_cos = Math.cos(out_rad).to_f32
        span = in_cos - out_cos
        span = 0.001_f32 if span < 0.001_f32
        base = idx * 16
        @lights[base + 13] = out_cos
        @lights[base + 14] = 1.0_f32 / span
        nil
      end

      def active_light_count : Int32
        cnt = 0
        i = 0
        while i < @light_count
          cnt += 1 if @lights[i * 16] > 0.5_f32
          i += 1
        end
        cnt
      end

      # Shades all registered `LitTarget` models for the current frame (`0.0 ms/frame` steady-state in `ShadingMode::Baked`).
      def apply!(targets : Array(LitTarget), camera_pos : Vector3) : Nil
        if @mode == ShadingMode::Baked && @baked_uploaded
          @last_shade_us = 0
          @last_shaded_vertices = 0
          @last_evaluated_pairs = 0
          @last_total_pairs = 0
          return
        end

        @floats[6] = camera_pos.x
        @floats[7] = camera_pos.y
        @floats[8] = camera_pos.z

        eff_kernel_mode = @mode == ShadingMode::Baked ? 4 : @mode.value
        @desc[0] = @light_count.to_u32
        @desc[1] = (@lights.address & 0xFFFFFFFF_u32).to_u32
        @desc[2] = eff_kernel_mode.to_u32
        @desc[3] = (@floats.address & 0xFFFFFFFF_u32).to_u32

        act_lights = active_light_count
        eval_pairs = 0
        tot_pairs = 0
        verts = 0

        c0 = Citrine.cpu_cycles
        ti = 0
        while ti < targets.size
          tgt = targets[ti]
          subs = tgt.submeshes
          si = 0
          while si < subs.size
            sub = subs[si]
            sub.prepare_transform!(tgt.position, tgt.yaw_rad, tgt.scale)
            ev = Citrine.shade_mesh_lights(@desc, sub.desc)
            eval_pairs += ev
            tot_pairs += act_lights
            verts += sub.vertex_count
            si += 1
          end
          ti += 1
        end
        c1 = Citrine.cpu_cycles
        cyc_diff = (c1 - c0) & 0x7FFFFFFF
        @last_shade_us = cyc_diff // 295
        @last_shaded_vertices = verts
        @last_evaluated_pairs = eval_pairs
        @last_total_pairs = tot_pairs
        @baked_uploaded = true if @mode == ShadingMode::Baked
        nil
      end

      # Bakes all `static: true` enabled lights + raycast occluder shadows into `LitSubmesh#baked_rgb`
      # on bare-metal MIPS R5900 + COP1 FPU (`Citrine_ShadeMeshLights` mode 5 — < 15 ms for 15,000+ vertices!).
      def bake!(targets : Array(LitTarget), occluders : Array(Occluder)) : Nil
        c0 = Citrine.cpu_cycles

        occ_cnt = occluders.size
        occ_cnt = MAX_OCCLUDERS if occ_cnt > MAX_OCCLUDERS
        oi = 0
        while oi < occ_cnt
          occ = occluders[oi]
          base = oi * 8
          if occ.is_sphere
            @occluder_buf[base + 0] = occ.center.x
            @occluder_buf[base + 1] = occ.center.y
            @occluder_buf[base + 2] = occ.center.z
            @occluder_buf[base + 3] = 0.0_f32
            @occluder_buf[base + 4] = 0.0_f32
            @occluder_buf[base + 5] = 0.0_f32
            @occluder_buf[base + 6] = occ.radius * occ.radius
            @occluder_buf[base + 7] = 0.0_f32
          else
            @occluder_buf[base + 0] = occ.min_pt.x
            @occluder_buf[base + 1] = occ.min_pt.y
            @occluder_buf[base + 2] = occ.min_pt.z
            @occluder_buf[base + 3] = occ.max_pt.x
            @occluder_buf[base + 4] = occ.max_pt.y
            @occluder_buf[base + 5] = occ.max_pt.z
            @occluder_buf[base + 6] = 0.0_f32
            @occluder_buf[base + 7] = 0.0_f32
          end
          oi += 1
        end

        @desc[0] = @light_count.to_u32
        @desc[1] = (@lights.address & 0xFFFFFFFF_u32).to_u32
        @desc[2] = 5_u32 # NativeBakeShadows
        @desc[3] = (@floats.address & 0xFFFFFFFF_u32).to_u32
        @desc[4] = occ_cnt.to_u32
        @desc[5] = (@occluder_buf.address & 0xFFFFFFFF_u32).to_u32

        ti = 0
        while ti < targets.size
          tgt = targets[ti]
          subs = tgt.submeshes
          si = 0
          while si < subs.size
            sub = subs[si]
            sub.prepare_transform!(tgt.position, tgt.yaw_rad, tgt.scale)
            Citrine.shade_mesh_lights(@desc, sub.desc)
            si += 1
          end
          ti += 1
        end

        @baked_uploaded = (@mode == ShadingMode::Baked)
        c1 = Citrine.cpu_cycles
        cyc_diff = (c1 - c0) & 0x7FFFFFFF
        @last_bake_ms = cyc_diff // 294912
        nil
      end
    end

    # Generates a subdivided UV-tiled planar `Mesh` (`cols x rows` quads) so per-vertex lighting,
    # spotlight cones, and baked cast shadows resolve smoothly across large floors and walls.
    def self.gen_subdivided_plane(width : Float32, depth : Float32, cols : Int32, rows : Int32, uv_u : Float32 = 4.0_f32, uv_v : Float32 = 4.0_f32) : Mesh
      m = Mesh.gen_plane(width, depth, cols.clamp(2, 48), rows.clamp(2, 48))
      m.scale_uvs!(uv_u, uv_v)
      m
    end
  end
end
