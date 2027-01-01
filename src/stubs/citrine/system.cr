# Citrine PS2 Hardware Telemetry & Port-Agnostic Input Ergonomics
# Modular engine abstraction - require "citrine/system"

require "../citrine"

module Citrine
  # Safe, zero-pointer access to PS2 Emotion Engine, Scratchpad RAM, GS VRAM,
  # GIF DMA, Managed Heap, and SPU2 Sound RAM runtime telemetry.
  module System
    # Active CPU + 3D + GIF DMA + GC work duration of the last frame in microseconds.
    def self.work_us : Int32
      Citrine.system_metric(10)
    end

    # Active frame work duration in milliseconds.
    def self.work_ms : Float32
      Citrine.system_metric(10).to_f32 * 0.001_f32
    end

    # Total VSync-to-VSync duration of the last frame in microseconds (~16,683 us at 59.94 Hz NTSC).
    def self.frame_us : Int32
      Citrine.system_metric(11)
    end

    # Total VSync-to-VSync duration in milliseconds.
    def self.frame_ms : Float32
      Citrine.system_metric(11).to_f32 * 0.001_f32
    end

    # Total 128-bit GS GIF quadwords DMA'd during the previous frame.
    def self.gif_qwc : Int32
      Citrine.system_metric(12)
    end

    # Live bytes currently in use on the 18 MB managed GC heap (`mapped - free_list`).
    def self.live_heap_bytes : Int32
      Citrine.system_metric(13)
    end

    def self.live_heap_kb : Int32
      Citrine.system_metric(13) >> 10
    end

    # Free coalesced bytes inside the currently mapped heap region.
    def self.free_heap_bytes : Int32
      Citrine.system_metric(14)
    end

    # Total mapped bytes from `0x00A00000` up to `heap_top`.
    def self.mapped_heap_bytes : Int32
      Citrine.system_metric(15)
    end

    # Total completed mark-and-sweep GC cycles since boot.
    def self.gc_cycles : Int32
      Citrine.system_metric(16)
    end

    # Free 256-byte GS VRAM texture blocks remaining (`0..7424`).
    def self.vram_free_blocks : Int32
      Texture.vram_free_blocks
    end

    def self.vram_free_kb : Int32
      Texture.vram_free_blocks >> 2
    end

    # Free bytes remaining in the SPU2 dynamic `.vag` SFX pool (`0x24000..0x1FFFFF`).
    def self.spu_free_bytes : Int32
      Citrine.free_memory
    end

    def self.spu_free_kb : Int32
      Citrine.free_memory >> 10
    end
  end

  # Ergonomic single-player / any-pad DualShock 2 helper checking Port 0 and Port 1 together.
  module Input
    def self.pressed?(btn : Button) : Bool
      Citrine.button_pressed?(0, btn) || Citrine.button_pressed?(1, btn)
    end

    def self.down?(btn : Button) : Bool
      Citrine.button_down?(0, btn) || Citrine.button_down?(1, btn)
    end

    def self.released?(btn : Button) : Bool
      Citrine.button_released?(0, btn) || Citrine.button_released?(1, btn)
    end

    def self.confirm_pressed? : Bool
      pressed?(Button::Cross)
    end

    def self.cancel_pressed? : Bool
      pressed?(Button::Circle) || pressed?(Button::Triangle)
    end

    def self.left_stick_x(deadzone : Float32 = 0.14_f32) : Float32
      v0 = Citrine.get_analog(0, 0)
      v1 = Citrine.get_analog(1, 0)
      v = v0.abs >= v1.abs ? v0 : v1
      v.abs < deadzone ? 0.0_f32 : v
    end

    def self.left_stick_y(deadzone : Float32 = 0.14_f32) : Float32
      v0 = Citrine.get_analog(0, 1)
      v1 = Citrine.get_analog(1, 1)
      v = v0.abs >= v1.abs ? v0 : v1
      v.abs < deadzone ? 0.0_f32 : v
    end

    def self.right_stick_x(deadzone : Float32 = 0.14_f32) : Float32
      v0 = Citrine.get_analog(0, 2)
      v1 = Citrine.get_analog(1, 2)
      v = v0.abs >= v1.abs ? v0 : v1
      v.abs < deadzone ? 0.0_f32 : v
    end

    def self.right_stick_y(deadzone : Float32 = 0.14_f32) : Float32
      v0 = Citrine.get_analog(0, 3)
      v1 = Citrine.get_analog(1, 3)
      v = v0.abs >= v1.abs ? v0 : v1
      v.abs < deadzone ? 0.0_f32 : v
    end

    def self.rumble(small_motor : Int32, large_motor : Int32) : Nil
      Citrine.set_rumble(0, small_motor, large_motor)
    end
  end
end

# Top-level shortcut aliases so `System.*` and `Input.*` work without `include Citrine`.
{% if flag?(:ps2) %}
  System = Citrine::System
{% end %}
Input = Citrine::Input
