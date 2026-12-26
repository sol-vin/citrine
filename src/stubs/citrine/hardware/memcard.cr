# Citrine PlayStation 2 Memory Card Subsystem (`mc0:` / `mc1:`)
# Modular hardware abstraction - require "citrine/hardware/memcard"
# Driven via IOP BIOS `rom0:SIO2MAN` + `rom0:MCMAN` + `rom0:MCSERV` (`0x80000400`) + `rom0:FILEIO` (`0x80000001`).

module Citrine
  module MemoryCard
    SLOT1 = 0
    SLOT2 = 1

    def self.present?(port : Int32 = 0) : Bool
      # Native NativeId::McGetInfo(port, 0)
      false
    end

    def self.formatted?(port : Int32 = 0) : Bool
      # Native NativeId::McGetInfo(port, 1)
      false
    end

    def self.free_space(port : Int32 = 0) : Int32
      # Native NativeId::McGetInfo(port, 2) -> free bytes
      0
    end

    def self.free_bytes(port : Int32 = 0) : Int32
      # Native NativeId::McGetInfo(port, 2) -> free bytes
      0
    end

    def self.card_type(port : Int32 = 0) : Int32
      # Native NativeId::McGetInfo(port, 3) -> 2 = PS2 8MB MagicGate
      0
    end

    def self.format(port : Int32 = 0) : Bool
      # Native NativeId::McFormat(port)
      false
    end

    def self.write_icon_sys(dir : String, title : String, port : Int32 = 0) : Bool
      # Native NativeId::McWriteIconSys(port, dir, title)
      false
    end

    def self.save_path(dir : String, filename : String, port : Int32 = 0) : String
      # Native String concatenation -> "mc0:/<dir>/<filename>"
      ""
    end

    def self.save(dir : String, filename : String, data : String | Bytes, title : String = "Citrine Save", port : Int32 = 0) : Bool
      # Native FsMkdir + McWriteIconSys + FsWriteFile
      false
    end

    def self.load(dir : String, filename : String, port : Int32 = 0) : String?
      # Native NativeId::FsReadFile
      nil
    end

    def self.load_bytes(dir : String, filename : String, port : Int32 = 0) : Bytes?
      # Native NativeId::FsSize + PointerMallocAtomic + FsReadChunk
      nil
    end

    def self.exists?(dir : String, filename : String = "", port : Int32 = 0) : Bool
      # Native NativeId::FsExists
      false
    end

    def self.delete(dir : String, filename : String, port : Int32 = 0) : Bool
      # Native NativeId::FsDelete
      false
    end

    def self.list(dir : String = "", port : Int32 = 0) : Array(String)
      # Native NativeId::FsListDir
      [] of String
    end
  end
end
