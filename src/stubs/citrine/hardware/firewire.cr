# Citrine PlayStation 2 i.LINK / FireWire (IEEE 1394a Sony CXD3222 `0xBF808400`) Hardware Probe
# Modular hardware abstraction - require "citrine/hardware/firewire"
#
# Hardware Reality Note:
# Sony physically removed the i.LINK / IEEE 1394 port starting with SCPH-5000x (2003) and all PS2 Slim models
# (`SCPH-7000x`..`9000x`), and modern PCSX2 builds leave `0xBF808400` unpopulated (`0`) or stubbed.
# For console-to-console / host link play, use `Citrine::Net` (`SMAP` 10/100 Ethernet UDP/TCP) instead.

module Citrine
  module FireWire
    def self.present? : Bool
      # Native NativeId::PeripheralProbe (flag 0x40)
      false
    end

    def self.controller_version : Int32
      # Native NativeId::PeripheralProbe(4) -> raw IOP 0xBF808400 Version register
      0
    end
  end
end
