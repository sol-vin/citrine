# Citrine PlayStation 2 Network Adapter (DEV9 SMAP 10/100 Ethernet) & IPv4 UDP/TCP Stack
# Modular hardware abstraction - require "citrine/net"
# Driven via pure-Crystal IOP `CIO.IRX` (`0xB0001000`/`0xB0002000`) + EE ARP/IPv4/ICMP/DHCP/UDP/TCP engine.

module Citrine
  module Net
    # Represents an IPv4 address composed of 4 octets.
    struct IPAddress
      property octets : StaticArray(UInt8, 4)

      def initialize(o1 : UInt8, o2 : UInt8, o3 : UInt8, o4 : UInt8)
        @octets = StaticArray[o1, o2, o3, o4]
      end

      def self.parse(str : String) : IPAddress
        parts = str.split(".")
        if parts.size == 4
          IPAddress.new(
            parts[0].to_u8? || 0_u8,
            parts[1].to_u8? || 0_u8,
            parts[2].to_u8? || 0_u8,
            parts[3].to_u8? || 0_u8
          )
        else
          IPAddress.new(0_u8, 0_u8, 0_u8, 0_u8)
        end
      end

      def to_s : String
        "#{@octets[0]}.#{@octets[1]}.#{@octets[2]}.#{@octets[3]}"
      end
    end

    # Returns true if the PS2 Network Adapter (DEV9 SPEED SMAP) hardware is detected.
    def self.present? : Bool
      # Native NativeId::PeripheralProbe (flag 0x02)
      false
    end

    # Returns the 6-byte hardware MAC address formatted as `"XX:XX:XX:XX:XX:XX"`.
    def self.mac_address : String
      # Native NativeId::NetMacString
      "00:00:00:00:00:00"
    end

    # Acquires an IPv4 lease via 4-way RFC-2131 DHCP (`DISCOVER -> OFFER -> REQUEST -> ACK`).
    def self.dhcp! : Bool
      # Native NativeId::NetConfigure(0, 0, 0)
      false
    end

    # Configures static IPv4 address, subnet mask, and default gateway (or DHCP if `ip` is empty).
    def self.configure(ip : String = "", mask : String = "255.255.255.0", gateway : String = "") : Bool
      # Native NativeId::NetConfigure
      false
    end

    def self.ip_address : String
      # Native NativeId::NetGetIpString(0)
      "0.0.0.0"
    end

    def self.gateway : String
      # Native NativeId::NetGetIpString(1)
      "0.0.0.0"
    end

    def self.subnet_mask : String
      # Native NativeId::NetGetIpString(2)
      "0.0.0.0"
    end

    # Hardware-backed UDP datagram socket over PS2 DEV9 SMAP Ethernet.
    class UdpSocket
      def initialize(port : Int32 = 0)
        # Native NativeId::UdpOpen
      end

      def bind(port : Int32) : Int32
        # Native NativeId::UdpOpen (in-place rebind)
        -1
      end

      def send_to(data : String, host : String, port : Int32) : Int32
        # Native NativeId::UdpSendTo
        -1
      end

      def receive(timeout_ms : Int32 = 500) : String
        # Native NativeId::UdpRecv
        ""
      end

      def close : Int32
        # Native NativeId::TcpRecvOrClose(sock, -1)
        0
      end
    end

    # Hardware-backed stream-oriented TCP client socket over PS2 DEV9 SMAP Ethernet.
    class TcpSocket
      def initialize
        # Native NativeId::UdpOpen(-2)
      end

      def initialize(host : String, port : Int32, timeout_ms : Int32 = 500)
        # Native NativeId::TcpConnect
      end

      def connect(host : String, port : Int32, timeout_ms : Int32 = 500) : Bool
        # Native NativeId::TcpConnect
        false
      end

      def connected? : Bool
        # Native NativeId::TcpConnect(0, sock, -2)
        false
      end

      def send(data : String) : Int32
        # Native NativeId::TcpSend
        -1
      end

      def receive(timeout_ms : Int32 = 500) : String
        # Native NativeId::TcpRecvOrClose
        ""
      end

      def gets(timeout_ms : Int32 = 500) : String
        # Native NativeId::TcpRecvOrClose
        ""
      end

      def close : Int32
        # Native NativeId::TcpRecvOrClose(sock, -1)
        0
      end
    end
  end
end
