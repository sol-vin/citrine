# Citrine PlayStation 2 Hard Disk Drive Subsystem (`DEV9` ATA IDE + Standard MBR/FAT32 `hdd0:`)
# Modular hardware abstraction - require "citrine/hardware/hdd"
# Driven via pure-Crystal IOP `CIO.IRX` (`0xB0000040` ATA LBA28 PIO + cache flush) and EE MBR/FAT32 + VFAT LFN driver.

module Citrine
  module HDD
    def self.present? : Bool
      # Native NativeId::PeripheralProbe (flag 0x01)
      false
    end

    def self.total_sectors : Int32
      # Native NativeId::PeripheralProbe(1)
      0
    end

    def self.capacity_mb : Int32
      # Native NativeId::PeripheralProbe(1) >> 11
      0
    end

    # Formats the PS2 HDD with a standard PC/Linux-mountable MBR (Partition 1 Type `0x0C` FAT32 LBA at LBA 64) + FAT32 volume.
    def self.format_fat32(label : String = "CITRINE") : Bool
      # Native NativeId::Fat32Format(0, label)
      false
    end

    def self.format(label : String = "CITRINE") : Bool
      # Native NativeId::Fat32Format(0, label)
      false
    end

    def self.free_space_kb : Int32
      # Native NativeId::Fat32FreeSpaceKB(0)
      0
    end

    def self.read_sectors(lba : Int32, count : Int32, dst : Bytes | Pointer(UInt8)) : Int32
      # Native NativeId::BlockReadSectors(0, lba, count, dst)
      -1
    end

    def self.write_sectors(lba : Int32, count : Int32, src : Bytes | Pointer(UInt8)) : Int32
      # Native NativeId::BlockWriteSectors(0, lba, count, src)
      -1
    end
  end
end
