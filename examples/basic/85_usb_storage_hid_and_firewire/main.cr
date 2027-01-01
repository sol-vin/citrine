# ==============================================================================
# Basic 85 — PS2 OpenHCI USB 1.1 (`mass:`, HID Keyboard/Mouse) & i.LINK FireWire
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Probes the PlayStation 2 IOP OpenHCI 1.0 USB Host Controller (`0xBF801600`)
# and CXD3222 IEEE-1394 i.LINK / FireWire controller (`0xBF808400`):
#   - Enumerates USB Boot-Protocol HID Keyboard & Mouse + Bulk-Only Mass Storage
#   - Formats and writes/reads files on a USB flash drive (`mass:/...`) if attached!

require "citrine/io"
require "citrine/input/usb"
require "citrine/hardware/firewire"

ohci_ok = USB.present?
ohci_rev = USB.ohci_revision
kbd_ok = Keyboard.connected?
mouse_ok = Mouse.connected?
msc_ok = USB.mass_storage_connected?
eyetoy_ok = USB.eyetoy_connected?
fw_ok = FireWire.present?
fw_ver = FireWire.controller_version

USB.poll if ohci_ok

puts "[85_usb_storage_hid_and_firewire] ohci=#{ohci_ok} rev=0x#{ohci_rev.to_s(16)} firewire=#{fw_ok} fw_ver=0x#{fw_ver.to_s(16)}"
puts "[85_usb_storage_hid_and_firewire] kbd=#{kbd_ok} mouse=#{mouse_ok}(#{Mouse.x},#{Mouse.y}) mass=#{msc_ok} eyetoy=#{eyetoy_ok}"

if msc_ok && USB.mass_total_sectors >= 1024
  fmt_ok = USB.format_fat32("PS2USB")
  Dir.mkdir_p("mass:/config")
  n = File.write("mass:/config/settings.txt", "audio=spu2_stereo\nusb_profile=1\n")
  txt = File.read("mass:/config/settings.txt")
  puts "[85_usb_storage_hid_and_firewire] mass_mb=#{USB.mass_capacity_mb} fmt=#{fmt_ok} bytes=#{n} ok=#{txt.includes?("spu2_stereo")}"
else
  puts "[85_usb_storage_hid_and_firewire] No USB Mass Storage image mounted on USB1 — OHCI & FireWire bus probe complete."
end
