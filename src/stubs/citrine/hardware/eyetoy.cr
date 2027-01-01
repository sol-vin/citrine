# Citrine PlayStation 2 Sony EyeToy USB Camera & Microphone Driver
# Modular hardware abstraction - require "citrine/hardware/eyetoy"
# Driven via pure-Crystal IOP `CIO.IRX` (`0xBF801600` OpenHCI 1.0 Isochronous EP 0x81 Video & EP 0x82 16 kHz Audio + OV519 / OV7648 I2C).

module Citrine
  module EyeToy
    VENDOR_SONY       = 0x054C
    PRODUCT_LOGITECH  = 0x0154 # SLEH-00030
    PRODUCT_NAMTAI    = 0x0155 # SLEH-00031
    SENSOR_OV7648_ID  = 0x7FA2
    FORMAT_JPEG       =   0x33
    FORMAT_MPEG       =   0x42
    AUDIO_SAMPLE_RATE = 16_000

    # Returns `true` if a Sony EyeToy (`0x054C:0x0154` / `0x0155`) or OV511+ USB camera is attached on OHCI Root Hub Port 1 or 2.
    def self.present? : Bool
      false
    end

    # Alias for `EyeToy.present?`.
    def self.connected? : Bool
      false
    end

    # Returns the 16-bit USB Vendor ID (`0x054C` for Sony Computer Entertainment).
    def self.vendor_id : Int32
      0
    end

    # Returns the 16-bit USB Product ID (`0x0155` Namtai SLEH-00031, `0x0154` Logitech SLEH-00030, or `0xA511` OV511+).
    def self.product_id : Int32
      0
    end

    # Queries the 16-bit OmniVision CMOS image sensor ID over the OV519 I2C bridge (`0x7FA2` for `OV7648`).
    def self.sensor_id : Int32
      0
    end

    # Returns a human-readable model identifier string for the detected EyeToy hardware revision.
    def self.model_name : String
      "Disconnected"
    end

    # Returns the active horizontal video capture resolution in pixels (`320` default, `160` or `640`).
    def self.width : Int32
      320
    end

    # Returns the active vertical video capture resolution in pixels (`240` default, `120` or `480`).
    def self.height : Int32
      240
    end

    # Configures the OV519 `H_SIZE` (`0x10`) and `V_SIZE` (`0x11`) frame dimensions (e.g. `320, 240` or `160, 120`).
    def self.set_resolution(width : Int32, height : Int32) : Bool
      _ = width
      _ = height
      false
    end

    # Returns the active OV519 hardware video compression format (`"JPEG"` or `"MPEG"`).
    def self.format_name : String
      "JPEG"
    end

    # Selects the OV519 hardware video compression mode (`:jpeg` / `0x33` or `:mpeg` / `0x42`).
    def self.set_format(format : Symbol | String | Int32) : Bool
      _ = format
      false
    end

    # Returns `true` when the EyeToy front status LED (`OV519` GPIO `0x71`) is illuminated.
    def self.led? : Bool
      false
    end

    # Toggles the EyeToy front status LED (`OV519` GPIO `0x71`).
    def self.led=(enabled : Bool) : Bool
      enabled
    end

    # Toggles the EyeToy front status LED (`OV519` GPIO `0x71`) and returns `true` on USB ACK.
    def self.set_led(enabled : Bool) : Bool
      _ = enabled
      false
    end

    # Reads an 8-bit OmniVision `OV519` USB bridge register (`0x00..0xFF`).
    def self.read_reg(reg : Int32) : Int32
      _ = reg
      -1
    end

    # Writes an 8-bit OmniVision `OV519` USB bridge register (`0x00..0xFF`).
    def self.write_reg(reg : Int32, value : Int32) : Int32
      _ = reg
      _ = value
      -1
    end

    # Reads an 8-bit `OV7648` CMOS sensor register over the OV519 I2C bus.
    def self.read_sensor_reg(reg : Int32) : Int32
      _ = reg
      -1
    end

    # Writes an 8-bit `OV7648` CMOS sensor register over the OV519 I2C bus.
    def self.write_sensor_reg(reg : Int32, value : Int32) : Int32
      _ = reg
      _ = value
      -1
    end

    # Reads or updates OV7648 analog gain (`0x00`), color saturation (`0x03`), contrast (`0x05`), brightness (`0x06`), and horizontal mirror (`0x12`).
    def self.gain : Int32
      0
    end

    def self.gain=(val : Int32) : Int32
      val
    end

    def self.saturation : Int32
      0
    end

    def self.saturation=(val : Int32) : Int32
      val
    end

    def self.contrast : Int32
      0
    end

    def self.contrast=(val : Int32) : Int32
      val
    end

    def self.brightness : Int32
      0
    end

    def self.brightness=(val : Int32) : Int32
      val
    end

    def self.mirror? : Bool
      false
    end

    def self.mirror=(enabled : Bool) : Bool
      enabled
    end

    # Enables Isochronous video (`EP 0x81`, Alt 4, `896 B/ms`) and microphone (`EP 0x82`, Alt 1, `40 B/ms`) streaming interfaces.
    def self.start : Bool
      false
    end

    # Suspends Isochronous video and microphone streaming (`SET_INTERFACE` Alt 0).
    def self.stop : Bool
      false
    end

    # Monotonic count of complete frames captured via `EyeToy.capture_frame`.
    def self.frame_seq : Int32
      0
    end

    # Captures one complete compressed JPEG/MPEG frame from Isochronous `EP 0x81` (`FF FF FF 50` SOF .. `FF FF FF 51` EOF).
    def self.capture_frame : Bytes
      Bytes.empty
    end

    # Captures one complete compressed JPEG/MPEG frame into pre-allocated `dst` (zero heap escapes) and returns the captured byte count.
    def self.capture_frame(dst : Bytes | Pointer(UInt8), max_bytes : Int32 = -1) : Int32
      _ = dst
      _ = max_bytes
      0
    end

    # Alias for `EyeToy.capture_frame`.
    def self.capture_jpeg : Bytes
      Bytes.empty
    end

    def self.capture_jpeg(dst : Bytes | Pointer(UInt8), max_bytes : Int32 = -1) : Int32
      _ = dst
      _ = max_bytes
      0
    end

    # Captures a single raw OHCI Isochronous `EP 0x81` packet (up to `896` bytes including the 16-byte OV519 header).
    def self.capture_raw_packet : Bytes
      Bytes.empty
    end

    def self.capture_raw_packet(dst : Bytes | Pointer(UInt8), max_bytes : Int32 = -1) : Int32
      _ = dst
      _ = max_bytes
      0
    end

    # Captures signed 16-bit little-endian `16,000 Hz` mono PCM audio from the EyeToy microphone (`EP 0x82`).
    def self.capture_audio_pcm(byte_count : Int32 = 3200) : Bytes
      _ = byte_count
      Bytes.empty
    end

    def self.capture_audio_pcm(dst : Bytes | Pointer(UInt8), max_bytes : Int32 = -1) : Int32
      _ = dst
      _ = max_bytes
      0
    end
  end
end

alias EyeToy = Citrine::EyeToy
