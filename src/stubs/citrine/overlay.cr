# Citrine Typed Dynamic Code Overlay (`COV1`) Lifecycle & Scene Abstraction
# Modular engine abstraction - require "citrine/overlay"

require "../citrine"

module Citrine
  # High-level wrapper around PS2 `COV1` dynamic code overlays (`0x002C0000..0x003DFFFF`).
  # Enforces strict 1-overlay-at-a-time residency and automatically reclaims GS VRAM textures,
  # SPU2 `.vag` sound effects, cooperative fibers, and Tier-2 heap allocations on unload.
  module Overlay
    def self.load(disc_path : String, state_or_seed) : Bool
      Citrine.overlay_load(disc_path, state_or_seed) != 0
    end

    def self.load(disc_path : String) : Bool
      Citrine.overlay_load(disc_path, 0) != 0
    end

    def self.unload : Bool
      Citrine.overlay_unload != 0
    end

    def self.step : Int32
      Citrine.overlay_step
    end

    def self.draw : Int32
      Citrine.overlay_draw
    end

    def self.active_id : Int32
      Citrine.overlay_active_id
    end

    def self.loaded? : Bool
      Citrine.overlay_active_id != 0
    end

    def self.code_bytes : Int32
      Citrine.overlay_code_bytes
    end

    def self.rodata_bytes : Int32
      Citrine.overlay_rodata_bytes
    end
  end

  # Base class for typed `COV1` overlay scenes sharing a GC-managed `State` object with the host executable.
  # Pair with `Citrine.export_overlay(MyRoomScene, MyGameState)` at the bottom of each overlay file.
  abstract class OverlayScene(T)
    getter state : T

    def initialize(@state : T)
    end

    def enter
    end

    abstract def update(dt : Float32)
    abstract def draw

    def exit
    end
  end
end

# Top-level shortcut alias to `Citrine::Overlay`.
Overlay = Citrine::Overlay
