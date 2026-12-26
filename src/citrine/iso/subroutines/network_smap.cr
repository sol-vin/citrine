module Citrine
  module ISO
    class RuntimeSubroutines
      # Complete EE Ethernet II + ARP + IPv4 + ICMP + DHCP + UDP + TCP Stack over DEV9 SMAP (`CIO.IRX`)
      def self.emit_network_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_NetMacString"
          # Jump over internal shared network helpers so ElfBuilder symbol lengths stay monotonic
          emitter.j("net_mac_str_entry")
          emitter.nop

          emit_network_internal_helpers(emitter)

          emitter.label("net_mac_str_entry")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.call("cio_run_probe")
          emitter.ori(A0, ZERO, 18)
          emitter.call("Citrine_StringAlloc")
          emitter.move(S0, V0)
          emitter.lui(S1, PERIPH_UPPER)
          # Format 6 MAC bytes at 0xB0..0xB5 as "XX:XX:XX:XX:XX:XX\0"
          emitter.move(T0, ZERO) # i = 0..5
          emitter.move(T1, S0)   # dst
          emitter.label("nmac_loop")
          emitter.addu(T2, S1, T0)
          emitter.lbu(T3, 0xB0, T2)
          emitter.srl(T4, T3, 4)
          emitter.sltiu(T5, T4, 10)
          emitter.bnez(T5, "nmac_h_dig"); emitter.nop
          emitter.addiu(T4, T4, 0x37); emitter.j("nmac_h_st"); emitter.nop
          emitter.label("nmac_h_dig"); emitter.addiu(T4, T4, 0x30)
          emitter.label("nmac_h_st"); emitter.sb(T4, 0, T1)

          emitter.andi(T4, T3, 0x0F)
          emitter.sltiu(T5, T4, 10)
          emitter.bnez(T5, "nmac_l_dig"); emitter.nop
          emitter.addiu(T4, T4, 0x37); emitter.j("nmac_l_st"); emitter.nop
          emitter.label("nmac_l_dig"); emitter.addiu(T4, T4, 0x30)
          emitter.label("nmac_l_st"); emitter.sb(T4, 1, T1)

          emitter.addiu(T0, T0, 1)
          emitter.sltiu(T5, T0, 6)
          emitter.beqz(T5, "nmac_done")
          emitter.nop
          emitter.ori(T4, ZERO, 0x3A) # ':'
          emitter.sb(T4, 2, T1)
          emitter.addiu(T1, T1, 3)
          emitter.j("nmac_loop")
          emitter.nop
          emitter.label("nmac_done")
          emitter.sb(ZERO, 2, T1)
          emitter.move(V0, S0)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_NetConfigure"
          # A0 = ip_str_or_0_for_dhcp, A1 = mask_str_or_0, A2 = gw_str_or_0 -> V0 = 1/0
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, A2)

          emitter.call("cio_run_probe")
          emitter.lui(S3, PERIPH_UPPER)
          emitter.lw(T0, 0x10, S3)   # flags
          emitter.andi(T0, T0, 0x02) # net_present?
          emitter.beqz(T0, "ncfg_fail")
          emitter.nop

          # Initialize ephemeral port if 0
          emitter.lw(T0, 0xBC, S3)
          emitter.bnez(T0, "ncfg_chk_arg")
          emitter.nop
          emitter.li(T0, 49152)
          emitter.sw(T0, 0xBC, S3)

          emitter.label("ncfg_chk_arg")
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S0, T0)
          emitter.bnez(T0, "ncfg_dhcp")
          emitter.nop
          emitter.lbu(T0, 0, S0)
          emitter.beqz(T0, "ncfg_dhcp")
          emitter.nop

          # Static IPv4 configuration
          emitter.move(A0, S0)
          emitter.call("net_parse_ipv4")
          emitter.sw(V0, 0xA4, S3)

          emitter.li(V0, 0xFFFFFF00_u32)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S1, T0)
          emitter.bnez(T0, "ncfg_st_mask")
          emitter.nop
          emitter.lbu(T0, 0, S1)
          emitter.beqz(T0, "ncfg_st_mask")
          emitter.nop
          emitter.move(A0, S1)
          emitter.call("net_parse_ipv4")
          emitter.label("ncfg_st_mask")
          emitter.sw(V0, 0xA8, S3)

          emitter.lw(T1, 0xA4, S3)
          emitter.li(T2, 0xFFFFFF00_u32)
          emitter.and_(T1, T1, T2)
          emitter.ori(V0, T1, 1) # default gateway = x.x.x.1
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S2, T0)
          emitter.bnez(T0, "ncfg_st_gw")
          emitter.nop
          emitter.lbu(T0, 0, S2)
          emitter.beqz(T0, "ncfg_st_gw")
          emitter.nop
          emitter.move(A0, S2)
          emitter.call("net_parse_ipv4")
          emitter.label("ncfg_st_gw")
          emitter.sw(V0, 0xAC, S3)
          emitter.ori(T0, ZERO, 1)
          emitter.sw(T0, 0xA0, S3)
          emitter.ori(V0, ZERO, 1)
          emitter.j("ncfg_ret")
          emitter.nop

          # Dynamic DHCP configuration (4-way DISCOVER -> OFFER -> REQUEST -> ACK, fallback 192.0.2.15)
          emitter.label("ncfg_dhcp")
          emitter.call("net_run_dhcp")
          emitter.bnez(V0, "ncfg_ret")
          emitter.nop
          # Fallback link-local/PCSX2 static IP 192.0.2.15 / 255.255.255.0 / 192.0.2.1
          emitter.li(T0, 0xC000020F_u32); emitter.sw(T0, 0xA4, S3)
          emitter.li(T0, 0xFFFFFF00_u32); emitter.sw(T0, 0xA8, S3)
          emitter.li(T0, 0xC0000201_u32); emitter.sw(T0, 0xAC, S3)
          emitter.ori(T0, ZERO, 1); emitter.sw(T0, 0xA0, S3)
          emitter.ori(V0, ZERO, 1)
          emitter.j("ncfg_ret")
          emitter.nop

          emitter.label("ncfg_fail")
          emitter.move(V0, ZERO)
          emitter.label("ncfg_ret")
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_NetGetIpString"
          # A0 = which (0=local_ip, 1=gateway_ip, 2=subnet_mask) -> V0 = String
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(T1, 0xA0, T0)
          emitter.bnez(T1, "ngip_ready")
          emitter.nop
          emitter.move(A0, ZERO); emitter.move(A1, ZERO); emitter.move(A2, ZERO)
          emitter.call("Citrine_NetConfigure")
          emitter.label("ngip_ready")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(S1, 0xA4, T0) # local_ip
          emitter.beqz(S0, "ngip_fmt")
          emitter.nop
          emitter.ori(T1, ZERO, 1)
          emitter.bne(S0, T1, "ngip_mask")
          emitter.nop
          emitter.lw(S1, 0xAC, T0) # gateway
          emitter.j("ngip_fmt"); emitter.nop
          emitter.label("ngip_mask")
          emitter.lw(S1, 0xA8, T0)

          emitter.label("ngip_fmt")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.addiu(T1, T0, 0x2C00) # scratch
          emitter.move(T2, T1)
          [24, 16, 8, 0].each_with_index do |sh, idx|
            if sh > 0
              emitter.srl(T3, S1, sh)
              emitter.andi(T3, T3, 0xFF)
            else
              emitter.andi(T3, S1, 0xFF)
            end
            # Format 0..255 decimal into T2
            emitter.sltiu(T4, T3, 100)
            emitter.bnez(T4, "ngip_lt100_#{idx}")
            emitter.nop
            emitter.ori(T5, ZERO, 100)
            emitter.divu(T3, T5)
            emitter.mflo(T6); emitter.mfhi(T3)
            emitter.addiu(T6, T6, 0x30); emitter.sb(T6, 0, T2); emitter.addiu(T2, T2, 1)
            emitter.ori(T5, ZERO, 10)
            emitter.divu(T3, T5)
            emitter.mflo(T6); emitter.mfhi(T3)
            emitter.addiu(T6, T6, 0x30); emitter.sb(T6, 0, T2); emitter.addiu(T2, T2, 1)
            emitter.j("ngip_ones_#{idx}"); emitter.nop

            emitter.label("ngip_lt100_#{idx}")
            emitter.sltiu(T4, T3, 10)
            emitter.bnez(T4, "ngip_ones_#{idx}")
            emitter.nop
            emitter.ori(T5, ZERO, 10)
            emitter.divu(T3, T5)
            emitter.mflo(T6); emitter.mfhi(T3)
            emitter.addiu(T6, T6, 0x30); emitter.sb(T6, 0, T2); emitter.addiu(T2, T2, 1)

            emitter.label("ngip_ones_#{idx}")
            emitter.addiu(T6, T3, 0x30); emitter.sb(T6, 0, T2); emitter.addiu(T2, T2, 1)
            if idx < 3
              emitter.ori(T6, ZERO, 0x2E) # '.'
              emitter.sb(T6, 0, T2); emitter.addiu(T2, T2, 1)
            end
          end
          emitter.sb(ZERO, 0, T2)
          emitter.subu(A1, T2, T1)
          emitter.move(A0, T1)
          emitter.call("cio_alloc_string_slice")
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_UdpOpen"
          # A0 = local_port (0 = ephemeral) -> V0 = sock_id (1..4) or -1
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(T1, 0xA0, T0)
          emitter.bnez(T1, "udpo_scan")
          emitter.nop
          emitter.move(A0, ZERO); emitter.move(A1, ZERO); emitter.move(A2, ZERO)
          emitter.call("Citrine_NetConfigure")

          emitter.label("udpo_scan")
          emitter.lui(T0, PERIPH_UPPER)
          # Check if A0 (S0) encodes in-place rebind: (sock_id << 16) | port (S0 >= 0x10000)
          emitter.srl(T6, S0, 16)
          emitter.beqz(T6, "udpo_chk_tcp_resv")
          emitter.nop
          emitter.addiu(T6, T6, -1)
          emitter.sltiu(T7, T6, 4)
          emitter.beqz(T7, "udpo_fail")
          emitter.nop
          emitter.ori(T3, ZERO, 48)
          emitter.multu(T6, T3); emitter.mflo(T3)
          emitter.addiu(T4, T0, 0x0140); emitter.addu(T4, T4, T3)
          emitter.andi(T5, S0, 0xFFFF)
          emitter.sw(T5, 8, T4) # update local_port in-place!
          emitter.addiu(V0, T6, 1)
          emitter.j("udpo_ret"); emitter.nop

          # Check if S0 == -2 (reserve unconnected TcpSocket slot -> state = 5)
          emitter.label("udpo_chk_tcp_resv")
          emitter.addiu(T6, ZERO, -2)
          emitter.beq(S0, T6, "udpo_port_ok")
          emitter.nop

          emitter.bgtz(S0, "udpo_port_ok")
          emitter.nop
          emitter.lw(S0, 0xBC, T0)
          emitter.addiu(T1, S0, 1)
          emitter.sw(T1, 0xBC, T0)
          emitter.label("udpo_port_ok")

          emitter.move(T1, ZERO) # idx 0..3
          emitter.label("udpo_slot_l")
          emitter.sltiu(T2, T1, 4)
          emitter.beqz(T2, "udpo_fail")
          emitter.nop
          emitter.ori(T3, ZERO, 48)
          emitter.multu(T1, T3); emitter.mflo(T3)
          emitter.addiu(T4, T0, 0x0140)
          emitter.addu(T4, T4, T3)
          emitter.lw(T5, 0, T4)
          emitter.beqz(T5, "udpo_found")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.j("udpo_slot_l"); emitter.nop

          emitter.label("udpo_found")
          emitter.addiu(T6, ZERO, -2)
          emitter.bne(S0, T6, "udpo_init_udp")
          emitter.nop
          emitter.ori(T5, ZERO, 5) # state = 5 (TCP_RESERVED_DISCONNECTED)
          emitter.ori(T6, ZERO, 2) # proto = 2 (TCP)
          emitter.sw(T5, 0, T4)
          emitter.sw(T6, 4, T4)
          emitter.sw(ZERO, 8, T4)
          emitter.sw(ZERO, 28, T4)
          emitter.addiu(V0, T1, 1)
          emitter.j("udpo_ret"); emitter.nop

          emitter.label("udpo_init_udp")
          emitter.ori(T5, ZERO, 1)
          emitter.sw(T5, 0, T4) # state = UDP_OPEN
          emitter.sw(T5, 4, T4) # proto = 1 (UDP)
          emitter.sw(S0, 8, T4) # local_port
          emitter.sw(ZERO, 12, T4)
          emitter.sw(ZERO, 16, T4)
          emitter.sw(ZERO, 28, T4) # rx_len = 0
          emitter.addiu(V0, T1, 1)
          emitter.j("udpo_ret"); emitter.nop
          emitter.label("udpo_fail")
          emitter.addiu(V0, ZERO, -1)
          emitter.label("udpo_ret")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_UdpSendTo"
          # A0 = sock_id, A1 = host_ip_str, A2 = dst_port, A3 = payload_str -> V0 = bytes_sent or -1
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # sock_ptr
          emitter.sw(S1, 52, SP) # dst_ip
          emitter.sw(S2, 48, SP) # dst_port
          emitter.sw(S3, 44, SP) # payload_str
          emitter.sw(S4, 40, SP) # payload_len
          emitter.sw(S5, 36, SP) # dst_mac_ptr

          emitter.addiu(T0, A0, -1)
          emitter.sltiu(T1, T0, 4)
          emitter.beqz(T1, "udps_fail")
          emitter.nop
          emitter.lui(T2, PERIPH_UPPER)
          emitter.ori(T3, ZERO, 48)
          emitter.multu(T0, T3); emitter.mflo(T3)
          emitter.addiu(S0, T2, 0x0140)
          emitter.addu(S0, S0, T3)
          emitter.move(S2, A2)
          emitter.move(S3, A3)

          emitter.move(A0, A1)
          emitter.call("net_parse_ipv4")
          emitter.beqz(V0, "udps_fail")
          emitter.nop
          emitter.move(S1, V0)

          # Measure payload_len (up to 1400 bytes)
          emitter.move(S4, ZERO)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S3, T0)
          emitter.bnez(T0, "udps_arp")
          emitter.nop
          emitter.label("udps_plen")
          emitter.sltiu(T0, S4, 1400)
          emitter.beqz(T0, "udps_arp")
          emitter.nop
          emitter.addu(T1, S3, S4)
          emitter.lbu(T2, 0, T1)
          emitter.beqz(T2, "udps_arp")
          emitter.nop
          emitter.addiu(S4, S4, 1)
          emitter.j("udps_plen"); emitter.nop

          emitter.label("udps_arp")
          emitter.move(A0, S1)
          emitter.call("net_arp_resolve")
          emitter.beqz(V0, "udps_fail")
          emitter.nop
          emitter.move(S5, V0)

          # Build Ethernet(14) + IPv4(20) + UDP(8) + Payload(S4) at net_tx_buf (0x2E00)
          emitter.lui(T0, PERIPH_UPPER)
          emitter.addiu(T1, T0, 0x2E00)
          6.times do |k|
            emitter.lbu(T2, k, S5); emitter.sb(T2, k, T1)
            emitter.lbu(T2, 0xB0 + k, T0); emitter.sb(T2, 6 + k, T1)
          end
          emitter.ori(T2, ZERO, 0x08); emitter.sb(T2, 12, T1)
          emitter.sb(ZERO, 13, T1)

          # IPv4 header at +14
          emitter.ori(T2, ZERO, 0x45); emitter.sb(T2, 14, T1)
          emitter.sb(ZERO, 15, T1)
          emitter.addiu(T3, S4, 28) # total ip_len = 20 + 8 + S4
          emitter.srl(T2, T3, 8); emitter.sb(T2, 16, T1); emitter.sb(T3, 17, T1)
          emitter.lw(T2, 0xB8, T0); emitter.addiu(T2, T2, 1); emitter.sw(T2, 0xB8, T0)
          emitter.srl(T4, T2, 8); emitter.sb(T4, 18, T1); emitter.sb(T2, 19, T1)
          emitter.sb(ZERO, 20, T1); emitter.sb(ZERO, 21, T1)
          emitter.ori(T2, ZERO, 64); emitter.sb(T2, 22, T1) # TTL = 64
          emitter.ori(T2, ZERO, 17); emitter.sb(T2, 23, T1) # proto = 17 (UDP)
          emitter.sb(ZERO, 24, T1); emitter.sb(ZERO, 25, T1)
          emitter.lw(T2, 0xA4, T0) # src_ip
          emitter.srl(T4, T2, 24); emitter.sb(T4, 26, T1)
          emitter.srl(T4, T2, 16); emitter.sb(T4, 27, T1)
          emitter.srl(T4, T2, 8); emitter.sb(T4, 28, T1)
          emitter.sb(T2, 29, T1)
          emitter.srl(T4, S1, 24); emitter.sb(T4, 30, T1)
          emitter.srl(T4, S1, 16); emitter.sb(T4, 31, T1)
          emitter.srl(T4, S1, 8); emitter.sb(T4, 32, T1)
          emitter.sb(S1, 33, T1)

          # Compute IPv4 checksum
          emitter.addiu(A0, T1, 14); emitter.ori(A1, ZERO, 20); emitter.move(A2, ZERO)
          emitter.call("net_checksum16")
          emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2E00)
          emitter.srl(T2, V0, 8); emitter.sb(T2, 24, T1); emitter.sb(V0, 25, T1)

          # UDP header at +34
          emitter.lw(T2, 8, S0) # local_port
          emitter.srl(T4, T2, 8); emitter.sb(T4, 34, T1); emitter.sb(T2, 35, T1)
          emitter.srl(T4, S2, 8); emitter.sb(T4, 36, T1); emitter.sb(S2, 37, T1)
          emitter.addiu(T3, S4, 8) # udp_len
          emitter.srl(T4, T3, 8); emitter.sb(T4, 38, T1); emitter.sb(T3, 39, T1)
          emitter.sb(ZERO, 40, T1); emitter.sb(ZERO, 41, T1)

          # Copy payload to +42
          emitter.addiu(T2, T1, 42)
          emitter.move(T3, S3)
          emitter.move(T4, S4)
          emitter.label("udps_cp")
          emitter.blez(T4, "udps_csum")
          emitter.nop
          emitter.lbu(T5, 0, T3); emitter.sb(T5, 0, T2)
          emitter.addiu(T3, T3, 1); emitter.addiu(T2, T2, 1); emitter.addiu(T4, T4, -1)
          emitter.j("udps_cp"); emitter.nop

          emitter.label("udps_csum")
          # UDP Pseudo-header sum: src_ip_hi + src_ip_lo + dst_ip_hi + dst_ip_lo + 17 + udp_len
          emitter.lw(T2, 0xA4, T0)
          emitter.srl(T3, T2, 16); emitter.andi(T2, T2, 0xFFFF); emitter.addu(A2, T3, T2)
          emitter.srl(T3, S1, 16); emitter.andi(T4, S1, 0xFFFF); emitter.addu(A2, A2, T3); emitter.addu(A2, A2, T4)
          emitter.addiu(A2, A2, 17)
          emitter.addiu(A1, S4, 8)
          emitter.addu(A2, A2, A1)
          emitter.addiu(A0, T1, 34)
          emitter.call("net_checksum16")
          emitter.bnez(V0, "udps_st_cs"); emitter.nop; emitter.ori(V0, ZERO, 0xFFFF)
          emitter.label("udps_st_cs")
          emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2E00)
          emitter.srl(T2, V0, 8); emitter.sb(T2, 40, T1); emitter.sb(V0, 41, T1)

          emitter.move(A0, T1)
          emitter.addiu(A1, S4, 42)
          emitter.call("net_tx_raw_frame")
          emitter.move(V0, S4)
          emitter.j("udps_ret"); emitter.nop

          emitter.label("udps_fail")
          emitter.addiu(V0, ZERO, -1)
          emitter.label("udps_ret")
          emitter.lw(S5, 36, SP)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_UdpRecv"
          # A0 = sock_id, A1 = timeout_ms -> V0 = String
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # sock_idx (0..3)
          emitter.sw(S1, 36, SP) # sock_ptr
          emitter.sw(S2, 32, SP) # loops

          emitter.addiu(S0, A0, -1)
          emitter.sltiu(T0, S0, 4)
          emitter.beqz(T0, "udpr_empty")
          emitter.nop
          emitter.lui(T0, PERIPH_UPPER)
          emitter.ori(T1, ZERO, 48)
          emitter.multu(S0, T1); emitter.mflo(T1)
          emitter.addiu(S1, T0, 0x0140)
          emitter.addu(S1, S1, T1)

          emitter.move(S2, A1)
          emitter.bgtz(S2, "udpr_poll")
          emitter.nop
          emitter.ori(S2, ZERO, 1)

          emitter.label("udpr_poll")
          emitter.lw(T0, 28, S1) # rx_len
          emitter.bgtz(T0, "udpr_got")
          emitter.nop
          emitter.blez(S2, "udpr_empty")
          emitter.nop
          emitter.call("net_rx_step")
          emitter.li(A0, 15_000)
          emitter.call("cio_delay_ee")
          emitter.addiu(S2, S2, -1)
          emitter.j("udpr_poll"); emitter.nop

          emitter.label("udpr_got")
          emitter.lw(A1, 28, S1)
          emitter.sw(ZERO, 28, S1) # consume
          emitter.li(T0, 0x002B8000_u32)
          emitter.sll(T1, S0, 11) # slot * 2048
          emitter.addu(A0, T0, T1)
          emitter.call("cio_alloc_string_slice")
          emitter.j("udpr_ret"); emitter.nop

          emitter.label("udpr_empty")
          emitter.move(A0, ZERO); emitter.move(A1, ZERO)
          emitter.call("cio_alloc_string_slice")
          emitter.label("udpr_ret")
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_TcpConnect"
          # A0 = host_ip_str, A1 = port, A2 = timeout_ms -> V0 = sock_id (1..4) or -1
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # sock_idx (0..3)
          emitter.sw(S1, 52, SP) # sock_ptr
          emitter.sw(S2, 48, SP) # dst_ip
          emitter.sw(S3, 44, SP) # dst_port
          emitter.sw(S4, 40, SP) # loops

          emitter.move(S2, A0)
          emitter.move(S3, A1)
          emitter.move(S4, A2)

          # Check if A2 == -2 (query connected? for sock_id in A1 -> V0 = 1/0)
          emitter.addiu(T0, ZERO, -2)
          emitter.bne(S4, T0, "tcpc_chk_cfg")
          emitter.nop
          emitter.addiu(T1, S3, -1)
          emitter.sltiu(T2, T1, 4)
          emitter.beqz(T2, "tcpc_not_conn")
          emitter.nop
          emitter.lui(T0, PERIPH_UPPER)
          emitter.ori(T2, ZERO, 48); emitter.multu(T1, T2); emitter.mflo(T2)
          emitter.addiu(T3, T0, 0x0140); emitter.addu(T3, T3, T2)
          emitter.lw(T4, 0, T3); emitter.ori(T5, ZERO, 3)
          emitter.bne(T4, T5, "tcpc_not_conn")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.j("tcpc_ret"); emitter.nop
          emitter.label("tcpc_not_conn")
          emitter.move(V0, ZERO)
          emitter.j("tcpc_ret"); emitter.nop

          emitter.label("tcpc_chk_cfg")
          emitter.lui(T0, PERIPH_UPPER)
          emitter.lw(T1, 0xA0, T0)
          emitter.bnez(T1, "tcpc_cfg_ok")
          emitter.nop
          emitter.move(A0, ZERO); emitter.move(A1, ZERO); emitter.move(A2, ZERO)
          emitter.call("Citrine_NetConfigure")
          emitter.label("tcpc_cfg_ok")

          emitter.move(A0, S2)
          emitter.call("net_parse_ipv4")
          emitter.beqz(V0, "tcpc_fail")
          emitter.nop
          emitter.move(S2, V0)

          # Check if S3 encodes existing slot: (sock_id << 16) | port
          emitter.lui(T0, PERIPH_UPPER)
          emitter.srl(T6, S3, 16)
          emitter.andi(S3, S3, 0xFFFF)
          emitter.beqz(T6, "tcpc_alloc_new")
          emitter.nop
          emitter.addiu(S0, T6, -1)
          emitter.sltiu(T1, S0, 4)
          emitter.beqz(T1, "tcpc_fail")
          emitter.nop
          emitter.ori(T2, ZERO, 48); emitter.multu(S0, T2); emitter.mflo(T2)
          emitter.addiu(S1, T0, 0x0140); emitter.addu(S1, S1, T2)
          emitter.j("tcpc_init_slot"); emitter.nop

          # Allocate free socket slot
          emitter.label("tcpc_alloc_new")
          emitter.move(S0, ZERO)
          emitter.label("tcpc_slot")
          emitter.sltiu(T1, S0, 4)
          emitter.beqz(T1, "tcpc_fail")
          emitter.nop
          emitter.ori(T2, ZERO, 48)
          emitter.multu(S0, T2); emitter.mflo(T2)
          emitter.addiu(S1, T0, 0x0140)
          emitter.addu(S1, S1, T2)
          emitter.lw(T3, 0, S1)
          emitter.beqz(T3, "tcpc_init_slot")
          emitter.nop
          emitter.addiu(S0, S0, 1)
          emitter.j("tcpc_slot"); emitter.nop

          emitter.label("tcpc_init_slot")
          emitter.lw(T2, 0xBC, T0); emitter.addiu(T3, T2, 1); emitter.sw(T3, 0xBC, T0)
          emitter.ori(T3, ZERO, 2)
          emitter.sw(T3, 0, S1)  # state = 2 (TCP_SYN_SENT)
          emitter.sw(T3, 4, S1)  # proto = 2 (TCP)
          emitter.sw(T2, 8, S1)  # local_port
          emitter.sw(S2, 12, S1) # remote_ip
          emitter.sw(S3, 16, S1) # remote_port
          emitter.li(T4, 0x10203040_u32)
          emitter.addu(T4, T4, T2)
          emitter.sw(T4, 20, S1) # snd_nxt = ISS
          emitter.sw(ZERO, 24, S1)
          emitter.sw(ZERO, 28, S1)

          # Resolve ARP first
          emitter.move(A0, S2)
          emitter.call("net_arp_resolve")
          emitter.beqz(V0, "tcpc_free_fail")
          emitter.nop

          # Transmit SYN (flags = 0x02)
          emitter.move(A0, S1)
          emitter.ori(A1, ZERO, 0x02)
          emitter.move(A2, ZERO)
          emitter.move(A3, ZERO)
          emitter.call("net_tcp_send_seg")

          emitter.bgtz(S4, "tcpc_wait")
          emitter.nop
          emitter.ori(S4, ZERO, 500)
          emitter.label("tcpc_wait")
          emitter.call("net_rx_step")
          emitter.lw(T0, 0, S1)
          emitter.ori(T1, ZERO, 3) # TCP_ESTABLISHED?
          emitter.beq(T0, T1, "tcpc_ok")
          emitter.nop
          emitter.blez(S4, "tcpc_free_fail")
          emitter.nop
          # Retransmit SYN if S4 == 250
          emitter.ori(T1, ZERO, 250)
          emitter.bne(S4, T1, "tcpc_dly")
          emitter.nop
          emitter.move(A0, S1); emitter.ori(A1, ZERO, 0x02); emitter.move(A2, ZERO); emitter.move(A3, ZERO)
          emitter.call("net_tcp_send_seg")
          emitter.label("tcpc_dly")
          emitter.li(A0, 20_000)
          emitter.call("cio_delay_ee")
          emitter.addiu(S4, S4, -1)
          emitter.j("tcpc_wait"); emitter.nop

          emitter.label("tcpc_ok")
          emitter.addiu(V0, S0, 1)
          emitter.j("tcpc_ret"); emitter.nop

          emitter.label("tcpc_free_fail")
          emitter.sw(ZERO, 0, S1)
          emitter.label("tcpc_fail")
          emitter.addiu(V0, ZERO, -1)
          emitter.label("tcpc_ret")
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_TcpSend"
          # A0 = sock_id, A1 = payload_str -> V0 = bytes_sent or -1
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # sock_ptr
          emitter.sw(S1, 36, SP) # payload_str
          emitter.sw(S2, 32, SP) # payload_len
          emitter.sw(S3, 28, SP) # poll_cnt

          emitter.addiu(T0, A0, -1)
          emitter.sltiu(T1, T0, 4)
          emitter.beqz(T1, "tcps_fail")
          emitter.nop
          emitter.lui(T2, PERIPH_UPPER)
          emitter.ori(T3, ZERO, 48)
          emitter.multu(T0, T3); emitter.mflo(T3)
          emitter.addiu(S0, T2, 0x0140)
          emitter.addu(S0, S0, T3)
          emitter.lw(T4, 0, S0)
          emitter.ori(T5, ZERO, 3)
          emitter.bne(T4, T5, "tcps_fail")
          emitter.nop

          emitter.move(S1, A1)
          emitter.move(S2, ZERO)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T0, S1, T0)
          emitter.bnez(T0, "tcps_fail")
          emitter.nop
          emitter.label("tcps_len")
          emitter.sltiu(T0, S2, 1400)
          emitter.beqz(T0, "tcps_do")
          emitter.nop
          emitter.addu(T1, S1, S2)
          emitter.lbu(T2, 0, T1)
          emitter.beqz(T2, "tcps_do")
          emitter.nop
          emitter.addiu(S2, S2, 1)
          emitter.j("tcps_len"); emitter.nop

          emitter.label("tcps_do")
          emitter.sw(ZERO, 32, S0) # ack_flag = 0
          emitter.move(A0, S0)
          emitter.ori(A1, ZERO, 0x18) # PSH | ACK
          emitter.move(A2, S1)
          emitter.move(A3, S2)
          emitter.call("net_tcp_send_seg")
          emitter.lw(T0, 20, S0)
          emitter.addu(T0, T0, S2)
          emitter.sw(T0, 20, S0) # snd_nxt += len

          emitter.ori(S3, ZERO, 80)
          emitter.label("tcps_ack_w")
          emitter.call("net_rx_step")
          emitter.lw(T0, 32, S0)
          emitter.bnez(T0, "tcps_ok")
          emitter.nop
          emitter.addiu(S3, S3, -1)
          emitter.bgtz(S3, "tcps_ack_w")
          emitter.nop

          emitter.label("tcps_ok")
          emitter.move(V0, S2)
          emitter.j("tcps_ret"); emitter.nop
          emitter.label("tcps_fail")
          emitter.addiu(V0, ZERO, -1)
          emitter.label("tcps_ret")
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_TcpRecvOrClose"
          # A0 = sock_id, A1 = timeout_ms (>=0 recv, <0 close!) -> V0 = String
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # sock_idx (0..3)
          emitter.sw(S1, 36, SP) # sock_ptr
          emitter.sw(S2, 32, SP) # timeout_loops

          emitter.addiu(S0, A0, -1)
          emitter.sltiu(T0, S0, 4)
          emitter.beqz(T0, "tcprc_empty")
          emitter.nop
          emitter.lui(T0, PERIPH_UPPER)
          emitter.ori(T1, ZERO, 48)
          emitter.multu(S0, T1); emitter.mflo(T1)
          emitter.addiu(S1, T0, 0x0140)
          emitter.addu(S1, S1, T1)
          emitter.move(S2, A1)

          emitter.bgez(S2, "tcprc_recv")
          emitter.nop
          # Close socket: send FIN | ACK (0x11) and mark slot free
          emitter.lw(T0, 0, S1)
          emitter.ori(T1, ZERO, 3)
          emitter.bne(T0, T1, "tcprc_clr")
          emitter.nop
          emitter.move(A0, S1); emitter.ori(A1, ZERO, 0x11); emitter.move(A2, ZERO); emitter.move(A3, ZERO)
          emitter.call("net_tcp_send_seg")
          emitter.label("tcprc_clr")
          emitter.sw(ZERO, 0, S1)
          emitter.sw(ZERO, 28, S1)
          emitter.j("tcprc_empty"); emitter.nop

          emitter.label("tcprc_recv")
          emitter.bgtz(S2, "tcprc_poll")
          emitter.nop
          emitter.ori(S2, ZERO, 1)
          emitter.label("tcprc_poll")
          emitter.lw(T0, 28, S1) # rx_len
          emitter.bgtz(T0, "tcprc_got")
          emitter.nop
          emitter.blez(S2, "tcprc_empty")
          emitter.nop
          emitter.call("net_rx_step")
          emitter.li(A0, 15_000)
          emitter.call("cio_delay_ee")
          emitter.addiu(S2, S2, -1)
          emitter.j("tcprc_poll"); emitter.nop

          emitter.label("tcprc_got")
          emitter.lw(A1, 28, S1)
          emitter.sw(ZERO, 28, S1)
          emitter.li(T0, 0x002B8000_u32)
          emitter.sll(T1, S0, 11)
          emitter.addu(A0, T0, T1)
          emitter.call("cio_alloc_string_slice")
          emitter.j("tcprc_ret"); emitter.nop

          emitter.label("tcprc_empty")
          emitter.move(A0, ZERO); emitter.move(A1, ZERO)
          emitter.call("cio_alloc_string_slice")
          emitter.label("tcprc_ret")
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        else
          return false
        end
        true
      end

      # Shared internal Ethernet, Checksum, ARP, DHCP, ICMP, UDP & TCP helpers
      private def self.emit_network_internal_helpers(emitter : MipsEmitter)
        # ---------------------------------------------------------------------
        # net_parse_ipv4(A0 = "a.b.c.d" -> V0 = UInt32 host-order)
        # ---------------------------------------------------------------------
        emitter.label("net_parse_ipv4")
        emitter.lui(T0, 0x0010)
        emitter.sltu(T0, A0, T0)
        emitter.bnez(T0, "np4_zero")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.move(T1, ZERO) # cur_octet
        emitter.move(T2, A0)
        emitter.label("np4_loop")
        emitter.lbu(T3, 0, T2)
        emitter.beqz(T3, "np4_fin")
        emitter.nop
        emitter.ori(T4, ZERO, 0x2E) # '.'
        emitter.bne(T3, T4, "np4_dig")
        emitter.nop
        emitter.sll(V0, V0, 8)
        emitter.andi(T1, T1, 0xFF)
        emitter.or_(V0, V0, T1)
        emitter.move(T1, ZERO)
        emitter.addiu(T2, T2, 1)
        emitter.j("np4_loop"); emitter.nop
        emitter.label("np4_dig")
        emitter.addiu(T4, T3, -0x30)
        emitter.sltiu(T5, T4, 10)
        emitter.beqz(T5, "np4_fin")
        emitter.nop
        emitter.ori(T5, ZERO, 10)
        emitter.multu(T1, T5); emitter.mflo(T1)
        emitter.addu(T1, T1, T4)
        emitter.addiu(T2, T2, 1)
        emitter.j("np4_loop"); emitter.nop
        emitter.label("np4_fin")
        emitter.sll(V0, V0, 8)
        emitter.andi(T1, T1, 0xFF)
        emitter.or_(V0, V0, T1)
        emitter.jr(RA); emitter.nop
        emitter.label("np4_zero")
        emitter.move(V0, ZERO)
        emitter.jr(RA); emitter.nop

        # ---------------------------------------------------------------------
        # net_checksum16(A0 = buf, A1 = len, A2 = init_sum -> V0 = ~sum & 0xFFFF)
        # ---------------------------------------------------------------------
        emitter.label("net_checksum16")
        emitter.move(T0, A0)
        emitter.move(T1, A1)
        emitter.move(T2, A2)
        emitter.label("ncs_loop")
        emitter.slti(T3, T1, 2)
        emitter.bnez(T3, "ncs_odd")
        emitter.nop
        emitter.lbu(T4, 0, T0)
        emitter.lbu(T5, 1, T0)
        emitter.sll(T4, T4, 8)
        emitter.or_(T4, T4, T5)
        emitter.addu(T2, T2, T4)
        emitter.addiu(T0, T0, 2)
        emitter.addiu(T1, T1, -2)
        emitter.j("ncs_loop"); emitter.nop
        emitter.label("ncs_odd")
        emitter.blez(T1, "ncs_fold")
        emitter.nop
        emitter.lbu(T4, 0, T0)
        emitter.sll(T4, T4, 8)
        emitter.addu(T2, T2, T4)
        emitter.label("ncs_fold")
        emitter.srl(T3, T2, 16)
        emitter.andi(T2, T2, 0xFFFF)
        emitter.addu(T2, T2, T3)
        emitter.srl(T3, T2, 16)
        emitter.addu(T2, T2, T3)
        emitter.xori(V0, T2, 0xFFFF)
        emitter.andi(V0, V0, 0xFFFF)
        emitter.jr(RA); emitter.nop

        # ---------------------------------------------------------------------
        # net_tx_raw_frame(A0 = frame_ptr, A1 = frame_len)
        # ---------------------------------------------------------------------
        emitter.label("net_tx_raw_frame")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP)
        emitter.sw(S1, 36, SP)
        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "ntx_ret")
        emitter.nop
        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x0600)
        emitter.sw(S1, 0, T1)
        emitter.addiu(T2, T1, 0x40)
        emitter.move(T3, S0)
        emitter.move(T4, S1)
        emitter.label("ntx_cp")
        emitter.blez(T4, "ntx_zero_pad")
        emitter.nop
        emitter.lbu(T5, 0, T3); emitter.sb(T5, 0, T2)
        emitter.addiu(T3, T3, 1); emitter.addiu(T2, T2, 1); emitter.addiu(T4, T4, -1)
        emitter.j("ntx_cp"); emitter.nop
        emitter.label("ntx_zero_pad")
        emitter.sw(ZERO, 0, T2)

        emitter.addiu(A0, T0, 0x0280)
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_NET_TX_RAW)
        emitter.move(A2, T1)
        emitter.addiu(A3, S1, 80)
        emitter.andi(T5, A3, 0xFFF0)
        emitter.addiu(A3, T5, 16)
        emitter.sw(T1, 16, SP)
        emitter.ori(T5, ZERO, 16)
        emitter.sw(T5, 20, SP)
        emitter.call("cio_sif_call")
        emitter.label("ntx_ret")
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # net_rx_step (polls 1 frame from SMAP RX FIFO; handles ARP, ICMP, DHCP, UDP, TCP!)
        # Returns V0 = frame_len (>0 if frame processed, 0 if FIFO empty)
        # ---------------------------------------------------------------------
        emitter.label("net_rx_step")
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # base 0x002B0000
        emitter.sw(S1, 52, SP) # rx_buf (0x3600)
        emitter.sw(S2, 48, SP) # frame_len
        emitter.sw(S3, 44, SP) # src_ip
        emitter.sw(S4, 40, SP) # l4_ptr

        emitter.call("cio_ensure_cio")
        emitter.beqz(V0, "nrx_empty")
        emitter.nop

        emitter.lui(S0, PERIPH_UPPER)
        emitter.addiu(T0, S0, 0x0600)
        emitter.sw(ZERO, 0, T0)
        emitter.addiu(A0, S0, 0x0280)
        emitter.ori(A1, ZERO, CitrineIoIrxBuilder::CMD_NET_RX_RAW)
        emitter.move(A2, T0)
        emitter.ori(A3, ZERO, 16)
        emitter.sw(T0, 16, SP)
        emitter.ori(T1, ZERO, 1600)
        emitter.sw(T1, 20, SP)
        emitter.call("cio_sif_call")

        emitter.lw(S2, 0x0600, S0)
        emitter.slti(T0, S2, 14)
        emitter.bnez(T0, "nrx_empty")
        emitter.nop

        # Copy received frame into net_rx_buf (0x3600) so 0x0600 is free for outgoing ARP/ACK TX!
        emitter.addiu(S1, S0, 0x3600)
        emitter.addiu(T0, S0, 0x0640)
        emitter.move(T1, S1)
        emitter.move(T2, S2)
        emitter.label("nrx_cp")
        emitter.blez(T2, "nrx_parse")
        emitter.nop
        emitter.lbu(T3, 0, T0); emitter.sb(T3, 0, T1)
        emitter.addiu(T0, T0, 1); emitter.addiu(T1, T1, 1); emitter.addiu(T2, T2, -1)
        emitter.j("nrx_cp"); emitter.nop

        emitter.label("nrx_parse")
        emitter.lbu(T0, 12, S1); emitter.lbu(T1, 13, S1)
        emitter.sll(T0, T0, 8); emitter.or_(T0, T0, T1) # ethertype
        emitter.ori(T2, ZERO, 0x0806)
        emitter.beq(T0, T2, "nrx_arp")
        emitter.nop
        emitter.ori(T2, ZERO, 0x0800)
        emitter.beq(T0, T2, "nrx_ipv4")
        emitter.nop
        emitter.j("nrx_done"); emitter.nop

        # --- ARP Frame (0x0806) ---
        emitter.label("nrx_arp")
        emitter.slti(T0, S2, 42)
        emitter.bnez(T0, "nrx_done")
        emitter.nop
        # Record sender IP (+28..31) & sender MAC (+22..27) into ARP Cache slot 0..3
        emitter.lbu(T0, 28, S1); emitter.sll(T0, T0, 24)
        emitter.lbu(T1, 29, S1); emitter.sll(T1, T1, 16); emitter.or_(T0, T0, T1)
        emitter.lbu(T1, 30, S1); emitter.sll(T1, T1, 8); emitter.or_(T0, T0, T1)
        emitter.lbu(T1, 31, S1); emitter.or_(S3, T0, T1) # spa
        emitter.beqz(S3, "nrx_arp_chk_req")
        emitter.nop
        emitter.andi(T2, S3, 3)
        emitter.sll(T2, T2, 4)
        emitter.addiu(T3, S0, 0x0100)
        emitter.addu(T3, T3, T2)
        emitter.ori(T4, ZERO, 1); emitter.sw(T4, 0, T3)
        emitter.sw(S3, 4, T3)
        6.times { |k| emitter.lbu(T4, 22 + k, S1); emitter.sb(T4, 8 + k, T3) }

        emitter.label("nrx_arp_chk_req")
        emitter.lbu(T0, 21, S1) # oper lo == 1 (Request)?
        emitter.ori(T1, ZERO, 1)
        emitter.bne(T0, T1, "nrx_done")
        emitter.nop
        emitter.lbu(T0, 38, S1); emitter.sll(T0, T0, 24)
        emitter.lbu(T1, 39, S1); emitter.sll(T1, T1, 16); emitter.or_(T0, T0, T1)
        emitter.lbu(T1, 40, S1); emitter.sll(T1, T1, 8); emitter.or_(T0, T0, T1)
        emitter.lbu(T1, 41, S1); emitter.or_(T0, T0, T1) # tpa
        emitter.lw(T2, 0xA4, S0)                         # local_ip
        emitter.bne(T0, T2, "nrx_done")
        emitter.nop

        # Build & transmit 42-byte ARP Reply at 0x2E00!
        emitter.addiu(T3, S0, 0x2E00)
        6.times do |k|
          emitter.lbu(T4, 22 + k, S1); emitter.sb(T4, k, T3); emitter.sb(T4, 32 + k, T3)
          emitter.lbu(T4, 0xB0 + k, S0); emitter.sb(T4, 6 + k, T3); emitter.sb(T4, 22 + k, T3)
        end
        emitter.ori(T4, ZERO, 0x08); emitter.sb(T4, 12, T3); emitter.ori(T4, ZERO, 0x06); emitter.sb(T4, 13, T3)
        emitter.sb(ZERO, 14, T3); emitter.ori(T4, ZERO, 1); emitter.sb(T4, 15, T3)
        emitter.ori(T4, ZERO, 0x08); emitter.sb(T4, 16, T3); emitter.sb(ZERO, 17, T3)
        emitter.ori(T4, ZERO, 6); emitter.sb(T4, 18, T3); emitter.ori(T4, ZERO, 4); emitter.sb(T4, 19, T3)
        emitter.sb(ZERO, 20, T3); emitter.ori(T4, ZERO, 2); emitter.sb(T4, 21, T3)
        4.times do |k|
          emitter.lbu(T4, 38 + k, S1); emitter.sb(T4, 28 + k, T3)
          emitter.lbu(T4, 28 + k, S1); emitter.sb(T4, 38 + k, T3)
        end
        emitter.move(A0, T3); emitter.ori(A1, ZERO, 42)
        emitter.call("net_tx_raw_frame")
        emitter.j("nrx_done"); emitter.nop

        # --- IPv4 Frame (0x0800) ---
        emitter.label("nrx_ipv4")
        emitter.slti(T0, S2, 34)
        emitter.bnez(T0, "nrx_done")
        emitter.nop
        emitter.lbu(T0, 14, S1)
        emitter.andi(T0, T0, 0x0F)
        emitter.sll(T0, T0, 2) # ihl bytes (typically 20)
        emitter.addiu(S4, S1, 14)
        emitter.addu(S4, S4, T0) # S4 = L4 header ptr

        # Opportunistically cache sender MAC if on local subnet!
        emitter.lbu(T1, 26, S1); emitter.sll(T1, T1, 24)
        emitter.lbu(T2, 27, S1); emitter.sll(T2, T2, 16); emitter.or_(T1, T1, T2)
        emitter.lbu(T2, 28, S1); emitter.sll(T2, T2, 8); emitter.or_(T1, T1, T2)
        emitter.lbu(T2, 29, S1); emitter.or_(S3, T1, T2) # src_ip
        emitter.beqz(S3, "nrx_ip_proto")
        emitter.nop
        emitter.andi(T2, S3, 3); emitter.sll(T2, T2, 4); emitter.addiu(T3, S0, 0x0100); emitter.addu(T3, T3, T2)
        emitter.ori(T4, ZERO, 1); emitter.sw(T4, 0, T3); emitter.sw(S3, 4, T3)
        6.times { |k| emitter.lbu(T4, 6 + k, S1); emitter.sb(T4, 8 + k, T3) }

        emitter.label("nrx_ip_proto")
        emitter.lbu(T1, 23, S1)  # IPv4 protocol
        emitter.ori(T2, ZERO, 1) # ICMP?
        emitter.beq(T1, T2, "nrx_icmp")
        emitter.nop
        emitter.ori(T2, ZERO, 17) # UDP?
        emitter.beq(T1, T2, "nrx_udp")
        emitter.nop
        emitter.ori(T2, ZERO, 6) # TCP?
        emitter.beq(T1, T2, "nrx_tcp")
        emitter.nop
        emitter.j("nrx_done"); emitter.nop

        # --- ICMP Echo Reply (Type 8 -> Type 0) ---
        emitter.label("nrx_icmp")
        emitter.lbu(T0, 0, S4)
        emitter.ori(T1, ZERO, 8)
        emitter.bne(T0, T1, "nrx_done")
        emitter.nop
        emitter.addiu(T2, S0, 0x2E00)
        emitter.move(T3, S1); emitter.move(T4, T2); emitter.move(T5, S2)
        emitter.label("nrx_icmp_cp")
        emitter.blez(T5, "nrx_icmp_fix"); emitter.nop
        emitter.lbu(T6, 0, T3); emitter.sb(T6, 0, T4)
        emitter.addiu(T3, T3, 1); emitter.addiu(T4, T4, 1); emitter.addiu(T5, T5, -1)
        emitter.j("nrx_icmp_cp"); emitter.nop
        emitter.label("nrx_icmp_fix")
        6.times do |k|
          emitter.lbu(T6, 6 + k, S1); emitter.sb(T6, k, T2)
          emitter.lbu(T6, 0xB0 + k, S0); emitter.sb(T6, 6 + k, T2)
        end
        4.times do |k|
          emitter.lbu(T6, 30 + k, S1); emitter.sb(T6, 26 + k, T2)
          emitter.lbu(T6, 26 + k, S1); emitter.sb(T6, 30 + k, T2)
        end
        emitter.subu(T6, S4, S1)
        emitter.addu(T7, T2, T6) # icmp_hdr in tx
        emitter.sb(ZERO, 0, T7); emitter.sb(ZERO, 2, T7); emitter.sb(ZERO, 3, T7)
        emitter.move(A0, T7); emitter.subu(A1, S2, T6); emitter.move(A2, ZERO)
        emitter.call("net_checksum16")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T2, T0, 0x2E00)
        emitter.subu(T6, S4, S1); emitter.addu(T7, T2, T6)
        emitter.srl(T8, V0, 8); emitter.sb(T8, 2, T7); emitter.sb(V0, 3, T7)
        emitter.move(A0, T2); emitter.move(A1, S2)
        emitter.call("net_tx_raw_frame")
        emitter.j("nrx_done"); emitter.nop

        # --- UDP Demux (DHCP port 68 + User Sockets 1..4) ---
        emitter.label("nrx_udp")
        emitter.lbu(T0, 2, S4); emitter.lbu(T1, 3, S4); emitter.sll(T0, T0, 8); emitter.or_(T0, T0, T1) # dst_port
        emitter.lbu(T2, 4, S4); emitter.lbu(T3, 5, S4); emitter.sll(T2, T2, 8); emitter.or_(T2, T2, T3) # udp_len
        emitter.addiu(T2, T2, -8)                                                                       # payload_len
        emitter.bltz(T2, "nrx_done")
        emitter.nop

        # Check DHCP client port 68
        emitter.ori(T3, ZERO, 68)
        emitter.bne(T0, T3, "nrx_udp_socks")
        emitter.nop
        emitter.slti(T3, T2, 240)
        emitter.bnez(T3, "nrx_done")
        emitter.nop
        # Parse DHCP OFFER/ACK at S4 + 8: yiaddr (+16..19 = +24..27 from S4)
        emitter.lbu(T4, 24, S4); emitter.sll(T4, T4, 24)
        emitter.lbu(T5, 25, S4); emitter.sll(T5, T5, 16); emitter.or_(T4, T4, T5)
        emitter.lbu(T5, 26, S4); emitter.sll(T5, T5, 8); emitter.or_(T4, T4, T5)
        emitter.lbu(T5, 27, S4); emitter.or_(T4, T4, T5)
        emitter.beqz(T4, "nrx_done")
        emitter.nop
        emitter.sw(T4, 0xA4, S0) # local_ip = yiaddr!
        # Default mask 255.255.255.0 & gateway = siaddr (+20..23 = +28..31 from S4) if non-zero
        emitter.li(T5, 0xFFFFFF00_u32); emitter.sw(T5, 0xA8, S0)
        emitter.and_(T6, T4, T5); emitter.ori(T6, T6, 1); emitter.sw(T6, 0xAC, S0)
        emitter.lbu(T5, 28, S4); emitter.sll(T5, T5, 24)
        emitter.lbu(T6, 29, S4); emitter.sll(T6, T6, 16); emitter.or_(T5, T5, T6)
        emitter.lbu(T6, 30, S4); emitter.sll(T6, T6, 8); emitter.or_(T5, T5, T6)
        emitter.lbu(T6, 31, S4); emitter.or_(T5, T5, T6)
        emitter.beqz(T5, "nrx_dhcp_opts")
        emitter.nop
        emitter.sw(T5, 0xAC, S0)
        emitter.label("nrx_dhcp_opts")
        # Scan DHCP options starting at S4 + 8 + 240 = S4 + 248 for Opt 1 (Mask) & Opt 3 (Router)
        emitter.addiu(T5, S4, 248)
        emitter.ori(T6, ZERO, 64)
        emitter.label("nrx_dhcp_opt_l")
        emitter.blez(T6, "nrx_dhcp_mark")
        emitter.nop
        emitter.lbu(T7, 0, T5)
        emitter.ori(T8, ZERO, 0xFF)
        emitter.beq(T7, T8, "nrx_dhcp_mark")
        emitter.nop
        emitter.beqz(T7, "nrx_dhcp_pad")
        emitter.nop
        emitter.lbu(T8, 1, T5)   # opt_len
        emitter.ori(T9, ZERO, 1) # Subnet Mask?
        emitter.bne(T7, T9, "nrx_dhcp_o3")
        emitter.nop
        emitter.lbu(T9, 2, T5); emitter.sll(T9, T9, 24)
        emitter.lbu(AT, 3, T5); emitter.sll(AT, AT, 16); emitter.or_(T9, T9, AT)
        emitter.lbu(AT, 4, T5); emitter.sll(AT, AT, 8); emitter.or_(T9, T9, AT)
        emitter.lbu(AT, 5, T5); emitter.or_(T9, T9, AT); emitter.sw(T9, 0xA8, S0)
        emitter.label("nrx_dhcp_o3")
        emitter.ori(T9, ZERO, 3) # Router?
        emitter.bne(T7, T9, "nrx_dhcp_oadv")
        emitter.nop
        emitter.lbu(T9, 2, T5); emitter.sll(T9, T9, 24)
        emitter.lbu(AT, 3, T5); emitter.sll(AT, AT, 16); emitter.or_(T9, T9, AT)
        emitter.lbu(AT, 4, T5); emitter.sll(AT, AT, 8); emitter.or_(T9, T9, AT)
        emitter.lbu(AT, 5, T5); emitter.or_(T9, T9, AT); emitter.sw(T9, 0xAC, S0)
        emitter.label("nrx_dhcp_oadv")
        emitter.addiu(T8, T8, 2)
        emitter.addu(T5, T5, T8)
        emitter.addiu(T6, T6, -1)
        emitter.j("nrx_dhcp_opt_l"); emitter.nop
        emitter.label("nrx_dhcp_pad")
        emitter.addiu(T5, T5, 1); emitter.addiu(T6, T6, -1)
        emitter.j("nrx_dhcp_opt_l"); emitter.nop
        emitter.label("nrx_dhcp_mark")
        emitter.ori(T7, ZERO, 1); emitter.sw(T7, 0xA0, S0)
        emitter.j("nrx_done"); emitter.nop

        emitter.label("nrx_udp_socks")
        emitter.move(T3, ZERO) # slot 0..3
        emitter.label("nrx_us_l")
        emitter.sltiu(T4, T3, 4)
        emitter.beqz(T4, "nrx_done")
        emitter.nop
        emitter.ori(T5, ZERO, 48)
        emitter.multu(T3, T5); emitter.mflo(T5)
        emitter.addiu(T6, S0, 0x0140); emitter.addu(T6, T6, T5)
        emitter.lw(T7, 0, T6)
        emitter.ori(T8, ZERO, 1)
        emitter.bne(T7, T8, "nrx_us_nx")
        emitter.nop
        emitter.lw(T7, 8, T6)
        emitter.bne(T7, T0, "nrx_us_nx")
        emitter.nop
        # Match! Copy T2 bytes from S4 + 8 into 0x002B8000 + slot*2048
        emitter.sltiu(T7, T2, 2048)
        emitter.bnez(T7, "nrx_us_cp0"); emitter.nop
        emitter.ori(T2, ZERO, 2047)
        emitter.label("nrx_us_cp0")
        emitter.sw(T2, 28, T6)
        emitter.li(T7, 0x002B8000_u32)
        emitter.sll(T8, T3, 11)
        emitter.addu(T7, T7, T8)
        emitter.addiu(T8, S4, 8)
        emitter.label("nrx_us_cp")
        emitter.blez(T2, "nrx_done"); emitter.nop
        emitter.lbu(T9, 0, T8); emitter.sb(T9, 0, T7)
        emitter.addiu(T8, T8, 1); emitter.addiu(T7, T7, 1); emitter.addiu(T2, T2, -1)
        emitter.j("nrx_us_cp"); emitter.nop
        emitter.label("nrx_us_nx")
        emitter.addiu(T3, T3, 1)
        emitter.j("nrx_us_l"); emitter.nop

        # --- TCP Demux ---
        emitter.label("nrx_tcp")
        emitter.lbu(T0, 0, S4); emitter.lbu(T1, 1, S4); emitter.sll(T0, T0, 8); emitter.or_(T0, T0, T1) # src_port
        emitter.lbu(T1, 2, S4); emitter.lbu(T2, 3, S4); emitter.sll(T1, T1, 8); emitter.or_(T1, T1, T2) # dst_port
        # Find matching TCP socket 0..3
        emitter.move(T3, ZERO)
        emitter.label("nrx_ts_l")
        emitter.sltiu(T4, T3, 4)
        emitter.beqz(T4, "nrx_done")
        emitter.nop
        emitter.ori(T5, ZERO, 48)
        emitter.multu(T3, T5); emitter.mflo(T5)
        emitter.addiu(T6, S0, 0x0140); emitter.addu(T6, T6, T5)
        emitter.lw(T7, 4, T6); emitter.ori(T8, ZERO, 2)
        emitter.bne(T7, T8, "nrx_ts_nx"); emitter.nop
        emitter.lw(T7, 8, T6); emitter.bne(T7, T1, "nrx_ts_nx"); emitter.nop
        emitter.lw(T7, 16, T6); emitter.bne(T7, T0, "nrx_ts_nx"); emitter.nop

        # Matched TCP socket T6 (slot T3)!
        emitter.lbu(T4, 4, S4); emitter.sll(T4, T4, 24)
        emitter.lbu(T5, 5, S4); emitter.sll(T5, T5, 16); emitter.or_(T4, T4, T5)
        emitter.lbu(T5, 6, S4); emitter.sll(T5, T5, 8); emitter.or_(T4, T4, T5)
        emitter.lbu(T5, 7, S4); emitter.or_(T4, T4, T5)                         # peer_seq
        emitter.lbu(T7, 12, S4); emitter.srl(T7, T7, 4); emitter.sll(T7, T7, 2) # tcp_hdr_len
        emitter.lbu(T8, 13, S4)                                                 # tcp_flags

        emitter.lw(T9, 0, T6)    # sock state
        emitter.ori(AT, ZERO, 2) # SYN_SENT?
        emitter.bne(T9, AT, "nrx_tcp_est")
        emitter.nop
        emitter.andi(AT, T8, 0x12)
        emitter.ori(T9, ZERO, 0x12) # SYN | ACK
        emitter.bne(AT, T9, "nrx_done")
        emitter.nop
        emitter.addiu(T4, T4, 1); emitter.sw(T4, 24, T6)                         # rcv_nxt = peer_seq + 1
        emitter.lw(T5, 20, T6); emitter.addiu(T5, T5, 1); emitter.sw(T5, 20, T6) # snd_nxt += 1
        emitter.ori(T5, ZERO, 3); emitter.sw(T5, 0, T6)                          # state = ESTABLISHED!
        emitter.move(A0, T6); emitter.ori(A1, ZERO, 0x10); emitter.move(A2, ZERO); emitter.move(A3, ZERO)
        emitter.call("net_tcp_send_seg")
        emitter.j("nrx_done"); emitter.nop

        emitter.label("nrx_tcp_est")
        emitter.andi(AT, T8, 0x10) # ACK?
        emitter.beqz(AT, "nrx_tcp_data")
        emitter.nop
        emitter.ori(AT, ZERO, 1); emitter.sw(AT, 32, T6) # ack_received = 1

        emitter.label("nrx_tcp_data")
        # ip_total_len at 16..17(S1)
        emitter.lbu(T5, 16, S1); emitter.lbu(T9, 17, S1); emitter.sll(T5, T5, 8); emitter.or_(T5, T5, T9)
        emitter.subu(AT, S4, S1)
        emitter.addiu(AT, AT, -14) # ihl
        emitter.subu(T5, T5, AT)
        emitter.subu(T5, T5, T7) # T5 = tcp_payload_len!
        emitter.blez(T5, "nrx_tcp_chk_fin")
        emitter.nop

        # Append T5 bytes from S4 + T7 into socket buffer 0x002B8000 + T3*2048!
        emitter.lw(T9, 28, T6) # cur rx_len
        emitter.li(AT, 0x002B8000_u32)
        emitter.sll(T0, T3, 11)
        emitter.addu(AT, AT, T0)
        emitter.addu(AT, AT, T9) # dst
        emitter.addu(T0, S4, T7) # src
        emitter.move(T1, T5)
        emitter.label("nrx_tcp_cp")
        emitter.blez(T1, "nrx_tcp_cp_d"); emitter.nop
        emitter.sltiu(T2, T9, 2047)
        emitter.beqz(T2, "nrx_tcp_cp_d"); emitter.nop
        emitter.lbu(T2, 0, T0); emitter.sb(T2, 0, AT)
        emitter.addiu(T0, T0, 1); emitter.addiu(AT, AT, 1)
        emitter.addiu(T9, T9, 1); emitter.addiu(T1, T1, -1)
        emitter.j("nrx_tcp_cp"); emitter.nop
        emitter.label("nrx_tcp_cp_d")
        emitter.sw(T9, 28, T6)
        emitter.lw(T0, 24, T6); emitter.addu(T0, T0, T5); emitter.sw(T0, 24, T6) # rcv_nxt += payload_len
        # Check if FIN also set -> rcv_nxt += 1
        emitter.andi(T1, T8, 0x01)
        emitter.beqz(T1, "nrx_tcp_send_ack")
        emitter.nop
        emitter.addiu(T0, T0, 1); emitter.sw(T0, 24, T6)
        emitter.label("nrx_tcp_send_ack")
        emitter.move(A0, T6); emitter.ori(A1, ZERO, 0x10); emitter.move(A2, ZERO); emitter.move(A3, ZERO)
        emitter.call("net_tcp_send_seg")
        emitter.j("nrx_done"); emitter.nop

        emitter.label("nrx_tcp_chk_fin")
        emitter.andi(T1, T8, 0x01)
        emitter.beqz(T1, "nrx_done")
        emitter.nop
        emitter.lw(T0, 24, T6); emitter.addiu(T0, T0, 1); emitter.sw(T0, 24, T6)
        emitter.move(A0, T6); emitter.ori(A1, ZERO, 0x10); emitter.move(A2, ZERO); emitter.move(A3, ZERO)
        emitter.call("net_tcp_send_seg")
        emitter.j("nrx_done"); emitter.nop

        emitter.label("nrx_ts_nx")
        emitter.addiu(T3, T3, 1)
        emitter.j("nrx_ts_l"); emitter.nop

        emitter.label("nrx_done")
        emitter.move(V0, S2)
        emitter.j("nrx_ret"); emitter.nop
        emitter.label("nrx_empty")
        emitter.move(V0, ZERO)
        emitter.label("nrx_ret")
        emitter.lw(S4, 40, SP)
        emitter.lw(S3, 44, SP)
        emitter.lw(S2, 48, SP)
        emitter.lw(S1, 52, SP)
        emitter.lw(S0, 56, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 64)

        # ---------------------------------------------------------------------
        # net_arp_resolve(A0 = target_ip_u32 -> V0 = ptr to 6-byte dst_mac or 0)
        # ---------------------------------------------------------------------
        emitter.label("net_arp_resolve")
        emitter.addiu(SP, SP, -48)
        emitter.sw(RA, 44, SP)
        emitter.sw(S0, 40, SP) # base
        emitter.sw(S1, 36, SP) # nexthop_ip
        emitter.sw(S2, 32, SP) # retries

        emitter.lui(S0, PERIPH_UPPER)
        # Broadcast IP -> return broadcast MAC at 0x00F4..0x00F9
        emitter.addiu(T0, ZERO, -1)
        emitter.bne(A0, T0, "narp_nh")
        emitter.nop
        emitter.ori(T1, ZERO, 0xFF)
        6.times { |k| emitter.sb(T1, 0xF4 + k, S0) }
        emitter.addiu(V0, S0, 0xF4)
        emitter.j("narp_ret"); emitter.nop

        emitter.label("narp_nh")
        emitter.lw(T0, 0xA4, S0) # local_ip
        emitter.lw(T1, 0xA8, S0) # mask
        emitter.and_(T2, A0, T1)
        emitter.and_(T3, T0, T1)
        emitter.move(S1, A0)
        emitter.beq(T2, T3, "narp_chk")
        emitter.nop
        emitter.lw(S1, 0xAC, S0) # gateway_ip

        emitter.label("narp_chk")
        emitter.ori(S2, ZERO, 120)
        emitter.label("narp_loop")
        4.times do |slot|
          off = 0x0100 + slot * 16
          emitter.lw(T0, off, S0)
          emitter.beqz(T0, "narp_s_#{slot}")
          emitter.nop
          emitter.lw(T1, off + 4, S0)
          emitter.bne(T1, S1, "narp_s_#{slot}")
          emitter.nop
          emitter.addiu(V0, S0, off + 8)
          emitter.j("narp_ret"); emitter.nop
          emitter.label("narp_s_#{slot}")
        end

        emitter.blez(S2, "narp_fail")
        emitter.nop
        # Send ARP Who-Has on S2 == 120 or S2 == 60
        emitter.ori(T0, ZERO, 120)
        emitter.beq(S2, T0, "narp_tx")
        emitter.nop
        emitter.ori(T0, ZERO, 60)
        emitter.bne(S2, T0, "narp_poll")
        emitter.nop

        emitter.label("narp_tx")
        emitter.addiu(T1, S0, 0x2E00)
        emitter.ori(T2, ZERO, 0xFF)
        6.times do |k|
          emitter.sb(T2, k, T1)
          emitter.sb(ZERO, 32 + k, T1)
          emitter.lbu(T3, 0xB0 + k, S0); emitter.sb(T3, 6 + k, T1); emitter.sb(T3, 22 + k, T1)
        end
        emitter.ori(T2, ZERO, 0x08); emitter.sb(T2, 12, T1); emitter.ori(T2, ZERO, 0x06); emitter.sb(T2, 13, T1)
        emitter.sb(ZERO, 14, T1); emitter.ori(T2, ZERO, 1); emitter.sb(T2, 15, T1)
        emitter.ori(T2, ZERO, 0x08); emitter.sb(T2, 16, T1); emitter.sb(ZERO, 17, T1)
        emitter.ori(T2, ZERO, 6); emitter.sb(T2, 18, T1); emitter.ori(T2, ZERO, 4); emitter.sb(T2, 19, T1)
        emitter.sb(ZERO, 20, T1); emitter.ori(T2, ZERO, 1); emitter.sb(T2, 21, T1)
        emitter.lw(T2, 0xA4, S0)
        emitter.srl(T3, T2, 24); emitter.sb(T3, 28, T1)
        emitter.srl(T3, T2, 16); emitter.sb(T3, 29, T1)
        emitter.srl(T3, T2, 8); emitter.sb(T3, 30, T1)
        emitter.sb(T2, 31, T1)
        emitter.srl(T3, S1, 24); emitter.sb(T3, 38, T1)
        emitter.srl(T3, S1, 16); emitter.sb(T3, 39, T1)
        emitter.srl(T3, S1, 8); emitter.sb(T3, 40, T1)
        emitter.sb(S1, 41, T1)
        emitter.move(A0, T1); emitter.ori(A1, ZERO, 42)
        emitter.call("net_tx_raw_frame")

        emitter.label("narp_poll")
        emitter.call("net_rx_step")
        emitter.li(A0, 15_000)
        emitter.call("cio_delay_ee")
        emitter.addiu(S2, S2, -1)
        emitter.j("narp_loop"); emitter.nop

        emitter.label("narp_fail")
        emitter.move(V0, ZERO)
        emitter.label("narp_ret")
        emitter.lw(S2, 32, SP)
        emitter.lw(S1, 36, SP)
        emitter.lw(S0, 40, SP)
        emitter.lw(RA, 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 48)

        # ---------------------------------------------------------------------
        # net_tcp_send_seg(A0 = sock_ptr, A1 = tcp_flags, A2 = data_ptr, A3 = data_len)
        # ---------------------------------------------------------------------
        emitter.label("net_tcp_send_seg")
        emitter.addiu(SP, SP, -64)
        emitter.sw(RA, 60, SP)
        emitter.sw(S0, 56, SP) # sock_ptr
        emitter.sw(S1, 52, SP) # tcp_flags
        emitter.sw(S2, 48, SP) # data_ptr
        emitter.sw(S3, 44, SP) # data_len
        emitter.sw(S4, 40, SP) # dst_mac

        emitter.move(S0, A0)
        emitter.move(S1, A1)
        emitter.move(S2, A2)
        emitter.move(S3, A3)

        emitter.lw(A0, 12, S0) # remote_ip
        emitter.call("net_arp_resolve")
        emitter.beqz(V0, "ntcps_ret")
        emitter.nop
        emitter.move(S4, V0)

        emitter.lui(T0, PERIPH_UPPER)
        emitter.addiu(T1, T0, 0x2E00)
        6.times do |k|
          emitter.lbu(T2, k, S4); emitter.sb(T2, k, T1)
          emitter.lbu(T2, 0xB0 + k, T0); emitter.sb(T2, 6 + k, T1)
        end
        emitter.ori(T2, ZERO, 0x08); emitter.sb(T2, 12, T1); emitter.sb(ZERO, 13, T1)

        # IPv4 Header (+14..33)
        emitter.ori(T2, ZERO, 0x45); emitter.sb(T2, 14, T1); emitter.sb(ZERO, 15, T1)
        emitter.addiu(T3, S3, 40) # 20 IP + 20 TCP + S3
        emitter.srl(T2, T3, 8); emitter.sb(T2, 16, T1); emitter.sb(T3, 17, T1)
        emitter.lw(T2, 0xB8, T0); emitter.addiu(T2, T2, 1); emitter.sw(T2, 0xB8, T0)
        emitter.srl(T4, T2, 8); emitter.sb(T4, 18, T1); emitter.sb(T2, 19, T1)
        emitter.ori(T2, ZERO, 0x40); emitter.sb(T2, 20, T1); emitter.sb(ZERO, 21, T1) # DF
        emitter.ori(T2, ZERO, 64); emitter.sb(T2, 22, T1)
        emitter.ori(T2, ZERO, 6); emitter.sb(T2, 23, T1) # TCP = 6
        emitter.sb(ZERO, 24, T1); emitter.sb(ZERO, 25, T1)
        emitter.lw(T2, 0xA4, T0)
        emitter.srl(T4, T2, 24); emitter.sb(T4, 26, T1)
        emitter.srl(T4, T2, 16); emitter.sb(T4, 27, T1)
        emitter.srl(T4, T2, 8); emitter.sb(T4, 28, T1)
        emitter.sb(T2, 29, T1)
        emitter.lw(T2, 12, S0)
        emitter.srl(T4, T2, 24); emitter.sb(T4, 30, T1)
        emitter.srl(T4, T2, 16); emitter.sb(T4, 31, T1)
        emitter.srl(T4, T2, 8); emitter.sb(T4, 32, T1)
        emitter.sb(T2, 33, T1)

        emitter.addiu(A0, T1, 14); emitter.ori(A1, ZERO, 20); emitter.move(A2, ZERO)
        emitter.call("net_checksum16")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2E00)
        emitter.srl(T2, V0, 8); emitter.sb(T2, 24, T1); emitter.sb(V0, 25, T1)

        # TCP Header (+34..53, 20 bytes)
        emitter.lw(T2, 8, S0); emitter.srl(T3, T2, 8); emitter.sb(T3, 34, T1); emitter.sb(T2, 35, T1)
        emitter.lw(T2, 16, S0); emitter.srl(T3, T2, 8); emitter.sb(T3, 36, T1); emitter.sb(T2, 37, T1)
        emitter.lw(T2, 20, S0) # snd_nxt
        emitter.srl(T3, T2, 24); emitter.sb(T3, 38, T1)
        emitter.srl(T3, T2, 16); emitter.sb(T3, 39, T1)
        emitter.srl(T3, T2, 8); emitter.sb(T3, 40, T1)
        emitter.sb(T2, 41, T1)
        emitter.lw(T2, 24, S0) # rcv_nxt
        emitter.srl(T3, T2, 24); emitter.sb(T3, 42, T1)
        emitter.srl(T3, T2, 16); emitter.sb(T3, 43, T1)
        emitter.srl(T3, T2, 8); emitter.sb(T3, 44, T1)
        emitter.sb(T2, 45, T1)
        emitter.ori(T2, ZERO, 0x50); emitter.sb(T2, 46, T1)                           # data offset = 5 words (20B)
        emitter.sb(S1, 47, T1)                                                        # flags
        emitter.ori(T2, ZERO, 0x20); emitter.sb(T2, 48, T1); emitter.sb(ZERO, 49, T1) # win = 8192
        emitter.sb(ZERO, 50, T1); emitter.sb(ZERO, 51, T1)                            # checksum
        emitter.sb(ZERO, 52, T1); emitter.sb(ZERO, 53, T1)                            # urgent

        # Copy payload to +54
        emitter.addiu(T2, T1, 54)
        emitter.move(T3, S2)
        emitter.move(T4, S3)
        emitter.label("ntcps_cp")
        emitter.blez(T4, "ntcps_csum"); emitter.nop
        emitter.lbu(T5, 0, T3); emitter.sb(T5, 0, T2)
        emitter.addiu(T3, T3, 1); emitter.addiu(T2, T2, 1); emitter.addiu(T4, T4, -1)
        emitter.j("ntcps_cp"); emitter.nop

        emitter.label("ntcps_csum")
        emitter.lw(T2, 0xA4, T0)
        emitter.srl(T3, T2, 16); emitter.andi(T2, T2, 0xFFFF); emitter.addu(A2, T3, T2)
        emitter.lw(T2, 12, S0)
        emitter.srl(T3, T2, 16); emitter.andi(T2, T2, 0xFFFF); emitter.addu(A2, A2, T3); emitter.addu(A2, A2, T2)
        emitter.addiu(A2, A2, 6)
        emitter.addiu(A1, S3, 20)
        emitter.addu(A2, A2, A1)
        emitter.addiu(A0, T1, 34)
        emitter.call("net_checksum16")
        emitter.lui(T0, PERIPH_UPPER); emitter.addiu(T1, T0, 0x2E00)
        emitter.srl(T2, V0, 8); emitter.sb(T2, 50, T1); emitter.sb(V0, 51, T1)

        emitter.move(A0, T1)
        emitter.addiu(A1, S3, 54)
        emitter.call("net_tx_raw_frame")

        emitter.label("ntcps_ret")
        emitter.lw(S4, 40, SP)
        emitter.lw(S3, 44, SP)
        emitter.lw(S2, 48, SP)
        emitter.lw(S1, 52, SP)
        emitter.lw(S0, 56, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 64)

        # ---------------------------------------------------------------------
        # net_run_dhcp(-> V0 = 1 if leased, 0 on timeout)
        # Sends DHCPDISCOVER (broadcast UDP 68 -> 67) and waits for DHCPOFFER/ACK!
        # ---------------------------------------------------------------------
        emitter.label("net_run_dhcp")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(S1, 20, SP)

        emitter.lui(S0, PERIPH_UPPER)
        emitter.sw(ZERO, 0xA0, S0) # net_inited = 0

        # Build 342-byte Ethernet(14) + IPv4(20) + UDP(8) + RFC-2131 BOOTP/DHCP(300) at 0x2E00
        emitter.addiu(T0, S0, 0x2E00)
        emitter.ori(T1, ZERO, 90); emitter.move(T2, T0)
        emitter.label("ndhcp_z")
        emitter.sw(ZERO, 0, T2); emitter.addiu(T2, T2, 4); emitter.addiu(T1, T1, -1)
        emitter.bgtz(T1, "ndhcp_z"); emitter.nop

        emitter.ori(T1, ZERO, 0xFF)
        6.times do |k|
          emitter.sb(T1, k, T0)
          emitter.lbu(T2, 0xB0 + k, S0); emitter.sb(T2, 6 + k, T0); emitter.sb(T2, 70 + k, T0) # chaddr at +42+28 = +70
        end
        emitter.ori(T1, ZERO, 0x08); emitter.sb(T1, 12, T0); emitter.sb(ZERO, 13, T0)
        # IPv4 (len = 328 = 0x0148, src = 0.0.0.0, dst = 255.255.255.255)
        emitter.ori(T1, ZERO, 0x45); emitter.sb(T1, 14, T0)
        emitter.ori(T1, ZERO, 0x01); emitter.sb(T1, 16, T0); emitter.ori(T1, ZERO, 0x48); emitter.sb(T1, 17, T0)
        emitter.ori(T1, ZERO, 64); emitter.sb(T1, 22, T0)
        emitter.ori(T1, ZERO, 17); emitter.sb(T1, 23, T0)
        emitter.ori(T1, ZERO, 0xFF)
        4.times { |k| emitter.sb(T1, 30 + k, T0) }
        emitter.addiu(A0, T0, 14); emitter.ori(A1, ZERO, 20); emitter.move(A2, ZERO)
        emitter.call("net_checksum16")
        emitter.addiu(T0, S0, 0x2E00)
        emitter.srl(T1, V0, 8); emitter.sb(T1, 24, T0); emitter.sb(V0, 25, T0)

        # UDP (src=68, dst=67, len=308=0x0134, csum=0 allowed for IPv4 UDP)
        emitter.ori(T1, ZERO, 68); emitter.sb(T1, 35, T0)
        emitter.ori(T1, ZERO, 67); emitter.sb(T1, 37, T0)
        emitter.ori(T1, ZERO, 0x01); emitter.sb(T1, 38, T0); emitter.ori(T1, ZERO, 0x34); emitter.sb(T1, 39, T0)

        # DHCP (+42): op=1, htype=1, hlen=6, xid=0xC1720001, flags=0x8000
        emitter.ori(T1, ZERO, 1); emitter.sb(T1, 42, T0); emitter.sb(T1, 43, T0)
        emitter.ori(T1, ZERO, 6); emitter.sb(T1, 44, T0)
        emitter.ori(T1, ZERO, 0xC1); emitter.sb(T1, 46, T0); emitter.ori(T1, ZERO, 0x72); emitter.sb(T1, 47, T0)
        emitter.ori(T1, ZERO, 0x01); emitter.sb(T1, 49, T0)
        emitter.ori(T1, ZERO, 0x80); emitter.sb(T1, 52, T0)
        # Magic cookie 63 82 53 63 at +42 + 236 = +278
        emitter.ori(T1, ZERO, 0x63); emitter.sb(T1, 278, T0); emitter.sb(T1, 281, T0)
        emitter.ori(T1, ZERO, 0x82); emitter.sb(T1, 279, T0)
        emitter.ori(T1, ZERO, 0x53); emitter.sb(T1, 280, T0)
        # Option 53 = 1 (DISCOVER), Option 55 = [1, 3, 6], End 0xFF
        emitter.ori(T1, ZERO, 53); emitter.sb(T1, 282, T0)
        emitter.ori(T1, ZERO, 1); emitter.sb(T1, 283, T0); emitter.sb(T1, 284, T0)
        emitter.ori(T1, ZERO, 55); emitter.sb(T1, 285, T0)
        emitter.ori(T1, ZERO, 3); emitter.sb(T1, 286, T0)
        emitter.ori(T1, ZERO, 1); emitter.sb(T1, 287, T0)
        emitter.ori(T1, ZERO, 3); emitter.sb(T1, 288, T0)
        emitter.ori(T1, ZERO, 6); emitter.sb(T1, 289, T0)
        emitter.ori(T1, ZERO, 0xFF); emitter.sb(T1, 290, T0)

        emitter.move(A0, T0); emitter.ori(A1, ZERO, 342)
        emitter.call("net_tx_raw_frame")

        emitter.ori(S1, ZERO, 120)
        emitter.label("ndhcp_wait")
        emitter.call("net_rx_step")
        emitter.lw(V0, 0xA0, S0)
        emitter.bnez(V0, "ndhcp_send_req")
        emitter.nop
        emitter.li(A0, 15_000)
        emitter.call("cio_delay_ee")
        emitter.addiu(S1, S1, -1)
        emitter.bgtz(S1, "ndhcp_wait")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.j("ndhcp_ret")
        emitter.nop

        # Complete 4-way RFC-2131 handshake: send DHCPREQUEST (Option 53=3, Option 50=yiaddr, Option 54=server)
        emitter.label("ndhcp_send_req")
        emitter.addiu(T0, S0, 0x2E00)
        emitter.ori(T1, ZERO, 120); emitter.move(T2, T0)
        emitter.label("ndhcp_z2")
        emitter.sw(ZERO, 0, T2); emitter.addiu(T2, T2, 4); emitter.addiu(T1, T1, -1)
        emitter.bgtz(T1, "ndhcp_z2"); emitter.nop

        emitter.ori(T1, ZERO, 0xFF)
        6.times do |k|
          emitter.sb(T1, k, T0)
          emitter.lbu(T2, 0xB0 + k, S0); emitter.sb(T2, 6 + k, T0); emitter.sb(T2, 70 + k, T0)
        end
        emitter.ori(T1, ZERO, 0x08); emitter.sb(T1, 12, T0); emitter.sb(ZERO, 13, T0)
        # IPv4 len = 328 (0x0148), UDP len = 308 (0x0134), total frame = 342
        emitter.ori(T1, ZERO, 0x45); emitter.sb(T1, 14, T0)
        emitter.ori(T1, ZERO, 0x01); emitter.sb(T1, 16, T0); emitter.ori(T1, ZERO, 0x48); emitter.sb(T1, 17, T0)
        emitter.ori(T1, ZERO, 64); emitter.sb(T1, 22, T0)
        emitter.ori(T1, ZERO, 17); emitter.sb(T1, 23, T0)
        emitter.ori(T1, ZERO, 0xFF)
        4.times { |k| emitter.sb(T1, 30 + k, T0) }
        emitter.addiu(A0, T0, 14); emitter.ori(A1, ZERO, 20); emitter.move(A2, ZERO)
        emitter.call("net_checksum16")
        emitter.addiu(T0, S0, 0x2E00)
        emitter.srl(T1, V0, 8); emitter.sb(T1, 24, T0); emitter.sb(V0, 25, T0)

        emitter.ori(T1, ZERO, 68); emitter.sb(T1, 35, T0)
        emitter.ori(T1, ZERO, 67); emitter.sb(T1, 37, T0)
        emitter.ori(T1, ZERO, 0x01); emitter.sb(T1, 38, T0); emitter.ori(T1, ZERO, 0x34); emitter.sb(T1, 39, T0)

        emitter.ori(T1, ZERO, 1); emitter.sb(T1, 42, T0); emitter.sb(T1, 43, T0)
        emitter.ori(T1, ZERO, 6); emitter.sb(T1, 44, T0)
        emitter.ori(T1, ZERO, 0xC1); emitter.sb(T1, 46, T0); emitter.ori(T1, ZERO, 0x72); emitter.sb(T1, 47, T0)
        emitter.ori(T1, ZERO, 0x01); emitter.sb(T1, 49, T0)
        emitter.ori(T1, ZERO, 0x80); emitter.sb(T1, 52, T0)
        emitter.ori(T1, ZERO, 0x63); emitter.sb(T1, 278, T0); emitter.sb(T1, 281, T0)
        emitter.ori(T1, ZERO, 0x82); emitter.sb(T1, 279, T0)
        emitter.ori(T1, ZERO, 0x53); emitter.sb(T1, 280, T0)
        emitter.ori(T1, ZERO, 53); emitter.sb(T1, 282, T0)
        emitter.ori(T1, ZERO, 1); emitter.sb(T1, 283, T0)
        emitter.ori(T1, ZERO, 3); emitter.sb(T1, 284, T0)  # DHCPREQUEST = 3
        emitter.ori(T1, ZERO, 50); emitter.sb(T1, 285, T0) # Requested IP
        emitter.ori(T1, ZERO, 4); emitter.sb(T1, 286, T0)
        emitter.lw(T2, 0xA4, S0)
        emitter.srl(T3, T2, 24); emitter.sb(T3, 287, T0)
        emitter.srl(T3, T2, 16); emitter.sb(T3, 288, T0)
        emitter.srl(T3, T2, 8); emitter.sb(T3, 289, T0)
        emitter.sb(T2, 290, T0)
        emitter.ori(T1, ZERO, 54); emitter.sb(T1, 291, T0) # Server ID
        emitter.ori(T1, ZERO, 4); emitter.sb(T1, 292, T0)
        emitter.lw(T2, 0xAC, S0)
        emitter.srl(T3, T2, 24); emitter.sb(T3, 293, T0)
        emitter.srl(T3, T2, 16); emitter.sb(T3, 294, T0)
        emitter.srl(T3, T2, 8); emitter.sb(T3, 295, T0)
        emitter.sb(T2, 296, T0)
        emitter.ori(T1, ZERO, 0xFF); emitter.sb(T1, 297, T0)

        emitter.move(A0, T0); emitter.ori(A1, ZERO, 342)
        emitter.call("net_tx_raw_frame")

        emitter.ori(S1, ZERO, 40)
        emitter.label("ndhcp_ack_w")
        emitter.call("net_rx_step")
        emitter.li(A0, 10_000)
        emitter.call("cio_delay_ee")
        emitter.addiu(S1, S1, -1)
        emitter.bgtz(S1, "ndhcp_ack_w")
        emitter.nop
        emitter.ori(V0, ZERO, 1)

        emitter.label("ndhcp_ret")
        emitter.lw(S1, 20, SP)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end
    end
  end
end
