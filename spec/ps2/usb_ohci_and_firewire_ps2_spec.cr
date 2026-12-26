require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

# Builds a genuine standard MBR (Partition 1 Type 0x0C FAT32 LBA at LBA 64) + FAT32 image on the host
# containing `/HOSTSEED.TXT` in the root directory (Cluster 2) so PS2 USB OHCI Bulk-Only Mass Storage
# proves two-way interoperability with standard PC/Linux FAT32 tooling.
private def create_host_fat32_usb_image(path : String, seed_filename_83 : String, seed_content : String)
  total_sectors = 16384 # 8 MB (16,384 x 512B)
  part_lba = 64
  part_sectors = total_sectors - part_lba
  rsvd_sectors = 32
  num_fats = 2
  sec_per_clus = 1
  sec_per_fat = 128 # covers 16,384 clusters

  img = Bytes.new(total_sectors * 512, 0_u8)

  # 1. Standard MBR at LBA 0
  IO::ByteFormat::LittleEndian.encode(0x12345678_u32, img[0x1B8, 4])
  p1 = img[0x1BE, 16]
  p1[0] = 0x80_u8
  p1[2] = 0x02_u8
  p1[4] = 0x0C_u8 # Partition Type 0x0C = FAT32 LBA
  p1[5] = 0xFE_u8
  p1[6] = 0xFF_u8
  p1[7] = 0xFF_u8
  IO::ByteFormat::LittleEndian.encode(part_lba.to_u32, p1[8, 4])
  IO::ByteFormat::LittleEndian.encode(part_sectors.to_u32, p1[12, 4])
  img[510] = 0x55_u8
  img[511] = 0xAA_u8

  # 2. FAT32 VBR at LBA 64 (and backup at LBA 70)
  [part_lba, part_lba + 6].each do |lba|
    vbr = img[lba * 512, 512]
    vbr[0] = 0xEB_u8; vbr[1] = 0x58_u8; vbr[2] = 0x90_u8
    vbr[3, 8].copy_from("MSWIN4.1".to_slice)
    IO::ByteFormat::LittleEndian.encode(512_u16, vbr[11, 2])
    vbr[13] = sec_per_clus.to_u8
    IO::ByteFormat::LittleEndian.encode(rsvd_sectors.to_u16, vbr[14, 2])
    vbr[16] = num_fats.to_u8
    vbr[21] = 0xF8_u8
    IO::ByteFormat::LittleEndian.encode(part_lba.to_u32, vbr[28, 4])
    IO::ByteFormat::LittleEndian.encode(part_sectors.to_u32, vbr[32, 4])
    IO::ByteFormat::LittleEndian.encode(sec_per_fat.to_u32, vbr[36, 4])
    IO::ByteFormat::LittleEndian.encode(2_u32, vbr[44, 4]) # root_cluster = 2
    IO::ByteFormat::LittleEndian.encode(1_u16, vbr[48, 2]) # fsinfo = +1
    IO::ByteFormat::LittleEndian.encode(6_u16, vbr[50, 2]) # backup = +6
    vbr[64] = 0x80_u8
    vbr[66] = 0x29_u8
    IO::ByteFormat::LittleEndian.encode(0xCAFE1234_u32, vbr[67, 4])
    vbr[71, 11].copy_from("HOSTUSB    ".to_slice)
    vbr[82, 8].copy_from("FAT32   ".to_slice)
    vbr[510] = 0x55_u8; vbr[511] = 0xAA_u8
  end

  # 3. FSInfo at LBA 65
  fsi = img[(part_lba + 1) * 512, 512]
  IO::ByteFormat::LittleEndian.encode(0x41615252_u32, fsi[0, 4])
  IO::ByteFormat::LittleEndian.encode(0x61417272_u32, fsi[484, 4])
  IO::ByteFormat::LittleEndian.encode(0xFFFFFFFF_u32, fsi[488, 4])
  IO::ByteFormat::LittleEndian.encode(4_u32, fsi[492, 4])
  fsi[510] = 0x55_u8; fsi[511] = 0xAA_u8

  # 4. FAT1 (LBA 96) & FAT2 (LBA 224): Cluster 2 = Root Dir EOC, Cluster 3 = seed file EOC
  [part_lba + rsvd_sectors, part_lba + rsvd_sectors + sec_per_fat].each do |fat_lba|
    fat = img[fat_lba * 512, 512]
    IO::ByteFormat::LittleEndian.encode(0x0FFFFFF8_u32, fat[0, 4])
    IO::ByteFormat::LittleEndian.encode(0x0FFFFFFF_u32, fat[4, 4])
    IO::ByteFormat::LittleEndian.encode(0x0FFFFFFF_u32, fat[8, 4])  # Cluster 2 (root dir)
    IO::ByteFormat::LittleEndian.encode(0x0FFFFFFF_u32, fat[12, 4]) # Cluster 3 (seed file)
  end

  # 5. Data Region starts at LBA 64 + 32 + 256 = 352 (Cluster 2 = LBA 352, Cluster 3 = LBA 353)
  data_start_lba = part_lba + rsvd_sectors + (num_fats * sec_per_fat)
  root_dir = img[data_start_lba * 512, 512]
  root_dir[0, 11].copy_from(seed_filename_83.to_slice)        # e.g. "HOSTSEEDTXT"
  root_dir[11] = 0x20_u8                                      # ATTR_ARCHIVE
  IO::ByteFormat::LittleEndian.encode(0_u16, root_dir[20, 2]) # cluster hi
  IO::ByteFormat::LittleEndian.encode(3_u16, root_dir[26, 2]) # cluster lo = 3
  IO::ByteFormat::LittleEndian.encode(seed_content.bytesize.to_u32, root_dir[28, 4])

  clus3 = img[(data_start_lba + 1) * 512, 512]
  clus3[0, seed_content.bytesize].copy_from(seed_content.to_slice)

  File.open(path, "wb") { |f| f.write(img) }
