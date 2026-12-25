# Citrine Virtual File System (`VFS`) & Scoped Asset Manager (`Assets`)
# Modular engine abstraction - require "citrine/assets"

require "../citrine"
require "./draw3d"
require "./audio"
require "./video"

module Citrine
  # Laser-head-aware PlayStation 2 Virtual File System (`DISC.TOC` + `.PAK` + HDD FAT32 Cache).
  # Compiler intrinsics in `peripheral_call_compiler.cr` lower `VFS.*` directly to `Citrine_VfsControl`
  # and `Citrine_CdvdReadSectors` on Emotion Engine hardware.
  module VFS
    def self.resolve_lba(path : String) : Int32
      Citrine.vfs_control(0, path, 0)
    end

    def self.last_optical_lba : Int32
      Citrine.vfs_control(1, "", 0)
    end

    def self.last_optical_lba=(lba : Int32) : Int32
      Citrine.vfs_control(2, "", lba)
    end

    def self.set_last_optical_lba(lba : Int32) : Int32
      Citrine.vfs_control(2, "", lba)
    end

    def self.set_active_zone(zone_id : Int32) : Int32
      Citrine.vfs_control(3, "", zone_id)
    end

    def self.active_zone=(zone_id : Int32) : Int32
      Citrine.vfs_control(3, "", zone_id)
    end

    def self.active_zone : Int32
      Citrine.vfs_control(4, "", 0)
    end

    def self.hdd_cache_enabled=(enabled : Bool) : Bool
      Citrine.vfs_control(5, "", enabled ? 1 : 0) != 0
    end

    def self.hdd_cache_enabled? : Bool
      Citrine.vfs_control(6, "", 0) != 0
    end

    def self.clear_hdd_cache! : Bool
      Citrine.vfs_control(7, "", 0) != 0
    end

    def self.last_resolved_size : Int32
      Citrine.vfs_control(8, "", 0)
    end

    def self.install_to_hdd(path : String) : Bool
      Citrine.vfs_control(9, path, 0) != 0
    end

    def self.read_sectors(lba : Int32, count : Int32, dest : Bytes) : Int32
      Citrine.cdvd_read_sectors(lba, count, dest.to_unsafe)
    end
  end

  # Scoped runtime asset cache managing GS VRAM textures, 3D models, bitmap fonts, and SPU2 SFX
  # with zone-aware unloading (`:global`, `:level_1`, `:downtown`, etc.).
  module Assets
    @@textures = Hash(String, Texture).new
    @@tex_scopes = Hash(String, Symbol).new

    @@models = Hash(String, Model).new
    @@model_scopes = Hash(String, Symbol).new

    @@fonts = Hash(String, Font).new
    @@font_scopes = Hash(String, Symbol).new

    @@sounds = Hash(String, Audio::Sound).new
    @@sound_scopes = Hash(String, Symbol).new

    # Positions the VFS optical head hint at the start of `zone_id` (`Citrine.zone_id(:downtown)`),
    # ensuring GTA-style replicated assets immediately resolve to the replica inside that zone's `.PAK`.
    def self.enter_zone(zone_id : Int32) : Int32
      VFS.set_active_zone(zone_id)
    end

    def self.texture(path : String, scope : Symbol = :global) : Texture
      if @@textures.has_key?(path)
        return @@textures[path]
      end
      tex = Texture.load(path)
      @@textures[path] = tex
      @@tex_scopes[path] = scope
      tex
    end

    def self.model(path : String, scope : Symbol = :global) : Model
      if @@models.has_key?(path)
        return @@models[path]
      end
      mdl = Citrine.load_model(path)
      @@models[path] = mdl
      @@model_scopes[path] = scope
      mdl
    end

    def self.font(path : String, scope : Symbol = :global) : Font
      if @@fonts.has_key?(path)
        return @@fonts[path]
      end
      fnt = Font.load(path)
      @@fonts[path] = fnt
      @@font_scopes[path] = scope
      fnt
    end

    def self.sound(path : String, scope : Symbol = :global) : Audio::Sound
      if @@sounds.has_key?(path)
        return @@sounds[path]
      end
      snd = Audio::Sound.load(path)
      @@sounds[path] = snd
      @@sound_scopes[path] = scope
      snd
    end

    # Unloads all GS VRAM / SPU2 / EE RAM assets tagged with `scope` and returns the count freed.
    def self.unload_scope(scope : Symbol) : Int32
      freed = 0

      t_keys = @@tex_scopes.keys
      ti = 0
      while ti < t_keys.size
        k = t_keys[ti]
        if @@tex_scopes[k]? == scope
          if tx = @@textures[k]?
            tx.unload
          end
          @@textures.delete(k)
          @@tex_scopes.delete(k)
          freed += 1
        end
        ti += 1
      end

      m_keys = @@model_scopes.keys
      mi = 0
      while mi < m_keys.size
        k = m_keys[mi]
        if @@model_scopes[k]? == scope
          if md = @@models[k]?
            md.unload
          end
          @@models.delete(k)
          @@model_scopes.delete(k)
          freed += 1
        end
        mi += 1
      end

      f_keys = @@font_scopes.keys
      fi = 0
      while fi < f_keys.size
        k = f_keys[fi]
        if @@font_scopes[k]? == scope
          if fn = @@fonts[k]?
            fn.unload
          end
          @@fonts.delete(k)
          @@font_scopes.delete(k)
          freed += 1
        end
        fi += 1
      end

      s_keys = @@sound_scopes.keys
      si = 0
      while si < s_keys.size
        k = s_keys[si]
        if @@sound_scopes[k]? == scope
          if sn = @@sounds[k]?
            sn.unload
          end
          @@sounds.delete(k)
          @@sound_scopes.delete(k)
          freed += 1
        end
        si += 1
      end

      freed
    end

    def self.unload_all : Int32
      freed = 0

      t_keys = @@textures.keys
      ti = 0
      while ti < t_keys.size
        k = t_keys[ti]
        if tx = @@textures[k]?
          tx.unload
          freed += 1
        end
        ti += 1
      end
      @@textures.clear
      @@tex_scopes.clear

      m_keys = @@models.keys
      mi = 0
      while mi < m_keys.size
        k = m_keys[mi]
        if md = @@models[k]?
          md.unload
          freed += 1
        end
        mi += 1
      end
      @@models.clear
      @@model_scopes.clear

      f_keys = @@fonts.keys
      fi = 0
      while fi < f_keys.size
        k = f_keys[fi]
        if fn = @@fonts[k]?
          fn.unload
          freed += 1
        end
        fi += 1
      end
      @@fonts.clear
      @@font_scopes.clear

      s_keys = @@sounds.keys
      si = 0
      while si < s_keys.size
        k = s_keys[si]
        if sn = @@sounds[k]?
          sn.unload
          freed += 1
        end
        si += 1
      end
      @@sounds.clear
      @@sound_scopes.clear

      freed
    end

    def self.cached_count : Int32
      @@textures.size + @@models.size + @@fonts.size + @@sounds.size
    end
  end
end

VFS    = Citrine::VFS
Assets = Citrine::Assets
