# Citrine Stream & Filesystem Hardware Stubs for PlayStation 2 EE/IOP Runtime
# Supports IO::Memory (EE heap) and File / Dir across cdrom0:, host:, mc0:, mc1:, hdd0:, and mass:

{% unless @top_level.has_constant?("IO") %}
  abstract class IO
    class Memory
      property pos : Int32
      property size : Int32

      def initialize(capacity : Int32 = 64)
        @pos = 0
        @size = 0
        @buffer = Bytes.new(capacity)
      end

      def write_byte(byte : UInt8 | Int32) : Nil
        # Native NativeId::MemoryIOWriteByte
      end

      def write(slice : Bytes | String) : Nil
        # Native NativeId::MemoryIOWrite
      end

      def print(obj) : Nil
        # Native NativeId::MemoryIOWrite
      end

      def puts(obj) : Nil
        # Native NativeId::MemoryIOPuts
      end

      def to_s : String
        # Native NativeId::MemoryIOToS
        ""
      end

      def rewind : Nil
        @pos = 0
      end

      def clear : Nil
        @pos = 0
        @size = 0
      end
    end
  end
{% end %}

{% unless @top_level.has_constant?("FileStream") %}
  class FileStream
    getter path : String
    getter pos : Int32
    getter size : Int32

    def initialize(@path : String, mode : String = "rb")
      @pos = 0
      @size = 0
    end

    def read(buf : Bytes) : Int32
      0
    end

    def read_slice(buf : Bytes, count : Int32) : Int32
      0
    end

    def read_bytes(buf : Bytes) : Int32
      0
    end

    def seek(offset : Int32, whence : Int32 = 0) : Int32
      @pos = offset
    end

    def rewind : Int32
      @pos = 0
    end

    def tell : Int32
      @pos
    end

    def eof? : Bool
      @pos >= @size
    end

    def closed? : Bool
      false
    end

    def close : Nil
      nil
    end

    def read_u8 : Int32
      0
    end

    def read_byte : Int32
      0
    end

    def read_u16 : Int32
      0
    end

    def read_i16 : Int32
      0
    end

    def read_i32 : Int32
      0
    end

    def read_u32 : Int32
      0
    end

    def read_u16_be : Int32
      0
    end

    def read_i32_be : Int32
      0
    end

    def read_f32 : Float32
      0.0_f32
    end

    def read_string(len : Int32) : String
      ""
    end
  end
{% end %}

module Citrine
  # Unified PS2 hardware File I/O across:
  # - `cdrom0:/...` (ISO-9660 DVD/CD-ROM via IOP `rom0:FILEIO`, read-only)
  # - `host:/...`   (Development HostFS via IOP `rom0:FILEIO`, read/write)
  # - `mc0:/...` & `mc1:/...` (8 MB Sony MagicGate Memory Cards via `rom0:MCMAN` + `rom0:FILEIO`)
  # - `hdd0:/...`   (DEV9 ATA Hard Disk MBR + FAT32 partition via `CIO.IRX`)
  # - `mass:/...`   (USB 1.1 OHCI Bulk-Only Mass Storage MBR + FAT32 via `CIO.IRX`)
  module File
    def self.read(path : String) : String
      # Native NativeId::FsReadFile (raises Exception if file does not exist)
      ""
    end

    def self.read?(path : String) : String?
      # Native NativeId::FsReadFile
      nil
    end

    def self.read_lines(path : String) : Array(String)
      # Native NativeId::FsReadFile + StringSplit
      [] of String
    end

    def self.read_bytes(path : String) : Bytes
      # Native NativeId::FsSize + PointerMallocAtomic + FsReadChunk
      Bytes.empty
    end

    def self.read_at(path : String, offset : Int32, buf : Bytes, count : Int32 = buf.size) : Int32
      # Native NativeId::FsReadChunk
      0
    end

    def self.open(path : String, mode : String = "rb") : FileStream
      FileStream.new(path, mode)
    end

    def self.open(path : String, mode : String = "rb", &block : FileStream -> T) : T forall T
      s = FileStream.new(path, mode)
      begin
        yield s
      ensure
        s.close
      end
    end

    def self.write(path : String, data : String | Bytes) : Int32
      # Native NativeId::FsWriteFile
      -1
    end

    def self.exists?(path : String) : Bool
      # Native NativeId::FsExists
      false
    end

    def self.file?(path : String) : Bool
      # Native NativeId::FsSize >= 0
      false
    end

    def self.directory?(path : String) : Bool
      # Native NativeId::FsSize == -2
      false
    end

    def self.size(path : String) : Int32
      # Native NativeId::FsSize
      -1
    end

    def self.delete(path : String) : Bool
      # Native NativeId::FsDelete
      false
    end
  end

  # Unified PS2 hardware Directory I/O across `cdrom0:`, `host:`, `mc0:`, `mc1:`, `hdd0:`, and `mass:`.
  module Dir
    def self.exists?(path : String) : Bool
      # Native NativeId::FsSize == -2
      false
    end

    def self.mkdir(path : String) : Bool
      # Native NativeId::FsMkdir
      false
    end

    def self.mkdir_p(path : String) : Bool
      # Native NativeId::FsMkdir
      false
    end

    def self.children(path : String) : Array(String)
      # Native NativeId::FsListDir
      [] of String
    end

    def self.entries(path : String) : Array(String)
      # Native NativeId::FsListDir
      [] of String
    end
  end
end