end

describe "PS2 Hardware Execution: USB 1.1 OHCI (Mass Storage + HID Keyboard/Mouse) & FireWire Probe" do
  it "enumerates USB Mass Storage + HID Mouse via OHCI, reads host-created FAT32, writes back to mass:, and probes FireWire" do
    usb_img_path = File.join(Dir.tempdir, "citrine_usb_msd_spec_#{Process.pid}_#{Random.rand(1000..9999)}.img")
    create_host_fat32_usb_image(usb_img_path, "HOSTSEEDTXT", "SEEDED_ON_PC_HOST_12345")

    begin
      tc = Citrine::Spec::Ps2TestCase.new("usb_msd_and_firewire")
      tc.auto_test_harness = true
      tc.with_usb_msd(usb_img_path)
      tc.with_usb_hid(port1_subtype: nil, port2_subtype: 1) # Port 1 = MSD, Port 2 = HID Mouse
      tc.source <<-CR
        require "citrine/io"
        require "citrine/input/usb"
        require "citrine/hardware/firewire"

        # 1. OHCI 1.0 controller & enumerated devices
        Test.assert(USB.present?, "usb_ohci_present")
        Test.assert_equal(0x10, USB.ohci_revision, "usb_ohci_rev_1_0")
        Test.assert(USB.mass_storage_connected?, "usb_msd_connected")
        Test.assert_equal(16384, USB.mass_total_sectors, "usb_msd_sectors_16384")
        Test.assert_equal(8, USB.mass_capacity_mb, "usb_msd_capacity_8mb")
        Test.assert(USB.mouse_connected?, "usb_port2_mouse_connected")
        Test.assert_equal(320, Mouse.x, "usb_mouse_init_x")
        Test.assert_equal(224, Mouse.y, "usb_mouse_init_y")

        # 2. Read host-created standard MBR+FAT32 file from mass:/
        Test.assert(File.exists?("mass:/HOSTSEED.TXT"), "usb_hostseed_exists")
        Test.assert_equal("SEEDED_ON_PC_HOST_12345", File.read("mass:/HOSTSEED.TXT"), "usb_hostseed_read")

        # 3. Create subdirectory & VFAT LFN file on mass:/ from PS2 EE/IOP
        Test.assert(Dir.mkdir("mass:/PS2_EXPORT"), "usb_mkdir_export")
        export_msg = "WRITTEN_FROM_PS2_USB_OHCI_BBB"
        Test.assert_equal(export_msg.bytesize, File.write("mass:/PS2_EXPORT/telemetry_log.txt", export_msg), "usb_write_lfn")
        Test.assert_equal(export_msg, File.read("mass:/PS2_EXPORT/telemetry_log.txt"), "usb_readback_lfn")

        root_kids = Dir.children("mass:/")
        Test.assert(root_kids.includes?("HOSTSEED.TXT"), "usb_root_has_hostseed")
        Test.assert(root_kids.includes?("PS2_EXPORT"), "usb_root_has_ps2_export")

        # 4. FireWire / i.LINK (0xBF808400) hardware presence probe (safe boolean + raw register)
        fw_ver = FireWire.controller_version
        fw_ok = (FireWire.present? == (fw_ver != 0 && fw_ver != -1))
        Test.assert(fw_ok, "firewire_probe_consistent")
      CR

      res = tc.run_and_verify(timeout: 20.seconds)

      if res.pcsx2_available?
        # Verify the PS2 USB OHCI Bulk-Only WRITE(10) genuinely persisted bytes onto the host USB image!
        updated_img = File.read(usb_img_path)
        updated_img.includes?("WRITTEN_FROM_PS2_USB_OHCI_BBB").should be_true
      end
    ensure
      15.times do
        break unless File.exists?(usb_img_path)
        begin
          File.delete(usb_img_path)
          break
        rescue
          sleep 0.05.seconds
        end
      end
    end
  end

  it "enumerates USB HID Boot Keyboard (Port 1) + Boot Mouse (Port 2) over OHCI interrupt endpoints" do
    tc = Citrine::Spec::Ps2TestCase.new("usb_hid_kbd_mouse")
    tc.auto_test_harness = true
    tc.with_usb_hid(port1_subtype: 0, port2_subtype: 1) # Port 1 = HID Keyboard, Port 2 = HID Mouse
    tc.source <<-CR
      require "citrine/input/usb"

      Test.assert(USB.present?, "usb_present")
      Test.assert(Keyboard.connected?, "usb_kbd_connected")
      Test.assert(Mouse.connected?, "usb_mouse_connected")
      USB.poll
      Test.assert_equal(0, Keyboard.modifiers, "kbd_idle_modifiers_0")
      Test.assert(!Keyboard.key_down?(Keyboard::KEY_A), "kbd_key_a_up")
      Test.assert(!Keyboard.key_pressed?(Keyboard::KEY_ENTER), "kbd_enter_not_pressed")
      Test.assert(!Mouse.button_down?(Mouse::MOUSE_BUTTON_LEFT), "mouse_left_up")
      Test.assert_equal(0, Mouse.delta_x, "mouse_idle_dx_0")
      Test.assert_equal(0, Mouse.delta_y, "mouse_idle_dy_0")
    CR

    tc.run_and_verify(timeout: 15.seconds)
  end
end
