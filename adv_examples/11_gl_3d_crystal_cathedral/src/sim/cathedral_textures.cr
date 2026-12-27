# Procedural PS2 GS VRAM Textures for 3D Crystal Cathedral
# 1. `tex_marble`: Checkered obsidian & veined quartz sanctuary mirror floor tile (64x64 PSMCT32)
# 2. `tex_caustic`: Stained-glass rose mandala caustic projection (64x64 PSMCT32)

require "citrine"

module CrystalCathedral
  class CathedralTextures
    TEX_DIM = 64

    getter tex_marble : UInt32
    getter tex_caustic : UInt32

    @freed : Bool

    def initialize
      @freed = false
      buf = Pointer(UInt32).malloc(TEX_DIM * TEX_DIM, 0_u32)

      build_marble_floor(buf)
      @tex_marble = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_rose_caustic(buf)
      @tex_caustic = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      buf.free
    end

    private def pack_rgba(r : Int32, g : Int32, b : Int32, a_ps2 : Int32 = 0x80) : UInt32
      cr = r < 0 ? 0 : (r > 255 ? 255 : r)
      cg = g < 0 ? 0 : (g > 255 ? 255 : g)
      cb = b < 0 ? 0 : (b > 255 ? 255 : b)
      ca = a_ps2 < 0 ? 0 : (a_ps2 > 0x80 ? 0x80 : a_ps2)
      (ca.to_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
    end

    private def hash2d(x : Int32, y : Int32) : Int32
      h = (x * 374761393 + y * 668265263) & 0x7FFFFFFF
      h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF
      (h ^ (h >> 16)) & 0xFF
    end

    private def build_marble_floor(buf : Pointer(UInt32))
      y = 0
      while y < 64
        ty = y // 32
        ly = y & 31
        x = 0
        while x < 64
          tx = x // 32
          lx = x & 31
          checker = ((tx + ty) & 1) == 0
          vein = (Math.sin((x.to_f32 * 0.21_f32) + Math.sin(y.to_f32 * 0.17_f32) * 2.2_f32) * 18.0_f32).to_i32
          n = (hash2d(x, y) & 15) - 8

          if lx == 0 || ly == 0 || lx == 31 || ly == 31
            # Gold-inlaid tile grout seam
            buf[y * 64 + x] = pack_rgba(142, 126, 84, 0x80)
          elsif checker
            # Dark sapphire-obsidian tile (more transparent so reflection shines through!)
            r = 34 + vein + n
            g = 44 + vein + n
            b = 70 + vein + n
            buf[y * 64 + x] = pack_rgba(r, g, b, 0x64)
          else
            # Pearl-slate marble tile
            r = 86 + vein + n
            g = 98 + vein + n
            b = 126 + vein + n
            buf[y * 64 + x] = pack_rgba(r, g, b, 0x74)
          end
          x += 1
        end
        y += 1
      end
    end

    private def build_rose_caustic(buf : Pointer(UInt32))
      y = 0
      while y < 64
        fy = (y.to_f32 - 31.5_f32) / 31.5_f32
        x = 0
        while x < 64
          fx = (x.to_f32 - 31.5_f32) / 31.5_f32
          r2 = fx * fx + fy * fy
          if r2 >= 1.0_f32
            buf[y * 64 + x] = 0_u32
          else
            rad = Math.sqrt(r2)
            ang = Math.atan2(fy, fx)
            petals = 0.5_f32 + 0.5_f32 * Math.cos(ang * 8.0_f32)
            ring = 0.5_f32 + 0.5_f32 * Math.cos(rad * 12.5_f32)
            env = (1.0_f32 - r2) * (0.35_f32 + 0.65_f32 * petals * ring)
            lum = (140.0_f32 + 115.0_f32 * petals).to_i32
            alpha = (env * 110.0_f32).to_i32
            buf[y * 64 + x] = pack_rgba(lum, lum, lum, alpha)
          end
          x += 1
        end
        y += 1
      end
    end

    def free
      return if @freed
      @freed = true
      Citrine.unload_texture(@tex_marble) if @tex_marble > 0_u32
      Citrine.unload_texture(@tex_caustic) if @tex_caustic > 0_u32
    end
  end
end
