# 3D Citrine::GL Immediate-Mode & PS2 GS ALPHA_1 Multi-Chamber Optical Renderer
#
# Exercises all 8 Citrine::GL 3D topologies (`POINTS`, `LINES`, `LINE_STRIP`, `LINE_LOOP`,
# `TRIANGLES`, `TRIANGLE_STRIP`, `TRIANGLE_FAN`, `QUADS`), 4x4 ModelView matrix stack,
# PS2 GS `ALPHA_1` hardware blend formulas, `ZMSK=1` read-only depth testing, `COLCLAMP`,
# and Two-Pass `CULL_FRONT` -> `CULL_BACK` convex 3D transparency!

require "citrine"
require "citrine/draw3d"
require "citrine/gl"
require "../config"
require "../sim/alchemy_world"

module BlendAlchemy
  class AlchemyRenderer
    BG_DARK    = Color.new(6_u8, 8_u8, 16_u8, 255_u8)
    BG_LIGHT   = Color.new(212_u8, 220_u8, 232_u8, 255_u8)
    HUD_BG     = Color.new(8_u8, 12_u8, 24_u8, 226_u8)
    HUD_BORDER = Color.new(74_u8, 112_u8, 174_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)
    LBL_MUTED  = Color.new(164_u8, 180_u8, 210_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 2.8_f32, 6.8_f32),
        target: Vector3.new(0.0_f32, 0.1_f32, 0.0_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 45.0_f32,
        projection: 0
      )
    end

    def draw(world : AlchemyWorld)
      cp = Math.cos(world.cam_pitch)
      sp = Math.sin(world.cam_pitch)
      dist = world.cam_dist
      @cam.position.x = Math.sin(world.cam_yaw) * cp * dist
      @cam.position.y = sp * dist
      @cam.position.z = Math.cos(world.cam_yaw) * cp * dist

      Citrine.clear_background(world.chamber == 1 ? BG_LIGHT : BG_DARK)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)
      GL.load_identity
      GL.unbind_texture
      GL.shade_model(true)
      GL.cull_face(GL::CULL_NONE)
      GL.color_clamp(world.active_colclamp)

      if world.chamber == 0
        draw_chamber_additive_rgb(world)
      elsif world.chamber == 1
        draw_chamber_subtractive_cmy(world)
      elsif world.chamber == 2
        draw_chamber_two_pass_glass(world)
      else
        draw_chamber_fix_and_modulo(world)
      end

      Citrine.end_mode_3d

      draw_hud(world) if world.show_hud
    end

    # -------------------------------------------------------------------------
    # Chamber 0: RGB Additive Light Space (`((Cs - 0) * As >> 7) + Cd`)
    # -------------------------------------------------------------------------
    private def draw_chamber_additive_rgb(world : AlchemyWorld)
      # Pass 1: Opaque Z-buffered stage grid (`GL::LINES`), rim (`GL::LINE_LOOP`), & central metallic prism (`GL::TRIANGLES`)
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)
      draw_stage_grid_3d(28, 42, 74)

      GL.matrix do
        GL.translate(0.0_f32, 0.15_f32, 0.0_f32)
        GL.rotate(world.anim_deg * 1.4_f32, 0.2_f32, 1.0_f32, 0.15_f32)
        GL.scale(0.58_f32, 0.78_f32, 0.58_f32)
        draw_opaque_octahedron(world, 52, 64, 92)
      end

      # Pass 2: Read-Only Z (`ZMSK=1`) Hardware Additive 3D Spotlight Cones, Intersection Pools, & Photon Cloud
      bmode = world.active_blend_mode_for(BlendMode::Additive)
      GL.blend_mode(bmode, world.pulsed_fix_value)
      GL.depth_mask(!world.zmsk_readonly)

      # 3 intersecting R, G, B 3D spotlight cones (`GL::TRIANGLE_FAN`) + focal floor discs (`GL::TRIANGLE_STRIP`)
      k = 0
      while k < 3
        ang = world.anim_deg * 0.75_f32 + k.to_f32 * 120.0_f32
        r = k == 0 ? 255 : 18
        g = k == 1 ? 255 : 18
        b = k == 2 ? 255 : 18

        GL.matrix do
          GL.rotate(ang, 0.0_f32, 1.0_f32, 0.0_f32)
          # Floor intersection pool centered near (0.62, -1.08, 0) so all 3 pools overlap around the origin!
          GL.matrix do
            GL.translate(0.62_f32, -1.08_f32, 0.0_f32)
            draw_glow_disc_strip(world, 1.38_f32, r, g, b, 196)
          end

          # Angled 3D volumetric light cone streaming down fromemitter at (1.85, 2.15, 0) toward (0.62, -1.08, 0)
          GL.translate(1.85_f32, 2.15_f32, 0.0_f32)
          GL.rotate(21.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
          draw_spotlight_cone_fan(world, 3.35_f32, 1.35_f32, r, g, b)
        end
        k += 1
      end

      # Orbiting plasma containment ring (`GL::TRIANGLE_STRIP`)
      GL.matrix do
        GL.rotate(world.anim_deg * -0.9_f32, 0.25_f32, 1.0_f32, 0.1_f32)
        draw_ribbon_ring_strip(world, 2.45_f32, 0.16_f32, 90, 170, 255, 130)
      end

      # 3D Photon Spark Cloud (`GL::POINTS`)
      GL.point_size(3)
      GL.points do
        i = 0
        while i < Config::PHOTON_COUNT
          hue = world.ph_hue[i]
          if hue == 0
            GL.color(255, 96, 96, 220)
          elsif hue == 1
            GL.color(96, 255, 120, 220)
          else
            GL.color(96, 150, 255, 220)
          end
          GL.vertex(world.ph_x[i], world.ph_y[i], world.ph_z[i])
          i += 1
        end
      end
    end

    # -------------------------------------------------------------------------
    # Chamber 1: CMY Subtractive Optical Filters (`((0 - Cs) * As >> 7) + Cd`)
    # -------------------------------------------------------------------------
    private def draw_chamber_subtractive_cmy(world : AlchemyWorld)
      # Pass 1: Bright white illuminated lightbox stage (`GL::QUADS`) & dark reference monolith
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)

      GL.quads do
        # Bright studio floor table
        GL.color(246, 248, 252, 255); GL.vertex(-3.2_f32, -1.25_f32, -3.2_f32)
        GL.color(246, 248, 252, 255); GL.vertex(3.2_f32, -1.25_f32, -3.2_f32)
        GL.color(228, 234, 244, 255); GL.vertex(3.2_f32, -1.25_f32, 3.2_f32)
        GL.color(228, 234, 244, 255); GL.vertex(-3.2_f32, -1.25_f32, 3.2_f32)
      end
      draw_stage_grid_3d(168, 180, 198)

      # Small opaque dark calibration obelisk in center
      GL.matrix do
        GL.translate(0.0_f32, -0.35_f32, 0.0_f32)
        GL.rotate(world.anim_deg, 0.0_f32, 1.0_f32, 0.0_f32)
        GL.scale(0.32_f32, 0.85_f32, 0.32_f32)
        draw_opaque_octahedron(world, 38, 44, 58)
      end

      # Pass 2: Subtractive CMY 3D Optical Glass Filter Plates (`GL::QUADS`)
      # Subtracting Red -> Cyan; Subtracting Green -> Magenta; Subtracting Blue -> Yellow!
      bmode = world.active_blend_mode_for(BlendMode::Subtractive)
      GL.blend_mode(bmode, world.pulsed_fix_value)
      GL.depth_mask(!world.zmsk_readonly)

      f = 0
      while f < 3
        ang = world.anim_deg * 0.8_f32 + f.to_f32 * 120.0_f32
        tilt = 18.0_f32 * Math.sin((world.frame_count.to_f32 * 0.03_f32) + f.to_f32 * 2.1_f32)
        # Amount of R, G, B wavelength absorbed by each filter
        sr = f == 0 ? 235 : 10
        sg = f == 1 ? 235 : 10
        sb = f == 2 ? 235 : 10

        GL.matrix do
          GL.rotate(ang, 0.0_f32, 1.0_f32, 0.0_f32)
          GL.translate(0.58_f32, 0.25_f32 + (f - 1).to_f32 * 0.18_f32, 0.0_f32)
          GL.rotate(tilt, 1.0_f32, 0.0_f32, 0.35_f32)

          # Filter glass pane (`GL::QUADS`) + floor shadow projection
          GL.quads do
            GL.color(sr, sg, sb, 224)
            GL.vertex(-1.35_f32, -1.15_f32, 0.0_f32)
            GL.vertex(1.35_f32, -1.15_f32, 0.0_f32)
            GL.color(sr, sg, sb, 196)
            GL.vertex(1.35_f32, 1.15_f32, 0.0_f32)
            GL.vertex(-1.35_f32, 1.15_f32, 0.0_f32)
          end
        end

        # Subtractive shadow pool cast onto the white studio table!
        GL.matrix do
          GL.rotate(ang, 0.0_f32, 1.0_f32, 0.0_f32)
          GL.translate(0.62_f32, -1.21_f32, 0.0_f32)
          draw_glow_disc_strip(world, 1.28_f32, sr, sg, sb, 210)
        end
        f += 1
      end

      # Pass 3: Crisp metallic filter frames (`GL::LINE_LOOP`) under standard Alpha
      GL.blend_mode(BlendMode::Alpha)
      f = 0
      while f < 3
        ang = world.anim_deg * 0.8_f32 + f.to_f32 * 120.0_f32
        tilt = 18.0_f32 * Math.sin((world.frame_count.to_f32 * 0.03_f32) + f.to_f32 * 2.1_f32)
        GL.matrix do
          GL.rotate(ang, 0.0_f32, 1.0_f32, 0.0_f32)
          GL.translate(0.58_f32, 0.25_f32 + (f - 1).to_f32 * 0.18_f32, 0.0_f32)
          GL.rotate(tilt, 1.0_f32, 0.0_f32, 0.35_f32)
          GL.line_loop do
            GL.color(30, 40, 62, 230)
            GL.vertex(-1.35_f32, -1.15_f32, 0.0_f32)
            GL.vertex(1.35_f32, -1.15_f32, 0.0_f32)
            GL.vertex(1.35_f32, 1.15_f32, 0.0_f32)
            GL.vertex(-1.35_f32, 1.15_f32, 0.0_f32)
          end
        end
        f += 1
      end
    end

    # -------------------------------------------------------------------------
    # Chamber 2: Two-Pass `CULL_FRONT` -> `CULL_BACK` Convex 3D Stained Glass
    # -------------------------------------------------------------------------
    private def draw_chamber_two_pass_glass(world : AlchemyWorld)
      # Pass 1: Opaque Z-buffered stage & glowing golden Citrine core jewel (`ZMSK = 0`)
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)
      draw_stage_grid_3d(32, 46, 80)

      GL.matrix do
        GL.rotate(world.anim_deg * -2.1_f32, 0.3_f32, 1.0_f32, 0.2_f32)
        GL.scale(0.68_f32, 0.92_f32, 0.68_f32)
        draw_opaque_octahedron(world, 245, 178, 38)
      end

      # Pass 2: Inner & Outer Convex Stained-Glass Shells rendered back-faces first (`CULL_FRONT`),
      # then front-faces (`CULL_BACK`) with `ZMSK = 1` for zero-sort artifact-free 3D glass!
      bmode = world.active_blend_mode_for(BlendMode::Alpha)
      GL.blend_mode(bmode, world.pulsed_fix_value)
      GL.depth_mask(!world.zmsk_readonly)

      # Inner Emerald/Cyan Glass Octahedron Shell
      GL.matrix do
        GL.rotate(world.anim_deg * 1.25_f32, 1.0_f32, 0.6_f32, 0.2_f32)
        GL.scale(1.38_f32, 1.38_f32, 1.38_f32)
        GL.cull_face(GL::CULL_FRONT)
        draw_stained_octahedron(world, 118)
        GL.cull_face(GL::CULL_BACK)
        draw_stained_octahedron(world, 148)
      end

      # Outer Jewel Stained-Glass Icosahedron Shell (20 facets)
      GL.matrix do
        GL.rotate(world.anim_deg * -0.75_f32, 0.25_f32, 1.0_f32, 0.4_f32)
        GL.scale(2.25_f32, 2.25_f32, 2.25_f32)
        GL.cull_face(GL::CULL_FRONT)
        draw_stained_icosahedron(world, 96)
        GL.cull_face(GL::CULL_BACK)
        draw_stained_icosahedron(world, 136)

        # Gold-leaded facet borders (`GL::LINES`)
        GL.cull_face(GL::CULL_NONE)
        draw_icosahedron_leadwork(world)
      end
      GL.cull_face(GL::CULL_NONE)
    end

    # -------------------------------------------------------------------------
    # Chamber 3: PS2 `FIX` Constant X-Ray Gimbal & `COLCLAMP=0` Modulo Wrap
    # -------------------------------------------------------------------------
    private def draw_chamber_fix_and_modulo(world : AlchemyWorld)
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)
      draw_stage_grid_3d(34, 30, 68)

      # Hierarchical 3-level nested 4x4 matrix stack gyroscope (`GL.matrix`)!
      fix_v = world.pulsed_fix_value
      bmode = world.active_blend_mode_for(BlendMode::FixedMix)
      GL.blend_mode(bmode, fix_v)
      GL.depth_mask(!world.zmsk_readonly)

      GL.matrix do
        GL.rotate(world.anim_deg * 0.9_f32, 0.0_f32, 1.0_f32, 0.2_f32)
        draw_ribbon_ring_strip(world, 2.45_f32, 0.34_f32, 255, 88, 190, 210)

        GL.matrix do
          GL.rotate(world.anim_deg * 1.45_f32, 1.0_f32, 0.0_f32, 0.0_f32)
          draw_ribbon_ring_strip(world, 1.92_f32, 0.32_f32, 72, 224, 255, 210)

          GL.matrix do
            GL.rotate(world.anim_deg * 2.05_f32, 0.0_f32, 0.0_f32, 1.0_f32)
            draw_ribbon_ring_strip(world, 1.38_f32, 0.30_f32, 255, 214, 64, 210)

            # High-energy central interference petals (`GL::QUADS`) pushing RGB sums > 255 to trigger COLCLAMP=0 modulo fringes!
            GL.blend_mode(world.active_blend_mode_for(BlendMode::Additive), fix_v)
            p = 0
            while p < 4
              GL.matrix do
                GL.rotate(p.to_f32 * 45.0_f32, 0.0_f32, 1.0_f32, 0.0_f32)
                GL.quads do
                  GL.color(240, 140, 255, 210); GL.vertex(-0.88_f32, -0.88_f32, 0.0_f32)
                  GL.color(120, 245, 220, 210); GL.vertex(0.88_f32, -0.88_f32, 0.0_f32)
                  GL.color(255, 210, 110, 210); GL.vertex(0.88_f32, 0.88_f32, 0.0_f32)
                  GL.color(255, 110, 180, 210); GL.vertex(-0.88_f32, 0.88_f32, 0.0_f32)
                end
              end
              p += 1
            end
          end
        end
      end

      # Orbiting 3D Lissajous energy filament (`GL::LINE_STRIP`)
      GL.blend_mode(BlendMode::Additive)
      GL.line_strip do
        t0 = world.frame_count.to_f32 * 0.035_f32
        s = 0
        while s <= 48
          u = (s.to_f32 / 48.0_f32) * 6.2831853_f32
          lx = Math.sin(u * 2.0_f32 + t0) * 2.1_f32
          ly = Math.cos(u * 3.0_f32 - t0 * 0.8_f32) * 1.15_f32
          lz = Math.sin(u * 3.0_f32 + t0 * 0.5_f32) * 2.1_f32
          GL.color(120 + (s * 2), 220, 255 - (s * 2), 220)
          GL.vertex(lx, ly, lz)
          s += 1
        end
      end
    end

    # -------------------------------------------------------------------------
    # Shared Zero-Allocation 3D GL Primitive Helpers
    # -------------------------------------------------------------------------
    private def draw_stage_grid_3d(r : Int32, g : Int32, b : Int32)
      y = -1.24_f32
      GL.lines do
        i = -3
        while i <= 3
          c = i.to_f32 * 1.0_f32
          GL.color(r, g, b, 255)
          GL.vertex(-3.0_f32, y, c)
          GL.vertex(3.0_f32, y, c)
          GL.vertex(c, y, -3.0_f32)
          GL.vertex(c, y, 3.0_f32)
          i += 1
        end
      end

      GL.line_loop do
        GL.color(r + 36, g + 44, b + 56, 255)
        GL.vertex(-3.05_f32, y + 0.01_f32, -3.05_f32)
        GL.vertex(3.05_f32, y + 0.01_f32, -3.05_f32)
        GL.vertex(3.05_f32, y + 0.01_f32, 3.05_f32)
        GL.vertex(-3.05_f32, y + 0.01_f32, 3.05_f32)
      end
    end

    private def draw_spotlight_cone_fan(world : AlchemyWorld, height : Float32, radius : Float32, r : Int32, g : Int32, b : Int32)
      GL.triangle_fan do
        GL.color(r, g, b, 224)
        GL.vertex(0.0_f32, 0.0_f32, 0.0_f32)
        i = 0
        while i <= Config::CONE_SLICES
          cx = world.cone_cos[i] * radius
          cz = world.cone_sin[i] * radius
          GL.color(r, g, b, 26)
          GL.vertex(cx, -height, cz)
          i += 1
        end
      end
    end

    private def draw_glow_disc_strip(world : AlchemyWorld, radius : Float32, r : Int32, g : Int32, b : Int32, center_a : Int32)
      GL.triangle_fan do
        GL.color(r, g, b, center_a)
        GL.vertex(0.0_f32, 0.0_f32, 0.0_f32)
        i = 0
        while i <= Config::CONE_SLICES
          GL.color(r, g, b, 12)
          GL.vertex(world.cone_cos[i] * radius, 0.0_f32, world.cone_sin[i] * radius)
          i += 1
        end
      end
    end

    private def draw_ribbon_ring_strip(world : AlchemyWorld, radius : Float32, half_h : Float32, r : Int32, g : Int32, b : Int32, alpha : Int32)
      GL.triangle_strip do
        i = 0
        while i <= Config::RING_SEGMENTS
          cx = world.ring_cos[i] * radius
          cz = world.ring_sin[i] * radius
          sh = 0.65_f32 + 0.35_f32 * world.ring_cos[i]
          cr = (r.to_f32 * sh).to_i32
          cg = (g.to_f32 * sh).to_i32
          cb = (b.to_f32 * sh).to_i32
          GL.color(cr, cg, cb, alpha)
          GL.vertex(cx, half_h, cz)
          GL.color(cb, cr, cg, (alpha * 2) // 3)
          GL.vertex(cx, -half_h, cz)
          i += 1
        end
      end
    end

    private def draw_opaque_octahedron(world : AlchemyWorld, r : Int32, g : Int32, b : Int32)
      GL.triangles do
        f = 0
        while f < 8
          shade = 0.55_f32 + (f % 4).to_f32 * 0.15_f32
          cr = (r.to_f32 * shade).to_i32
          cg = (g.to_f32 * shade).to_i32
          cb = (b.to_f32 * shade).to_i32
          cr = 255 if cr > 255; cg = 255 if cg > 255; cb = 255 if cb > 255
          base = f * 3
          k = 0
          while k < 3
            vi = world.oct_idx[base + k]
            boost = k == 0 ? 32 : 0
            vr = cr + boost; vr = 255 if vr > 255
            vg = cg + boost; vg = 255 if vg > 255
            vb = cb + boost; vb = 255 if vb > 255
            GL.color(vr, vg, vb, 255)
            GL.vertex(world.oct_vx[vi], world.oct_vy[vi], world.oct_vz[vi])
            k += 1
          end
          f += 1
        end
      end
    end

    private def draw_stained_octahedron(world : AlchemyWorld, alpha : Int32)
      GL.triangles do
        f = 0
        while f < 8
          if (f & 1) == 0
            GL.color(36, 232, 188, alpha)
          else
            GL.color(56, 168, 255, alpha)
          end
          base = f * 3
          i0 = world.oct_idx[base]
          i1 = world.oct_idx[base + 1]
          i2 = world.oct_idx[base + 2]
          GL.vertex(world.oct_vx[i0], world.oct_vy[i0], world.oct_vz[i0])
          GL.vertex(world.oct_vx[i1], world.oct_vy[i1], world.oct_vz[i1])
          GL.vertex(world.oct_vx[i2], world.oct_vy[i2], world.oct_vz[i2])
          f += 1
        end
      end
    end

    private def draw_stained_icosahedron(world : AlchemyWorld, alpha : Int32)
      GL.triangles do
        f = 0
        while f < 20
          pal = f % 5
          if pal == 0
            cr = 250; cg = 64; cb = 128 # Ruby Rose
          elsif pal == 1
            cr = 54; cg = 176; cb = 255 # Sapphire
          elsif pal == 2
            cr = 255; cg = 186; cb = 42 # Citrine Amber
          elsif pal == 3
            cr = 168; cg = 78; cb = 255 # Amethyst
          else
            cr = 44; cg = 228; cb = 162 # Emerald
          end

          base = f * 3
          i0 = world.ico_idx[base]
          i1 = world.ico_idx[base + 1]
          i2 = world.ico_idx[base + 2]
          GL.color(cr, cg, cb, alpha)
          GL.vertex(world.ico_vx[i0], world.ico_vy[i0], world.ico_vz[i0])
          GL.color((cr * 4) // 5, (cg * 4) // 5, cb, alpha)
          GL.vertex(world.ico_vx[i1], world.ico_vy[i1], world.ico_vz[i1])
          GL.color(cr, (cg * 4) // 5, (cb * 4) // 5, alpha)
          GL.vertex(world.ico_vx[i2], world.ico_vy[i2], world.ico_vz[i2])
          f += 1
        end
      end
    end

    private def draw_icosahedron_leadwork(world : AlchemyWorld)
      GL.lines do
        GL.color(252, 214, 112, 185)
        f = 0
        while f < 20
          base = f * 3
          i0 = world.ico_idx[base]
          i1 = world.ico_idx[base + 1]
          i2 = world.ico_idx[base + 2]
          GL.vertex(world.ico_vx[i0], world.ico_vy[i0], world.ico_vz[i0])
          GL.vertex(world.ico_vx[i1], world.ico_vy[i1], world.ico_vz[i1])
          GL.vertex(world.ico_vx[i1], world.ico_vy[i1], world.ico_vz[i1])
          GL.vertex(world.ico_vx[i2], world.ico_vy[i2], world.ico_vz[i2])
          f += 1
        end
      end
    end

    private def draw_hud(world : AlchemyWorld)
      Citrine.draw_rectangle(10, 8, 620, 44, HUD_BORDER)
      Citrine.draw_rectangle(12, 10, 616, 40, HUD_BG)
      Citrine.draw_text("09 // 3D CITRINE::GL BLEND ALCHEMY & PS2 GS ALPHA_1 LAB", 20, 14, 10, LBL_GOLD)
      Citrine.draw_text("FPS #{world.clock.fps}  EE #{world.clock.ee_load_pct}%", 502, 14, 10, Color::Green)

      clamp_txt = world.active_colclamp ? "SATURATE" : "MODULO-256"
      zmsk_txt = world.zmsk_readonly ? "READ-ONLY (ZMSK=1)" : "Z-WRITE (ZMSK=0)"
      Citrine.draw_text("#{world.chamber_name} | OVR: #{world.blend_override_name}", 20, 32, 9, Color::Cyan)

      Citrine.draw_rectangle(10, 414, 620, 26, HUD_BORDER)
      Citrine.draw_rectangle(12, 416, 616, 22, HUD_BG)
      Citrine.draw_text("CLAMP:#{clamp_txt}  DEPTH:#{zmsk_txt}  [TRI]Chamber [O]Formula [SQ]Clamp [X]ZMask", 18, 422, 9, LBL_MUTED)
    end
  end
end
