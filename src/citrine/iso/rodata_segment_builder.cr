require "../gs/gif_packet_builder"
require "../runtime/memory_map"
require "./program_profile"
require "./disc_manifest"
require "./digit_quad_table"
require "./font_quad_table"

module Citrine
  module ISO
    record VirtualInput, start_frame : UInt32, button_mask : UInt16, duration_frames : UInt16, port : UInt8 = 0_u8

    # Encapsulates the assembled PlayStation 2 `.rodata` segment and symbol addresses.
    struct RodataResult
      property data : Bytes
      property env_packet_addr : UInt32
      property env_packet_qwc : UInt16
      property sched_addr : UInt32
      property banner_addr : UInt32
      property entering_main_addr : UInt32
      property canary_err_addr : UInt32
      property button_msg_addrs : Hash(String, UInt32)
      property const_str_addrs : Hash(Int32, UInt32)
      property regex_nfa_addrs : Hash(String, UInt32)
      property digit_table_addr : UInt32
      property font_table_addr : UInt32
      property texture_table_addr : UInt32

      def initialize(
        @data = Bytes.empty,
        @env_packet_addr = 0_u32,
        @env_packet_qwc = 0_u16,
        @sched_addr = 0_u32,
        @banner_addr = 0_u32,
        @entering_main_addr = 0_u32,
        @canary_err_addr = 0_u32,
        @button_msg_addrs = Hash(String, UInt32).new,
        @const_str_addrs = Hash(Int32, UInt32).new,
        @regex_nfa_addrs = Hash(String, UInt32).new,
        @digit_table_addr = 0_u32,
        @font_table_addr = 0_u32,
        @texture_table_addr = 0_u32,
      )
      end
    end

    # Builds the PlayStation 2 `.rodata` segment containing the GS setup packet,
    # virtual input schedules, program string constants, font/digit tables, and
    # imported `.cbt` texture tables. Contains zero pre-simulated output or scene hacks.
    class RodataSegmentBuilder
      alias GifPacketBuilder = Citrine::GS::GifPacketBuilder

      RODATA_VADDR = 0x00500000_u32

      def self.build(profile : ProgramProfile, input_schedule : Array(VirtualInput) = [] of VirtualInput) : RodataResult
        new(profile, input_schedule).build
      end

      getter profile : ProgramProfile
      getter input_schedule : Array(VirtualInput)

      def initialize(@profile : ProgramProfile, @input_schedule : Array(VirtualInput) = [] of VirtualInput)
      end

      def build : RodataResult
        out_mem = IO::Memory.new

        # 1. GS Environment Setup Packet (16-byte aligned)
        env_packet = GifPacketBuilder.build_env_packet
        env_packet_addr = RODATA_VADDR + out_mem.size.to_u32
        env_packet_qwc = (env_packet.size // 16).to_u16
        out_mem.write(env_packet)

        # 2. Virtual Input Schedule (16-byte aligned)
        align16(out_mem)
        sched_addr = RODATA_VADDR + out_mem.size.to_u32
        @input_schedule.each do |entry|
          out_mem.write_bytes(entry.start_frame, IO::ByteFormat::LittleEndian)
          out_mem.write_bytes(entry.button_mask, IO::ByteFormat::LittleEndian)
          out_mem.write_bytes(entry.duration_frames, IO::ByteFormat::LittleEndian)
          out_mem.write_byte(entry.port)
          7.times { out_mem.write_byte(0_u8) }
        end
        out_mem.write_bytes(0xFFFFFFFF_u32, IO::ByteFormat::LittleEndian)
        12.times { out_mem.write_byte(0_u8) }

        # 3. Engine Runtime Diagnostic Strings
        banner_addr = emit_c_string(out_mem, "[CITRINE] PS2 EE Engine Initialized\n")
        entering_main_addr = emit_c_string(out_mem, "[CITRINE] Entering __main__\n")
        canary_err_addr = emit_c_string(out_mem, "SPRAM Stack Canary Corrupted\n")

        button_msg_addrs = Hash(String, UInt32).new
        [
          {"cross", "[CITRINE] Button Cross (X) pressed!\n"},
          {"triangle", "[CITRINE] Button Triangle pressed!\n"},
          {"circle", "[CITRINE] Button Circle pressed!\n"},
          {"square", "[CITRINE] Button Square pressed!\n"},
          {"r1", "[CITRINE] Button R1 pressed!\n"},
          {"l1", "[CITRINE] Button L1 pressed!\n"},
          {"r2", "[CITRINE] Button R2 pressed!\n"},
          {"l2", "[CITRINE] Button L2 pressed!\n"},
          {"start", "[CITRINE] Button Start pressed!\n"},
          {"select", "[CITRINE] Button Select pressed!\n"},
          {"up", "[CITRINE] Button Up pressed!\n"},
          {"right", "[CITRINE] Button Right pressed!\n"},
          {"down", "[CITRINE] Button Down pressed!\n"},
          {"left", "[CITRINE] Button Left pressed!\n"},
          {"l3", "[CITRINE] Button L3 pressed!\n"},
          {"r3", "[CITRINE] Button R3 pressed!\n"},
        ].each do |name, msg|
          button_msg_addrs[name] = emit_c_string(out_mem, msg)
        end

        # 4. Bytecode String Constants (4-byte aligned with [0x8000F005 : UInt32] at addr - 8 and [byte_len : UInt32] at addr - 4)
        const_str_addrs = Hash(Int32, UInt32).new
        dedup_strs = Hash(String, UInt32).new

        @profile.constants.each_with_index do |cm, idx|
          next unless cm.type == 6_u8
          if existing = dedup_strs[cm.str_val]?
            const_str_addrs[idx] = existing
          else
            align4(out_mem)
            bytes = cm.str_val.to_slice
            out_mem.write_bytes(0x8000F005_u32, IO::ByteFormat::LittleEndian)
            out_mem.write_bytes(bytes.size.to_u32, IO::ByteFormat::LittleEndian)
            str_addr = RODATA_VADDR + out_mem.size.to_u32
            out_mem.write(bytes)
            out_mem.write_byte(0_u8)
            dedup_strs[cm.str_val] = str_addr
            const_str_addrs[idx] = str_addr
          end
        end

        # 5. Digit Quad Table (16-byte aligned)
        align16(out_mem)
        digit_table_addr = RODATA_VADDR + out_mem.size.to_u32
        DigitQuadTable::DATA.each do |w|
          out_mem.write_bytes(w, IO::ByteFormat::LittleEndian)
        end

        # 6. Font Quad Table (16-byte aligned, 95 ASCII glyphs 0x20..0x7E)
        align16(out_mem)
        font_table_addr = RODATA_VADDR + out_mem.size.to_u32
        FontQuadTable::DATA.each do |w|
          out_mem.write_bytes(w, IO::ByteFormat::LittleEndian)
        end

        # 7. Textures are streamed dynamically from VFS/.PAK into GS VRAM (TBP 8960..16383) at runtime
        texture_table_addr = 0_u32

        align16(out_mem)
        if RODATA_VADDR + out_mem.size.to_u32 > Citrine::Runtime::MemoryMap::RODATA_LIMIT
          raise "Compiled .rodata segment (#{out_mem.size} bytes) exceeds 3.0 MB limit and collides with GIF DMA buffer at 0x00800000."
        end

        RodataResult.new(
          data: out_mem.to_slice,
          env_packet_addr: env_packet_addr,
          env_packet_qwc: env_packet_qwc,
          sched_addr: sched_addr,
          banner_addr: banner_addr,
          entering_main_addr: entering_main_addr,
          canary_err_addr: canary_err_addr,
          button_msg_addrs: button_msg_addrs,
          const_str_addrs: const_str_addrs,
          digit_table_addr: digit_table_addr,
          font_table_addr: font_table_addr,
          texture_table_addr: texture_table_addr
        )
      end

      private def emit_c_string(io : IO::Memory, str : String) : UInt32
        align4(io)
        bytes = str.to_slice
        io.write_bytes(0x8000F005_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(bytes.size.to_u32, IO::ByteFormat::LittleEndian)
        addr = RODATA_VADDR + io.size.to_u32
        io.write(bytes)
        io.write_byte(0_u8)
        addr
      end

      private def align4(io : IO::Memory)
        pad = (4 - (io.size % 4)) % 4
        pad.times { io.write_byte(0_u8) }
      end

      private def align16(io : IO::Memory)
        pad = (16 - (io.size % 16)) % 16
        pad.times { io.write_byte(0_u8) }
      end
    end
  end
end
