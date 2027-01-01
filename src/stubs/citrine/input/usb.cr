# Citrine PlayStation 2 USB 1.1 OpenHCI (OHCI) Peripheral Drivers
# Modular hardware abstraction - require "citrine/input/usb"
# Driven via pure-Crystal IOP `CIO.IRX` (`0xBF801600` OHCI + Boot HID Keyboard/Mouse + Bulk-Only Mass Storage).

module Citrine
  module USB
    def self.present? : Bool
      # Native NativeId::PeripheralProbe (flag 0x04)
      false
    end

    def self.ohci_revision : Int32
      # Native NativeId::PeripheralProbe(2) -> 0x10 for OpenHCI 1.0
      0
    end

    def self.keyboard_connected? : Bool
      # Native NativeId::PeripheralProbe (flag 0x08)
      false
    end

    def self.mouse_connected? : Bool
      # Native NativeId::PeripheralProbe (flag 0x10)
      false
    end

    def self.mass_storage_connected? : Bool
      # Native NativeId::PeripheralProbe (flag 0x20)
      false
    end

    def self.eyetoy_connected? : Bool
      # Native NativeId::PeripheralProbe (flag 0x80)
      false
    end

    def self.mass_total_sectors : Int32
      # Native NativeId::PeripheralProbe(3)
      0
    end

    def self.mass_capacity_mb : Int32
      # Native NativeId::PeripheralProbe(3) >> 11
      0
    end

    def self.poll : Int32
      # Native NativeId::UsbPollHid
      0
    end

    def self.format_fat32(label : String = "PS2USB") : Bool
      # Native NativeId::Fat32Format(1, label)
      false
    end

    def self.free_space_kb : Int32
      # Native NativeId::Fat32FreeSpaceKB(1)
      0
    end

    def self.read_sectors(lba : Int32, count : Int32, dst : Bytes | Pointer(UInt8)) : Int32
      # Native NativeId::BlockReadSectors(1, lba, count, dst)
      -1
    end

    def self.write_sectors(lba : Int32, count : Int32, src : Bytes | Pointer(UInt8)) : Int32
      # Native NativeId::BlockWriteSectors(1, lba, count, src)
      -1
    end
  end

  module Input
    # USB HID Boot-Protocol Keyboard driver (`0xBF801600` OHCI interrupt IN endpoint).
    module Keyboard
      KEY_SPACE      =  32
      KEY_APOSTROPHE =  39
      KEY_COMMA      =  44
      KEY_MINUS      =  45
      KEY_PERIOD     =  46
      KEY_SLASH      =  47
      KEY_ZERO       =  48
      KEY_ONE        =  49
      KEY_TWO        =  50
      KEY_THREE      =  51
      KEY_FOUR       =  52
      KEY_FIVE       =  53
      KEY_SIX        =  54
      KEY_SEVEN      =  55
      KEY_EIGHT      =  56
      KEY_NINE       =  57
      KEY_A          =  65
      KEY_B          =  66
      KEY_C          =  67
      KEY_D          =  68
      KEY_E          =  69
      KEY_F          =  70
      KEY_G          =  71
      KEY_H          =  72
      KEY_I          =  73
      KEY_J          =  74
      KEY_K          =  75
      KEY_L          =  76
      KEY_M          =  77
      KEY_N          =  78
      KEY_O          =  79
      KEY_P          =  80
      KEY_Q          =  81
      KEY_R          =  82
      KEY_S          =  83
      KEY_T          =  84
      KEY_U          =  85
      KEY_V          =  86
      KEY_W          =  87
      KEY_X          =  88
      KEY_Y          =  89
      KEY_Z          =  90
      KEY_ESCAPE     = 256
      KEY_ENTER      = 257
      KEY_TAB        = 258
      KEY_BACKSPACE  = 259
      KEY_RIGHT      = 262
      KEY_LEFT       = 263
      KEY_DOWN       = 264
      KEY_UP         = 265

      MOD_LCTRL  = 0xE0
      MOD_LSHIFT = 0xE1
      MOD_LALT   = 0xE2
      MOD_RCTRL  = 0xE4
      MOD_RSHIFT = 0xE5
      MOD_RALT   = 0xE6

      def self.connected? : Bool
        # Native NativeId::PeripheralProbe (flag 0x08)
        false
      end

      def self.poll : Int32
        # Native NativeId::UsbPollHid
        0
      end

      def self.modifiers : Int32
        # Native NativeId::UsbKeyQuery(0, 3)
        0
      end

      def self.key_down?(key : Int32) : Bool
        # Native NativeId::UsbKeyQuery(hid_scancode, 0)
        false
      end

      def self.key_pressed?(key : Int32) : Bool
        # Native NativeId::UsbKeyQuery(hid_scancode, 1)
        false
      end

      def self.key_released?(key : Int32) : Bool
        # Native NativeId::UsbKeyQuery(hid_scancode, 2)
        false
      end
    end

    # USB HID Boot-Protocol Mouse pointing device driver (`0xBF801600` OHCI interrupt IN endpoint).
    module Mouse
      MOUSE_BUTTON_LEFT   = 0
      MOUSE_BUTTON_RIGHT  = 1
      MOUSE_BUTTON_MIDDLE = 2

      def self.connected? : Bool
        # Native NativeId::PeripheralProbe (flag 0x10)
        false
      end

      def self.poll : Int32
        # Native NativeId::UsbPollHid
        0
      end

      def self.x : Int32
        # Native NativeId::UsbMouseQuery(0)
        320
      end

      def self.y : Int32
        # Native NativeId::UsbMouseQuery(1)
        224
      end

      def self.delta_x : Int32
        # Native NativeId::UsbMouseQuery(2)
        0
      end

      def self.delta_y : Int32
        # Native NativeId::UsbMouseQuery(3)
        0
      end

      def self.buttons : Int32
        # Native NativeId::UsbMouseQuery(4)
        0
      end

      def self.wheel : Int32
        # Native NativeId::UsbMouseQuery(5)
        0
      end

      def self.button_down?(button : Int32) : Bool
        # Native NativeId::UsbMouseQuery(4) bit test
        false
      end
    end
  end
end
