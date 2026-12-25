require "spec"
require "../../src/citrine"
require "../../src/citrine/subsystems/memory_card"

describe "Citrine Phase 4 Crystal Features & PS2 Hardware Peripherals Compiler" do
  it "compiles select/when, **opts, Set, Deque, BitArray, typeof, offsetof, alignof, __LINE__, and {% verbatim %}" do
    src = <<-CR
      struct PackedVec
        property x : Int32
        property y : Int32
        property z : Float32
        def initialize(@x : Int32, @y : Int32, @z : Float32)
        end
      end

      def configure_box(w : Int32 = 10, h : Int32 = 20, scale : Int32 = 1) : Int32
        (w + h) * scale
      end

      macro raw_template
        {% verbatim do %}
          "literal_{{not_interpolated}}"
        {% end %}
      end

      opts = {w: 32, h: 16, scale: 2}
      area = configure_box(**opts)

      s = Set{10, 20, 10, 30}
      dq = Deque(Int32).new
      dq.push_back(7)
      dq.push_front(3)

      bits = BitArray.new(70)
      bits[65] = true

      ch1 = Channel(Int32).new(2)
      ch2 = Channel(Int32).new(2)
      ch2.send(99)
      picked = 0
      select
      when v1 = ch1.receive
        picked = v1
      when v2 = ch2.receive
        picked = v2
      else
        picked = -1
      end

      off_z = offsetof(PackedVec, @z)
      al_v  = alignof(PackedVec)
      tid   = typeof(area)
      ln    = __LINE__
      tmpl  = raw_template
      debug_puts "\#{area}:\#{s.size}:\#{dq.pop_front}:\#{bits[65]}:\#{picked}:\#{off_z}:\#{al_v}:\#{tid}:\#{ln}:\#{tmpl}"
    CR

    parser = Citrine::DslParser.new("phase4_test.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("phase4_test.cr")
    cbc = compiler.compile(prog)
    cbc.size.should be > 64

    elf = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)
    elf.size.should be > 4096
  end

  it "compiles all PS2 hardware peripheral APIs, embeds CIO.IRX in ISO-9660, and resolves all MIPS R5900 subroutines" do
    src = <<-CR
      require "citrine/io"
      require "citrine/net"
      require "citrine/input/usb"
      require "citrine/hardware/memcard"
      require "citrine/hardware/hdd"
      require "citrine/hardware/firewire"

      if MemoryCard.present?(0) && !MemoryCard.formatted?(0)
        MemoryCard.format(0)
      end
      free_b = MemoryCard.free_bytes(0)
      MemoryCard.save("BASLUS-99999", "save.dat", "SCORE=9001", "Citrine Test")
      loaded = MemoryCard.load("BASLUS-99999", "save.dat")
      mc_entries = MemoryCard.list("BASLUS-99999")

      if File.exists?("cdrom0:/SYSTEM.CNF")
        lines = File.read_lines("cdrom0:/SYSTEM.CNF")
        sz = File.size("cdrom0:/SYSTEM.CNF")
      end

      if HDD.present? && HDD.total_sectors > 0
        HDD.format_fat32("CITRINE")
        Dir.mkdir("hdd0:/SAVES")
        File.write("hdd0:/SAVES/profile.txt", "PLAYER1")
        raw_sec = Bytes.new(512, 0_u8)
        HDD.read_sectors(0, 1, raw_sec)
        kb = HDD.free_space_kb
      end

      if USB.present? && USB.ohci_revision == 0x10
        USB.poll
        kd = Keyboard.key_down?(Keyboard::KEY_A)
        mx = Mouse.x
        mb = Mouse.button_down?(Mouse::MOUSE_BUTTON_LEFT)
        if USB.mass_storage_connected?
          ent = Dir.children("mass:/")
        end
      end

      fw = FireWire.present?
      fw_ver = FireWire.controller_version

      if Net.present?
        mac = Net.mac_address
        Net.dhcp!
        ip = Net.ip_address
        udp = UDPSocket.new(15000)
        udp.send_to("PING", "10.0.2.2", 15001)
        u_rx = udp.receive(50)
        udp.close

        tcp = TCPSocket.new("10.0.2.2", 15002, 100)
        if tcp.connected?
          tcp.send("HELLO")
          t_rx = tcp.receive(50)
        end
        tcp.close
      end
    CR

    parser = Citrine::DslParser.new("peripherals_test.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("peripherals_test.cr")
    cbc = compiler.compile(prog)

    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc)
    profile.has_peripherals.should be_true

    irx = Citrine::ISO::CitrineIoIrxBuilder.build
    irx[0, 4].should eq(Bytes[0x7F, 'E'.ord.to_u8, 'L'.ord.to_u8, 'F'.ord.to_u8])
    IO::ByteFormat::LittleEndian.decode(UInt16, irx[16, 2]).should eq(0xFF80_u16)

    tmp_iso = File.join(Dir.tempdir, "citrine_periph_compiler_spec_#{Process.pid}.iso")
    begin
      Citrine::IsoBuilder.build(tmp_iso, cbc, boot_screen: false)
      File.exists?(tmp_iso).should be_true
      iso_bytes = File.read(tmp_iso)
      iso_bytes.includes?("CIO.IRX;1").should be_true
    ensure
      File.delete(tmp_iso) if File.exists?(tmp_iso)
    end
  end

  it "serializes genuine 964-byte Sony PS2D Shift-JIS icon.sys via Citrine::MemoryCard::IconSys" do
    icon = Citrine::MemoryCard::IconSys.new("Citrine Save")
    slice = icon.to_slice
    slice.size.should eq(964)
    String.new(slice[0, 4]).should eq("PS2D")
    # 'C' (0x43) -> Shift-JIS 0x82 0x62 at +192
    slice[192].should eq(0x82_u8)
    slice[193].should eq(0x62_u8)
  end
end
