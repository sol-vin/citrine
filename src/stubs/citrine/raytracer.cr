# Citrine Bare-Metal PS2 Real-Time Raytracer Subsystem
# Modular engine abstraction - require "citrine/raytracer"
#
# Executes multi-bounce analytic raytracing on the PlayStation 2 Emotion Engine
# R5900 + COP1 FPU (`Citrine.raytrace_scene`) into a 16-byte-aligned `PSMCT32`
# pixel buffer and streams frames directly into GS VRAM via DMA2 (`Citrine.update_texture_raw`)
# with hardware `TEX1_1` bilinear upscaling, 2x temporal checkerboard reconstruction,
# and 4-way progressive RGSS sub-pixel anti-aliasing.

require "../citrine"
require "./math"
require "./gl"

module Citrine
  module Raytracer
    MAX_SPHERES =  16
    MAX_BOXES   =   8
    MAX_LIGHTS  =   4
    MAX_WIDTH   = 320
    MAX_HEIGHT  = 224

    enum MaterialKind : Int32
      Diffuse  = 0
      Metallic = 1
      Glass    = 2
      Emissive = 3
    end

    enum FloorStyle : Int32
      None        = 0
      MarbleCheck = 1
      SynthGrid   = 2
      Obsidian    = 3
    end

    enum ReconMode : Int32
      FullFrame        = 0
      Checkerboard2x   = 1
      ProgressiveRGSS4 = 2
    end

    enum ShadowMode : Int32
      Off       = 0
      Hard      = 1
      AllLights = 2
    end

    # Zero-allocation bare-metal PS2 real-time raytracing scene & GS VRAM presenter.
    class Engine
      getter width : Int32
      getter height : Int32
      getter sphere_count : Int32
      getter box_count : Int32
      getter light_count : Int32
      getter frame_index : Int32
      getter last_rays_traced : Int32
      getter last_trace_us : Int32

      property max_bounces : Int32
      property recon_mode : ReconMode
      property shadow_mode : ShadowMode
      property floor_style : FloorStyle
      property bilinear_upscale : Bool
      property progressive_aa : Bool

      @desc : Pointer(UInt32)
      @pixel_buf : Pointer(UInt32)
      @spheres : Pointer(Float32)
      @boxes : Pointer(Float32)
      @lights : Pointer(Float32)
      @cam_env : Pointer(Float32)
      @tex : Texture
      @tex_bilinear : Bool
      @force_fill_frames : Int32
      @last_cam_hash : Float32

      def initialize(width : Int32 = 160, height : Int32 = 112, bilinear : Bool = true)
        @width = width.clamp(64, MAX_WIDTH)
        @height = height.clamp(48, MAX_HEIGHT)
        @sphere_count = 0
        @box_count = 0
        @light_count = 0
        @frame_index = 0
        @last_rays_traced = 0
        @last_trace_us = 0
        @max_bounces = 2
        @recon_mode = ReconMode::FullFrame
        @shadow_mode = ShadowMode::Hard
        @floor_style = FloorStyle::MarbleCheck
        @bilinear_upscale = bilinear
        @progressive_aa = true
        @force_fill_frames = 2
        @last_cam_hash = -99999.0_f32

        @desc = Pointer(UInt32).malloc(16, 0_u32)
        @pixel_buf = Pointer(UInt32).malloc(MAX_WIDTH * MAX_HEIGHT, 0x8018100C_u32)
        @spheres = Pointer(Float32).malloc(MAX_SPHERES * 12, 0.0_f32)
        @boxes = Pointer(Float32).malloc(MAX_BOXES * 12, 0.0_f32)
        @lights = Pointer(Float32).malloc(MAX_LIGHTS * 8, 0.0_f32)
        @cam_env = Pointer(Float32).malloc(24, 0.0_f32)

        # Default sky, floor & ambient parameters
        set_sky(Color.new(18, 36, 82, 255), Color.new(165, 205, 245, 255))
        set_floor(0.0_f32, 0.32_f32, Color.new(225, 220, 210, 255), FloorStyle::MarbleCheck)
        set_ambient(0.18_f32)

        @tex_bilinear = bilinear
        @tex = Texture.create_rgba32(@width, @height, @pixel_buf, bilinear: bilinear)
      end

      # Reconfigures active raytracing resolution and GS texture filter without leaking GS VRAM blocks.
      def set_resolution!(new_w : Int32, new_h : Int32, recon : ReconMode = @recon_mode, bilinear : Bool = @bilinear_upscale) : Nil
        clamped_w = new_w.clamp(64, MAX_WIDTH)
        clamped_h = new_h.clamp(48, MAX_HEIGHT)
        @recon_mode = recon
        @bilinear_upscale = bilinear
        if clamped_w != @width || clamped_h != @height || bilinear != @tex_bilinear || @tex.handle == 0_u32
          if @tex.handle > 0_u32
            Citrine.unload_texture(@tex)
          end
          @width = clamped_w
          @height = clamped_h
          @tex_bilinear = bilinear
          @tex = Texture.create_rgba32(@width, @height, @pixel_buf, bilinear: bilinear)
        end
        invalidate_history!
        nil
      end

      # Marks temporal/progressive history dirty (e.g. after switching scenes or jumping the camera).
      def invalidate_history! : Nil
        @force_fill_frames = 2
        nil
      end

      # Clears spheres, boxes, and lights for rebuilding or animating a frame's dynamic scene.
      def clear_primitives! : Nil
        @sphere_count = 0
        @box_count = 0
        @light_count = 0
        nil
      end

      def set_sky(zenith : Color, horizon : Color) : Nil
        inv = 0.003921569_f32
        @cam_env[12] = zenith.r.to_f32 * inv
        @cam_env[13] = zenith.g.to_f32 * inv
        @cam_env[14] = zenith.b.to_f32 * inv
        @cam_env[15] = horizon.r.to_f32 * inv
        @cam_env[16] = horizon.g.to_f32 * inv
        @cam_env[17] = horizon.b.to_f32 * inv
        nil
      end

      def set_floor(y : Float32, reflectivity : Float32, primary_color : Color, style : FloorStyle = FloorStyle::MarbleCheck) : Nil
        inv = 0.003921569_f32
        @floor_style = style
        @cam_env[18] = y
        @cam_env[19] = reflectivity.clamp(0.0_f32, 0.95_f32)
        @cam_env[20] = primary_color.r.to_f32 * inv
        @cam_env[21] = primary_color.g.to_f32 * inv
        @cam_env[22] = primary_color.b.to_f32 * inv
        nil
      end

      def set_ambient(level : Float32) : Nil
        @cam_env[23] = level.clamp(0.02_f32, 1.0_f32)
        nil
      end

      # Adds an analytic sphere (`Diffuse`, `Metallic`, `Glass` with refractive index `ior`, or `Emissive`).
      def add_sphere(
        center : Vector3,
        radius : Float32,
        color : Color,
        reflectivity : Float32 = 0.0_f32,
        kind : MaterialKind = MaterialKind::Diffuse,
        ior_or_emission : Float32 = 1.52_f32,
      ) : Int32
        return -1 if @sphere_count >= MAX_SPHERES
        idx = @sphere_count
        base = idx * 12
        inv = 0.003921569_f32
        r = radius < 0.05_f32 ? 0.05_f32 : radius
        @spheres[base + 0] = center.x
        @spheres[base + 1] = center.y
        @spheres[base + 2] = center.z
        @spheres[base + 3] = r
        @spheres[base + 4] = color.r.to_f32 * inv
        @spheres[base + 5] = color.g.to_f32 * inv
        @spheres[base + 6] = color.b.to_f32 * inv
        @spheres[base + 7] = reflectivity.clamp(0.0_f32, 0.98_f32)
        if kind == MaterialKind::Glass
          eff_ior = ior_or_emission < 1.05_f32 ? 1.52_f32 : ior_or_emission
          @spheres[base + 8] = 1.0_f32 / eff_ior
        else
          @spheres[base + 8] = ior_or_emission
        end
        @spheres[base + 9] = 32.0_f32
        @spheres[base + 10] = kind.value.to_f32
        @spheres[base + 11] = r * r
        @sphere_count = idx + 1
        idx
      end

      # Updates an existing sphere's center in-place without rebuilding the scene.
      def set_sphere_center(idx : Int32, center : Vector3) : Nil
        return if idx < 0 || idx >= @sphere_count
        base = idx * 12
        @spheres[base + 0] = center.x
        @spheres[base + 1] = center.y
        @spheres[base + 2] = center.z
        nil
      end

      # Adds an axis-aligned 3D box / architectural column (`min_pt .. max_pt`).
      def add_box(
        min_pt : Vector3,
        max_pt : Vector3,
        color : Color,
        reflectivity : Float32 = 0.0_f32,
        kind : MaterialKind = MaterialKind::Diffuse,
      ) : Int32
        return -1 if @box_count >= MAX_BOXES
        idx = @box_count
        base = idx * 12
        inv = 0.003921569_f32
        @boxes[base + 0] = min_pt.x < max_pt.x ? min_pt.x : max_pt.x
        @boxes[base + 1] = min_pt.y < max_pt.y ? min_pt.y : max_pt.y
        @boxes[base + 2] = min_pt.z < max_pt.z ? min_pt.z : max_pt.z
        @boxes[base + 3] = min_pt.x > max_pt.x ? min_pt.x : max_pt.x
        @boxes[base + 4] = min_pt.y > max_pt.y ? min_pt.y : max_pt.y
        @boxes[base + 5] = min_pt.z > max_pt.z ? min_pt.z : max_pt.z
        @boxes[base + 6] = color.r.to_f32 * inv
        @boxes[base + 7] = color.g.to_f32 * inv
        @boxes[base + 8] = color.b.to_f32 * inv
        @boxes[base + 9] = reflectivity.clamp(0.0_f32, 0.98_f32)
        eff_k = kind == MaterialKind::Glass ? MaterialKind::Metallic : kind
        @boxes[base + 10] = eff_k.value.to_f32
        @boxes[base + 11] = 0.0_f32
        @box_count = idx + 1
        idx
      end

      # Adds a directional sun/key light (`direction_to_light` points towards the light source).
      def add_directional_light(direction_to_light : Vector3, color : Color, intensity : Float32 = 1.0_f32) : Int32
        return -1 if @light_count >= MAX_LIGHTS
        idx = @light_count
        base = idx * 8
        len = Math.sqrt(
          direction_to_light.x * direction_to_light.x +
          direction_to_light.y * direction_to_light.y +
          direction_to_light.z * direction_to_light.z
        ).to_f32
        inv_l = len > 0.0001_f32 ? (1.0_f32 / len) : 1.0_f32
        scale_c = 0.003921569_f32 * intensity
        @lights[base + 0] = direction_to_light.x * inv_l
        @lights[base + 1] = direction_to_light.y * inv_l
        @lights[base + 2] = direction_to_light.z * inv_l
        @lights[base + 3] = 0.0_f32
        @lights[base + 4] = color.r.to_f32 * scale_c
        @lights[base + 5] = color.g.to_f32 * scale_c
        @lights[base + 6] = color.b.to_f32 * scale_c
        @lights[base + 7] = 0.0_f32
        @light_count = idx + 1
        idx
      end

      # Adds a colored shadow-casting point light with smooth windowed quadratic falloff up to `radius`.
      def add_point_light(position : Vector3, color : Color, intensity : Float32 = 1.2_f32, radius : Float32 = 18.0_f32) : Int32
        return -1 if @light_count >= MAX_LIGHTS
        idx = @light_count
        base = idx * 8
        r = radius < 0.5_f32 ? 0.5_f32 : radius
        scale_c = 0.003921569_f32 * intensity
        @lights[base + 0] = position.x
        @lights[base + 1] = position.y
        @lights[base + 2] = position.z
        @lights[base + 3] = r
        @lights[base + 4] = color.r.to_f32 * scale_c
        @lights[base + 5] = color.g.to_f32 * scale_c
        @lights[base + 6] = color.b.to_f32 * scale_c
        @lights[base + 7] = 1.0_f32 / (r * r)
        @light_count = idx + 1
        idx
      end

      # Precomputes camera plane basis vectors and runs `Citrine.raytrace_scene` on the R5900 FPU.
      def render!(camera : Camera3D, scene_moving : Bool = false) : Int32
        px = camera.position.x
        py = camera.position.y
        pz = camera.position.z
        tx = camera.target.x
        ty = camera.target.y
        tz = camera.target.z

        fx = tx - px
        fy = ty - py
        fz = tz - pz
        flen = Math.sqrt(fx * fx + fy * fy + fz * fz).to_f32
        if flen > 0.0001_f32
          inv_f = 1.0_f32 / flen
          fx *= inv_f; fy *= inv_f; fz *= inv_f
        else
          fx = 0.0_f32; fy = 0.0_f32; fz = -1.0_f32
        end

        # Right = normalize(cross(forward, up))
        ux = camera.up.x; uy = camera.up.y; uz = camera.up.z
        rx = fy * uz - fz * uy
        ry = fz * ux - fx * uz
        rz = fx * uy - fy * ux
        rlen = Math.sqrt(rx * rx + ry * ry + rz * rz).to_f32
        if rlen > 0.0001_f32
          inv_r = 1.0_f32 / rlen
          rx *= inv_r; ry *= inv_r; rz *= inv_r
        else
          rx = 1.0_f32; ry = 0.0_f32; rz = 0.0_f32
        end

        # True Up = cross(right, forward)
        tux = ry * fz - rz * fy
        tuy = rz * fx - rx * fz
        tuz = rx * fy - ry * fx

        fov_rad = camera.fovy * 0.017453292_f32
        half_h = Math.tan(fov_rad * 0.5_f32).to_f32
        # Display aspect is always 640 / 448 = 1.4285714 regardless of internal buffer aspect
        half_w = half_h * 1.4285714_f32

        wf = @width.to_f32
        hf = @height.to_f32
        step_x_scale = (2.0_f32 * half_w) / wf
        step_y_scale = (-2.0_f32 * half_h) / hf

        dx_x = rx * step_x_scale; dx_y = ry * step_x_scale; dx_z = rz * step_x_scale
        dy_x = tux * step_y_scale; dy_y = tuy * step_y_scale; dy_z = tuz * step_y_scale

        tl_x = fx - rx * half_w + tux * half_h + dx_x * 0.5_f32 + dy_x * 0.5_f32
        tl_y = fy - ry * half_w + tuy * half_h + dx_y * 0.5_f32 + dy_y * 0.5_f32
        tl_z = fz - rz * half_w + tuz * half_h + dx_z * 0.5_f32 + dy_z * 0.5_f32

        @cam_env[0] = px; @cam_env[1] = py; @cam_env[2] = pz
        @cam_env[3] = tl_x; @cam_env[4] = tl_y; @cam_env[5] = tl_z
        @cam_env[6] = dx_x; @cam_env[7] = dx_y; @cam_env[8] = dx_z
        @cam_env[9] = dy_x; @cam_env[10] = dy_y; @cam_env[11] = dy_z

        cam_hash = px * 1.3_f32 + py * 2.1_f32 + pz * 3.7_f32 + fx * 5.1_f32 + fy * 7.3_f32 + fz * 11.1_f32
        cam_moved = (cam_hash - @last_cam_hash).abs > 0.002_f32
        @last_cam_hash = cam_hash

        flags = (@recon_mode.value & 3) |
                ((@max_bounces.clamp(0, 3) & 3) << 2) |
                ((@shadow_mode.value & 3) << 4) |
                ((@floor_style.value & 3) << 6)

        if @force_fill_frames > 0
          flags |= 0x100
          @force_fill_frames -= 1
        elsif @progressive_aa && @recon_mode == ReconMode::ProgressiveRGSS4 && !cam_moved && !scene_moving
          flags |= 0x200
        end

        @desc[0] = (@pixel_buf.address & 0xFFFFFFFF_u32).to_u32
        @desc[1] = @width.to_u32
        @desc[2] = @height.to_u32
        @desc[3] = flags.to_u32
        @desc[4] = @frame_index.to_u32
        @desc[5] = @sphere_count.to_u32
        @desc[6] = (@spheres.address & 0xFFFFFFFF_u32).to_u32
        @desc[7] = @box_count.to_u32
        @desc[8] = (@boxes.address & 0xFFFFFFFF_u32).to_u32
        @desc[9] = @light_count.to_u32
        @desc[10] = (@lights.address & 0xFFFFFFFF_u32).to_u32
        @desc[11] = (@cam_env.address & 0xFFFFFFFF_u32).to_u32
        @desc[12] = 0_u32

        c0 = Citrine.cpu_cycles
        rays = Citrine.raytrace_scene(@desc)
        c1 = Citrine.cpu_cycles
        # PS2 EE COP0 Count increments at 294.912 MHz (~295 cycles/us)
        cyc_diff = (c1 - c0) & 0x7FFFFFFF
        @last_trace_us = cyc_diff // 295
        @last_rays_traced = rays
        @frame_index = (@frame_index + 1) & 0x3FFFFFFF

        if @tex.handle > 0_u32
          Citrine.update_texture_raw(@tex.handle, @pixel_buf, Pointer(UInt8).null)
        end
        rays
      end

      # Draws the raytraced GS VRAM texture upscaled across `(dx, dy, dw, dh)` on the PlayStation 2 GS.
      def present(dx : Int32 = 0, dy : Int32 = 0, dw : Int32 = 640, dh : Int32 = 448, tint : Color = Color::White) : Nil
        return if @tex.handle == 0_u32
        @tex.draw(dx, dy, width: dw, height: dh, tint: tint)
        nil
      end

      # Reads back a packed `0x80BBGGRR` pixel from the EE raytrace buffer (useful for specs & histogram telemetry).
      def pixel_at(x : Int32, y : Int32) : UInt32
        return 0_u32 if x < 0 || x >= @width || y < 0 || y >= @height
        @pixel_buf[y * @width + x]
      end
    end
  end
end
