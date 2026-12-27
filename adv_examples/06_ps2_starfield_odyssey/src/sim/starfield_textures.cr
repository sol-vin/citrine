# Procedural PS2 GS VRAM Celestial Texture Generator for 3D Starfield Odyssey
# Uploads 5 bilinear-filtered 64x64 PSMCT32 textures directly into GS VRAM:
# 1. `tex_gas_giant`   : Banded Jovian/Saturnian storm belts + Great Amber Vortex
# 2. `tex_terrestrial` : Deep oceans, continents, polar ice caps, & cloud swirls
# 3. `tex_lava`        : Volcanic obsidian crust with glowing magma & cyan rifts
# 4. `tex_rings`       : Concentric Saturnian ice/gold ring bands with Cassini gap alpha
# 5. `tex_nebula`      : Soft radial plasma glow sprite for volumetric nebulae & comet ions

require "citrine"

module StarfieldSim
  class StarfieldTextures
    TEX_DIM = 64

    getter tex_gas_giant : UInt32
    getter tex_terrestrial : UInt32
    getter tex_lava : UInt32
    getter tex_rings : UInt32
    getter tex_nebula : UInt32

    @freed : Bool

    def initialize
      @freed = false
      buf = Pointer(UInt32).malloc(TEX_DIM * TEX_DIM, 0_u32)

      build_gas_giant(buf)
      @tex_gas_giant = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 1)

      build_terrestrial(buf)
      @tex_terrestrial = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 1)

      build_lava_world(buf)
      @tex_lava = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 1)

      build_planetary_rings(buf)
      @tex_rings = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 1)

      build_nebula_glow(buf)
      @tex_nebula = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 1)

      buf.free
    end

    def planet_tex(kind : Int32) : UInt32
      if kind == 0
        @tex_gas_giant
      elsif kind == 1
        @tex_terrestrial
      else
        @tex_lava
      end
    end

    private def pack_rgba(r : Int32, g : Int32, b : Int32, a_ps2 : Int32 = 0x80) : UInt32
      cr = r < 0 ? 0 : (r > 255 ? 255 : r)
      cg = g < 0 ? 0 : (g > 255 ? 255 : g)
      cb = b < 0 ? 0 : (b > 255 ? 255 : b)
      ca = a_ps2 < 0 ? 0 : (a_ps2 > 0x80 ? 0x80 : a_ps2)
      (ca.to_u32 << 24) | (cb.to_u32 << 16) | (cg.to_u32 << 8) | cr.to_u32
    end

    private def hash2d(x : Int32, y : Int32) : Int32
      wx = x & 63
      wy = y & 63
      h = (wx * 374761393 + wy * 668265263) & 0x7FFFFFFF
      h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF
      (h ^ (h >> 16)) & 0xFF
    end

    private def smooth_noise(fx : Float32, fy : Float32) : Float32
      ix = fx.to_i32
      iy = fy.to_i32
      tx = fx - ix.to_f32
      ty = fy - iy.to_f32
      sx = tx * tx * (3.0_f32 - 2.0_f32 * tx)
      sy = ty * ty * (3.0_f32 - 2.0_f32 * ty)

      n00 = hash2d(ix, iy).to_f32 / 255.0_f32
      n10 = hash2d(ix + 1, iy).to_f32 / 255.0_f32
      n01 = hash2d(ix, iy + 1).to_f32 / 255.0_f32
      n11 = hash2d(ix + 1, iy + 1).to_f32 / 255.0_f32

      nx0 = n00 + (n10 - n00) * sx
      nx1 = n01 + (n11 - n01) * sx
      nx0 + (nx1 - nx0) * sy
    end

    private def fbm(x : Int32, y : Int32) : Float32
      fx = x.to_f32 * 0.125_f32
      fy = y.to_f32 * 0.125_f32
      v = smooth_noise(fx, fy) * 0.55_f32 +
          smooth_noise(fx * 2.0_f32, fy * 2.0_f32) * 0.30_f32 +
          smooth_noise(fx * 4.0_f32, fy * 4.0_f32) * 0.15_f32
      v
    end

    # 1. Jovian / Saturnian Banded Gas Giant with Turbulent Eddies & Great Storm Eye
    private def build_gas_giant(buf : Pointer(UInt32))
      y = 0
      while y < 64
        lat = y.to_f32 / 63.0_f32
        x = 0
        while x < 64
          turb = fbm(x, y)
          wave = Math.sin(x.to_f32 * 0.19635_f32 + turb * 3.5_f32) * 0.035_f32
          band = Math.sin((lat + wave) * 21.0_f32)
          fine = Math.cos((lat * 44.0_f32) + turb * 4.0_f32)

          r = (196.0_f32 + band * 42.0_f32 + fine * 14.0_f32).to_i32
          g = (144.0_f32 + band * 38.0_f32 + fine * 18.0_f32).to_i32
          b = (96.0_f32 - band * 22.0_f32 + fine * 24.0_f32).to_i32

          # Great Crimson-Amber Storm Oval around (x=38, y=38)
          dx = (x - 38).to_f32 * 0.72_f32
          dy = (y - 38).to_f32 * 1.35_f32
          d2 = dx * dx + dy * dy
          if d2 < 64.0_f32
            swirl = (1.0_f32 - d2 / 64.0_f32)
            ring = Math.sin(Math.sqrt(d2) * 1.4_f32) * 18.0_f32
            r = (r.to_f32 * (1.0_f32 - swirl) + (238.0_f32 + ring) * swirl).to_i32
            g = (g.to_f32 * (1.0_f32 - swirl) + (102.0_f32 + ring) * swirl).to_i32
            b = (b.to_f32 * (1.0_f32 - swirl) + 58.0_f32 * swirl).to_i32
          end

          buf[y * 64 + x] = pack_rgba(r, g, b, 0x80)
          x += 1
        end
        y += 1
      end
    end

    # 2. Terrestrial Ocean, Continent, Polar Ice Cap & Cloud Swirl World
    private def build_terrestrial(buf : Pointer(UInt32))
      y = 0
      while y < 64
        pole_dist = (y - 32).abs
        x = 0
        while x < 64
          elev = fbm(x + 11, y + 7)
          cloud = fbm(x * 2 + 29, y + 19)

          if pole_dist >= 27 || (pole_dist >= 24 && elev > 0.44_f32)
            # Polar ice cap
            r = 228; g = 238; b = 250
          elsif elev < 0.49_f32
            # Deep & coastal ocean
            depth = elev / 0.49_f32
            r = (16.0_f32 + depth * 28.0_f32).to_i32
            g = (58.0_f32 + depth * 88.0_f32).to_i32
            b = (138.0_f32 + depth * 92.0_f32).to_i32
          elsif elev < 0.64_f32
            # Emerald lowlands & forests
            t = (elev - 0.49_f32) / 0.15_f32
            r = (44.0_f32 + t * 56.0_f32).to_i32
            g = (138.0_f32 + t * 32.0_f32).to_i32
            b = (56.0_f32 - t * 14.0_f32).to_i32
          else
            # Ochre highlands & snow peaks
            t = (elev - 0.64_f32) / 0.36_f32
            r = (142.0_f32 + t * 88.0_f32).to_i32
            g = (122.0_f32 + t * 94.0_f32).to_i32
            b = (86.0_f32 + t * 124.0_f32).to_i32
          end

          # Wispy atmospheric cloud deck
          if cloud > 0.58_f32
            cw = (cloud - 0.58_f32) * 2.1_f32
            cw = 0.82_f32 if cw > 0.82_f32
            r = (r.to_f32 + (246.0_f32 - r.to_f32) * cw).to_i32
            g = (g.to_f32 + (250.0_f32 - g.to_f32) * cw).to_i32
            b = (b.to_f32 + (255.0_f32 - b.to_f32) * cw).to_i32
          end

          buf[y * 64 + x] = pack_rgba(r, g, b, 0x80)
          x += 1
        end
        y += 1
      end
    end

    # 3. Exotic Volcanic / Magma-Fissure Exoplanet
    private def build_lava_world(buf : Pointer(UInt32))
      y = 0
      while y < 64
        x = 0
        while x < 64
          n1 = fbm(x + 3, y + 41)
          n2 = fbm(x * 2 + 17, y * 2 + 5)
          ridge = (n1 - 0.5_f32).abs * 2.0_f32

          if ridge < 0.14_f32
            # White-hot / orange magma fissure vein
            heat = 1.0_f32 - (ridge / 0.14_f32)
            r = 255
            g = (110.0_f32 + heat * 135.0_f32).to_i32
            b = (24.0_f32 + heat * 96.0_f32).to_i32
          else
            # Basalt & obsidian crust with purple/crimson metallic sheen
            c = (34.0_f32 + n2 * 64.0_f32).to_i32
            r = c + 24
            g = c - 4
            b = c + 18
          end

          buf[y * 64 + x] = pack_rgba(r, g, b, 0x80)
          x += 1
        end
        y += 1
      end
    end

    # 4. Saturnian Concentric Ring System (U = radial distance 0..1 across ring width)
    private def build_planetary_rings(buf : Pointer(UInt32))
      y = 0
      while y < 64
        x = 0
        while x < 64
          # u = x / 63.0 maps inner ring edge (x=0) to outer ring edge (x=63)
          u = x.to_f32 / 63.0_f32
          ripple = Math.sin(u * 52.0_f32) * 0.5_f32 + 0.5_f32
          fine = Math.cos(u * 128.0_f32) * 0.5_f32 + 0.5_f32

          # Inner fade, outer fade, and iconic Cassini Division gap around u in [0.58..0.67]
          edge_fade = 1.0_f32
          edge_fade = u / 0.10_f32 if u < 0.10_f32
          edge_fade = (1.0_f32 - u) / 0.10_f32 if u > 0.90_f32
          cassini = (u > 0.57_f32 && u < 0.67_f32) ? 0.12_f32 : 1.0_f32

          density = (0.38_f32 + ripple * 0.42_f32 + fine * 0.20_f32) * edge_fade * cassini
          alpha = (density * 116.0_f32).to_i32
          if alpha < 8
            buf[y * 64 + x] = 0_u32
          else
            r = (212.0_f32 + ripple * 36.0_f32).to_i32
            g = (192.0_f32 + fine * 34.0_f32).to_i32
            b = (156.0_f32 + (1.0_f32 - u) * 58.0_f32).to_i32
            buf[y * 64 + x] = pack_rgba(r, g, b, alpha)
          end
          x += 1
        end
        y += 1
      end
    end

    # 5. Soft Radial Volumetric Plasma Glow (used for 3D Nebulae & Comet Ion Tails)
    private def build_nebula_glow(buf : Pointer(UInt32))
      y = 0
      while y < 64
        dy = (y.to_f32 - 31.5_f32) / 31.5_f32
        x = 0
        while x < 64
          dx = (x.to_f32 - 31.5_f32) / 31.5_f32
          r2 = dx * dx + dy * dy
          if r2 >= 1.0_f32
            buf[y * 64 + x] = 0_u32
          else
            falloff = (1.0_f32 - r2)
            falloff = falloff * falloff
            wisp = 0.72_f32 + fbm(x, y) * 0.45_f32
            v = falloff * wisp
            v = 1.0_f32 if v > 1.0_f32
            c = (48.0_f32 + v * 207.0_f32).to_i32
            a = (v * 112.0_f32).to_i32
            buf[y * 64 + x] = a < 4 ? 0_u32 : pack_rgba(c, c, c, a)
          end
          x += 1
        end
        y += 1
      end
    end

    def free
      return if @freed
      @freed = true
      Citrine.unload_texture(@tex_gas_giant) if @tex_gas_giant > 0_u32
      Citrine.unload_texture(@tex_terrestrial) if @tex_terrestrial > 0_u32
      Citrine.unload_texture(@tex_lava) if @tex_lava > 0_u32
      Citrine.unload_texture(@tex_rings) if @tex_rings > 0_u32
      Citrine.unload_texture(@tex_nebula) if @tex_nebula > 0_u32
    end
  end
end
