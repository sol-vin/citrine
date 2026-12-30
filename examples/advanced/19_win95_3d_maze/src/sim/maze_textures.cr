# Procedural PS2 GS VRAM Texture Generator for Classic Windows 95 "3D Maze"
# Uploads 6 crisp 64x64 PSMCT32 textures directly to GS VRAM (`TBP 8960+`) and
# immediately frees the temporary staging buffer so EE heap usage stays minimal.

require "citrine"

module Maze3DSim
  class MazeTextures
    TEX_DIM = 64

    getter tex_brick : UInt32
    getter tex_wood : UInt32
    getter tex_ceiling : UInt32
    getter tex_panel : UInt32
    getter tex_start : UInt32
    getter tex_smiley : UInt32
    getter tex_rat : UInt32

    @freed : Bool

    def initialize
      @freed = false
      buf = Pointer(UInt32).malloc(TEX_DIM * TEX_DIM, 0_u32)

      build_brick(buf)
      @tex_brick = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_wood(buf)
      @tex_wood = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_ceiling(buf)
      @tex_ceiling = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_art_panel(buf)
      @tex_panel = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_start_sign(buf)
      @tex_start = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_smiley(buf)
      @tex_smiley = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_rat(buf)
      @tex_rat = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      buf.free
    end

    private def pack_rgba(r : Int32, g : Int32, b : Int32, a_ps2 : Int32 = 0x80) : UInt32
      cr = r < 0 ? 0 : (r > 255 ? 255 : r)
      cg = g < 0 ? 0 : (g > 255 ? 255 : g)
      cb = b < 0 ? 0 : (b > 255 ? 255 : b)
      (a_ps2.to_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
    end

    private def hash2d(x : Int32, y : Int32) : Int32
      h = (x * 374761393 + y * 668265263) & 0x7FFFFFFF
      h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF
      (h ^ (h >> 16)) & 0xFF
    end

    # Classic Windows 95 Red-Brick & Gray-Mortar texture (4 brick courses per 64px tile)
    private def build_brick(buf : Pointer(UInt32))
      y = 0
      while y < 64
        row = y // 16
        ry = y & 15
        stagger = (row & 1) == 1 ? 16 : 0
        x = 0
        while x < 64
          rx = (x + stagger) & 31
          n = (hash2d(x, y) & 31) - 16
          b_hash = (hash2d((x + stagger) // 32, row) & 23) - 11
          if ry <= 1 || rx <= 1
            # Mortar groove
            m = 166 + (n // 2)
            buf[y * 64 + x] = pack_rgba(m + 4, m + 2, m - 4)
          else
            # Brick face with bevel highlight along top/left & shadow along bottom/right
            bev = (ry == 2 || rx == 2) ? 24 : ((ry == 15 || rx == 31) ? -26 : 0)
            r = 168 + b_hash + bev + n
            g = 56 + (b_hash // 2) + (bev // 2) + (n // 2)
            b = 44 + (bev // 3) + (n // 3)
            buf[y * 64 + x] = pack_rgba(r, g, b)
          end
          x += 1
        end
        y += 1
      end
    end

    # Classic Windows 95 Golden-Oak Wood Plank Floor
    private def build_wood(buf : Pointer(UInt32))
      y = 0
      while y < 64
        x = 0
        while x < 64
          plank = x // 16
          px = x & 15
          butt_y = (plank * 23 + 11) & 63
          n = (hash2d(x, y // 4) & 15) - 8
          grain = (((y + plank * 17) * 3 + (hash2d(plank, y // 2) & 7)) & 15) - 8
          if px == 0 || y == butt_y
            buf[y * 64 + x] = pack_rgba(78, 50, 26)
          else
            tone = (plank & 1) == 0 ? 0 : -12
            r = 176 + tone + grain + n
            g = 122 + tone + (grain * 2 // 3) + (n // 2)
            b = 66 + (tone // 2) + (grain // 2)
            buf[y * 64 + x] = pack_rgba(r, g, b)
          end
          x += 1
        end
        y += 1
      end
    end

    # Classic Mineral / Acoustic Stone Tile Ceiling
    private def build_ceiling(buf : Pointer(UInt32))
      y = 0
      while y < 64
        ty = y & 31
        x = 0
        while x < 64
          tx = x & 31
          n = (hash2d(x, y) & 31) - 16
          speck = (hash2d(x * 3, y * 3) & 15) == 0 ? -34 : 0
          if tx == 0 || ty == 0
            buf[y * 64 + x] = pack_rgba(92, 96, 104)
          else
            v = 178 + (n // 2) + speck
            buf[y * 64 + x] = pack_rgba(v, v + 2, v + 6)
          end
          x += 1
        end
        y += 1
      end
    end

    # Framed Citrine PS2 / OpenGL Fractal Emblem Wall Art Panel
    private def build_art_panel(buf : Pointer(UInt32))
      y = 0
      while y < 64
        x = 0
        while x < 64
          if x < 5 || x >= 59 || y < 5 || y >= 59
            # Gold picture frame border
            bev = (x < 3 || y < 3) ? 28 : -20
            buf[y * 64 + x] = pack_rgba(208 + bev, 162 + bev, 46)
          else
            # Julia/Plasma jewel fractal canvas inside frame
            fx = (x - 32).to_f32 * 0.055_f32
            fy = (y - 32).to_f32 * 0.055_f32
            zx = fx; zy = fy
            iter = 0
            while iter < 14
              xx = zx * zx - zy * zy - 0.72_f32
              yy = 2.0_f32 * zx * zy + 0.27_f32
              zx = xx; zy = yy
              break if (zx * zx + zy * zy) > 4.0_f32
              iter += 1
            end
            r = 24 + iter * 15
            g = 40 + ((iter * 23) & 180)
            b = 90 + iter * 11
            buf[y * 64 + x] = pack_rgba(r, g, b)
          end
          x += 1
        end
        y += 1
      end
    end

    # Cutout Floating "START" Sign Billboard (PS2 alpha = 0 outside sign)
    private def build_start_sign(buf : Pointer(UInt32))
      y = 0
      while y < 64
        x = 0
        while x < 64
          if y < 14 || y >= 50 || x < 4 || x >= 60
            buf[y * 64 + x] = 0_u32
          elsif y < 17 || y >= 47 || x < 7 || x >= 57
            buf[y * 64 + x] = pack_rgba(235, 240, 250, 0x80)
          else
            # Emerald start badge with crisp chevron arrow
            dx = x - 32
            dy = (y - 32).abs
            arrow = (dx >= -12 && dx <= 12) && ((dx + 12) // 2 >= dy)
            if arrow
              buf[y * 64 + x] = pack_rgba(252, 224, 64, 0x80)
            else
              buf[y * 64 + x] = pack_rgba(24, 138, 86, 0x80)
            end
          end
          x += 1
        end
        y += 1
      end
    end

    # Iconic Windows 95 3D Maze Yellow Smiley Exit Billboard (PS2 alpha = 0 outside disc)
    private def build_smiley(buf : Pointer(UInt32))
      y = 0
      while y < 64
        dy = y - 32
        x = 0
        while x < 64
          dx = x - 32
          r2 = dx * dx + dy * dy
          if r2 > 28 * 28
            buf[y * 64 + x] = 0_u32
          elsif r2 >= 25 * 25
            buf[y * 64 + x] = pack_rgba(24, 20, 12, 0x80)
          else
            # Eyes
            le = (dx + 9) * (dx + 9) + (dy + 7) * (dy + 7) <= 13
            re = (dx - 9) * (dx - 9) + (dy + 7) * (dy + 7) <= 13
            # Classic broad smile arc
            mr2 = dx * dx + (dy - 2) * (dy - 2)
            smile = dy >= 5 && mr2 >= 13 * 13 && mr2 <= 17 * 17
            if le || re || smile
              buf[y * 64 + x] = pack_rgba(20, 18, 14, 0x80)
            else
              shade = 250 - (r2 // 22)
              buf[y * 64 + x] = pack_rgba(shade, shade - 22, 28, 0x80)
            end
          end
          x += 1
        end
        y += 1
      end
    end

    # Iconic Windows 95 Gray Maze Rat Cutout Billboard Sprite
    private def build_rat(buf : Pointer(UInt32))
      y = 0
      while y < 64
        x = 0
        while x < 64
          # Side-profile scurrying rat facing right (y=42..58 paws/floor, body oval, head, pink ear, tail)
          bx = x - 30; by = y - 42
          body = (bx * bx * 100) // (16 * 16) + (by * by * 100) // (10 * 10) <= 100
          hx = x - 46; hy = y - 40
          head = (hx * hx * 100) // (10 * 10) + (hy * hy * 100) // (7 * 7) <= 100
          ex = x - 42; ey = y - 31
          ear = (ex * ex + ey * ey) <= 22
          eye = ((x - 49) * (x - 49) + (y - 38) * (y - 38)) <= 4
          nose = ((x - 56) * (x - 56) + (y - 41) * (y - 41)) <= 5
          paws = (y >= 50 && y <= 56) && ((x >= 21 && x <= 25) || (x >= 37 && x <= 41))
          tail_y = 44 - ((16 - x) // 3)
          tail = x >= 4 && x <= 16 && (y - tail_y).abs <= 1

          if nose
            buf[y * 64 + x] = pack_rgba(240, 130, 145, 0x80)
          elsif eye
            buf[y * 64 + x] = pack_rgba(245, 40, 48, 0x80)
          elsif ear
            inner = (ex * ex + ey * ey) <= 10
            buf[y * 64 + x] = inner ? pack_rgba(226, 138, 152, 0x80) : pack_rgba(128, 132, 140, 0x80)
          elsif head || body || paws
            fur = 132 + ((hash2d(x, y) & 23) - 11) - ((y - 34) * 2)
            buf[y * 64 + x] = pack_rgba(fur, fur + 2, fur + 8, 0x80)
          elsif tail
            buf[y * 64 + x] = pack_rgba(214, 142, 152, 0x80)
          else
            buf[y * 64 + x] = 0_u32
          end
          x += 1
        end
        y += 1
      end
    end

    def free
      return if @freed
      @freed = true
      Citrine.unload_texture(@tex_brick) if @tex_brick > 0_u32
      Citrine.unload_texture(@tex_wood) if @tex_wood > 0_u32
      Citrine.unload_texture(@tex_ceiling) if @tex_ceiling > 0_u32
      Citrine.unload_texture(@tex_panel) if @tex_panel > 0_u32
      Citrine.unload_texture(@tex_start) if @tex_start > 0_u32
      Citrine.unload_texture(@tex_smiley) if @tex_smiley > 0_u32
      Citrine.unload_texture(@tex_rat) if @tex_rat > 0_u32
    end
  end
end
