# ==============================================================================
# Basic 84 — PS2 Expansion Bay DEV9 ATA Hard Disk (`hdd0:`) & FAT32 Filesystem
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Drives the PlayStation 2 DEV9 SPEED ASIC (`0xB0000040`) ATA IDE controller via
# Citrine's pure-Crystal IOP `CIO.IRX` DMA Channel 8 driver:
#   - Queries `IDENTIFY DEVICE` (`0xEC`) LBA28 sector count & capacity
#   - Reads/writes raw 512-byte ATA LBA sectors (`HDD.write_sectors` / `read_sectors`)
#   - Formats and mounts a FAT32 partition (`hdd0:/...`) for `Dir` & `File` I/O!

require "citrine/io"
require "citrine/hardware/hdd"

present = HDD.present?
sectors = HDD.total_sectors
cap_mb = HDD.capacity_mb
puts "[84_hdd_ata_and_fat32] hdd_present=#{present} total_sectors=#{sectors} capacity_mb=#{cap_mb}"

if present && sectors >= 1024
  # 1. Raw 512-byte sector write/read at scratch LBA 16 (before partition LBA 64)
  tx_sec = Bytes.new(512, 0_u8)
  "CITRINE_ATA_DMA8_OK".to_slice.each_with_index { |b, i| tx_sec[i] = b }
  wr_rc = HDD.write_sectors(16, 1, tx_sec)

  rx_sec = Bytes.new(512, 0_u8)
  rd_rc = HDD.read_sectors(16, 1, rx_sec)
  raw_tag = String.build do |io|
    19.times { |i| io << rx_sec[i].chr }
  end

  # 2. Format & mount `hdd0:` FAT32 volume and perform standard Crystal `File`/`Dir` I/O
  fmt_ok = HDD.format_fat32("PS2HDD")
  Dir.mkdir_p("hdd0:/saves/slot1")
  written = File.write("hdd0:/saves/slot1/manifest.txt", "zone=Citadel\nchecksum=7788\n")
  read_back = File.read("hdd0:/saves/slot1/manifest.txt")
  entries = Dir.children("hdd0:/saves/slot1")

  puts "[84_hdd_ata_and_fat32] raw_sector_wr=#{wr_rc} rd=#{rd_rc} tag=#{raw_tag}"
  puts "[84_hdd_ata_and_fat32] fat32_fmt=#{fmt_ok} written=#{written} match=#{read_back.starts_with?("zone=Citadel")} dir_count=#{entries.size} free_kb=#{HDD.free_space_kb}"
else
  puts "[84_hdd_ata_and_fat32] Expansion Bay ATA HDD not attached — configure DEV9 HDD image in PCSX2 to test live LBA/FAT32 I/O."
end
