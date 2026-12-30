# 3D Color-Space Gamut & STQ Tomographic Volumetric Renderer (`Citrine::GL`)
#
# Demonstrates three distinct 3D color/alpha volume techniques:
# 1. Dominant-axis back-to-front 3D RGB Color-Space Cube (`(x,y,z) -> (R,G,B)`) + 64-point gamut lattice
# 2. 3D HSV Cylindrical/Conical Chromatic Gamut + Two-Pass Translucent Mantle + Complementary Helix
# 3. 20-Slice Camera-Aligned `STQ` Perspective-Textured Tomographic Nebula Volume

require "citrine"
require "citrine/draw3d"
require "citrine/gl"
require "../config"
require "../sim/volume_world"

module ColorSpaceVolume
  class VolumeRenderer
    BG_DARK    = Color.new(7_u8, 10_u8, 18_u8, 255_u8)
    BG_PAPER   = Color.new(224_u8, 230_u8, 240_u8, 255_u8)
    HUD_BG     = Color.new(8_u8, 12_u8, 24_u8, 226_u8)
    HUD_BORDER = Color.new(74_u8, 112_u8, 174_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)
    LBL_MUTED  = Color.new(164_u8, 180_u8, 210_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 2.4_f32, 6.2_f32),
        target: Vector3.new(0.0_f32, 0.0_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 44.0_f32,
        projection: 0
      )
    end

    def draw(world : VolumeWorld)
      cp = Math.cos(world.cam_pitch)
      sp = Math.sin(world.cam_pitch)
      dist = world.cam_dist
      @cam.position.x = Math.sin(world.cam_yaw) * cp * dist
      @cam.position.y = sp * dist
      @cam.position.z = Math.cos(world.cam_yaw) * cp * dist

      sub_active = (world.blend_regime == 3)
      Citrine.clear_background(sub_active ? BG_PAPER : BG_DARK)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)
      GL.load_identity
      GL.unbind_texture
      GL.shade_model(true)
      GL.cull_face(GL::CULL_NONE)
      GL.color_clamp(true)

      if world.space_mode == 0
        draw_rgb_color_cube_volume(world)
      elsif world.space_mode == 1
        draw_hsv_cone_gamut(world)
      else
        draw_tomographic_stq_nebula(world)
      end

      Citrine.end_mode_3d

      draw_hud(world) if world.show_hud
    end

    # Maps 3D coordinate `(x, y, z)` in `[-ext .. +ext]` directly to RGB `[0..255]`!
    private def emit_rgb_cube_vertex(x : Float32, y : Float32, z : Float32, ext : Float32, alpha : Int32)
      inv = 1.0_f32 / (2.0_f32 * ext)
      r = ((x + ext) * inv * 255.0_f32).to_i32
      g = ((y + ext) * inv * 255.0_f32).to_i32
      b = ((z + ext) * inv * 255.0_f32).to_i32
      r = 0 if r < 0; r = 255 if r > 255
      g = 0 if g < 0; g = 255 if g > 255
      b = 0 if b < 0; b = 255 if b > 255
      GL.color(r, g, b, alpha)
      GL.vertex(x, y, z)
    end

    # -------------------------------------------------------------------------
    # Mode 0: View-Aligned Back-to-Front Sliced 3D RGB Color-Space Cube
    # -------------------------------------------------------------------------
    private def draw_rgb_color_cube_volume(world : VolumeWorld)
      ext = 1.55_f32

      # 1. Opaque RGB gamut wireframe bounding cage (`GL::LINES`) & Black-to-White neutral diagonal!
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)

      if world.show_lattice
        GL.lines do
          # 12 gamut cube edges with exact Gouraud color transitions between primaries/secondaries
          s = -1
          while s <= 1
            fs = s.to_f32 * ext
            t = -1
            while t <= 1
              ft = t.to_f32 * ext
              emit_rgb_cube_vertex(-ext, fs, ft, ext, 255); emit_rgb_cube_vertex(ext, fs, ft, ext, 255)
              emit_rgb_cube_vertex(fs, -ext, ft, ext, 255); emit_rgb_cube_vertex(fs, ext, ft, ext, 255)
              emit_rgb_cube_vertex(fs, ft, -ext, ext, 255); emit_rgb_cube_vertex(fs, ft, ext, ext, 255)
              t += 2
            end
            s += 2
          end
          # Neutral grayscale axis: Black (-ext,-ext,-ext) -> White (+ext,+ext,+ext)
          GL.color(40, 40, 40, 255); GL.vertex(-ext, -ext, -ext)
          GL.color(255, 255, 255, 255); GL.vertex(ext, ext, ext)
        end

        # 64-node (4x4x4) 3D RGB gamut lattice (`GL::POINTS`)
        GL.point_size(4)
        GL.points do
          ix = 0
          while ix < 4
            fx = -ext + (ix.to_f32 / 3.0_f32) * (2.0_f32 * ext)
            iy = 0
            while iy < 4
              fy = -ext + (iy.to_f32 / 3.0_f32) * (2.0_f32 * ext)
              iz = 0
              while iz < 4
                fz = -ext + (iz.to_f32 / 3.0_f32) * (2.0_f32 * ext)
                emit_rgb_cube_vertex(fx, fy, fz, ext, 255)
                iz += 1
              end
              iy += 1
            end
            ix += 1
          end
        end
      end

      # 2. Dominant-camera-axis back-to-front translucent 3D RGB volume slices (`GL::QUADS`, `ZMSK = 1`)
      bmode = world.resolved_blend_mode(BlendMode::Alpha)
      GL.blend_mode(bmode)
      GL.depth_mask(false)

      cx = @cam.position.x
      cy = @cam.position.y
      cz = @cam.position.z
      ax = cx.abs; ay = cy.abs; az = cz.abs

      slices = world.dense_slices ? Config::CUBE_SLICES : 8
      alpha = world.dense_slices ? 54 : 84

      GL.quads do
        i = 0
        while i < slices
          # u runs 0.0 (farthest face from camera) -> 1.0 (closest face to camera)
          u = (i.to_f32 + 0.5_f32) / slices.to_f32
          if ax >= ay && ax >= az
            coord = cx >= 0.0_f32 ? (-ext + u * 2.0_f32 * ext) : (ext - u * 2.0_f32 * ext)
            emit_rgb_cube_vertex(coord, -ext, -ext, ext, alpha)
            emit_rgb_cube_vertex(coord, ext, -ext, ext, alpha)
            emit_rgb_cube_vertex(coord, ext, ext, ext, alpha)
            emit_rgb_cube_vertex(coord, -ext, ext, ext, alpha)
          elsif ay >= ax && ay >= az
            coord = cy >= 0.0_f32 ? (-ext + u * 2.0_f32 * ext) : (ext - u * 2.0_f32 * ext)
            emit_rgb_cube_vertex(-ext, coord, -ext, ext, alpha)
            emit_rgb_cube_vertex(ext, coord, -ext, ext, alpha)
            emit_rgb_cube_vertex(ext, coord, ext, ext, alpha)
            emit_rgb_cube_vertex(-ext, coord, ext, ext, alpha)
          else
            coord = cz >= 0.0_f32 ? (-ext + u * 2.0_f32 * ext) : (ext - u * 2.0_f32 * ext)
            emit_rgb_cube_vertex(-ext, -ext, coord, ext, alpha)
            emit_rgb_cube_vertex(ext, -ext, coord, ext, alpha)
            emit_rgb_cube_vertex(ext, ext, coord, ext, alpha)
            emit_rgb_cube_vertex(-ext, ext, coord, ext, alpha)
          end
          i += 1
        end
      end

      # Highlighted sweeping cross-section slice frame (`GL::LINE_LOOP`)
      sw = world.slice_sweep * ext * 0.92_f32
      GL.blend_mode(BlendMode::Additive)
      GL.line_loop do
        GL.color(255, 255, 255, 220)
        GL.vertex(-ext * 1.03_f32, sw, -ext * 1.03_f32)
        GL.vertex(ext * 1.03_f32, sw, -ext * 1.03_f32)
        GL.vertex(ext * 1.03_f32, sw, ext * 1.03_f32)
        GL.vertex(-ext * 1.03_f32, sw, ext * 1.03_f32)
      end
    end

    # -------------------------------------------------------------------------
    # Mode 1: 3D HSV Chromatic Cone, Value Spine & Complementary Double-Helix
    # -------------------------------------------------------------------------
    private def draw_hsv_cone_gamut(world : VolumeWorld)
      top_y = 1.35_f32
      bot_y = -1.45_f32
      max_r = 2.05_f32

      # 1. Opaque central Value (`V = 0..1`) grayscale spine
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)
      GL.lines do
        GL.color(18, 18, 22, 255); GL.vertex(0.0_f32, bot_y, 0.0_f32)
        GL.color(255, 255, 255, 255); GL.vertex(0.0_f32, top_y + 0.35_f32, 0.0_f32)
      end

      # 2. Rotating 3D HSV Conical Shells (`GL.matrix` + Two-Pass `CULL_FRONT` -> `CULL_BACK`)
      bmode = world.resolved_blend_mode(BlendMode::Alpha)
      GL.blend_mode(bmode)
      GL.depth_mask(false)

      GL.matrix do
        GL.rotate(world.spin_deg * 0.6_f32, 0.0_f32, 1.0_f32, 0.0_f32)

        # Inner Saturation=0.55 cone shell & Outer Saturation=1.0 cone shell
        pass = 0
        while pass < 2
          GL.cull_face(pass == 0 ? GL::CULL_FRONT : GL::CULL_BACK)
          draw_hsv_cone_shell(world, bot_y, top_y, max_r * 0.54_f32, 0.55_f32, 92)
          draw_hsv_cone_shell(world, bot_y, top_y, max_r, 1.0_f32, 118)
          pass += 1
        end
        GL.cull_face(GL::CULL_NONE)

        # Top V=1.0 Hue-Saturation Wheel (`GL::TRIANGLE_FAN` from White S=0 center to Pure Hue S=1 rim!)
        GL.triangle_fan do
          GL.color(255, 255, 255, 132)
          GL.vertex(0.0_f32, top_y, 0.0_f32)
          i = 0
          while i <= Config::HUE_SEGMENTS
            GL.color(world.hue_r[i], world.hue_g[i], world.hue_b[i], 156)
            GL.vertex(world.hue_cos[i] * max_r, top_y, world.hue_sin[i] * max_r)
            i += 1
          end
        end

        # Sweeping horizontal Value cross-section ring (`GL::LINE_LOOP`)
        val_t = 0.5_f32 + 0.42_f32 * world.slice_sweep
        sy = bot_y + val_t * (top_y - bot_y)
        sr = max_r * val_t
        GL.line_loop do
          i = 0
          while i < Config::HUE_SEGMENTS
            vr = (world.hue_r[i].to_f32 * val_t).to_i32
            vg = (world.hue_g[i].to_f32 * val_t).to_i32
            vb = (world.hue_b[i].to_f32 * val_t).to_i32
            GL.color(vr, vg, vb, 240)
            GL.vertex(world.hue_cos[i] * sr, sy, world.hue_sin[i] * sr)
            i += 1
          end
        end
      end

      # 3. Complementary Hue Double-Helix (`GL::LINE_STRIP` + `GL::POINTS`)
      if world.show_lattice
        GL.blend_mode(BlendMode::Additive)
        strand = 0
        while strand < 2
          offset = strand == 0 ? 0 : (Config::HUE_SEGMENTS // 2)
          GL.line_strip do
            s = 0
            while s <= 36
              u = s.to_f32 / 36.0_f32
              ang = u * 12.56637_f32 + (strand.to_f32 * 3.14159_f32) + (world.frame_count.to_f32 * 0.03_f32)
              hy = bot_y + u * (top_y - bot_y + 0.25_f32)
              hr = 0.35_f32 + u * (max_r * 0.98_f32)
              hi = ((s + offset) % Config::HUE_SEGMENTS)
              GL.color(world.hue_r[hi], world.hue_g[hi], world.hue_b[hi], 220)
              GL.vertex(Math.cos(ang) * hr, hy, Math.sin(ang) * hr)
              s += 1
            end
          end
          strand += 1
        end
      end
    end

    private def draw_hsv_cone_shell(world : VolumeWorld, bot_y : Float32, top_y : Float32, rad : Float32, sat : Float32, alpha : Int32)
      # Outward-CCW winding around +Y axis: top rim at (cos, top_y, sin) -> bottom apex (0, bot_y, 0)
      GL.triangle_strip do
        i = 0
        while i <= Config::HUE_SEGMENTS
          # Desaturate toward white (255) when sat < 1.0
          r = (255.0_f32 * (1.0_f32 - sat) + world.hue_r[i].to_f32 * sat).to_i32
          g = (255.0_f32 * (1.0_f32 - sat) + world.hue_g[i].to_f32 * sat).to_i32
          b = (255.0_f32 * (1.0_f32 - sat) + world.hue_b[i].to_f32 * sat).to_i32
          # Flip i order (negative angle direction) so outward normal faces outside the cone!
          idx = Config::HUE_SEGMENTS - i
          r = (255.0_f32 * (1.0_f32 - sat) + world.hue_r[idx].to_f32 * sat).to_i32
          g = (255.0_f32 * (1.0_f32 - sat) + world.hue_g[idx].to_f32 * sat).to_i32
          b = (255.0_f32 * (1.0_f32 - sat) + world.hue_b[idx].to_f32 * sat).to_i32
          GL.color(r, g, b, alpha)
          GL.vertex(world.hue_cos[idx] * rad, top_y, world.hue_sin[idx] * rad)
          GL.color(14, 14, 20, alpha)
          GL.vertex(0.0_f32, bot_y, 0.0_f32)
          i += 1
        end
      end
    end

    # -------------------------------------------------------------------------
    # Mode 2: 20-Slice Camera-Aligned `STQ` Tomographic Volumetric Nebula
    # -------------------------------------------------------------------------
    private def draw_tomographic_stq_nebula(world : VolumeWorld)
      # Compute orthonormal camera-facing billboard basis `(rx,ry,rz)`, `(ux,uy,uz)`, `(fx,fy,fz)`
      fx = @cam.target.x - @cam.position.x
      fy = @cam.target.y - @cam.position.y
      fz = @cam.target.z - @cam.position.z
      flen = Math.sqrt(fx * fx + fy * fy + fz * fz)
      inv_f = flen > 0.001_f32 ? (1.0_f32 / flen) : 1.0_f32
      fx *= inv_f; fy *= inv_f; fz *= inv_f

      # right = normalize(cross(fwd, (0,1,0))) = (-fz, 0, fx)
      rx = -fz; ry = 0.0_f32; rz = fx
      rlen = Math.sqrt(rx * rx + rz * rz)
      inv_r = rlen > 0.001_f32 ? (1.0_f32 / rlen) : 1.0_f32
      rx *= inv_r; rz *= inv_r

      # up = cross(right, fwd)
      ux = ry * fz - rz * fy
      uy = rz * fx - rx * fz
      uz = rx * fy - ry * fx

      # Optional bounding coordinate cage (`GL::LINES`)
      if world.show_lattice
        GL.blend_mode(BlendMode::Opaque)
        GL.depth_mask(true)
        GL.lines do
          c = world.blend_regime == 3 ? 130 : 48
          GL.color(c, c + 16, c + 44, 255)
          k = -2
          while k <= 2
            fk = k.to_f32 * 0.95_f32
            GL.vertex(-1.9_f32, -1.55_f32, fk); GL.vertex(1.9_f32, -1.55_f32, fk)
            GL.vertex(fk, -1.55_f32, -1.9_f32); GL.vertex(fk, -1.55_f32, 1.9_f32)
            k += 1
          end
        end
      end

      # Default Mode 2 blend is Additive Emission Nebula (press Circle for Alpha Smoke or Subtractive Ink!)
      bmode = world.resolved_blend_mode(BlendMode::Additive)
      GL.blend_mode(bmode)
      GL.depth_mask(false)

      slices = world.dense_slices ? Config::TOMO_SLICES : 10
      t_anim = world.frame_count.to_f32 * 0.018_f32

      i = 0
      while i < slices
        # Back-to-front along camera forward ray: d = +1.85 (farthest) down to -1.85 (closest)
        u = (i.to_f32 + 0.5_f32) / slices.to_f32
        depth = 1.85_f32 - u * 3.70_f32
        # Spherical volume cross-section radius swells in the middle (`u = 0.5`) and tapers at poles!
        env = 1.0_f32 - ((u - 0.5_f32) * 1.65_f32) * ((u - 0.5_f32) * 1.65_f32)
        env = 0.22_f32 if env < 0.22_f32
        half_sz = 1.15_f32 + 1.15_f32 * Math.sqrt(env)

        # Alternate outer plasma cloud & inner spiral filament textures
        if (i % 3) == 1
          GL.bind_texture(world.textures.tex_filaments)
        else
          GL.bind_texture(world.textures.tex_nebula)
        end

        # Rotate each tomographic slice slightly in view plane by depth + time for volumetric 3D swirl!
        rot = t_anim * ((i & 1) == 0 ? 1.0_f32 : -0.8_f32) + u * 3.4_f32
        ca = Math.cos(rot) * half_sz
        sa = Math.sin(rot) * half_sz

        # 2D rotated tangent axes in the view-aligned slice plane
        ax_x = rx * ca + ux * sa
        ax_y = ry * ca + uy * sa
        ax_z = rz * ca + uz * sa

        ay_x = -rx * sa + ux * ca
        ay_y = -ry * sa + uy * ca
        ay_z = -rz * sa + uz * ca

        cx = fx * depth
        cy = fy * depth
        cz = fz * depth

        # Chromatic depth gradient across the 3D volume (Violet/Blue far -> Cyan/Emerald mid -> Amber/Rose near)
        hi = ((i * 2 + (world.frame_count // 4)) % Config::HUE_SEGMENTS)
        cr = world.hue_r[hi]
        cg = world.hue_g[hi]
        cb = world.hue_b[hi]
        alpha = world.dense_slices ? 142 : 196

        GL.quads do
          GL.color(cr, cg, cb, alpha)
          GL.tex_coord(0.0_f32, 0.0_f32)
          GL.vertex(cx - ax_x - ay_x, cy - ax_y - ay_y, cz - ax_z - ay_z)

          GL.tex_coord(1.0_f32, 0.0_f32)
          GL.vertex(cx + ax_x - ay_x, cy + ax_y - ay_y, cz + ax_z - ay_z)

          GL.color(cb, cr, cg, alpha)
          GL.tex_coord(1.0_f32, 1.0_f32)
          GL.vertex(cx + ax_x + ay_x, cy + ax_y + ay_y, cz + ax_z + ay_z)

          GL.tex_coord(0.0_f32, 1.0_f32)
          GL.vertex(cx - ax_x + ay_x, cy - ax_y + ay_y, cz - ax_z + ay_z)
        end
        i += 1
      end

      GL.unbind_texture
    end

    private def draw_hud(world : VolumeWorld)
      Citrine.draw_rectangle(10, 8, 620, 44, HUD_BORDER)
      Citrine.draw_rectangle(12, 10, 616, 40, HUD_BG)
      Citrine.draw_text("10 // 3D COLOR-SPACE GAMUTS & STQ TOMOGRAPHIC VOLUME SLICER", 20, 14, 10, LBL_GOLD)
      Citrine.draw_text("FPS #{world.clock.fps}  EE #{world.clock.ee_load_pct}%", 502, 14, 10, Color::Green)
      Citrine.draw_text("#{world.mode_title} | BLEND: #{world.regime_name}", 20, 32, 9, Color::Cyan)

      Citrine.draw_rectangle(10, 414, 620, 26, HUD_BORDER)
      Citrine.draw_rectangle(12, 416, 616, 22, HUD_BG)
      sl_txt = world.dense_slices ? "HIGH (14-20)" : "LOW (8-10)"
      lt_txt = world.show_lattice ? "ON" : "OFF"
      Citrine.draw_text("SLICES:#{sl_txt}  LATTICE:#{lt_txt}  [TRI]Space [O]Blend [SQ]Slices [X]Lattice [DPAD]Orbit", 18, 422, 9, LBL_MUTED)
    end
  end
end
