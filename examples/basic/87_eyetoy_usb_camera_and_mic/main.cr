# ==============================================================================
# Basic 87 — Sony PS2 EyeToy USB Camera (`OV519` / `OV7648`) & 16 kHz Microphone
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Drives the official Sony PlayStation 2 EyeToy USB Camera (`0x054C:0x0154`
# Logitech SLEH-00030 / `0x054C:0x0155` Namtai SLEH-00031) directly over the
# IOP OpenHCI 1.0 controller (`0xBF801600`):
#   - Enumerates the 8-byte `EP0` OmniVision `OV519` bridge & reads the `OV7648`
#     CMOS sensor ID (`0x7FA2`) over the OV519 I2C bus
#   - Controls the front status LED (`0x71`), resolution (`320x240`), gain & mirror
#   - Streams compressed JPEG frames from Isochronous `EP 0x81` (`896 B/ms`) and
#     16 kHz 16-bit mono PCM audio from the built-in microphone (`EP 0x82`, `40 B/ms`)!

require "citrine/input/usb"
require "citrine/hardware/eyetoy"

ohci_ok = USB.present?
cam_ok = EyeToy.present?

puts "[87_eyetoy_usb_camera_and_mic] ohci=#{ohci_ok} eyetoy_connected=#{cam_ok} model=#{EyeToy.model_name}"

if cam_ok
  vid = EyeToy.vendor_id
  pid = EyeToy.product_id
  sid = EyeToy.sensor_id

  EyeToy.set_resolution(320, 240)
  EyeToy.set_format(:jpeg)
  EyeToy.led = true
  EyeToy.gain = 24
  EyeToy.brightness = 128
  EyeToy.mirror = true

  # Capture 1 complete compressed JPEG video frame (SOF FF FF FF 50 .. EOF FF FF FF 51)
  frame = EyeToy.capture_frame
  has_jpeg_soi = frame.size >= 2 && frame[0] == 0xFF_u8 && frame[1] == 0xD8_u8

  # Capture 800 bytes (25 ms @ 16,000 Hz 16-bit mono) from the EyeToy microphone
  pcm = EyeToy.capture_audio_pcm(800)

  puts "[87_eyetoy_usb_camera_and_mic] vid=0x#{vid.to_s(16)} pid=0x#{pid.to_s(16)} sensor=0x#{sid.to_s(16)} res=#{EyeToy.width}x#{EyeToy.height} fmt=#{EyeToy.format_name}"
  puts "[87_eyetoy_usb_camera_and_mic] led=#{EyeToy.led?} gain=#{EyeToy.gain} mirror=#{EyeToy.mirror?}"
  puts "[87_eyetoy_usb_camera_and_mic] frame_seq=#{EyeToy.frame_seq} frame_bytes=#{frame.size} jpeg_soi=#{has_jpeg_soi} mic_pcm_bytes=#{pcm.size}"
else
  puts "[87_eyetoy_usb_camera_and_mic] No EyeToy attached on USB1/USB2 — attach [USB1] Type = webcam in PCSX2 for live video & mic capture."
end
