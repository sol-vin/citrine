require "socket"
require "../compiler/source_map"
require "../ast/types"
require "../runtime/memory_map"

module Citrine
  module Cradare2
    class GdbClient
      alias MM = Citrine::Runtime::MemoryMap

      getter host : String
      getter port : Int32
      getter socket : TCPSocket?
      getter source_map : SourceMap?

      def initialize(@host : String = "127.0.0.1", @port : Int32 = 1234, @source_map : SourceMap? = nil)
      end

      def connect : Bool
        {% if flag?(:wasm32) %}
          false
        {% else %}
          begin
            sock = TCPSocket.new(@host, @port, connect_timeout: 1.0.seconds)
            sock.read_timeout = 1.5.seconds
            sock.write_timeout = 1.5.seconds
            sock.sync = true
            sock.tcp_nodelay = true
            sock.write_byte('+'.ord.to_u8)
            @socket = sock
            true
          rescue
            false
          end
        {% end %}
      end

      def close
        @socket.try { |s| s.close rescue nil }
        @socket = nil
      end

      def send_command(cmd : String) : String
        s = @socket
        return "" unless s

        csum = 0
        cmd.each_byte { |b| csum = (csum + b) & 0xFF }
        packet = "$#{cmd}##{csum.to_s(16).rjust(2, '0')}"
        s.print(packet)
        s.flush

        read_packet
      rescue
        ""
      end

      private def read_packet : String
        s = @socket
        return "" unless s

        buf = IO::Memory.new
        in_packet = false

        while byte = s.read_byte
          char = byte.chr
          if !in_packet
            if char == '$'
              in_packet = true
            end
            next
          elsif char == '#'
            s.read_byte
            s.read_byte
            s.write_byte('+'.ord.to_u8)
            s.flush
            break
          else
            buf << char
          end
        end

        buf.to_s
      end

      def read_memory(address : UInt64, length : Int32) : Bytes?
        cmd = sprintf("m%x,%x", address, length)
        resp = send_command(cmd)
        return nil if resp.empty? || resp.starts_with?("E") || resp.size < length * 2

        bytes = Bytes.new(length)
        (0...length).each do |i|
          hex = resp[i * 2, 2]
          bytes[i] = hex.to_u8(16)
        end
        bytes
      end

      # Reads a 32-bit virtual register from Citrine's SPRAM VReg window (0x70000400 + idx * 4).
      def read_spram_vreg_u32(reg_index : Int32) : UInt32?
        return nil if reg_index < 0 || reg_index >= MM::SPRAM_MAX_VREGS

        vreg_addr = (MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_BASE.to_u32).to_u64 + (reg_index.to_u64 * 4_u64)
        bytes = read_memory(vreg_addr, 4)
        return nil unless bytes && bytes.size == 4
        IO::ByteFormat::LittleEndian.decode(UInt32, bytes)
      end

      # Infers the likely runtime ValueType of an unboxed 32-bit SPRAM VReg word.
      def read_spram_register(reg_index : Int32) : ValueType?
        val = read_spram_vreg_u32(reg_index)
        return nil unless val
        return ValueType::Nil if val == 0_u32
        if (val >= MM::RODATA_BASE && val < MM::RODATA_LIMIT) ||
           (val >= MM::SCRATCH_BASE && val < MM::SCRATCH_LIMIT) ||
           (val >= MM::HEAP_BASE && val < MM::HEAP_LIMIT)
          return ValueType::Pointer
        end
        ValueType::Int32
      end
    end
  end
end
