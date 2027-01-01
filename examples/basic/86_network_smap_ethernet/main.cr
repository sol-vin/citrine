# ==============================================================================
# Basic 86 — PS2 Network Adapter SMAP 10/100 Ethernet, IPv4/DHCP & Sockets
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Drives the PlayStation 2 DEV9 SMAP 10/100 Ethernet MAC & EMAC3 (`0xB0001000` /
# `0xB0002000`) with Citrine's built-in ARP, DHCP, ICMP, UDP, and TCP IPv4 stack.

require "citrine/net"

smap_ok = Net.present?
puts "[86_network_smap_ethernet] smap_present=#{smap_ok} mac=#{Net.mac_address}"

if smap_ok
  # Configure deterministic static IPv4 (or call `Net.dhcp!` on a DHCP network)
  cfg_ok = Net.configure("10.0.2.15", "255.255.255.0", "10.0.2.2")
  puts "[86_network_smap_ethernet] cfg=#{cfg_ok} ip=#{Net.ip_address} mask=#{Net.subnet_mask} gw=#{Net.gateway}"

  udp = UDPSocket.new(9876)
  sent = udp.send_to("CITRINE_PS2_HEARTBEAT", "10.0.2.2", 9876)
  udp.close
  puts "[86_network_smap_ethernet] udp_bound_port=9876 tx_bytes=#{sent}"
else
  puts "[86_network_smap_ethernet] DEV9 SMAP Ethernet adapter not attached — enable DEV9 Ethernet in PCSX2 for live packet TX/RX."
end
