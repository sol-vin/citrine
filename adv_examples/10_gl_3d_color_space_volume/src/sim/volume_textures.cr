# Procedural PS2 GS VRAM Volumetric Density Textures for 3D Tomographic Volume Slicing
# Uploads two 64x64 PSMCT32 textures with smooth PS2 `0x00..0x80` alpha radial density fields,
# freeing temporary EE staging memory immediately after GS upload.

require "citrine"

module ColorSpaceVolume
  class VolumeTextures
    TEX_DIM = 64

    getter tex_nebula : UInt32
    getter tex_filaments : UInt32

    @freed : Bool

    def initialize
      @freed = false
      buf = Pointer(UInt32).malloc(TEX_DIM * TEX_DIM, 0_u32)

      build_nebula_density(buf)
      @tex_nebula = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      build_ring_filaments(buf)
      @tex_filaments = Citrine.upload_texture_raw(TEX_DIM, TEX_DIM, 0, buf, Pointer(UInt32).null, 0)

      buf.free
    end

    private def pack_rgba(r : Int32, g : Int32, b : Int32, a_ps2 : Int32) : UInt32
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

    # Multi-lobe radial plasma cloud density slice
    private def build_nebula_density(buf : Pointer(UInt32))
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
            falloff = 1.0_f32 - r2
            falloff2 = falloff * falloff
            ang = Math.atan2(fy, fx)
            rad = Math.sqrt(r2)
            lobe = 0.68_f32 + 0.32_f32 * Math.sin(ang * 3.0_f32 + rad * 5.2_f32)
            n = (hash2d(x, y) & 31).to_f32 * 0.008_f32
            dens = falloff2 * (lobe + n)
            dens = 1.0_f32 if dens > 1.0_f32

            # White-hot core transitioning to soft luminous shell (modulated by 3D vertex color!)
            lum = (145.0_f32 + dens * 110.0_f32).to_i32
            alpha = (dens * 108.0_f32).to_i32
            buf[y * 64 + x] = pack_rgba(lum, lum, lum, alpha)
          end
          x += 1
        end
        y += 1
      end
    end

    # Concentric swirling vortex filament density slice
    private def build_ring_filaments(buf : Pointer(UInt32))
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
            spiral = 0.5_f32 + 0.5_f32 * Math.cos(rad * 14.0_f32 - ang * 2.0_f32)
            env = (1.0_f32 - r2) * (0.35_f32 + 0.65_f32 * spiral)
            lum = (155.0_f32 + spiral * 100.0_f32).to_i32
            alpha = (env * 96.0_f32).to_i32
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
      Citrine.unload_texture(@tex_nebula) if @tex_nebula > 0_u32
      Citrine.unload_texture(@tex_filaments) if @tex_filaments > 0_u32
    end
  end
end
