require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
{% unless flag?(:windows) %}
  require "socket"
{% end %}

describe "PS2 Hardware Execution: DEV9 SMAP 10/100 Ethernet Adapter (DHCP, ARP, IPv4, UDP, TCP)" do
  it "acquires a DHCP lease via SMAP and completes live UDP + TCP round-trip echo with host OS sockets" do
    log_file = File.join(Dir.tempdir, "citrine_host_net_echo_#{Process.pid}_#{Random.rand(1000..9999)}.log")
    ready_file = File.join(Dir.tempdir, "citrine_host_net_ready_#{Process.pid}_#{Random.rand(1000..9999)}.txt")
    ps_script = File.join(Dir.tempdir, "citrine_host_net_srv_#{Process.pid}_#{Random.rand(1000..9999)}.ps1")

    host_ip = "127.0.0.1"
    udp_port = 0
    tcp_port = 0
    helper_proc : Process? = nil

    {% if flag?(:windows) %}
      # Use native .NET Winsock2 UdpClient + TcpListener with Redirect::Close (file handshake)
      # to avoid Crystal Win32 IOCP socket/pipe teardown bugs across large multi-spec suites.
      File.write(ps_script, <<-PS1)
        param([string]$ReadyPath, [string]$LogPath)
        $ErrorActionPreference = "Stop"
        $ipObj = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
          Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' -and $_.GetIPProperties().GatewayAddresses.Count -gt 0 } |
          ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
          Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
          Select-Object -First 1
        $hostIp = if ($ipObj) { $ipObj.Address.IPAddressToString } else { "127.0.0.1" }

        $udp = [System.Net.Sockets.UdpClient]::new(0)
        $udpPort = ([System.Net.IPEndPoint]$udp.Client.LocalEndPoint).Port
        $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, 0)
        $tcp.Start()
        $tcpPort = ([System.Net.IPEndPoint]$tcp.LocalEndpoint).Port

        [System.IO.File]::WriteAllText($ReadyPath, "READY|$hostIp|$udpPort|$tcpPort")

        $udpTask = $udp.ReceiveAsync()
        $tcpTask = $tcp.AcceptTcpClientAsync()
        $udpDone = $false
        $tcpDone = $false
        $sw = [System.Diagnostics.Stopwatch]::StartNew()

        while ($sw.Elapsed.TotalSeconds -lt 30 -and (-not ($udpDone -and $tcpDone))) {
          if (-not $udpDone -and $udpTask.IsCompleted) {
            if ($udpTask.Status -eq 'RanToCompletion') {
              $res = $udpTask.Result
              $msg = [System.Text.Encoding]::UTF8.GetString($res.Buffer)
              Add-Content -Path $LogPath -Value "UDP:$msg"
              $reply = [System.Text.Encoding]::UTF8.GetBytes("HOST_UDP_PONG:$msg")
              [void]$udp.Send($reply, $reply.Length, $res.RemoteEndPoint)
              $udpDone = $true
            }
          }
          if (-not $tcpDone -and $tcpTask.IsCompleted) {
            if ($tcpTask.Status -eq 'RanToCompletion') {
              $cli = $tcpTask.Result
              $stream = $cli.GetStream()
              $stream.ReadTimeout = 3000
              $buf = New-Object byte[] 512
              $n = $stream.Read($buf, 0, 512)
              if ($n -gt 0) {
                $tmsg = [System.Text.Encoding]::UTF8.GetString($buf, 0, $n).Trim()
                Add-Content -Path $LogPath -Value "TCP:$tmsg"
                $ack = [System.Text.Encoding]::UTF8.GetBytes("HOST_TCP_ACK:$tmsg")
                $stream.Write($ack, $ack.Length * 0, $ack.Length)
                $stream.Flush()
              }
              $cli.Close()
              $tcpDone = $true
            }
          }
          Start-Sleep -Milliseconds 15
        }
        $udp.Close()
        $tcp.Stop()
      PS1

      p = Process.new(
        "pwsh",
        ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ps_script, ready_file, log_file],
        input: Process::Redirect::Close,
        output: Process::Redirect::Close,
        error: Process::Redirect::Close
      )
      helper_proc = p
      100.times do
        break if File.exists?(ready_file) && File.size(ready_file) > 6
        sleep 0.05.seconds
      end
      ready_line = File.exists?(ready_file) ? File.read(ready_file).strip : ""
      parts = ready_line.split("|")
      raise "Failed to start host network responder: #{ready_line}" unless parts.size == 4 && parts[0] == "READY"
      host_ip = parts[1]
      udp_port = parts[2].to_i
      tcp_port = parts[3].to_i
    {% else %}
      if cname = ENV["HOSTNAME"]?
        if infos = (Socket::Addrinfo.resolve(cname, 0, type: Socket::Type::DGRAM, family: Socket::Family::INET) rescue nil)
          if found = infos.find { |ai| !ai.ip_address.address.starts_with?("127.") && ai.ip_address.address != "0.0.0.0" }
            host_ip = found.ip_address.address
          end
        end
      end
      udp_srv = UDPSocket.new(Socket::Family::INET)
      udp_srv.bind("0.0.0.0", 0)
      udp_port = udp_srv.local_address.port
      tcp_srv = TCPServer.new("0.0.0.0", 0)
      tcp_port = tcp_srv.local_address.port
      spawn do
        msg, addr = udp_srv.receive
        File.open(log_file, "a") { |f| f.puts("UDP:#{msg}") }
        udp_srv.send("HOST_UDP_PONG:#{msg}", to: addr)
      rescue
      end
      spawn do
        if cli = tcp_srv.accept?
          slice = Bytes.new(512)
          n = cli.read(slice)
          if n > 0
            got = String.new(slice[0, n]).strip
            File.open(log_file, "a") { |f| f.puts("TCP:#{got}") }
            cli << "HOST_TCP_ACK:#{got}"
            cli.flush
          end
          cli.close rescue nil
        end
      rescue
      end
    {% end %}

    begin
      tc = Citrine::Spec::Ps2TestCase.new("network_smap_dhcp_udp_tcp")
      tc.auto_test_harness = true
      tc.with_ethernet(intercept_dhcp: true)
      tc.source <<-CR
        require "citrine/net"

        # 1. SMAP Hardware Presence & EEPROM MAC
        Test.assert(Net.present?, "smap_net_present")
        mac = Net.mac_address
        Test.assert_equal(17, mac.size, "smap_mac_format_len_17")
        Test.assert(mac != "00:00:00:00:00:00", "smap_mac_nonzero")

        # 2. 4-Way RFC-2131 DHCP Lease (DISCOVER -> OFFER -> REQUEST -> ACK)
        Test.assert(Net.dhcp!, "smap_dhcp_lease_ok")
        ip = Net.ip_address
        gw = Net.gateway
        mask = Net.subnet_mask
        debug_puts "[NET] PS2 IP=" + ip + " GW=" + gw + " MASK=" + mask + " MAC=" + mac
        Test.assert(ip != "0.0.0.0", "smap_ip_assigned")
        Test.assert(gw != "0.0.0.0", "smap_gw_assigned")
        Test.assert(mask != "0.0.0.0", "smap_mask_assigned")

        # 3. Live UDP Round-Trip Datagram Echo with Host OS Socket
        udp = UDPSocket.new(19400)
        udp_rx = ""
        attempt = 0
        while attempt < 5 && udp_rx == ""
          sent_b = udp.send_to("CITRINE_UDP_PING_64", "#{host_ip}", #{udp_port})
          if sent_b > 0
            udp_rx = udp.receive(600)
          end
          attempt += 1
        end
        udp.close
        Test.assert_equal("HOST_UDP_PONG:CITRINE_UDP_PING_64", udp_rx, "smap_udp_roundtrip_echo")

        # 4. Live TCP 3-Way Handshake + Stream Payload + Echo + FIN Close with Host OS Socket
        tcp = TCPSocket.new("#{host_ip}", #{tcp_port}, 1500)
        Test.assert(tcp.connected?, "smap_tcp_3way_handshake_connected")
        if tcp.connected?
          tsent = tcp.send("CITRINE_TCP_SYN_DATA\\n")
          Test.assert(tsent > 0, "smap_tcp_psh_ack_sent")
          tcp_rx = tcp.receive(1500)
          Test.assert_equal("HOST_TCP_ACK:CITRINE_TCP_SYN_DATA", tcp_rx, "smap_tcp_roundtrip_echo")
        else
          Test.fail("smap_tcp_psh_ack_sent")
          Test.fail("smap_tcp_roundtrip_echo")
        end
        tcp.close
      CR

      res = tc.run_and_verify(timeout: 25.seconds)

      if res.pcsx2_available?
        20.times do
          break if File.exists?(log_file) && File.read(log_file).includes?("TCP:")
          sleep 0.05.seconds
        end
        host_log = File.exists?(log_file) ? File.read(log_file) : ""
        host_log.includes?("UDP:CITRINE_UDP_PING_64").should be_true
        host_log.includes?("TCP:CITRINE_TCP_SYN_DATA").should be_true
      end
    ensure
      if hp = helper_proc
        {% if flag?(:windows) %}
          Process.run("taskkill", ["/F", "/T", "/PID", hp.pid.to_s], input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close) rescue nil
        {% else %}
          hp.terminate rescue nil
        {% end %}
        hp.wait rescue nil
      end
      File.delete(ps_script) if File.exists?(ps_script)
      File.delete(ready_file) if File.exists?(ready_file)
      File.delete(log_file) if File.exists?(log_file)
    end
  end
end
