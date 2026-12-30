# Multi-Pass 3D Citrine::GL Crystal Cathedral Renderer
#
# Combines 5 distinct 3D GL & PS2 GS ALPHA_1 rendering passes in a single frame:
#   Pass 1: Planar 3D Mirror Reflection (`GL.scale(1.0, -1.0, 1.0)`) beneath `y = 0`
#   Pass 2: Semi-Transparent `STQ` Obsidian-Marble Glass Floor (`BlendMode::Alpha`, `ZMSK = 0`)
#   Pass 3: Opaque Fluted Gothic Columns, Vault Arches & Altar (`BlendMode::Opaque`, `ZMSK = 0`)
#   Pass 4: Rotating Stained-Glass Rose Window & Twisted Möbius Crystal Ribbon (`BlendMode::Alpha`, `ZMSK = 1`)
#   Pass 5: Volumetric Coloured Sunbeam God-Rays, Caustic Mandala & Dust Motes (`Additive` / `Subtractive`, `ZMSK = 1`)

require "citrine"
require "citrine/draw3d"
require "citrine/gl"
require "../config"
require "../sim/cathedral_world"

module CrystalCathedral
  class CathedralRenderer
    BG_DAWN    = Color.new(10_u8, 12_u8, 26_u8, 255_u8)
    BG_ASTRAL  = Color.new(6_u8, 8_u8, 20_u8, 255_u8)
    BG_ECLIPSE = Color.new(196_u8, 204_u8, 222_u8, 255_u8)
    HUD_BG     = Color.new(8_u8, 12_u8, 24_u8, 226_u8)
    HUD_BORDER = Color.new(74_u8, 112_u8, 174_u8, 255_u8)
    LBL_GOLD   = Color.new(251_u8, 191_u8, 36_u8, 255_u8)
    LBL_MUTED  = Color.new(164_u8, 180_u8, 210_u8, 255_u8)

    @cam : Camera3D

    def initialize
      @cam = Camera3D.new(
        position: Vector3.new(0.0_f32, 1.95_f32, 5.4_f32),
        target: Vector3.new(0.0_f32, 1.35_f32, -1.6_f32),
        up: Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
        fovy: 46.0_f32,
        projection: 0
      )
    end

    def draw(world : CathedralWorld)
      dist = 5.65_f32
      cp = Math.cos(world.cam_pitch)
      sp = Math.sin(world.cam_pitch)
      @cam.position.x = Math.sin(world.cam_yaw) * cp * dist
      @cam.position.y = 0.65_f32 + sp * 4.4_f32
      @cam.position.z = 1.1_f32 + Math.cos(world.cam_yaw) * cp * dist
      @cam.target.x = 0.0_f32
      @cam.target.y = 1.35_f32
      @cam.target.z = -1.35_f32

      bg = world.light_theme == 2 ? BG_ECLIPSE : (world.light_theme == 1 ? BG_ASTRAL : BG_DAWN)
      Citrine.clear_background(bg)
      Citrine.clear_depth_buffer

      Citrine.begin_mode_3d(@cam)
      GL.load_identity
      GL.unbind_texture
      GL.shade_model(true)
      GL.cull_face(GL::CULL_NONE)
      GL.color_clamp(true)

      # -----------------------------------------------------------------------
      # PASS 1: Planar 3D Mirror World beneath `y = 0` (`GL.scale(1, -1, 1)`)
      # -----------------------------------------------------------------------
      if world.show_mirror
        GL.matrix do
          GL.scale(1.0_f32, -1.0_f32, 1.0_f32)
          draw_sanctuary_pillars_and_altar(world, true)
          draw_stained_glass_and_mobius(world, true)
          draw_volumetric_godrays(world, true) if world.show_godrays
        end
      end

      # -----------------------------------------------------------------------
      # PASS 2: Semi-Transparent `STQ` Obsidian-Marble Floor (`y = 0`, `ZMSK = 0`)
      # Stamps exact `y = 0` depth while alpha-blending over Pass 1 reflections!
      # -----------------------------------------------------------------------
      draw_translucent_marble_floor(world)

      # -----------------------------------------------------------------------
      # PASS 3: Opaque Upper-World Gothic Columns, Arches & Altar (`ZMSK = 0`)
      # -----------------------------------------------------------------------
      draw_sanctuary_pillars_and_altar(world, false)

      # -----------------------------------------------------------------------
      # PASS 4: Stained-Glass Rose Windows & Twisted Möbius Ribbon (`ZMSK = 1`)
      # -----------------------------------------------------------------------
      draw_stained_glass_and_mobius(world, false)

      # -----------------------------------------------------------------------
      # PASS 5: Volumetric Coloured God-Rays, Caustic Pool & Motes (`ZMSK = 1`)
      # -----------------------------------------------------------------------
      if world.show_godrays
        draw_floor_caustic_mandala(world)
        draw_volumetric_godrays(world, false)
      end

      Citrine.end_mode_3d

      draw_hud(world) if world.show_hud
    end

    private def draw_translucent_marble_floor(world : CathedralWorld)
      GL.bind_texture(world.textures.tex_marble)
      GL.blend_mode(BlendMode::Alpha)
      GL.depth_mask(true)

      fa = world.floor_alpha
      # Subdivide floor into a 4x4 grid of `STQ` quads (`x = -3.4..+3.4`, `z = -3.8..+3.4`) for crisp perspective tiling
      GL.quads do
        iz = 0
        while iz < 4
          z0 = -3.8_f32 + iz.to_f32 * 1.8_f32
          z1 = z0 + 1.8_f32
          ix = 0
          while ix < 4
            x0 = -3.4_f32 + ix.to_f32 * 1.7_f32
            x1 = x0 + 1.7_f32
            tint = world.light_theme == 2 ? 235 : 215
            GL.color(tint, tint + 6, 255, fa)
            GL.tex_coord(0.0_f32, 0.0_f32); GL.vertex(x0, 0.0_f32, z0)
            GL.tex_coord(1.0_f32, 0.0_f32); GL.vertex(x1, 0.0_f32, z0)
            GL.tex_coord(1.0_f32, 1.0_f32); GL.vertex(x1, 0.0_f32, z1)
            GL.tex_coord(0.0_f32, 1.0_f32); GL.vertex(x0, 0.0_f32, z1)
            ix += 1
          end
          iz += 1
        end
      end

      GL.unbind_texture
    end

    private def draw_sanctuary_pillars_and_altar(world : CathedralWorld, reflected : Bool)
      GL.unbind_texture
      GL.blend_mode(BlendMode::Opaque)
      GL.depth_mask(true)

      dim = reflected ? 0.72_f32 : 1.0_f32
      base_c = world.light_theme == 2 ? 128 : 74

      # 6 Fluted Columns along the cathedral nave (`x = -2.55, +2.55`, `z = -2.7, -0.4, +1.9`)
      row = 0
      while row < 3
        pz = -2.7_f32 + row.to_f32 * 2.3_f32
        side = -1
        while side <= 1
          px = side.to_f32 * 2.55_f32
          draw_octagonal_pillar(px, pz, 0.24_f32, 3.35_f32, (base_c.to_f32 * dim).to_i32)
          side += 2
        end

        # Vaulted Gothic Transverse Arch Rib (`GL::LINE_STRIP`) connecting Left & Right columns
        GL.line_strip do
          s = 0
          while s <= 12
            u = s.to_f32 / 12.0_f32
            ax = -2.55_f32 + u * 5.10_f32
            arch = 1.0_f32 - ((u - 0.5_f32) * 2.0_f32) * ((u - 0.5_f32) * 2.0_f32)
            ay = 3.35_f32 + arch * 0.95_f32
            GL.color((120.0_f32 * dim).to_i32, (138.0_f32 * dim).to_i32, (186.0_f32 * dim).to_i32, 255)
            GL.vertex(ax, ay, pz)
            s += 1
          end
        end
        row += 1
      end

      # Central Sanctuary Altar Pedestal (`z = -0.55`)
      c_top = (118.0_f32 * dim).to_i32
      c_side = (64.0_f32 * dim).to_i32
      GL.quads do
        # Top slab (`y = 0.42`)
        GL.color(c_top, c_top + 10, c_top + 32, 255)
        GL.vertex(-0.68_f32, 0.42_f32, -1.23_f32)
        GL.vertex(0.68_f32, 0.42_f32, -1.23_f32)
        GL.vertex(0.68_f32, 0.42_f32, 0.13_f32)
        GL.vertex(-0.68_f32, 0.42_f32, 0.13_f32)
        # Front face
        GL.color(c_side, c_side + 8, c_side + 24, 255)
        GL.vertex(-0.68_f32, 0.01_f32, 0.13_f32)
        GL.vertex(0.68_f32, 0.01_f32, 0.13_f32)
        GL.vertex(0.68_f32, 0.42_f32, 0.13_f32)
        GL.vertex(-0.68_f32, 0.42_f32, 0.13_f32)
        # Left & Right faces
        GL.vertex(-0.68_f32, 0.01_f32, -1.23_f32)
        GL.vertex(-0.68_f32, 0.01_f32, 0.13_f32)
        GL.vertex(-0.68_f32, 0.42_f32, 0.13_f32)
        GL.vertex(-0.68_f32, 0.42_f32, -1.23_f32)

        GL.vertex(0.68_f32, 0.01_f32, 0.13_f32)
        GL.vertex(0.68_f32, 0.01_f32, -1.23_f32)
        GL.vertex(0.68_f32, 0.42_f32, -1.23_f32)
        GL.vertex(0.68_f32, 0.42_f32, 0.13_f32)
      end
    end

    private def draw_octagonal_pillar(px : Float32, pz : Float32, rad : Float32, height : Float32, base_c : Int32)
      GL.triangle_strip do
        i = 0
        while i <= 8
          ang = (i.to_f32 / 8.0_f32) * 6.2831853_f32
          cx = px + Math.cos(ang) * rad
          cz = pz + Math.sin(ang) * rad
          lit = base_c + (Math.cos(ang - 0.6_f32) * 34.0_f32).to_i32
          lit = 20 if lit < 20
          GL.color(lit, lit + 8, lit + 24, 255)
          GL.vertex(cx, height, cz)
          GL.color((lit * 3) // 4, ((lit + 8) * 3) // 4, ((lit + 24) * 3) // 4, 255)
          GL.vertex(cx, 0.01_f32, cz)
          i += 1
        end
      end
    end

    private def draw_stained_glass_and_mobius(world : CathedralWorld, reflected : Bool)
      GL.unbind_texture
      if world.light_theme == 1
        GL.blend_mode(BlendMode::FixedMix, reflected ? 52 : 76)
      else
        GL.blend_mode(BlendMode::Alpha)
      end
      GL.depth_mask(false)

      a_scale = reflected ? 132 : 184

      # 1. Far Apse Rotating Stained-Glass Rose Window (`z = -3.45, y = 2.15`)
      GL.matrix do
        GL.translate(0.0_f32, 2.15_f32, -3.45_f32)
        GL.rotate(world.rose_deg, 0.0_f32, 0.0_f32, 1.0_f32)

        # Inner 16-petal jewel wheel (`GL::TRIANGLE_FAN`)
        GL.triangle_fan do
          GL.color(255, 244, 196, a_scale)
          GL.vertex(0.0_f32, 0.0_f32, 0.0_f32)
          i = 0
          while i <= Config::ROSE_PETALS
            GL.color(world.petal_r[i], world.petal_g[i], world.petal_b[i], a_scale)
            GL.vertex(world.rose_cos[i] * 0.92_f32, world.rose_sin[i] * 0.92_f32, 0.0_f32)
            i += 1
          end
        end

        # Outer Stained-Glass Lancet Ring (`GL::QUADS`)
        GL.quads do
          i = 0
          while i < Config::ROSE_PETALS
            ni = i + 1
            c0x = world.rose_cos[i]; s0y = world.rose_sin[i]
            c1x = world.rose_cos[ni]; s1y = world.rose_sin[ni]
            ci = (i + 2) % Config::ROSE_PETALS
            GL.color(world.petal_r[ci], world.petal_g[ci], world.petal_b[ci], a_scale)
            GL.vertex(c0x * 0.98_f32, s0y * 0.98_f32, 0.0_f32)
            GL.vertex(c1x * 0.98_f32, s1y * 0.98_f32, 0.0_f32)
            GL.vertex(c1x * 1.62_f32, s1y * 1.62_f32, 0.0_f32)
            GL.vertex(c0x * 1.62_f32, s0y * 1.62_f32, 0.0_f32)
            i += 1
          end
        end

        # Gold-leaded gothic tracery rim (`GL::LINE_LOOP`)
        GL.line_loop do
          GL.color(246, 208, 108, 220)
          i = 0
          while i < Config::ROSE_PETALS
            GL.vertex(world.rose_cos[i] * 1.64_f32, world.rose_sin[i] * 1.64_f32, 0.02_f32)
            i += 1
          end
        end
      end

      # 2. Hovering 3D Twisted Iridescent Möbius Crystal Ribbon above Altar (`y = 1.48, z = -0.55`)
      GL.matrix do
        GL.translate(0.0_f32, 1.48_f32, -0.55_f32)
        GL.rotate(world.mobius_deg, 0.18_f32, 1.0_f32, 0.12_f32)
        GL.rotate(24.0_f32, 1.0_f32, 0.0_f32, 0.0_f32)

        maj_r = 0.86_f32
        half_w = 0.24_f32
        GL.triangle_strip do
          j = 0
          while j <= Config::MOBIUS_SEGMENTS
            cu = world.mob_cos[j]
            su = world.mob_sin[j]
            ch = world.mob_half_cos[j]
            sh = world.mob_half_sin[j]

            r_hi = maj_r + half_w * ch
            r_lo = maj_r - half_w * ch
            y_hi = half_w * sh
            y_lo = -half_w * sh

            pi = j % Config::ROSE_PETALS
            GL.color(world.petal_r[pi], world.petal_g[pi], world.petal_b[pi], a_scale)
            GL.vertex(r_hi * cu, y_hi, r_hi * su)
            GL.color(world.petal_b[pi], world.petal_r[pi], world.petal_g[pi], a_scale)
            GL.vertex(r_lo * cu, y_lo, r_lo * su)
            j += 1
          end
        end
      end
    end

    private def draw_floor_caustic_mandala(world : CathedralWorld)
      GL.bind_texture(world.textures.tex_caustic)
      if world.light_theme == 2
        GL.blend_mode(BlendMode::Subtractive)
      else
        GL.blend_mode(BlendMode::Additive)
      end
      GL.depth_mask(false)

      GL.matrix do
        GL.translate(0.0_f32, 0.018_f32, -0.55_f32)
        GL.rotate(-world.rose_deg * 0.8_f32, 0.0_f32, 1.0_f32, 0.0_f32)
        GL.quads do
          GL.color(255, 196, 92, 196)
          GL.tex_coord(0.0_f32, 0.0_f32); GL.vertex(-1.85_f32, 0.0_f32, -1.85_f32)
          GL.color(92, 208, 255, 196)
          GL.tex_coord(1.0_f32, 0.0_f32); GL.vertex(1.85_f32, 0.0_f32, -1.85_f32)
          GL.color(255, 92, 168, 196)
          GL.tex_coord(1.0_f32, 1.0_f32); GL.vertex(1.85_f32, 0.0_f32, 1.85_f32)
          GL.color(92, 245, 176, 196)
          GL.tex_coord(0.0_f32, 1.0_f32); GL.vertex(-1.85_f32, 0.0_f32, 1.85_f32)
        end
      end
      GL.unbind_texture
    end

    private def draw_volumetric_godrays(world : CathedralWorld, reflected : Bool)
      GL.unbind_texture
      if world.light_theme == 2
        GL.blend_mode(BlendMode::Subtractive)
      elsif world.light_theme == 1
        GL.blend_mode(BlendMode::PureAdd, reflected ? 42 : 68)
      else
        GL.blend_mode(BlendMode::Additive)
      end
      GL.depth_mask(false)

      top_a = reflected ? 68 : 112
      bot_a = 10

      # 5 Volumetric Coloured Light Shafts streaming from the Rose Window (`z = -3.38`) onto the Nave Floor
      b = 0
      while b < 5
        ang_rad = (world.rose_deg * 0.0174533_f32) + (b.to_f32 * 1.256637_f32)
        sx = Math.cos(ang_rad) * 1.15_f32
        sy = 2.15_f32 + Math.sin(ang_rad) * 1.05_f32
        ex = sx * 1.45_f32
        ez = -0.75_f32 + (b - 2).to_f32 * 0.55_f32
        pi = (b * 3) % Config::ROSE_PETALS
        cr = world.petal_r[pi]
        cg = world.petal_g[pi]
        cb = world.petal_b[pi]

        GL.quads do
          GL.color(cr, cg, cb, top_a)
          GL.vertex(sx - 0.24_f32, sy, -3.36_f32)
          GL.vertex(sx + 0.24_f32, sy, -3.36_f32)
          GL.color(cr, cg, cb, bot_a)
          GL.vertex(ex + 0.62_f32, 0.03_f32, ez)
          GL.vertex(ex - 0.62_f32, 0.03_f32, ez)
        end
        b += 1
      end

      # Sparkling 3D Dust Motes inside the sunbeams (`GL::POINTS`)
      if !reflected
        GL.point_size(3)
        GL.points do
          i = 0
          while i < Config::MOTE_COUNT
            pi = i % Config::ROSE_PETALS
            GL.color(world.petal_r[pi], world.petal_g[pi], world.petal_b[pi], 210)
            GL.vertex(world.mote_x[i], world.mote_y[i], world.mote_z[i])
            i += 1
          end
        end
      end
    end

    private def draw_hud(world : CathedralWorld)
      Citrine.draw_rectangle(10, 8, 620, 44, HUD_BORDER)
      Citrine.draw_rectangle(12, 10, 616, 40, HUD_BG)
      Citrine.draw_text("11 // 3D GL CRYSTAL CATHEDRAL: PLANAR MIRROR & GOD-RAYS", 20, 14, 10, LBL_GOLD)
      Citrine.draw_text("FPS #{world.clock.fps}  EE #{world.clock.ee_load_pct}%", 502, 14, 10, Color::Green)
      Citrine.draw_text("#{world.theme_name} | FLOOR: #{world.floor_mode_name}", 20, 32, 9, Color::Cyan)

      Citrine.draw_rectangle(10, 414, 620, 26, HUD_BORDER)
      Citrine.draw_rectangle(12, 416, 616, 22, HUD_BG)
      mir_txt = world.show_mirror ? "ON" : "OFF"
      ray_txt = world.show_godrays ? "ON" : "OFF"
      Citrine.draw_text("MIRROR:#{mir_txt}  RAYS:#{ray_txt}  [TRI]Theme [O]Floor [SQ]GodRays [X]3DMirror [DPAD]Look", 18, 422, 9, LBL_MUTED)
    end
  end
end
